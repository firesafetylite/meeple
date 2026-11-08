import XCTest
@testable import MeepleCore

/// Sending while a reply is streaming used to wait for the whole turn to finish. Now the stream stops at the
/// next chunk, the message is folded in, and the bot carries on with it in view.
@MainActor
final class MidReplyInterruptTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Helper", job: "")

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// A long stream: the reply must not finish it once the user has typed.
    func testSendingStopsTheStreamEarly() async throws {
        let pieces = (0..<40).map { StreamEvent.text("chunk\($0) ") }
        let p = ScriptedProvider(rounds: [pieces], final: [.text("Final answer.")], delay: .milliseconds(20))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: p, model: "m")
        vm.send(text: "start")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(vm.isStreaming, "should still be streaming")
        vm.send(text: "actually, stop and read this")
        await vm.waitForReply()

        // The request that followed the interrupt must contain the new message.
        let sawInterject = p.requests.dropFirst().contains { req in
            req.messages.contains { $0.role == .user && $0.content == "actually, stop and read this" }
        }
        XCTAssertTrue(sawInterject, "the bot never saw the interjection")
        // And it answered after it, rather than only at the end of the whole turn.
        XCTAssertTrue(vm.messages.contains { $0.role == .assistant && $0.content.contains("Final answer.") })
    }

    /// The half-finished answer is kept: the turn is continued, not thrown away.
    func testPartialReplyIsKept() async throws {
        let pieces = (0..<40).map { StreamEvent.text("chunk\($0) ") }
        let p = ScriptedProvider(rounds: [pieces], final: [.text("Final answer.")], delay: .milliseconds(20))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: p, model: "m")
        vm.send(text: "start")
        try await Task.sleep(for: .milliseconds(120))
        vm.send(text: "hold on")
        await vm.waitForReply()
        XCTAssertTrue(vm.messages.contains { $0.role == .assistant && $0.content.contains("chunk") },
                      "the text already shown to the user must not disappear")
    }

    /// A message sent while a tool is being called still runs that tool rather than dropping it.
    func testToolCallInFlightStillRuns() async throws {
        let call = ToolCall(id: "c1", name: "get_current_time", arguments: "{}")
        let p = ScriptedProvider(rounds: [[.text("Checking"), .toolCalls([call])]],
                                 final: [.text("Done.")], delay: .milliseconds(40))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: p, model: "m")
        vm.send(text: "start")
        try await Task.sleep(for: .milliseconds(60))
        vm.send(text: "and the date")
        await vm.waitForReply()
        XCTAssertTrue(vm.messages.contains { $0.role == .tool },
                      "a tool the model already asked for must still run")
    }

    /// Interrupting repeatedly in one reply can't restart it forever.
    func testRepeatedInterruptsAreCapped() async throws {
        let pieces = (0..<200).map { StreamEvent.text("c\($0) ") }
        let p = ScriptedProvider(rounds: [pieces], final: [.text("Final answer.")], delay: .milliseconds(5))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: p, model: "m")
        vm.send(text: "start")
        for n in 0..<20 {
            try await Task.sleep(for: .milliseconds(30))
            vm.send(text: "interjection \(n)")
        }
        await vm.waitForReply()
        XCTAssertFalse(vm.isStreaming)
        // The turn ended; nothing is left stuck in the queue.
        XCTAssertTrue(vm.queued.isEmpty)
    }
}
