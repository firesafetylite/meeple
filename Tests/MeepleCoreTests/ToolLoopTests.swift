import XCTest
@testable import MeepleCore

@MainActor
final class ToolLoopTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Helper", job: "")

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func makeVM(_ provider: ChatProvider, tools: ToolRegistry? = nil) -> ChatViewModel {
        ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m", tools: tools)
    }

    func testToolsAreOfferedToTheModel() async throws {
        let provider = ScriptedProvider(rounds: [])
        let vm = makeVM(provider)
        vm.send(text: "hi")
        await vm.waitForReply()
        let names = provider.requests.first?.tools.map(\.name) ?? []
        XCTAssertEqual(names, ["remember", "forget", "get_current_time", "write_note_file", "list_files", "read_file", "write_file", "run_command", "web_search", "web_fetch", "set_thinking", "send_attachment"])
        XCTAssertEqual(provider.requests.first?.tools.first { $0.name == "write_note_file" }?.risk, .risky)
    }

    func testSafeToolRunsAndResultGoesBack() async throws {
        let provider = ScriptedProvider(rounds: [[.text("Noting that. "), call("remember", #"{"text":"Likes tea"}"#, id: "c1")]],
                                        final: [.text("Got it.")])
        let vm = makeVM(provider)
        vm.send(text: "I like tea")
        await vm.waitForReply()
        XCTAssertEqual(vm.memory.notes.map(\.text), ["Likes tea"])
        XCTAssertEqual(vm.memory.notes.first?.source, .bot)
        XCTAssertEqual(provider.requests.count, 2)
        let second = provider.requests[1].messages
        XCTAssertEqual(second.map(\.role), [.system, .user, .assistant, .tool])
        XCTAssertEqual(second[2].toolCalls?.first?.id, "c1")
        XCTAssertEqual(second[3].toolCallID, "c1")
        XCTAssertTrue(second[3].content.hasPrefix("Saved to memory"))
        // The prompt is pinned for the conversation so providers can reuse the cached prefix, and it is
        // refreshed once per reply rather than once per tool round: rebuilding it here would change the
        // prefix between rounds and throw the cache away. The note lands on the next reply.
        XCTAssertFalse(second[0].content.contains("Likes tea"))
        XCTAssertEqual(vm.messages.last?.content, "Got it.")
        XCTAssertFalse(vm.isStreaming)
        XCTAssertEqual(storage.loadMessages(botID: bot.id), vm.messages)
    }

    func testForgetToolRemovesNote() async throws {
        let vm = makeVM(ScriptedProvider(rounds: []))
        let note = try vm.memory.add("Old fact")
        vm.provider = ScriptedProvider(rounds: [[call("forget", #"{"note":"\#(note.shortID)"}"#)]])
        vm.send(text: "forget it")
        await vm.waitForReply()
        XCTAssertEqual(vm.memory.notes, [])
    }

    func testMultipleRoundsAndCalls() async throws {
        let provider = ScriptedProvider(rounds: [
            [call("get_current_time", id: "t1")],
            [call("remember", #"{"text":"A"}"#, id: "r1"), call("remember", #"{"text":"B"}"#, id: "r2")],
        ], final: [.text("All done.")])
        let vm = makeVM(provider)
        vm.send(text: "go")
        await vm.waitForReply()
        XCTAssertEqual(provider.requests.count, 3)
        XCTAssertEqual(vm.memory.notes.map(\.text), ["A", "B"])
        let last = provider.requests[2].messages
        XCTAssertEqual(last.filter { $0.role == .tool }.compactMap(\.toolCallID), ["t1", "r1", "r2"])
        XCTAssertEqual(vm.messages.last?.content, "All done.")
        XCTAssertNil(vm.lastError)
    }

    /// Rounds of one tool call each, with different arguments so the loop breaker never fires.
    func varying(_ n: Int, from start: Int = 0, final: [StreamEvent] = [.text("Summary so far.")]) -> ScriptedProvider {
        ScriptedProvider(rounds: (start..<(start + n)).map { i in [call("get_current_time", #"{"n":"\#(i)"}"#, id: "v\(i)")] }, final: final)
    }

    func testRoundCapStopsEndlessToolUse() async throws {
        let provider = varying(10)
        let vm = makeVM(provider)
        vm.maxToolRounds = 3
        vm.send(text: "loop")
        await vm.waitForReply()
        // 3 tool rounds + the one that was refused + one tool-free summary request.
        XCTAssertEqual(provider.requests.count, 5)
        XCTAssertEqual(vm.messages.filter { $0.role == .tool }.count, 3)
        let summaryRequest = try XCTUnwrap(provider.requests.last)
        XCTAssertTrue(summaryRequest.tools.isEmpty)
        XCTAssertTrue(summaryRequest.messages.last?.content.hasPrefix("[Meeple] You've reached the tool step limit") == true)
        XCTAssertFalse(vm.messages.contains { $0.content.hasPrefix("[Meeple]") })   // the nudge is never saved
        XCTAssertNil(vm.lastError)
        XCTAssertFalse(vm.isStreaming)
        // The rounds ran out on request 5, so it played a tool call: no text, so no empty bubble.
        XCTAssertFalse(vm.messages.contains { $0.role == .assistant && $0.kind == .text && $0.content.isEmpty && $0.toolCalls == nil })
        let notice = try XCTUnwrap(vm.messages.last)
        XCTAssertEqual(notice.kind, .notice)
        XCTAssertFalse(notice.isError)
        XCTAssertEqual(notice.content, "Reached the tool step limit (3). Press Continue to let Helper keep going.")
        XCTAssertTrue(vm.canContinue(notice))
        // The refused calls are not left dangling in the next request.
        vm.provider = RecordingProvider(pieces: ["ok"])
        vm.send(text: "next")
        await vm.waitForReply()
        let sent = try XCTUnwrap((vm.provider as? RecordingProvider)?.calls.first)
        let asked = Set(sent.flatMap { $0.toolCalls ?? [] }.map(\.id))
        let answered = Set(sent.compactMap(\.toolCallID))
        XCTAssertEqual(asked, answered)
        XCTAssertFalse(vm.canContinue(notice))   // no longer the last message
    }

    func testFinalSummaryAnswersTheUser() async throws {
        let provider = ScriptedProvider(rounds: [[call("get_current_time", #"{"n":"1"}"#)], [call("get_current_time", #"{"n":"2"}"#)]],
                                        final: [.text("Here is what I found so far.")])
        let vm = makeVM(provider)
        vm.maxToolRounds = 1
        vm.send(text: "go")
        await vm.waitForReply()
        XCTAssertEqual(provider.requests.count, 3)
        let texts = vm.messages.filter { $0.role == .assistant && $0.kind == .text }.map(\.content)
        XCTAssertEqual(texts.last, "Here is what I found so far.")
        XCTAssertTrue(vm.messages.last?.content.hasPrefix(ChatViewModel.toolLimitPrefix) == true)
    }

    func testDefaultLimitIsTwentyFive() async throws {
        let provider = varying(30)
        let vm = makeVM(provider)
        XCTAssertEqual(vm.maxToolRounds, 25)
        vm.send(text: "lots")
        await vm.waitForReply()
        XCTAssertEqual(vm.messages.filter { $0.role == .tool }.count, 25)
        XCTAssertEqual(provider.requests.count, 27)
    }

    func testContinueResetsTheCounter() async throws {
        let vm = makeVM(varying(10))
        vm.maxToolRounds = 2
        vm.send(text: "go")
        await vm.waitForReply()
        XCTAssertEqual(vm.messages.filter { $0.role == .tool }.count, 2)
        let second = varying(2, from: 100, final: [.text("Finished.")])
        vm.provider = second
        vm.continueAfterLimit()
        await vm.waitForReply()
        // A fresh count: 2 more tool rounds, then the plain answer (no second limit).
        XCTAssertEqual(vm.messages.filter { $0.role == .tool }.count, 4)
        XCTAssertEqual(second.requests.count, 3)
        XCTAssertEqual(vm.messages.last?.content, "Finished.")
        XCTAssertEqual(vm.messages.filter { $0.role == .user }.last?.content, "Continue.")
        XCTAssertFalse(vm.messages.last.map(vm.canContinue) ?? true)
    }

    func testContinueNeedsTheLimitNoticeLast() async throws {
        let provider = ScriptedProvider(rounds: [], final: [.text("Hi.")])
        let vm = makeVM(provider)
        vm.send(text: "hi")
        await vm.waitForReply()
        vm.continueAfterLimit()
        await vm.waitForReply()
        XCTAssertEqual(provider.requests.count, 1)
        vm.addNotice("Handed off to X: hi")
        XCTAssertFalse(vm.canContinue(try XCTUnwrap(vm.messages.last)))
    }

    func testLoopBreakerRefusesTheSameCallRepeated() async throws {
        let provider = ScriptedProvider.endless("get_current_time", arguments: #"{"a":"1","b":"2"}"#)
        let vm = makeVM(provider)
        vm.send(text: "loop")
        await vm.waitForReply()
        let tools = vm.messages.filter { $0.role == .tool }
        XCTAssertEqual(tools.count, 4)
        XCTAssertFalse(tools[0].content.hasPrefix("Not run"))
        XCTAssertFalse(tools[1].content.hasPrefix("Not run"))
        XCTAssertTrue(tools[2].content.hasPrefix("Not run: you already made this exact call"), tools[2].content)
        XCTAssertTrue(tools[3].content.hasPrefix("Not run"))
        XCTAssertEqual(provider.requests.count, 5)   // 4 rounds + the tool-free summary
        XCTAssertTrue(provider.requests.last?.tools.isEmpty == true)
        XCTAssertTrue(vm.messages.last?.content.contains("kept repeating the same tool call") == true)
        XCTAssertFalse(vm.messages.last.map(vm.canContinue) ?? true)
    }

    func testLoopBreakerIgnoresKeyOrder() {
        XCTAssertEqual(ChatViewModel.canonicalArguments(#"{"a":1,"b":"x"}"#), ChatViewModel.canonicalArguments(#"{ "b":"x", "a":1 }"#))
    }

    func testStepSettingAppliesToChatsAndPersists() throws {
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in RecordingProvider() }
        XCTAssertEqual(app.maxToolRounds, 25)
        let vm = try XCTUnwrap(app.chat(for: bot.id))
        XCTAssertEqual(vm.maxToolRounds, 25)
        try app.setMaxToolSteps(50)
        XCTAssertEqual(vm.maxToolRounds, 50)
        XCTAssertEqual(storage.loadSettings().maxToolSteps, 50)
    }

    func testUnknownToolAndBadArguments() async throws {
        let provider = ScriptedProvider(rounds: [[call("rm_rf", id: "x1"), call("remember", "{not json", id: "x2")]])
        let vm = makeVM(provider)
        vm.send(text: "go")
        await vm.waitForReply()
        let results = vm.messages.filter { $0.role == .tool }.map(\.content)
        XCTAssertTrue(results[0].contains("no tool called"))
        XCTAssertTrue(results[1].contains("not a valid JSON"))
        XCTAssertEqual(vm.memory.notes, [])
    }

    func testCurrentTimeTool() async throws {
        let memory = BotMemory(botID: bot.id, storage: storage)
        var context = ToolContext(botID: bot.id, memory: memory, filesFolder: storage.filesFolder(bot.id))
        context.now = { Date(timeIntervalSince1970: 0) }
        context.timeZone = TimeZone(identifier: "UTC")!
        let text = try await CurrentTimeTool().run([:], context: context)
        XCTAssertTrue(text.contains("1970-01-01T00:00:00Z"))
    }

    func testWriteNoteFileStaysInsideBotFolder() async throws {
        XCTAssertEqual(WriteNoteFileTool.safeFileName("../../etc/passwd"), "etcpasswd.txt")
        XCTAssertEqual(WriteNoteFileTool.safeFileName("/tmp/x.txt"), "tmpx.txt")
        XCTAssertEqual(WriteNoteFileTool.safeFileName("..."), "note.txt")
        XCTAssertEqual(WriteNoteFileTool.safeFileName("Shopping list"), "Shopping list.txt")
        let memory = BotMemory(botID: bot.id, storage: storage)
        let context = ToolContext(botID: bot.id, memory: memory, filesFolder: storage.filesFolder(bot.id))
        _ = try await WriteNoteFileTool().run(["filename": "../../escape", "text": "hello"], context: context)
        let written = storage.filesFolder(bot.id).appendingPathComponent("escape.txt")
        XCTAssertEqual(try String(contentsOf: written, encoding: .utf8), "hello")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escape.txt").path))
        do {
            _ = try await WriteNoteFileTool().run(["filename": "big", "text": .string(String(repeating: "x", count: 20_001))], context: context)
            XCTFail("expected too long")
        } catch {}
    }
}
