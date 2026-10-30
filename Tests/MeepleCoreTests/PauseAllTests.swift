import XCTest
@testable import MeepleCore

@MainActor
final class PauseAllTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testPauseAllStopsEveryStream() async throws {
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in
            RecordingProvider(pieces: Array(repeating: "x", count: 50), delay: .milliseconds(20))
        }
        let a = try app.createBot(name: "A", job: "")
        let b = try app.createBot(name: "B", job: "")
        let chatA = app.chat(for: a.id)!, chatB = app.chat(for: b.id)!
        chatA.send(text: "go")
        chatB.send(text: "go")
        try await Task.sleep(for: .milliseconds(60))
        app.pauseAll()
        await chatA.waitForReply()
        await chatB.waitForReply()
        XCTAssertTrue(app.isPaused)
        XCTAssertFalse(chatA.isStreaming)
        XCTAssertFalse(chatB.isStreaming)
        XCTAssertLessThan(chatA.messages.last!.content.count, 50)
        XCTAssertLessThan(chatB.messages.last!.content.count, 50)
    }

    func testPausedChatsRefuseToSendUntilResume() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in provider }
        let a = try app.createBot(name: "A", job: "")
        app.pauseAll()
        let chat = app.chat(for: a.id)!          // created after pausing: still paused
        XCTAssertTrue(chat.isPaused)
        chat.send(text: "hi")
        await chat.waitForReply()
        XCTAssertEqual(provider.calls.count, 0)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertNotNil(chat.lastError)
        app.resumeAll()
        chat.send(text: "hi")
        await chat.waitForReply()
        XCTAssertEqual(provider.calls.count, 1)
        XCTAssertEqual(chat.messages.last?.content, "ok")
    }

    func testPauseAllClosesApprovalAndToolDoesNotRun() async throws {
        let spy = SpyRiskyTool()
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in
            ScriptedProvider(rounds: [[call("spy_risky")]])
        }
        let a = try app.createBot(name: "A", job: "")
        let chat = app.chat(for: a.id)!
        chat.tools = ToolRegistry([spy])
        chat.send(text: "go")
        _ = await waitUntil { chat.messages.contains { $0.kind == .approval } }
        let cardID = chat.messages.first { $0.kind == .approval }!.id
        app.pauseAll()
        await chat.waitForReply()
        chat.approve(cardID)                     // clicking after pause does nothing
        XCTAssertEqual(spy.runs, 0)
        XCTAssertEqual(chat.messages.first { $0.kind == .approval }?.approval?.status, .paused)
        XCTAssertTrue(chat.messages.first { $0.role == .tool }!.content.contains("paused"))
    }

    func testPauseBlocksSafeToolsInTheSameRound() async throws {
        // Pause lands while the model is still streaming a round that asks for a safe tool.
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in
            ScriptedProvider(rounds: [[.text("a"), .text("b"), call("remember", #"{"text":"x"}"#)]], delay: .milliseconds(40))
        }
        let a = try app.createBot(name: "A", job: "")
        let chat = app.chat(for: a.id)!
        chat.send(text: "go")
        try await Task.sleep(for: .milliseconds(60))
        app.pauseAll()
        await chat.waitForReply()
        XCTAssertEqual(chat.memory.notes, [])
    }
}
