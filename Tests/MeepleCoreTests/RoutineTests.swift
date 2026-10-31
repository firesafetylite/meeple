import XCTest
@testable import MeepleCore

final class RoutineScheduleTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }()
    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }
    func parts(_ d: Date) -> [Int] {
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        return [c.year!, c.month!, c.day!, c.hour!, c.minute!]
    }

    func testDailyLaterTodayOrTomorrow() {
        let s = RoutineSchedule.daily(hour: 9, minute: 30)
        XCTAssertEqual(parts(s.nextRun(after: date(2026, 5, 4, 8), calendar: cal)!), [2026, 5, 4, 9, 30])
        XCTAssertEqual(parts(s.nextRun(after: date(2026, 5, 4, 9, 30), calendar: cal)!), [2026, 5, 5, 9, 30])
    }

    func testWeeklyPicksTheNearestDay() {
        // 2026-05-06 is a Wednesday. Mon (2) and Fri (6).
        let s = RoutineSchedule.weekly([6, 2], hour: 18, minute: 0)
        XCTAssertEqual(s.weekdays, [2, 6])
        XCTAssertEqual(parts(s.nextRun(after: date(2026, 5, 6, 12), calendar: cal)!), [2026, 5, 8, 18, 0])
        XCTAssertEqual(parts(s.nextRun(after: date(2026, 5, 8, 19), calendar: cal)!), [2026, 5, 11, 18, 0])
        XCTAssertNotNil(RoutineSchedule.weekly([], hour: 1, minute: 0).problem)
    }

    func testIntervalHasAOneHourMinimum() {
        XCTAssertEqual(RoutineSchedule.every(hours: 0).intervalHours, 1)
        XCTAssertEqual(RoutineSchedule.every(hours: -5).intervalHours, 1)
        let start = date(2026, 5, 4, 8)
        XCTAssertEqual(RoutineSchedule.every(hours: 3).nextRun(after: start, calendar: cal), start.addingTimeInterval(3 * 3600))
    }

    func testDailyKeepsLocalTimeAcrossDST() {
        let s = RoutineSchedule.daily(hour: 9, minute: 0)
        // Spring forward: 2026-03-08 in Chicago.
        let spring = s.nextRun(after: date(2026, 3, 7, 10), calendar: cal)!
        XCTAssertEqual(parts(spring), [2026, 3, 8, 9, 0])
        XCTAssertEqual(spring.timeIntervalSince(date(2026, 3, 7, 9)), 23 * 3600)
        // Fall back: 2026-11-01.
        let fall = s.nextRun(after: date(2026, 10, 31, 10), calendar: cal)!
        XCTAssertEqual(parts(fall), [2026, 11, 1, 9, 0])
        XCTAssertEqual(fall.timeIntervalSince(date(2026, 10, 31, 9)), 25 * 3600)
        // A time that doesn't exist that night runs at the next valid time, once.
        let skipped = RoutineSchedule.daily(hour: 2, minute: 30).nextRun(after: date(2026, 3, 7, 12), calendar: cal)!
        XCTAssertEqual(cal.dateComponents([.day], from: skipped).day, 8)
        XCTAssertGreaterThan(skipped, date(2026, 3, 8, 1, 59))
        // A time that happens twice runs on the first one.
        let twice = RoutineSchedule.daily(hour: 1, minute: 30).nextRun(after: date(2026, 10, 31, 12), calendar: cal)!
        XCTAssertEqual(twice.timeIntervalSince(date(2026, 11, 1, 0, 30)), 3600)
    }

    func testDueAndMissed() {
        let now = Date()
        var r = Routine(botID: UUID(), name: "n", prompt: "p", schedule: .every(hours: 1), nextRunAt: now.addingTimeInterval(10))
        XCTAssertEqual(r.due(at: now), .notDue)
        r.nextRunAt = now.addingTimeInterval(-20)
        XCTAssertEqual(r.due(at: now), .due)
        r.nextRunAt = now.addingTimeInterval(-Routine.lateGrace - 1)
        XCTAssertEqual(r.due(at: now), .missed)
        r.enabled = false
        XCTAssertEqual(r.due(at: now), .notDue)
    }

    func testIntervalCatchUpKeepsRhythmWithoutABurst() {
        let anchor = date(2026, 5, 4, 8)
        let r = Routine(botID: UUID(), name: "n", prompt: "p", schedule: .every(hours: 2), nextRunAt: anchor)
        let next = r.nextRun(after: anchor.addingTimeInterval(5 * 3600 + 60), calendar: cal)!
        XCTAssertEqual(next, anchor.addingTimeInterval(6 * 3600))
    }

    func testDescribe() {
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(RoutineSchedule.every(hours: 1).describe(calendar: cal, locale: en), "Every hour")
        XCTAssertEqual(RoutineSchedule.every(hours: 4).describe(calendar: cal, locale: en), "Every 4 hours")
        XCTAssertTrue(RoutineSchedule.daily(hour: 9, minute: 0).describe(calendar: cal, locale: en).hasPrefix("Every day at 9:00"))
        XCTAssertTrue(RoutineSchedule.weekly([2, 3, 4, 5, 6], hour: 7, minute: 5).describe(calendar: cal, locale: en).hasPrefix("Weekdays at 7:05"))
        XCTAssertTrue(RoutineSchedule.weekly([2, 4], hour: 7, minute: 5).describe(calendar: cal, locale: en).hasPrefix("Mon, Wed at"))
    }

    func testDecodingFillsDefaultsAndDropsBrokenEntries() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try MeepleStorage(root: root)
        let good = #"{"id":"\#(UUID().uuidString)","botID":"\#(UUID().uuidString)","name":"Morning"}"#
        try Data("[\(good), {\"id\":\"nope\"}, 42]".utf8).write(to: root.appendingPathComponent("routines.json"))
        let list = storage.loadRoutines()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].name, "Morning")
        XCTAssertTrue(list[0].enabled)
        XCTAssertEqual(list[0].schedule.kind, .daily)
        XCTAssertNil(list[0].lastRunAt)
    }
}

