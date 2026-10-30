import XCTest
@testable import MeepleCore

@MainActor
final class FakeNotifier: Notifier {
    var allow = true
    var permissionRequests = 0
    var posted: [BotNotification] = []
    func requestPermission() async -> Bool {
        permissionRequests += 1
        return allow
    }
    func post(_ notification: BotNotification) { posted.append(notification) }
}

@MainActor
final class FakeLoginItemService: LoginItemService {
    var status: LoginItemStatus
    var needsApproval = false
    var failWith: Error?
    var registerCalls = 0
    init(status: LoginItemStatus = .notRegistered) { self.status = status }
    func register() throws {
        registerCalls += 1
        if let failWith { throw failWith }
        status = needsApproval ? .requiresApproval : .enabled
    }
    func unregister() throws {
        if let failWith { throw failWith }
        status = .notRegistered
    }
}

@MainActor
final class BackgroundTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func makeApp(_ provider: @escaping @autoclosure () -> ChatProvider) -> AppModel {
        AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in provider() }
    }

    func card(_ vm: ChatViewModel) -> ChatMessage? { vm.messages.last { $0.kind == .approval } }

    // MARK: Window closed

    func testReplyAndToolLoopFinishWithWindowClosed() async throws {
        let app = makeApp(ScriptedProvider(rounds: [[call("remember", #"{"text":"likes tea"}"#)]],
                                           final: [.text("Noted.")], delay: .milliseconds(30)))
        let a = try app.createBot(name: "A", job: "")
        let chat = app.chat(for: a.id)!
        chat.send(text: "remember tea")
        app.setPresence(windowVisible: false, appActive: false)   // the user closes the window
        XCTAssertFalse(app.isUIActive)
        await chat.waitForReply()
        XCTAssertEqual(chat.messages.last?.content, "Noted.")
        XCTAssertTrue(chat.messages.contains { $0.role == .tool })
        XCTAssertTrue(app.bot(a.id)!.hasUnread, "selected bot still gets a dot when the window is closed")
        app.refreshActivity()
        XCTAssertEqual(app.activity.unread, 1)
        XCTAssertEqual(app.activity.working, 0)
        app.setPresence(windowVisible: true, appActive: true)    // Open Meeple
        XCTAssertFalse(app.bot(a.id)!.hasUnread)
    }

    func testActivityCountsWorkingAndWaiting() async throws {
        let spy = SpyRiskyTool()
        let app = makeApp(ScriptedProvider(rounds: [[call("spy_risky")]]))
        let a = try app.createBot(name: "A", job: "")
        let chat = app.chat(for: a.id)!
        chat.tools = ToolRegistry([spy])
        chat.send(text: "go")
        _ = await waitUntil { self.card(chat)?.approval?.status == .pending }
        app.refreshActivity()
        XCTAssertEqual(app.activity.waitingForApproval, 1)
        XCTAssertEqual(app.activity.summary, "1 waiting for approval")
        app.pauseAll()
        XCTAssertTrue(app.activity.paused)
        XCTAssertEqual(app.activity.summary, "Paused")
    }

    // MARK: Notifications

    func testNotificationsOffByDefaultAndNoPermissionAsked() async throws {
        XCTAssertFalse(AppSettings().notificationsEnabled)
        let old = #"{"model":"m","baseURL":"https://x","schemaVersion":1}"#.data(using: .utf8)!
        XCTAssertFalse(try JSONDecoder().decode(AppSettings.self, from: old).notificationsEnabled)
        let app = makeApp(RecordingProvider(pieces: ["ok"]))
        let notifier = FakeNotifier()
        app.notifier = notifier
        let a = try app.createBot(name: "A", job: "")
        app.setPresence(windowVisible: false, appActive: false)
        let chat = app.chat(for: a.id)!
        chat.send(text: "hi")
        await chat.waitForReply()
        XCTAssertTrue(notifier.posted.isEmpty)
        XCTAssertEqual(notifier.permissionRequests, 0)
    }

    func testEnablingAsksPermissionAndPostsOnlyWhenNotInFront() async throws {
        let app = makeApp(RecordingProvider(pieces: ["secret plan"]))
        let notifier = FakeNotifier()
        app.notifier = notifier
        let a = try app.createBot(name: "A", job: "")
        let problem = await app.setNotificationsEnabled(true)
        XCTAssertNil(problem)
        XCTAssertEqual(notifier.permissionRequests, 1)
        XCTAssertTrue(app.settings.notificationsEnabled)
        XCTAssertTrue(storage.loadSettings().notificationsEnabled)

        let chat = app.chat(for: a.id)!
        chat.send(text: "hi")                       // window in front: no notification
        await chat.waitForReply()
        XCTAssertTrue(notifier.posted.isEmpty)

        app.setPresence(windowVisible: true, appActive: false)    // window open, another app in front
        chat.send(text: "again")
        await chat.waitForReply()
        XCTAssertEqual(notifier.posted.count, 1)
        let n = try XCTUnwrap(notifier.posted.first)
        XCTAssertEqual(n.kind, .replyFinished)
        XCTAssertEqual(n.title, "A")
        XCTAssertFalse(n.body.contains("secret"), "notifications never carry message text")

        await app.setNotificationsEnabled(false)
        chat.send(text: "third")
        await chat.waitForReply()
        XCTAssertEqual(notifier.posted.count, 1)
    }

    func testPermissionRefusedKeepsNotificationsOff() async throws {
        let app = makeApp(RecordingProvider())
        let notifier = FakeNotifier()
        notifier.allow = false
        app.notifier = notifier
        let problem = await app.setNotificationsEnabled(true)
        XCTAssertNotNil(problem)
        XCTAssertFalse(app.settings.notificationsEnabled)
        app.notifier = nil
        let none = await app.setNotificationsEnabled(true)
        XCTAssertNotNil(none)
        XCTAssertFalse(app.settings.notificationsEnabled)
    }

    func testApprovalNotificationCannotApprove() async throws {
        let spy = SpyRiskyTool()
        let app = makeApp(ScriptedProvider(rounds: [[call("spy_risky")]], final: [.text("Done.")]))
        app.approvalTimeout = .seconds(5)
        let notifier = FakeNotifier()
        app.notifier = notifier
        let a = try app.createBot(name: "A", job: "")
        let b = try app.createBot(name: "B", job: "")     // B is selected
        await app.setNotificationsEnabled(true)
        app.setPresence(windowVisible: false, appActive: false)
        let chat = app.chat(for: a.id)!
        chat.tools = ToolRegistry([spy])
        chat.send(text: "go")
        _ = await waitUntil { self.card(chat)?.approval?.status == .pending }
        XCTAssertEqual(notifier.posted.map(\.kind), [.needsApproval])
        XCTAssertTrue(app.bot(a.id)!.hasUnread)

        // Clicking the notification only shows the bot.
        app.openFromNotification(botID: a.id)
        app.setPresence(windowVisible: true, appActive: true)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(app.selectedBotID, a.id)
        XCTAssertNotEqual(app.selectedBotID, b.id)
        XCTAssertEqual(card(chat)?.approval?.status, .pending)
        XCTAssertEqual(spy.runs, 0)

        // Only the click on the card in the app runs the tool.
        chat.approve(card(chat)!.id)
        await chat.waitForReply()
        XCTAssertEqual(spy.runs, 1)
    }

    // MARK: Loop pause persistence

    func testLoopPauseSurvivesRestartUntilResumed() async throws {
        let app = makeApp(RecordingProvider())
        let a = try app.createBot(name: "A", job: "")
        let b = try app.createBot(name: "B", job: "")
        let c = try app.createBot(name: "C", job: "")
        app.teamPause([a.id, b.id], reason: "A and B kept messaging each other.")

        let restarted = makeApp(RecordingProvider())
        XCTAssertEqual(restarted.loopPausedBotIDs, [a.id, b.id])
        XCTAssertTrue(restarted.chat(for: a.id)!.isPaused)
        XCTAssertEqual(restarted.chat(for: a.id)!.pauseReason, "A and B kept messaging each other.")
        XCTAssertTrue(restarted.chat(for: b.id)!.isPaused)
        XCTAssertFalse(restarted.chat(for: c.id)!.isPaused)
        XCTAssertFalse(restarted.isPaused, "Pause All itself is still not saved")

        restarted.resumeBot(a.id)
        let again = makeApp(RecordingProvider())
        XCTAssertFalse(again.chat(for: a.id)!.isPaused)
        XCTAssertTrue(again.chat(for: b.id)!.isPaused)
        again.resumeAll()
        XCTAssertFalse(makeApp(RecordingProvider()).chat(for: b.id)!.isPaused)
    }

    func testDeletingBotDropsItsLoopPause() async throws {
        let app = makeApp(RecordingProvider())
        let a = try app.createBot(name: "A", job: "")
        app.teamPause([a.id], reason: "loop")
        try app.deleteBot(id: a.id)
        XCTAssertTrue(storage.loadLoopPauses().isEmpty)
    }

    // MARK: Sleep and wake

    func testSleepStopsStreamingWithVisibleMessageAndWakeRecovers() async throws {
        let provider = RecordingProvider(pieces: Array(repeating: "x", count: 50), delay: .milliseconds(20))
        let app = makeApp(provider)
        let a = try app.createBot(name: "A", job: "")
        let chat = app.chat(for: a.id)!
        chat.send(text: "go")
        try await Task.sleep(for: .milliseconds(60))
        app.systemWillSleep()
        await chat.waitForReply()
        XCTAssertFalse(chat.isStreaming)
        XCTAssertEqual(chat.messages.last?.content, ChatViewModel.sleepMessage)
        XCTAssertTrue(chat.messages.last!.isError)
        XCTAssertEqual(chat.lastError, ChatViewModel.sleepMessage)
        XCTAssertTrue(app.activity.asleep)

        // Nothing new reaches the network while asleep.
        let before = provider.calls.count
        chat.send(text: "while asleep")
        await chat.waitForReply()
        XCTAssertEqual(provider.calls.count, before)
        XCTAssertEqual(chat.messages.last?.content, ChatViewModel.sleepMessage)

        app.systemDidWake()
        XCTAssertFalse(app.isAsleep)
        chat.send(text: "after wake")
        await chat.waitForReply()
        XCTAssertEqual(provider.calls.count, before + 1)
        XCTAssertEqual(chat.messages.last?.content.count, 50)
        XCTAssertNil(chat.lastError)
    }

    func testSleepFailsBotToBotTaskCleanly() async throws {
        let app = makeApp(RecordingProvider(pieces: Array(repeating: "y", count: 50), delay: .milliseconds(20)))
        let a = try app.createBot(name: "A", job: "")
        let b = try app.createBot(name: "B", job: "")
        let chatB = app.chat(for: b.id)!
        let task = Task { await chatB.handleTeamTask(from: a, text: "help", task: TaskContext(taskID: UUID(), originBotID: a.id)) }
        _ = await waitUntil { chatB.isStreaming }
        try await Task.sleep(for: .milliseconds(40))
        app.systemWillSleep()
        let outcome = await task.value
        guard case .failed = outcome else { return XCTFail("expected a failure, got \(outcome)") }
        XCTAssertEqual(chatB.messages.last?.content, ChatViewModel.sleepMessage)
    }

    func testApprovalsKeepTheirDeadlineAcrossSleep() async throws {
        let spy = SpyRiskyTool()
        let app = makeApp(ScriptedProvider(rounds: [[call("spy_risky")]]))
        app.approvalTimeout = .seconds(120)
        let a = try app.createBot(name: "A", job: "")
        let chat = app.chat(for: a.id)!
        chat.tools = ToolRegistry([spy])
        chat.send(text: "go")
        _ = await waitUntil { self.card(chat)?.approval?.status == .pending }
        app.systemWillSleep()
        XCTAssertEqual(card(chat)?.approval?.status, .pending, "sleep doesn't close a waiting card")
        XCTAssertTrue(chat.isStreaming)
        app.systemDidWake(now: Date().addingTimeInterval(30))     // short nap
        XCTAssertEqual(card(chat)?.approval?.status, .pending)
        app.systemWillSleep()
        app.systemDidWake(now: Date().addingTimeInterval(200))    // slept past the deadline
        await chat.waitForReply()
        XCTAssertEqual(card(chat)?.approval?.status, .expired)
        XCTAssertEqual(spy.runs, 0)
        XCTAssertTrue(chat.messages.first { $0.role == .tool }!.content.contains("did not answer in time"))
    }

    // MARK: Launch at login

    func testLoginItemControllerWithFake() {
        let none = LoginItemController(service: nil)
        XCTAssertFalse(none.isAvailable)
        none.setEnabled(true)
        XCTAssertFalse(none.isOn)
        XCTAssertNotNil(none.message)

        let unbundled = FakeLoginItemService(status: .notFound)
        let disabled = LoginItemController(service: unbundled)
        XCTAssertFalse(disabled.isAvailable)
        XCTAssertTrue(disabled.explanation.contains("Meeple.app"))
        disabled.setEnabled(true)
        XCTAssertEqual(unbundled.registerCalls, 0)

        let fake = FakeLoginItemService()
        let controller = LoginItemController(service: fake)
        XCTAssertTrue(controller.isAvailable)
        XCTAssertFalse(controller.isOn)
        controller.setEnabled(true)
        XCTAssertEqual(controller.status, .enabled)
        XCTAssertTrue(controller.isOn)
        XCTAssertNil(controller.message)
        controller.setEnabled(false)
        XCTAssertEqual(controller.status, .notRegistered)

        fake.needsApproval = true
        controller.setEnabled(true)
        XCTAssertEqual(controller.status, .requiresApproval)
        XCTAssertTrue(controller.isOn)
        XCTAssertTrue(controller.message!.contains("System Settings"))

        struct Boom: LocalizedError { var errorDescription: String? { "not allowed" } }
        fake.status = .notRegistered
        fake.failWith = Boom()
        controller.setEnabled(true)
        XCTAssertEqual(controller.status, .notRegistered)
        XCTAssertTrue(controller.message!.contains("not allowed"))

        fake.status = .enabled              // changed in System Settings
        controller.refresh()
        XCTAssertTrue(controller.isOn)
    }

    // MARK: The seam

    func testCoreHasNoUIImports() throws {
        let core = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MeepleCore")
        let files = try FileManager.default.contentsOfDirectory(at: core, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for banned in ["import SwiftUI", "import AppKit", "import Cocoa", "import UserNotifications", "import ServiceManagement"] {
                XCTAssertFalse(text.contains(banned), "\(file.lastPathComponent) has \(banned)")
            }
        }
    }
}
