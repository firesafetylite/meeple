import XCTest
@testable import MeepleCore

@MainActor
final class ChatViewModelTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Helper", job: "Answers questions.")

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testSendStreamsIntoAssistantMessageAndSaves() async throws {
        let provider = RecordingProvider(pieces: ["Hel", "lo", "!"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.draft = "  hi there  "
        vm.send()
        XCTAssertTrue(vm.isStreaming)
        XCTAssertEqual(vm.draft, "")
        await vm.waitForReply()
        XCTAssertFalse(vm.isStreaming)
        XCTAssertEqual(vm.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(vm.messages[0].content, "hi there")
        XCTAssertEqual(vm.messages[1].content, "Hello!")
        XCTAssertEqual(storage.loadMessages(botID: bot.id), vm.messages)
    }

    func testRequestStartsWithSystemPromptAndIncludesHistory() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "one")
        await vm.waitForReply()
        vm.send(text: "two")
        await vm.waitForReply()
        let sent = try XCTUnwrap(provider.calls.last)
        XCTAssertEqual(sent.map(\.role), [.system, .user, .assistant, .user])
        XCTAssertEqual(sent[0].content, vm.systemPrompt)
        XCTAssertEqual(sent.map(\.content).suffix(3), ["one", "ok", "two"])
    }

    func testEmptyDraftIsIgnored() {
        let provider = RecordingProvider()
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.draft = "   \n "
        vm.send()
        XCTAssertTrue(vm.messages.isEmpty)
        XCTAssertTrue(provider.calls.isEmpty)
    }

    func testErrorIsShownAndNotSentBack() async throws {
        let failing = RecordingProvider(pieces: [], failWith: .missingAPIKey)
        let vm = ChatViewModel(bot: bot, storage: storage, provider: failing, model: "m")
        vm.send(text: "hi")
        await vm.waitForReply()
        XCTAssertEqual(vm.messages.count, 2)
        XCTAssertTrue(vm.messages[1].isError)
        XCTAssertNotNil(vm.lastError)

        let ok = RecordingProvider(pieces: ["fine"])
        vm.provider = ok
        vm.send(text: "again")
        await vm.waitForReply()
        let sent = try XCTUnwrap(ok.calls.first)
        XCTAssertFalse(sent.contains { $0.isError })
        XCTAssertNil(vm.lastError)
    }

    func testPartialReplyKeptWhenStreamFails() async throws {
        let provider = RecordingProvider(pieces: ["half"], failWith: .api("boom"))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "hi")
        await vm.waitForReply()
        XCTAssertEqual(vm.messages.map(\.content).prefix(2), ["hi", "half"])
        XCTAssertEqual(vm.messages.last?.isError, true)
    }

    func testStopKeepsPartialReply() async throws {
        let provider = RecordingProvider(pieces: ["a", "b", "c", "d", "e", "f"], delay: .milliseconds(50))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "hi")
        try await Task.sleep(for: .milliseconds(120))
        vm.stop()
        await vm.waitForReply()
        XCTAssertFalse(vm.isStreaming)
        let reply = vm.messages.last { $0.role == .assistant }?.content ?? ""
        XCTAssertLessThan(reply.count, 6)
        XCTAssertFalse(vm.messages.contains { $0.isError })
    }

    func testSendingWhileStreamingQueuesInsteadOfStartingASecondTurn() async throws {
        let provider = RecordingProvider(pieces: ["a", "b"], delay: .milliseconds(30))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "first")
        vm.send(text: "second")
        XCTAssertEqual(vm.queued.count, 1)
        XCTAssertEqual(vm.messages.filter { $0.role == .user }.count, 1)   // not posted until its turn
        while vm.isStreaming || !vm.queued.isEmpty { await vm.waitForReply() }
        XCTAssertEqual(provider.calls.count, 2)   // two turns, one after the other
        XCTAssertEqual(vm.messages.filter { $0.role == .user }.map(\.content), ["first", "second"])
    }

    func testHistoryLoadsFromDisk() async throws {
        let vm = ChatViewModel(bot: bot, storage: storage, provider: RecordingProvider(), model: "m")
        vm.send(text: "remember")
        await vm.waitForReply()
        let again = ChatViewModel(bot: bot, storage: storage, provider: RecordingProvider(), model: "m")
        XCTAssertEqual(again.messages.first?.content, "remember")
    }
}