@MainActor
final class RoutineRunTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    var apps: [AppModel] = []

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
    }
    override func tearDown() async throws {
        for a in apps { a.stopRoutineTimer() }
        try? FileManager.default.removeItem(at: root)
    }

    func makeApp(_ provider: ChatProvider) -> AppModel {
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in provider }
        app.approvalTimeout = .milliseconds(300)
        apps.append(app)
        return app
    }

    /// A routine due right now (created a minute ago, every hour, next run moved to now).
    func dueRoutine(_ app: AppModel, bot: Bot, prompt: String = "Check the news", now: Date) throws -> Routine {
        app.routineClock = { now.addingTimeInterval(-3600) }
        let r = try app.createRoutine(botID: bot.id, name: "Morning", prompt: prompt, schedule: .every(hours: 1))
        XCTAssertEqual(app.routines.first?.nextRunAt, now)
        return r
    }

    func testRunSendsALabelledTurnAndRecordsTheResult() async throws {
        let p = RecordingProvider(pieces: ["All quiet."])
        let app = makeApp(p)
        let bot = try app.createBot(name: "Scout", job: "")
        let now = Date()
        let r = try dueRoutine(app, bot: bot, now: now)
        app.tickRoutines(now: now.addingTimeInterval(5))
        let vm = app.chat(for: bot.id)!
        XCTAssertEqual(vm.messages.first?.scheduledName, "Morning")
        XCTAssertEqual(vm.messages.first?.content, "Check the news")
        await vm.waitForReply()
        do { let ok = await waitUntil { app.routines.first?.lastResult == "Ran: All quiet." }; XCTAssertTrue(ok) }
        XCTAssertEqual(app.routines.first?.lastRunAt?.timeIntervalSince1970 ?? 0, now.addingTimeInterval(5).timeIntervalSince1970, accuracy: 0.01)
        XCTAssertEqual(app.routines.first?.nextRunAt, now.addingTimeInterval(3600))
        XCTAssertEqual(p.requests.count, 1)
        XCTAssertEqual(app.usage.usage.requests, 1, "routine runs count against the daily budget")
        let entry = app.activityLog.entries.last { $0.kind == .routine }
        XCTAssertEqual(entry?.summary, r.name)
        XCTAssertEqual(entry?.result, "ran")
        // Saved and reloaded.
        XCTAssertEqual(storage.loadRoutines().first?.lastResult, "Ran: All quiet.")
    }

    func testRoutineRunsNeverAutoApproveEvenWithAlwaysAllowOn() async throws {
        let spy = SpyRiskyTool()
        let p = ScriptedProvider(rounds: [[call("spy_risky")]], final: [.text("Done.")])
        let app = makeApp(p)
        let notifier = FakeNotifier()
        app.notifier = notifier
        _ = await app.setNotificationsEnabled(true)
        app.setPresence(windowVisible: false, appActive: false)
        try app.setAlwaysAllowAll(true)
        try app.setAlwaysAllow(tool: "spy_risky", true)
        let bot = try app.createBot(name: "Scout", job: "")
        let vm = app.chat(for: bot.id)!
        vm.tools = ToolRegistry([spy])
        let now = Date()
        _ = try dueRoutine(app, bot: bot, now: now)
        app.tickRoutines(now: now)

        do { let ok = await waitUntil { vm.isWaitingForApproval }; XCTAssertTrue(ok, "the normal approval card shows") }
        let card = vm.messages.first { $0.kind == .approval }
        XCTAssertEqual(card?.approval?.status, .pending)
        XCTAssertTrue(notifier.posted.contains { $0.kind == .needsApproval && $0.approvalID == card?.id })
        await vm.waitForReply()
        XCTAssertEqual(spy.runs, 0)
        XCTAssertEqual(vm.messages.first { $0.kind == .approval }?.approval?.status, .expired)
        do { let ok = await waitUntil { app.routines.first?.lastResult?.contains("1 tool not approved") == true }; XCTAssertTrue(ok) }
        XCTAssertTrue(app.activityLog.entries.contains { $0.kind == .approval && $0.result == "timed out" })
        XCTAssertFalse(app.activityLog.entries.contains { $0.result.contains("auto-allowed") })

        // Control: the same chat, a normal message, does auto-allow.
        let p2 = ScriptedProvider(rounds: [[call("spy_risky")]], final: [.text("Done.")])
        vm.provider = p2
        vm.send(text: "go")
        await vm.waitForReply()
        XCTAssertEqual(spy.runs, 1)
    }

    func testTeammatesInARoutineChainAreNotAutoApprovedEither() async throws {
        let spy = SpyRiskyTool()
        let p = ScriptedProvider(rounds: [[call("spy_risky")]], final: [.text("ok")])
        let vm = ChatViewModel(bot: Bot(name: "B", job: ""), storage: storage, provider: p, model: "m",
                               tools: ToolRegistry([spy]))
        vm.approvalTimeout = .milliseconds(200)
        vm.isAlwaysAllowed = { _ in true }
        let result = await vm.handleTeamTask(from: Bot(name: "A", job: ""), text: "please",
                                             task: TaskContext(taskID: UUID(), originBotID: UUID(), scheduled: true))
        XCTAssertEqual(spy.runs, 0)
        XCTAssertEqual(vm.messages.first { $0.kind == .approval }?.approval?.status, .expired)
        if case .failed = result { XCTFail("the reply itself still finishes") }
    }

    func testPausedBotsAndPauseAllAreSkipped() async throws {
        let p = RecordingProvider(pieces: ["x"])
        let app = makeApp(p)
        let bot = try app.createBot(name: "Scout", job: "")
        let now = Date()
        _ = try dueRoutine(app, bot: bot, now: now)
        try app.setBotPaused(bot.id, true)
        app.tickRoutines(now: now)
        XCTAssertEqual(app.routines.first?.lastResult, "Skipped: paused.")
        XCTAssertEqual(app.routines.first?.nextRunAt, now.addingTimeInterval(3600))
        try app.setBotPaused(bot.id, false)

        app.pauseAll()
        app.tickRoutines(now: now.addingTimeInterval(3600))
        XCTAssertEqual(app.routines.first?.lastResult, "Skipped: paused.")
        XCTAssertEqual(p.requests.count, 0)
        XCTAssertEqual(app.activityLog.entries.filter { $0.kind == .routine && $0.result == "skipped" }.count, 2)
    }

    func testBudgetUsedUpSkipsWithAClearResult() async throws {
        let p = RecordingProvider(pieces: ["x"])
        let app = makeApp(p)
        var limits = app.settings.limits
        limits.dailyRequestLimit = 1
        try app.updateLimits(limits)
        app.usage.record(requestCharacters: 10, replyCharacters: 10)
        let bot = try app.createBot(name: "Scout", job: "")
        let now = Date()
        _ = try dueRoutine(app, bot: bot, now: now)
        app.tickRoutines(now: now)
        XCTAssertEqual(app.routines.first?.lastResult, "Skipped: today's budget is used up.")
        XCTAssertEqual(p.requests.count, 0)
    }

    func testBusyBotIsSkippedNeverTwoRunsAtOnce() async throws {
        let p = RecordingProvider(pieces: ["a", "b", "c"], delay: .milliseconds(100))
        let app = makeApp(p)
        let bot = try app.createBot(name: "Scout", job: "")
        let now = Date()
        app.routineClock = { now.addingTimeInterval(-3600) }
        _ = try app.createRoutine(botID: bot.id, name: "One", prompt: "1", schedule: .every(hours: 1))
        _ = try app.createRoutine(botID: bot.id, name: "Two", prompt: "2", schedule: .every(hours: 1))
        app.tickRoutines(now: now)
        XCTAssertEqual(app.routines[0].lastResult, "Running…")
        XCTAssertEqual(app.routines[1].lastResult, "Skipped: Scout was busy.")
        await app.chat(for: bot.id)!.waitForReply()
        XCTAssertEqual(p.requests.count, 1)
    }

    func testMissedRunsAreSkippedOnLaunchNotReplayed() async throws {
        let p = RecordingProvider(pieces: ["x"])
        let first = makeApp(p)
        let bot = try first.createBot(name: "Scout", job: "")
        first.routineClock = { Date().addingTimeInterval(-10 * 3600) }
        _ = try first.createRoutine(botID: bot.id, name: "Hourly", prompt: "p", schedule: .every(hours: 1))
        _ = try first.createRoutine(botID: bot.id, name: "Daily", prompt: "p", schedule: .daily(hour: 3, minute: 0))
        var saved = storage.loadRoutines()
        saved[1].nextRunAt = Date().addingTimeInterval(-3 * 3600)
        try storage.saveRoutines(saved)

        let now = Date()
        let second = makeApp(p)
        XCTAssertTrue(second.routines.allSatisfy { ($0.nextRunAt ?? .distantPast) > now })
        XCTAssertTrue(second.routines.allSatisfy { $0.lastResult?.hasPrefix("Skipped: Meeple wasn't running") == true })
        second.tickRoutines(now: now)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(p.requests.count, 0)
        // Far overdue while running (the Mac slept): skipped too.
        second.routineClock = { now.addingTimeInterval(-3600) }
        let r = try second.createRoutine(botID: bot.id, name: "Late", prompt: "p", schedule: .every(hours: 1))
        second.tickRoutines(now: now.addingTimeInterval(Routine.lateGrace + 60))
        XCTAssertTrue(second.routines.first { $0.id == r.id }?.lastResult?.hasPrefix("Skipped: missed") == true)
        XCTAssertEqual(p.requests.count, 0)
    }

    func testLimitsValidationAndBotDeletion() throws {
        let app = makeApp(RecordingProvider())
        let bot = try app.createBot(name: "Scout", job: "")
        for i in 0..<Routine.maxPerBot {
            _ = try app.createRoutine(botID: bot.id, name: "R\(i)", prompt: "p", schedule: .every(hours: 2))
        }
        XCTAssertThrowsError(try app.createRoutine(botID: bot.id, name: "One more", prompt: "p", schedule: .every(hours: 2)))
        XCTAssertThrowsError(try app.createRoutine(botID: UUID(), name: "x", prompt: "p", schedule: .every(hours: 2)))
        let other = try app.createBot(name: "Other", job: "")
        XCTAssertThrowsError(try app.createRoutine(botID: other.id, name: " ", prompt: "p", schedule: .every(hours: 2)))
        XCTAssertThrowsError(try app.createRoutine(botID: other.id, name: "x", prompt: "  ", schedule: .every(hours: 2)))
        XCTAssertThrowsError(try app.createRoutine(botID: other.id, name: "x", prompt: "p", schedule: .weekly([], hour: 1, minute: 0)))
        let kept = try app.createRoutine(botID: other.id, name: "Keep", prompt: "p", schedule: .every(hours: 2))
        app.setRoutineEnabled(kept.id, false)
        XCTAssertNil(app.routines.first { $0.id == kept.id }?.nextRunAt)
        app.setRoutineEnabled(kept.id, true)
        XCTAssertNotNil(app.routines.first { $0.id == kept.id }?.nextRunAt)
        try app.deleteBot(id: bot.id)
        XCTAssertEqual(app.routines.map(\.id), [kept.id])
        XCTAssertEqual(storage.loadRoutines().map(\.id), [kept.id])
        app.deleteRoutine(kept.id)
        XCTAssertTrue(storage.loadRoutines().isEmpty)
    }
}
