import XCTest
@testable import MeepleCore

@MainActor
final class NotificationActionTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    struct Setup { let app: AppModel; let notifier: FakeNotifier; let a: Bot; let b: Bot; let chat: ChatViewModel; let spy: SpyRiskyTool }

    func setUpWaitingCard() async throws -> Setup {
        let spy = SpyRiskyTool()
        let provider = ScriptedProvider(rounds: [[call("spy_risky", #"{"x":1}"#)]], final: [.text("Done.")])
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in provider }
        app.approvalTimeout = .seconds(5)
        let notifier = FakeNotifier()
        app.notifier = notifier
        let a = try app.createBot(name: "A", job: "")
        let b = try app.createBot(name: "B", job: "")
        await app.setNotificationsEnabled(true)
        app.setPresence(windowVisible: false, appActive: false)
        let chat = app.chat(for: a.id)!
        chat.tools = ToolRegistry([spy])
        chat.send(text: "go")
        _ = await waitUntil { notifier.posted.contains { $0.kind == .needsApproval } }
        return Setup(app: app, notifier: notifier, a: a, b: b, chat: chat, spy: spy)
    }

    func pendingCard(_ chat: ChatViewModel) -> ChatMessage? { chat.messages.last { $0.kind == .approval } }

    func testNotificationCarriesTheCardID() async throws {
        let s = try await setUpWaitingCard()
        let n = try XCTUnwrap(s.notifier.posted.first { $0.kind == .needsApproval })
        XCTAssertEqual(n.approvalID, pendingCard(s.chat)?.id)
        XCTAssertEqual(n.botID, s.a.id)
        XCTAssertTrue(n.body.contains("spy_risky"))
        s.chat.stop()
    }

    func testApproveRunsThatCardOnly() async throws {
        let s = try await setUpWaitingCard()
        let card = try XCTUnwrap(s.notifier.posted.last?.approvalID)
        // Wrong bot and a random id do nothing.
        XCTAssertEqual(s.app.answerFromNotification(botID: s.b.id, approvalID: card, approve: true), .ignored)
        XCTAssertEqual(s.app.answerFromNotification(botID: s.a.id, approvalID: UUID(), approve: true), .ignored)
        XCTAssertEqual(pendingCard(s.chat)?.approval?.status, .pending)
        XCTAssertEqual(s.spy.runs, 0)
        XCTAssertEqual(s.app.answerFromNotification(botID: s.a.id, approvalID: card, approve: true), .approved)
        await s.chat.waitForReply()
        XCTAssertEqual(s.spy.runs, 1)
        XCTAssertEqual(pendingCard(s.chat)?.approval?.status, .approved)
        // Pressing it again later is stale: no second run.
        XCTAssertEqual(s.app.answerFromNotification(botID: s.a.id, approvalID: card, approve: true), .ignored)
        XCTAssertEqual(s.spy.runs, 1)
    }

    func testDenyWorks() async throws {
        let s = try await setUpWaitingCard()
        let card = try XCTUnwrap(s.notifier.posted.last?.approvalID)
        XCTAssertEqual(s.app.answerFromNotification(botID: s.a.id, approvalID: card, approve: false), .denied)
        await s.chat.waitForReply()
        XCTAssertEqual(s.spy.runs, 0)
        XCTAssertEqual(pendingCard(s.chat)?.approval?.status, .denied)
    }

    func testPausedMeansNoApproval() async throws {
        let s = try await setUpWaitingCard()
        let card = try XCTUnwrap(s.notifier.posted.last?.approvalID)
        s.app.pauseAll()
        XCTAssertEqual(s.app.answerFromNotification(botID: s.a.id, approvalID: card, approve: true), .ignored)
        await s.chat.waitForReply()
        XCTAssertEqual(s.spy.runs, 0)
        s.app.resumeAll()
        XCTAssertEqual(s.app.answerFromNotification(botID: s.a.id, approvalID: card, approve: true), .ignored, "the card closed when paused")
        XCTAssertEqual(s.spy.runs, 0)
    }

    func testRedactorHidesKeys() {
        let out = ActivityRedactor.redact("curl -H 'Authorization: Bearer abcdef123456789' xai-ABCDEFGHIJKLMNOP api_key=hunter22 /Users/me/Developer/a-very-long-folder-name/another-long-folder")
        XCTAssertFalse(out.contains("abcdef123456789"))
        XCTAssertFalse(out.contains("xai-ABCDEFGHIJKLMNOP"))
        XCTAssertFalse(out.contains("hunter22"))
        XCTAssertTrue(out.contains("/Users/me/Developer/a-very-long-folder-name/another-long-folder"))
    }
}
