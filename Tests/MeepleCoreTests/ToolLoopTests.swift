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
        XCTAssertEqual(names, ["remember", "forget", "get_current_time", "write_note_file", "list_files", "read_file", "write_file", "run_command", "set_thinking"])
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
        XCTAssertTrue(second[0].content.contains("Likes tea"))   // prompt rebuilt with the new note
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

    func testRoundCapStopsEndlessToolUse() async throws {
        let provider = ScriptedProvider.endless("get_current_time")
        let vm = makeVM(provider)
        vm.maxToolRounds = 3
        vm.send(text: "loop")
        await vm.waitForReply()
        XCTAssertEqual(provider.requests.count, 4)    // 3 tool rounds + the one that was refused
        XCTAssertEqual(vm.messages.filter { $0.role == .tool }.count, 3)
        XCTAssertEqual(vm.messages.last?.isError, true)
        XCTAssertTrue(vm.lastError?.contains("Stopped after 3 tool steps") == true)
        XCTAssertFalse(vm.isStreaming)
        // The refused calls are not left dangling in the next request.
        vm.provider = RecordingProvider(pieces: ["ok"])
        vm.send(text: "next")
        await vm.waitForReply()
        let sent = try XCTUnwrap((vm.provider as? RecordingProvider)?.calls.first)
        let asked = Set(sent.flatMap { $0.toolCalls ?? [] }.map(\.id))
        let answered = Set(sent.compactMap(\.toolCallID))
        XCTAssertEqual(asked, answered)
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