@MainActor
final class SendWhileThinkingTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Helper", job: "Answers questions.")
    override func setUp() async throws { root = try makeTempRoot(); storage = try MeepleStorage(root: root); try storage.saveBot(bot) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testMessagesSentDuringAReplyGoOutAfterInOrder() async throws {
        let p = ScriptedProvider(rounds: [], final: [.text("ok")], delay: .milliseconds(30))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: p, model: "m")
        vm.send(text: "one")
        XCTAssertTrue(vm.isStreaming)
        vm.draft = "two"; vm.send()
        vm.send(text: "three")
        XCTAssertEqual(vm.queued.map(\.text), ["two", "three"])
        XCTAssertEqual(vm.messages.filter { $0.role == .user }.map(\.content), ["one"])
        while vm.isStreaming || !vm.queued.isEmpty { await vm.waitForReply() }
        XCTAssertTrue(vm.queued.isEmpty)
        XCTAssertEqual(vm.messages.map(\.role), [.user, .assistant, .user, .assistant, .user, .assistant])
        XCTAssertEqual(vm.messages.filter { $0.role == .user }.map(\.content), ["one", "two", "three"])
        XCTAssertEqual(p.requests.count, 3)   // one request per turn, never two at once
    }

    /// The point of steering: a message typed while the bot is working reaches it during the same
    /// turn, at the next tool boundary, rather than as a fresh turn once everything is done.
    func testMessageSentMidToolWorkJoinsTheRunningTurn() async throws {
        let call = ToolCall(id: "call-1", name: "get_current_time", arguments: "{}")
        let p = ScriptedProvider(rounds: [[.text("Checking"), .toolCalls([call])]],
                                 final: [.text("All done.")], delay: .milliseconds(60))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: p, model: "m")
        vm.send(text: "start the job")
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertTrue(vm.isStreaming)
        vm.send(text: "also check the logs")
        XCTAssertEqual(vm.queued.count, 1)                 // held while the reply streams
        while vm.isStreaming || !vm.queued.isEmpty { await vm.waitForReply() }

        XCTAssertTrue(vm.queued.isEmpty)
        XCTAssertEqual(p.requests.count, 2, "one turn, two rounds — not two turns")
        let second = p.requests[1].messages
        XCTAssertTrue(second.contains { $0.role == .user && $0.content == "also check the logs" },
                      "the bot sees the message before it answers")
        // It lands after the tool result from the round it interrupted, and before the final reply.
        let roles = second.map(\.role)
        let toolIndex = roles.lastIndex(of: .tool)
        let steerIndex = second.lastIndex { $0.role == .user && $0.content == "also check the logs" }
        XCTAssertNotNil(toolIndex)
        XCTAssertNotNil(steerIndex)
        XCTAssertGreaterThan(steerIndex!, toolIndex!)
        // The half-finished answer is kept: the turn was not restarted.
        XCTAssertTrue(vm.messages.contains { $0.role == .assistant && $0.content.contains("Checking") })
        XCTAssertEqual(vm.messages.last?.content, "All done.")
    }

    func testSteeredMessageIsNotSentTwice() async throws {
        let call = ToolCall(id: "call-1", name: "get_current_time", arguments: "{}")
        // Two events in the round, so the send below lands mid-stream rather than after the round.
        let p = ScriptedProvider(rounds: [[.text("Working"), .toolCalls([call])]], final: [.text("Done.")], delay: .milliseconds(60))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: p, model: "m")
        vm.send(text: "go")
        try await Task.sleep(for: .milliseconds(90))
        vm.send(text: "steer once")
        while vm.isStreaming || !vm.queued.isEmpty { await vm.waitForReply() }
        let occurrences = vm.messages.filter { $0.role == .user && $0.content == "steer once" }.count
        XCTAssertEqual(occurrences, 1)
        XCTAssertEqual(p.requests.count, 2)
    }

    func testStopPutsQueuedMessagesBackInTheBox() async throws {
        let p = ScriptedProvider(rounds: [], final: [.text("a"), .text("b"), .text("c")], delay: .milliseconds(100))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: p, model: "m")
        vm.send(text: "one")
        vm.send(text: "two")
        vm.stop()
        await vm.waitForReply()
        XCTAssertTrue(vm.queued.isEmpty)
        XCTAssertEqual(vm.draft, "two")
        XCTAssertFalse(vm.messages.contains { $0.role == .user && $0.content == "two" })
        XCTAssertLessThanOrEqual(p.requests.count, 1)
    }

    func testUnqueueReturnsTextToTheBox() async throws {
        let p = ScriptedProvider(rounds: [], final: [.text("ok")], delay: .milliseconds(50))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: p, model: "m")
        vm.send(text: "one"); vm.send(text: "two")
        vm.unqueue(vm.queued[0].id)
        XCTAssertEqual(vm.draft, "two")
        await vm.waitForReply()
        XCTAssertEqual(p.requests.count, 1)
    }
}
