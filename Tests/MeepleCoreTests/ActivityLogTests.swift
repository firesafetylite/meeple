import XCTest
@testable import MeepleCore

@MainActor
final class ActivityLogTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    var file: URL { root.appendingPathComponent("activity.jsonl") }
    func lines() -> [String] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    func entry(_ n: Int, bot: UUID? = nil) -> ActivityEntry {
        ActivityEntry(date: Date(timeIntervalSince1970: TimeInterval(n)), kind: .tool, botID: bot ?? UUID(), botName: "B\(n)",
                      toolName: "run_command", summary: "echo \(n)", result: "ran")
    }

    // MARK: The log itself

    func testAppendsAndReloadsNewestFirst() {
        let log = ActivityLog(file: file)
        log.record(entry(1)); log.record(entry(2)); log.record(entry(3))
        XCTAssertEqual(lines().count, 3)
        let again = ActivityLog(file: file)
        XCTAssertEqual(again.newestFirst().map(\.summary), ["echo 3", "echo 2", "echo 1"])
    }

    func testTrimsToCapOnLaunch() {
        let log = ActivityLog(file: file, cap: 100)
        for n in 1...8 { log.record(entry(n)) }
        let trimmed = ActivityLog(file: file, cap: 5)
        XCTAssertEqual(trimmed.entries.map(\.summary), ["echo 4", "echo 5", "echo 6", "echo 7", "echo 8"])
        XCTAssertEqual(lines().count, 5, "the file is rewritten, not just the memory copy")
    }

    func testDropsBrokenLinesOnLaunch() throws {
        let log = ActivityLog(file: file)
        log.record(entry(1))
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data("{not json\n".utf8)); try handle.close()
        XCTAssertEqual(ActivityLog(file: file).entries.count, 1)
        XCTAssertEqual(lines().count, 1)
    }

    func testRedactsKeysAndClipsText() {
        let log = ActivityLog(file: file)
        let key = "xai-" + String(repeating: "a1B2", count: 12)
        let long = "echo " + String(repeating: "x ", count: 400)
        log.record(ActivityEntry(kind: .tool, botID: nil, botName: "A", toolName: "run_command",
                                 summary: "curl -H 'Authorization: Bearer \(key)'\nls ~/Documents/report.txt", result: "failed",
                                 detail: String(repeating: "e", count: 500)))
        log.record(ActivityEntry(kind: .tool, botID: nil, botName: "A", toolName: "run_command", summary: long, result: "ran"))
        let first = log.entries[0]
        XCTAssertFalse(first.summary.contains(key))
        XCTAssertFalse(first.summary.contains("\n"))
        XCTAssertTrue(first.summary.contains("~/Documents/report.txt"), "paths stay readable")
        XCTAssertLessThanOrEqual(first.detail!.count, ActivityLog.detailLimit)
        XCTAssertLessThanOrEqual(log.entries[1].summary.count, ActivityLog.commandLimit)
        let onDisk = lines().joined()
        XCTAssertFalse(onDisk.contains(key))
    }

    func testToolSummaryNeverHoldsContentsOrNotes() {
        let write = JSONValue.object(["path": .string("notes/plan.md"), "content": .string("TOP SECRET BODY")])
        XCTAssertEqual(ActivityLog.toolSummary(name: "write_file", arguments: write), "notes/plan.md")
        let note = JSONValue.object(["note": .string("my bank pin is 1234")])
        XCTAssertEqual(ActivityLog.toolSummary(name: "remember", arguments: note), "a memory note")
        XCTAssertEqual(ActivityLog.toolSummary(name: "forget", arguments: note), "a memory note")
        let mcp = JSONValue.object(["query": .string("private stuff")])
        XCTAssertEqual(ActivityLog.toolSummary(name: "github_search", arguments: mcp), "")
        XCTAssertEqual(ActivityLog.toolSummary(name: "run_command", arguments: .object(["command": .string("ls -la")])), "ls -la")
    }

    func testOutcomeFromToolText() {
        XCTAssertEqual(ActivityLog.outcome(of: "Exit 0.\nok").result, "ran")
        XCTAssertEqual(ActivityLog.outcome(of: "Exit 2.\nboom").result, "failed")
        XCTAssertEqual(ActivityLog.outcome(of: "Error: nope").result, "failed")
        XCTAssertEqual(ActivityLog.outcome(of: "Stopped after 60 seconds.\n…").result, "timed out")
    }

    func testFilterByBotAndClear() {
        let log = ActivityLog(file: file)
        let a = UUID(), b = UUID()
        log.record(entry(1, bot: a)); log.record(entry(2, bot: b))
        log.record(ActivityEntry(kind: .message, botID: b, botName: "B", toBotID: a, toName: "A", summary: "hi", result: "sent"))
        XCTAssertEqual(log.newestFirst(bot: a).count, 2, "messages to the bot count too")
        XCTAssertEqual(log.newestFirst(bot: b).count, 2)
        log.clear()
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: What the app records

    func app(_ provider: ChatProvider) -> AppModel {
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in provider }
        app.approvalTimeout = .seconds(5)
        return app
    }

    func testApprovedAndDeniedToolRunsAreLogged() async throws {
        let provider = ScriptedProvider(rounds: [[call("spy_risky")], [call("spy_risky")]], final: [.text("Done.")])
        let app = app(provider)
        let a = try app.createBot(name: "A", job: "")
        let chat = app.chat(for: a.id)!
        let spy = SpyRiskyTool()
        chat.tools = ToolRegistry([spy])
        chat.send(text: "go")
        _ = await waitUntil { chat.messages.last?.approval?.status == .pending }
        chat.approve(chat.messages.last!.id)
        _ = await waitUntil { chat.messages.filter { $0.kind == .approval }.count == 2 && chat.messages.last?.approval?.status == .pending }
        chat.deny(chat.messages.last!.id)
        await chat.waitForReply()
        // TEMP-MEASURE: the timing rig adds entries, so ignore them here.
        let got = app.activityLog.entries.filter { $0.kind != .timing }.map { "\($0.kind.rawValue):\($0.result)" }
        XCTAssertEqual(got, ["approval:approved", "tool:ran", "approval:denied", "tool:denied"])
        XCTAssertTrue(app.activityLog.entries.filter { $0.kind != .timing }.allSatisfy { $0.botID == a.id && $0.toolName == "spy_risky" })
        XCTAssertEqual(spy.runs, 1)
    }

    func testAlwaysAllowedToolIsLoggedAsAutoAllowed() async throws {
        let provider = ScriptedProvider(rounds: [[call("spy_risky")]], final: [.text("Done.")])
        let app = app(provider)
        try app.setAlwaysAllow(tool: "spy_risky", true)
        let a = try app.createBot(name: "A", job: "")
        let chat = app.chat(for: a.id)!
        chat.tools = ToolRegistry([SpyRiskyTool()])
        chat.send(text: "go")
        await chat.waitForReply()
        // TEMP-MEASURE: timing entries filtered out.
        XCTAssertEqual(app.activityLog.entries.filter { $0.kind != .timing }.map(\.result), ["auto-allowed", "ran · auto-allowed"])
    }

    func testBotMessagesAreLoggedWithPreview() async throws {
        let app = app(RecordingProvider(pieces: ["Sure thing"]))
        let b = try app.createBot(name: "B", job: "")
        let a = try app.createBot(name: "A", job: "", allowedTeammates: [b.id])
        _ = await app.router.send(from: a.id, to: "B", text: "Please draft the intro", task: nil)
        let msgs = app.activityLog.entries.filter { $0.kind == .message }
        XCTAssertEqual(msgs.map(\.result), ["sent", "replied"])
        XCTAssertEqual(msgs[0].botName, "A"); XCTAssertEqual(msgs[0].toName, "B")
        XCTAssertEqual(msgs[0].summary, "Please draft the intro")
        XCTAssertEqual(msgs[1].botID, b.id)
    }

    // MARK: Per-bot pause

    func testPausedBotDoesNotReply() async throws {
        let provider = RecordingProvider(pieces: ["hi"])
        let app = app(provider)
        let a = try app.createBot(name: "A", job: "")
        try app.setBotPaused(a.id, true)
        let chat = app.chat(for: a.id)!
        chat.send(text: "hello")
        XCTAssertEqual(provider.calls.count, 0)
        XCTAssertTrue(chat.lastError?.contains("A is paused") ?? false)
    }

    func testPausingABotClosesItsWaitingCardAndRunsNoTool() async throws {
        let provider = ScriptedProvider(rounds: [[call("spy_risky")]], final: [.text("Done.")])
        let app = app(provider)
        let a = try app.createBot(name: "A", job: "")
        let chat = app.chat(for: a.id)!
        let spy = SpyRiskyTool()
        chat.tools = ToolRegistry([spy])
        chat.send(text: "go")
        _ = await waitUntil { chat.messages.last?.approval?.status == .pending }
        let card = chat.messages.last!.id
        try app.setBotPaused(a.id, true)
        chat.approve(card)
        await chat.waitForReply()
        XCTAssertEqual(spy.runs, 0)
        XCTAssertNotEqual(chat.messages.first { $0.id == card }?.approval?.status, .approved)
    }

    func testPausedBotRefusesRouterMessages() async throws {
        let bP = RecordingProvider(pieces: ["hi"])
        let app = app(bP)
        let b = try app.createBot(name: "B", job: "")
        let a = try app.createBot(name: "A", job: "", allowedTeammates: [b.id])
        try app.setBotPaused(b.id, true)
        let r = await app.router.send(from: a.id, to: "B", text: "hello", task: nil)
        XCTAssertTrue(r.contains("B is paused"))
        XCTAssertEqual(bP.calls.count, 0)
    }

    func testBotPauseIsSavedAndSeparateFromPauseAll() throws {
        let app1 = app(RecordingProvider())
        let a = try app1.createBot(name: "A", job: "")
        let b = try app1.createBot(name: "B", job: "")
        try app1.setBotPaused(a.id, true)

        let app2 = app(RecordingProvider())
        XCTAssertTrue(app2.bot(a.id)!.paused)
        XCTAssertTrue(app2.chat(for: a.id)!.isPaused)
        app2.pauseAll(); app2.resumeAll()
        XCTAssertTrue(app2.chat(for: a.id)!.isPaused, "Resume All leaves a paused bot paused")
        XCTAssertFalse(app2.chat(for: b.id)!.isPaused)
        try app2.setBotPaused(a.id, false)
        XCTAssertFalse(app2.bot(a.id)!.paused)
        XCTAssertFalse(app2.chat(for: a.id)!.isPaused)
    }

    func testOldBotsDecodeUnpaused() throws {
        let json = #"{"id":"\#(UUID().uuidString)","name":"Old","createdAt":0}"#
        let bot = try JSONDecoder().decode(Bot.self, from: Data(json.utf8))
        XCTAssertFalse(bot.paused)
    }
}
