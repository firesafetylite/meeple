import XCTest
@testable import MeepleCore

/// A fake AI service that tells planning calls (they ask for `max_tokens`) from talk calls, and lets a test hold
/// either phase for each bot at a gate ("plan:Ann", "talk:Ben", or "*").
final class PhaseProvider: ChatProvider, @unchecked Sendable {
    let id = "phase"
    private let lock = NSLock()
    private var open: Set<String>
    private var _log: [String] = []
    private var _running = 0
    private var _maxRunning = 0
    private var _requests: [(String, ChatRequest)] = []
    /// (bot name, is a planning call, request) -> reply text; throw to fail the call.
    let reply: @Sendable (String, Bool, ChatRequest) throws -> String

    init(openAll: Bool = true, _ reply: @escaping @Sendable (String, Bool, ChatRequest) throws -> String) {
        self.reply = reply
        open = openAll ? ["*"] : []
    }

    var log: [String] { lock.withLock { _log } }
    var starts: [String] { log.filter { $0.hasPrefix("start:") }.map { String($0.dropFirst(6)) } }
    var plans: [String] { starts.filter { $0.hasPrefix("plan:") } }
    var talks: [String] { starts.filter { $0.hasPrefix("talk:") }.map { String($0.dropFirst(5)) } }
    var running: Int { lock.withLock { _running } }
    var maxRunning: Int { lock.withLock { _maxRunning } }
    func requests(_ key: String) -> [ChatRequest] { lock.withLock { _requests.filter { $0.0 == key }.map(\.1) } }
    func openGate(_ key: String) { lock.withLock { _ = open.insert(key) } }
    private func isOpen(_ key: String) -> Bool { lock.withLock { open.contains("*") || open.contains(key) } }

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        let name = GatedProvider.name(of: request)
        let isPlan = request.maxTokens != nil
        let key = (isPlan ? "plan:" : "talk:") + name
        lock.withLock {
            _requests.append((key, request)); _log.append("start:\(key)")
            _running += 1; _maxRunning = max(_maxRunning, _running)
        }
        return AsyncThrowingStream { c in
            let task = Task {
                defer { self.lock.withLock { self._running -= 1; self._log.append("end:\(key)") } }
                while !self.isOpen(key) {
                    if Task.isCancelled { c.finish(throwing: CancellationError()); return }
                    try? await Task.sleep(for: .milliseconds(5))
                }
                do {
                    let text = try self.reply(name, isPlan, request)
                    c.yield(.text(String(text.prefix(5))))
                    c.yield(.text(String(text.dropFirst(5))))
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}

private func plan(_ reply: Bool, _ angle: String, _ draft: String = "") -> String {
    #"{"reply": \#(reply), "angle": "\#(angle)", "draft": "\#(draft)"}"#
}

@MainActor
final class ThinkThenTalkTests: XCTestCase {
    var root: URL!
    var apps: [AppModel] = []
    override func setUp() async throws { root = try makeTempRoot() }
    override func tearDown() async throws { apps = []; try? FileManager.default.removeItem(at: root) }

    func make(_ p: ChatProvider, names: [String] = ["Ann", "Ben", "Cy"], group: String = "Crew",
              mode: GroupReplyMode = .relevant) throws -> (AppModel, GroupChat, GroupChatViewModel) {
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        apps.append(app)
        let ids = try names.map { try app.createBot(name: $0, job: "Helps.").id }
        let g = try app.createGroup(name: group, memberIDs: ids, replyMode: mode)
        XCTAssertEqual(g.replyStyle, .thinkThenTalk, "new groups think first by default")
        return (app, g, app.groupChat(for: g.id)!)
    }

    func until(_ what: String, timeout: Double = 5, _ cond: @escaping () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > end { XCTFail("timed out waiting for \(what)"); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func bots(_ chat: GroupChatViewModel) -> [String] { chat.messages.filter { $0.senderBotID != nil && !$0.isError }.map(\.senderName) }

    nonisolated static let topics = ["Ann": "pasta carbonara", "Ben": "grilled salmon", "Cy": "spicy tacos", "Dee": "mushroom risotto"]

    // MARK: Think, then talk

    func testThinkPhaseOverlapsAndShowsNothingThenBotsTalkInTurn() async throws {
        let p = PhaseProvider(openAll: false) { name, isPlan, _ in
            isPlan ? plan(true, Self.topics[name]!) : "Try \(Self.topics[name]!) tonight, it's easy."
        }
        let (_, _, chat) = try make(p)
        chat.send(text: "Ann and Ben, dinner ideas?")
        await until("both planning") { p.running == 2 }
        XCTAssertEqual(Set(p.plans), ["plan:Ann", "plan:Ben"])
        XCTAssertEqual(bots(chat), [], "planning shows no messages")
        XCTAssertEqual(chat.typing.count, 2, "both show the thinking animation")
        let ann = p.requests("plan:Ann")[0]
        XCTAssertEqual(ann.maxTokens, GroupTurns.planMaxTokens)
        XCTAssertTrue(ann.tools.isEmpty)
        XCTAssertTrue(ann.messages[0].content.contains("PRIVATE PLANNING STEP"))
        XCTAssertTrue(ann.messages[0].content.contains("Ben is planning at the same time"))
        for k in ["plan:Ann", "plan:Ben", "talk:Ann", "talk:Ben"] { p.openGate(k) }
        await chat.waitUntilIdle()
        // Talk is one at a time, in order, after all planning.
        XCTAssertEqual(Array(p.log.suffix(4)), ["start:talk:Ann", "end:talk:Ann", "start:talk:Ben", "end:talk:Ben"])
        XCTAssertEqual(bots(chat), ["Ann", "Ben"])
        // Ben sees Ann's reply and his own plan.
        let ben = p.requests("talk:Ben")[0]
        XCTAssertTrue(ben.messages.map(\.content).contains("Ann: Try pasta carbonara tonight, it's easy."))
        XCTAssertTrue(ben.messages[0].content.contains("grilled salmon"))
        XCTAssertTrue(ben.messages[0].content.contains("one at a time"))
        XCTAssertNil(ben.maxTokens)
        XCTAssertEqual(chat.typing, [])
    }

    func testDuplicatePlansAreDroppedAndTheCapHolds() async throws {
        let p = PhaseProvider { name, isPlan, _ in
            let angles = ["Ann": "pasta carbonara", "Ben": "pasta carbonara recipe", "Cy": "grilled salmon", "Dee": "spicy tacos"]
            return isPlan ? plan(true, angles[name]!) : "Go with \(angles[name]!)."
        }
        let (_, _, chat) = try make(p, names: ["Ann", "Ben", "Cy", "Dee"], mode: .everyone)
        chat.send(text: "what should I cook tonight")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.plans.count, 4)
        // Ann and Ben had the same idea (Ben's is more specific), and at most two speak.
        XCTAssertEqual(p.talks, ["Ben", "Cy"])
        XCTAssertEqual(bots(chat), ["Ben", "Cy"])
    }

    func testSpeakersRules() {
        let a = UUID(), b = UUID(), c = UUID()
        let thoughts = [BotThought(botID: a, reply: true, angle: "octopus hearts"),
                        BotThought(botID: b, reply: true, angle: "octopus hearts"),
                        BotThought(botID: c, reply: false, angle: "")]
        XCTAssertEqual(GroupTurns.speakers(thoughts: thoughts, mustAnswer: [], cap: 2), [a])
        XCTAssertEqual(GroupTurns.speakers(thoughts: thoughts, mustAnswer: [c], cap: 1), [c], "named bots first, even past the cap")
        XCTAssertEqual(GroupTurns.parseThought(#"sure: {"reply": false, "angle": "x"}"#, botID: a).reply, false)
        XCTAssertEqual(GroupTurns.parseThought("[PASS]", botID: a).reply, false)
        XCTAssertEqual(GroupTurns.parseThought("", botID: a).reply, true, "an empty or garbled plan still gets a turn")
    }

    func testPassInTalkPhaseIsDropped() async throws {
        let p = PhaseProvider { name, isPlan, _ in
            isPlan ? plan(true, Self.topics[name]!) : (name == "Ben" ? "[PASS]" : "Pasta carbonara is quick.")
        }
        let (_, _, chat) = try make(p)
        chat.send(text: "Ann and Ben, dinner ideas?")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks, ["Ann", "Ben"])
        XCTAssertEqual(bots(chat), ["Ann"])
    }

    func testWhenEveryPlanDeclinesOneBotStillAnswers() async throws {
        let p = PhaseProvider { _, isPlan, _ in isPlan ? plan(false, "") : "Mild and sunny, around 70." }
        let (_, _, chat) = try make(p, mode: .everyone)
        chat.send(text: "what's the weather like?")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.plans.count, 3)
        XCTAssertEqual(p.talks.count, 1)
        XCTAssertEqual(bots(chat).count, 1)
    }

    // MARK: Filler

    func testHiGetsOneReplyEvenIfEveryBotPlansOne() async throws {
        let p = PhaseProvider { name, isPlan, _ in isPlan ? plan(true, Self.topics[name]!) : "Hey! \(Self.topics[name]!) time?" }
        let (_, _, chat) = try make(p, mode: .everyone)
        for text in ["hi", "so guys", "yo"] {
            let before = bots(chat).count
            chat.send(text: text)
            await chat.waitUntilIdle()
            XCTAssertEqual(bots(chat).count - before, 1, "\"\(text)\" gets one reply")
        }
        XCTAssertEqual(p.talks.count, 3)
        XCTAssertTrue(p.requests("talk:Ann")[0].messages[0].content.contains("exactly one brief reply"))
    }

    func testMetaDeferralRepliesAreDroppedSilently() async throws {
        for text in ["That one's Meeple 1's — leaving it to him.",
                     "Still here... want a fifth fact or a different topic?",
                     "That's Ann's to answer.", "I'll let Ben take this one.", "Staying out of this one."] {
            XCTAssertTrue(GroupTurns.isMetaDeferral(text), text)
        }
        for text in ["That's Ann's idea, and I'd add a salad.", "Octopuses have three hearts.", "I'm still here in Chicago."] {
            XCTAssertFalse(GroupTurns.isMetaDeferral(text), text)
        }
        let p = PhaseProvider { name, isPlan, _ in
            if isPlan { return plan(true, Self.topics[name]!) }
            switch name {
            case "Ann": return "Octopuses have three hearts."
            case "Ben": return "That one's Ann's — leaving it to her."
            default: return "Still here... want a fifth fact or a different topic?"
            }
        }
        let (_, _, chat) = try make(p)
        chat.send(text: "Ann, Ben and Cy: a fact each?")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks, ["Ann", "Ben", "Cy"])
        XCTAssertEqual(bots(chat), ["Ann"])
        XCTAssertFalse(chat.messages.contains { $0.isError })
    }

    // MARK: Who gets asked

    func testHi1OnlyCallsMeeple1WithNoPlanning() async throws {
        let p = PhaseProvider { name, _, _ in name == "Meeple 1" ? "Hey!" : "That's @Meeple 1's cue." }
        let (_, _, chat) = try make(p, names: ["Meeple 1", "Meeple 2", "Meeple 3"], group: "crew")
        chat.send(text: "hi 1")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.starts, ["talk:Meeple 1"])
        XCTAssertEqual(bots(chat), ["Meeple 1"])
    }

    func testAll3OfYouThinksThenEachTalksOnce() async throws {
        let facts = ["Meeple 1": "Octopuses have three hearts.", "Meeple 2": "Honey never spoils.", "Meeple 3": "Bananas are berries."]
        let p = PhaseProvider { name, isPlan, _ in isPlan ? plan(true, facts[name]!) : facts[name]! }
        let (_, _, chat) = try make(p, names: ["Meeple 1", "Meeple 2", "Meeple 3"], group: "crew")
        chat.send(text: "hey crew all 3 of you discuss smth random")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.plans.count, 3)
        XCTAssertEqual(p.talks, ["Meeple 1", "Meeple 2", "Meeple 3"])
        XCTAssertEqual(bots(chat), ["Meeple 1", "Meeple 2", "Meeple 3"])
    }

    func testSmartRepliesOffStillThinksThenTalks() async throws {
        let p = PhaseProvider { name, isPlan, _ in isPlan ? plan(true, Self.topics[name]!) : "Have \(Self.topics[name]!)." }
        let (app, _, chat) = try make(p, names: ["Ann", "Ben", "Cy", "Dee"])
        try app.setBotPaused(app.bots[3].id, true)
        try app.setSmartGroupReplies(false)
        chat.send(text: "hi")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.plans.count, 3)
        XCTAssertEqual(p.talks, ["Ann", "Ben", "Cy"], "every active bot takes part; the paused one doesn't")
    }

    // MARK: Stop and errors

    func testStopCancelsThePlanningPhase() async throws {
        let p = PhaseProvider(openAll: false) { name, isPlan, _ in isPlan ? plan(true, Self.topics[name]!) : "x" }
        let (_, _, chat) = try make(p)
        chat.send(text: "Ann and Ben, dinner ideas?")
        await until("planning") { p.running == 2 }
        chat.stop()
        await chat.waitUntilIdle()
        await until("all stopped") { p.running == 0 }
        XCTAssertEqual(p.talks, [])
        XCTAssertEqual(bots(chat), [])
        XCTAssertFalse(chat.isRunning)
    }

    func testStopCancelsTheTalkPhase() async throws {
        let p = PhaseProvider(openAll: false) { name, isPlan, _ in isPlan ? plan(true, Self.topics[name]!) : "Have \(Self.topics[name]!)." }
        let (_, _, chat) = try make(p)
        p.openGate("plan:Ann"); p.openGate("plan:Ben")
        chat.send(text: "Ann and Ben, dinner ideas?")
        await until("Ann talking") { p.talks == ["Ann"] }
        chat.stop()
        await chat.waitUntilIdle()
        p.openGate("*")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(p.talks, ["Ann"], "Ben never starts")
        XCTAssertEqual(bots(chat), [])
    }

    func testOneBotsErrorDoesNotBlockTheOthers() async throws {
        let p = PhaseProvider { name, isPlan, _ in
            if name == "Ann" { throw ProviderError.api("Ann's service is down") }
            return isPlan ? plan(true, Self.topics[name]!) : "Have \(Self.topics[name]!)."
        }
        let (_, _, chat) = try make(p)
        chat.send(text: "Ann and Ben, dinner ideas?")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks, ["Ann", "Ben"], "a failed plan still gets a turn, so its error shows")
        XCTAssertEqual(chat.messages.filter(\.isError).map(\.senderName), ["Ann"])
        XCTAssertEqual(bots(chat), ["Ben"])
    }

    func testEveryMessageIsSavedOnceInOrder() async throws {
        let p = PhaseProvider { name, isPlan, _ in isPlan ? plan(true, Self.topics[name]!) : "Have \(Self.topics[name]!)." }
        let (app, g, chat) = try make(p)
        chat.send(text: "Ann, Ben and Cy, dinner ideas?")
        await chat.waitUntilIdle()
        let saved = app.storage.loadGroupMessages(g.id)
        XCTAssertEqual(saved.map(\.id), chat.messages.map(\.id))
        XCTAssertEqual(saved.map(\.senderName), ["You", "Ann", "Ben", "Cy"])
    }

    // MARK: Bots pinging each other

    func testPingedBotGetsATurnAndMentionsShowAsMentions() async throws {
        let p = PhaseProvider { name, _, _ in name == "Ann" ? "It's 4. @Ben can you double-check?" : "Yes, 2 + 2 is 4." }
        let (app, _, chat) = try make(p)
        XCTAssertTrue(app.settings.botsCanPing, "on by default")
        chat.send(text: "Ann, what's 2+2?")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.starts, ["talk:Ann", "talk:Ben"])
        XCTAssertEqual(bots(chat), ["Ann", "Ben"])
        XCTAssertEqual(chat.messages[1].text, "It's 4. @Ben can you double-check?", "the @ stays so it shows as a mention")
        let ben = p.requests("talk:Ben")[0].messages[0].content
        XCTAssertTrue(ben.contains("Ann mentioned you"))
        XCTAssertTrue(p.requests("talk:Ann")[0].messages[0].content.contains("only when you have a specific question or handoff"))
    }

    func testPingedBotMayPass() async throws {
        let p = PhaseProvider { name, _, _ in name == "Ann" ? "Done. @Ben FYI." : "[PASS]" }
        let (_, _, chat) = try make(p)
        chat.send(text: "Ann, summarize")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.starts, ["talk:Ann", "talk:Ben"])
        XCTAssertEqual(bots(chat), ["Ann"])
    }

    func testPingCapsAndEachBotOnce() async throws {
        let next = ["Ann": "Ben", "Ben": "Cy", "Cy": "Dee", "Dee": "Ann"]
        let p = PhaseProvider { name, _, _ in "Point from \(name) number \(name.count). @\(next[name]!) what about \(Self.topics[name]!)?" }
        let (_, _, chat) = try make(p, names: ["Ann", "Ben", "Cy", "Dee"])
        chat.send(text: "Ann, start a chain")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks, ["Ann", "Ben", "Cy", "Dee"], "at most \(GroupTurns.maxPingReplies) bot-triggered replies")
        XCTAssertEqual(GroupTurns.maxPingReplies, 3)
        // The next message gets a fresh allowance.
        chat.send(text: "Ann, again")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks.count, 8)
    }

    func testNoSelfPingAndPausedBotsAreSkipped() async throws {
        let p = PhaseProvider { name, _, _ in name == "Ann" ? "@Ann note to self. @Cy and @Ben, thoughts on the plan?" : "Looks fine to me, \(name) here." }
        let (app, _, chat) = try make(p)
        try app.setBotPaused(app.bots[2].id, true)
        chat.send(text: "Ann, plan it")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks, ["Ann", "Ben"])
    }

    func testSwitchOffMeansBotMentionsNeverRoute() async throws {
        let p = PhaseProvider { name, _, _ in name == "Ann" ? "@Ben your turn" : "Hey there." }
        let (app, _, chat) = try make(p)
        try app.setBotsCanPing(false)
        XCTAssertFalse(app.groupBotsCanPing)
        chat.send(text: "Ann, go")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks, ["Ann"])
        XCTAssertTrue(p.requests("talk:Ann")[0].messages[0].content.contains("Don't @mention other bots"))
        // A bot's own post doesn't route by its @mentions either; the group still gets one ordinary turn on it.
        let result = app.teamPost(from: app.bots[0].id, toGroup: "Crew", text: "@Cy can you check the build?")
        XCTAssertTrue(result.hasPrefix("Posted") && result.contains("can't ping"), result)
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks.count, 2, "one turn for the post")
        XCTAssertNotEqual(p.talks.last, "Ann", "never the poster")
    }

    func testPostToGroupMentionWakesThatBot() async throws {
        let p = PhaseProvider { _, _, _ in "The build is green." }
        let (app, _, chat) = try make(p)
        let result = app.teamPost(from: app.bots[0].id, toGroup: "Crew", text: "@Cy can you check the build?")
        XCTAssertTrue(result.contains("asked Cy"), result)
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks, ["Cy"])
        XCTAssertEqual(bots(chat), ["Ann", "Cy"])
    }

    func testBotsCanPingSettingRoundTrips() throws {
        let p = PhaseProvider { _, _, _ in "x" }
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        XCTAssertTrue(app.settings.botsCanPing)
        try app.setBotsCanPing(false)
        let again = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        XCTAssertFalse(again.settings.botsCanPing)
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"model":"grok-4"}"#.utf8))
        XCTAssertTrue(old.botsCanPing)
    }
}

/// Settings > Group chats > "Think before replying".
@MainActor
final class ThinkBeforeReplyingTests: XCTestCase {
    var root: URL!
    var apps: [AppModel] = []
    override func setUp() async throws { root = try makeTempRoot() }
    override func tearDown() async throws { apps = []; try? FileManager.default.removeItem(at: root) }

    nonisolated static let topics = ["Ann": "pasta carbonara", "Ben": "grilled salmon", "Cy": "spicy tacos", "Dee": "mushroom risotto"]

    func make(_ p: ChatProvider, names: [String] = ["Ann", "Ben", "Cy"], mode: GroupReplyMode = .relevant,
              think: Bool = false) throws -> (AppModel, GroupChatViewModel) {
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        apps.append(app)
        let ids = try names.map { try app.createBot(name: $0, job: "Helps.").id }
        let g = try app.createGroup(name: "Crew", memberIDs: ids, replyMode: mode)
        try app.setThinkBeforeReplying(think)
        return (app, app.groupChat(for: g.id)!)
    }

    func bots(_ chat: GroupChatViewModel) -> [String] { chat.messages.filter { $0.senderBotID != nil && !$0.isError }.map(\.senderName) }

    func testSettingIsOnByDefaultAndRoundTrips() throws {
        let p = PhaseProvider { _, _, _ in "x" }
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        XCTAssertTrue(app.settings.thinkBeforeReplying)
        XCTAssertTrue(app.groupThinkFirst)
        try app.setThinkBeforeReplying(false)
        XCTAssertFalse(app.groupThinkFirst)
        let again = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        XCTAssertFalse(again.settings.thinkBeforeReplying, "saved and loaded again")
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"model":"grok-4"}"#.utf8))
        XCTAssertTrue(old.thinkBeforeReplying, "settings saved before the switch existed load as on")
    }

    func testOffMakesNoPlanningCallsAndBotsStillTakeTurns() async throws {
        let p = PhaseProvider(openAll: false) { name, _, _ in "Try \(Self.topics[name]!) tonight." }
        let (_, chat) = try make(p)
        chat.send(text: "Ann and Ben, dinner ideas?")
        let end = Date().addingTimeInterval(5)
        while p.starts.isEmpty && Date() < end { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(p.starts, ["talk:Ann"], "one at a time, no planning")
        p.openGate("*")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.plans, [])
        XCTAssertEqual(p.starts, ["talk:Ann", "talk:Ben"])
        XCTAssertEqual(p.maxRunning, 1)
        XCTAssertEqual(bots(chat), ["Ann", "Ben"])
        let ben = p.requests("talk:Ben")[0]
        XCTAssertTrue(ben.messages.map(\.content).contains("Ann: Try pasta carbonara tonight."))
        XCTAssertTrue(ben.messages[0].content.contains("one at a time"))
        XCTAssertFalse(ben.messages[0].content.contains("planned privately"))
    }

    func testOffStillPicksSensibly() async throws {
        let p = PhaseProvider { name, _, _ in "Have \(Self.topics[name]!)." }
        let (_, chat) = try make(p, names: ["Ann", "Ben", "Cy", "Dee"])
        chat.send(text: "Cy, dinner?")                      // single, named
        await chat.waitUntilIdle()
        XCTAssertEqual(p.starts, ["talk:Cy"])
        chat.send(text: "what does everyone think about dinner?")   // everyone => all
        await chat.waitUntilIdle()
        XCTAssertEqual(Array(p.talks.dropFirst()), ["Ann", "Ben", "Cy", "Dee"])
        XCTAssertEqual(p.plans, [])
    }

    func testOffKeepsTheCapAndTheFillerAndDuplicateGuards() async throws {
        let p = PhaseProvider { name, _, _ in
            switch name {
            case "Ann": return "Pasta carbonara is quick and cheap tonight."
            case "Ben": return "Pasta carbonara is quick and cheap tonight!"
            case "Cy": return "That one's Ann's — leaving it to her."
            default: return "[PASS]"
            }
        }
        let (_, chat) = try make(p, names: ["Ann", "Ben", "Cy", "Dee"], mode: .everyone)
        chat.send(text: "what should I cook tonight")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks, ["Ann", "Ben"], "at most two speak")
        XCTAssertEqual(bots(chat), ["Ann"], "the repeat is dropped")
        chat.send(text: "hi")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks.count, 3, "small talk: one bot")
        XCTAssertEqual(p.plans, [])
    }

    func testOffWhenEveryoneMightPassStillGetsAnAnswerAndMetaIsDropped() async throws {
        let p = PhaseProvider { name, _, _ in name == "Ann" ? "Still here... want a fifth fact or a different topic?" : "[PASS]" }
        let (_, chat) = try make(p, names: ["Ann", "Ben"], mode: .everyone)
        chat.send(text: "random fact please")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.plans, [])
        XCTAssertEqual(bots(chat), [], "filler and passes post nothing")
        XCTAssertEqual(p.talks.count, 3, "two turns, then one fallback try")
    }

    func testOffWithSmartRepliesOffAndPings() async throws {
        let p = PhaseProvider { name, _, _ in name == "Ann" ? "Done. @Cy can you check the numbers?" : "Checked, \(name) agrees." }
        let (app, chat) = try make(p)
        chat.send(text: "Ann, total it")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks, ["Ann", "Cy"], "pings still work")
        try app.setSmartGroupReplies(false)
        chat.send(text: "thoughts on lunch?")
        await chat.waitUntilIdle()
        XCTAssertEqual(Array(p.talks.dropFirst(2).prefix(3)), ["Ann", "Ben", "Cy"], "every active bot, in turn")
        XCTAssertEqual(p.plans, [])
    }

    func testAllAtOnceNeverPlansEitherWay() async throws {
        let p = PhaseProvider { name, _, _ in "Have \(Self.topics[name]!)." }
        let (app, chat) = try make(p, think: true)
        try app.updateGroup(id: chat.group.id, name: "Crew", memberIDs: chat.group.memberIDs, replyStyle: .allAtOnce)
        chat.send(text: "Ann and Ben, dinner?")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.plans, [])
        XCTAssertEqual(bots(chat), ["Ann", "Ben"])
    }

    func testOnStillPlans() async throws {
        let p = PhaseProvider { name, isPlan, _ in
            isPlan ? #"{"reply": true, "angle": "\#(Self.topics[name]!)"}"# : "Have \(Self.topics[name]!)."
        }
        let (_, chat) = try make(p, think: true)
        chat.send(text: "Ann and Ben, dinner?")
        await chat.waitUntilIdle()
        XCTAssertEqual(Set(p.plans), ["plan:Ann", "plan:Ben"])
        XCTAssertEqual(p.talks, ["Ann", "Ben"])
    }
}

/// A bot's `post_to_group` post gives the group a turn, like any new message.
@MainActor
final class BotPostTurnTests: XCTestCase {
    var root: URL!
    var apps: [AppModel] = []
    override func setUp() async throws { root = try makeTempRoot() }
    override func tearDown() async throws { apps = []; try? FileManager.default.removeItem(at: root) }

    nonisolated static let topics = ["Ann": "the disk is nearly full", "Ben": "restart the VM tonight",
                                     "Cy": "the backup failed", "Dee": "memory looks fine"]
    static let report = "VM status on the Mac: CPU 40 percent, disk 91 percent, two containers restarting overnight."

    func make(_ p: ChatProvider, style: GroupReplyStyle = .thinkThenTalk, think: Bool = true) throws -> (AppModel, [Bot], GroupChatViewModel) {
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        apps.append(app)
        let bots = try ["Ann", "Ben", "Cy", "Dee"].map { try app.createBot(name: $0, job: "Helps.") }
        let g = try app.createGroup(name: "Crew", memberIDs: bots.map(\.id))
        try app.updateGroup(id: g.id, name: "Crew", memberIDs: g.memberIDs, replyStyle: style)
        try app.setThinkBeforeReplying(think)
        return (app, bots, app.groupChat(for: g.id)!)
    }

    func bots(_ chat: GroupChatViewModel) -> [String] { chat.messages.dropFirst().filter { !$0.isError }.map(\.senderName) }

    func testUnaddressedPostGivesOneBotATurnAndNeverThePoster() async throws {
        let p = PhaseProvider { name, _, _ in "Worth noting \(Self.topics[name]!)." }
        let (app, b, chat) = try make(p)
        let result = app.teamPost(from: b[0].id, toGroup: "Crew", text: Self.report)
        XCTAssertTrue(result.hasPrefix("Posted"), result)
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks.count, 1, "one relevant responder")
        XCTAssertFalse(p.talks.contains("Ann"))
        XCTAssertEqual(bots(chat).count, 1)
        let prompt = p.requests("talk:\(p.talks[0])")[0].messages[0].content
        XCTAssertTrue(prompt.contains("Ann, another bot"), "told a bot wrote it")
        XCTAssertTrue(prompt.contains("[PASS]"))
    }

    func testTheResponderMayPassAndNobodyIsForced() async throws {
        let p = PhaseProvider { _, _, _ in "[PASS]" }
        let (app, b, chat) = try make(p)
        _ = app.teamPost(from: b[0].id, toGroup: "Crew", text: Self.report)
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks.count, 1, "given the chance, no fallback")
        XCTAssertEqual(chat.messages.count, 1)
    }

    func testFillerAcknowledgementIsDropped() async throws {
        let p = PhaseProvider { _, _, _ in "Still here... want a fifth fact or a different topic?" }
        let (app, b, chat) = try make(p)
        _ = app.teamPost(from: b[0].id, toGroup: "Crew", text: Self.report)
        await chat.waitUntilIdle()
        XCTAssertEqual(chat.messages.count, 1)
    }

    func testEveryonePostThinksFirstThenTakesTurnsWithinTheCap() async throws {
        let p = PhaseProvider { name, isPlan, _ in
            isPlan ? #"{"reply": true, "angle": "\#(Self.topics[name]!)"}"# : "Worth noting \(Self.topics[name]!)."
        }
        let (app, b, chat) = try make(p)
        _ = app.teamPost(from: b[0].id, toGroup: "Crew", text: "Everyone: " + Self.report + " Thoughts?")
        await chat.waitUntilIdle()
        XCTAssertEqual(Set(p.plans), ["plan:Ben", "plan:Cy", "plan:Dee"], "the poster doesn't plan")
        XCTAssertFalse(p.talks.contains("Ann"))
        XCTAssertLessThanOrEqual(p.talks.count, GroupTurns.maxPingReplies)
        XCTAssertEqual(p.maxRunning > 0, true)
    }

    func testEveryonePostWithThinkingOffMakesNoPlanningCalls() async throws {
        let p = PhaseProvider { name, _, _ in "Worth noting \(Self.topics[name]!)." }
        let (app, b, chat) = try make(p, think: false)
        _ = app.teamPost(from: b[0].id, toGroup: "Crew", text: "Everyone: " + Self.report + " Thoughts?")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.plans, [])
        XCTAssertFalse(p.talks.isEmpty)
        XCTAssertFalse(p.talks.contains("Ann"))
        XCTAssertLessThanOrEqual(p.talks.count, GroupTurns.maxPingReplies)
    }

    func testMentionOnlyWakeStillWorks() async throws {
        let p = PhaseProvider { name, _, _ in "Checked: \(Self.topics[name]!)." }
        let (app, b, chat) = try make(p)
        let result = app.teamPost(from: b[0].id, toGroup: "Crew", text: "@Cy " + Self.report)
        XCTAssertTrue(result.contains("asked Cy"), result)
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks, ["Cy"])
        XCTAssertEqual(p.plans, [])
    }

    func testPingChainsFromAPostStopAtTheCap() async throws {
        let next = ["Ben": "Cy", "Cy": "Dee", "Dee": "Ann", "Ann": "Ben"]
        let p = PhaseProvider { name, _, _ in "Over to @\(next[name]!) about \(Self.topics[name]!)." }
        let (app, b, chat) = try make(p)
        _ = app.teamPost(from: b[0].id, toGroup: "Crew", text: "@Ben " + Self.report)
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks.count, GroupTurns.maxPingReplies)
        XCTAssertEqual(p.talks.first, "Ben")
    }

    func testUnaddressedPostRepliesAndTheirPingsShareOneCap() async throws {
        let next = ["Ann": "Ben", "Ben": "Cy", "Cy": "Dee", "Dee": "Ben"]
        let p = PhaseProvider { name, _, _ in "Over to @\(next[name]!) about \(Self.topics[name]!)." }
        let (app, b, chat) = try make(p, think: false)
        _ = app.teamPost(from: b[0].id, toGroup: "Crew", text: "Everyone: " + Self.report + " Thoughts?")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks.count, GroupTurns.maxPingReplies)
    }

    func testPostWhileTheGroupIsBusyGetsItsTurnAfterwards() async throws {
        let p = PhaseProvider(openAll: false) { name, _, _ in "Worth noting \(Self.topics[name]!)." }
        let (app, b, chat) = try make(p)
        chat.send(text: "Cy, how's the backup?")
        let end = Date().addingTimeInterval(5)
        while p.starts.isEmpty && Date() < end { try await Task.sleep(for: .milliseconds(5)) }
        let result = app.teamPost(from: b[0].id, toGroup: "Crew", text: Self.report)
        XCTAssertTrue(result.hasPrefix("Posted"), result)
        p.openGate("*")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.talks.count, 2, "the user's message, then the post")
        XCTAssertFalse(p.talks.contains("Ann"))
    }

    func testSmartRepliesOffGivesEveryOtherBotATurnUpToTheCap() async throws {
        let p = PhaseProvider { name, _, _ in "Worth noting \(Self.topics[name]!)." }
        let (app, b, chat) = try make(p, style: .allAtOnce)
        try app.setSmartGroupReplies(false)
        _ = app.teamPost(from: b[0].id, toGroup: "Crew", text: Self.report)
        await chat.waitUntilIdle()
        XCTAssertEqual(Set(p.talks), ["Ben", "Cy", "Dee"])
        XCTAssertEqual(p.plans, [])
    }

    func testPlanForBotPostRules() throws {
        let bots = ["Ann", "Ben", "Cy", "Dee"].map { Bot(name: $0, job: "") }
        var paused = bots; paused[3].paused = true
        let one = GroupTurns.planForBotPost(text: Self.report, posterID: bots[0].id, members: paused, history: [],
                                            smart: true, useNames: true)
        XCTAssertEqual(one.queue.count, 1)
        XCTAssertFalse(one.queue.contains(bots[0].id))
        XCTAssertFalse(one.queue.contains(bots[3].id))
        XCTAssertEqual(one.mustAnswer, [])
        XCTAssertNil(one.fallback)
        let all = GroupTurns.planForBotPost(text: "everyone, " + Self.report, posterID: bots[0].id, members: bots,
                                            history: [], smart: true, useNames: true)
        XCTAssertEqual(all.queue, bots.dropFirst().map(\.id))
        XCTAssertLessThanOrEqual(all.cap, GroupTurns.maxPingReplies)
        let named = GroupTurns.planForBotPost(text: "Cy, the backup failed", posterID: bots[0].id, members: bots,
                                              history: [], smart: true, useNames: true)
        XCTAssertEqual(named.queue, [bots[2].id])
        let off = GroupTurns.planForBotPost(text: "hi", posterID: bots[0].id, members: bots, history: [], smart: false, useNames: true)
        XCTAssertEqual(off.queue, bots.dropFirst().map(\.id))
        let alone = GroupTurns.planForBotPost(text: "hi", posterID: bots[0].id, members: [bots[0]], history: [], smart: true, useNames: true)
        XCTAssertTrue(alone.queue.isEmpty)
    }
}

/// Settings > Chat > "Show tool calls".
final class ToolCallDisplayTests: XCTestCase {
    enum Item { case message(ChatMessage), tools(UUID, [ToolStep], Bool)
        var message: ChatMessage? { if case .message(let m) = self { return m }; return nil }
    }

    func call(_ id: String, _ tool: String) -> ChatMessage {
        var m = ChatMessage(role: .assistant, content: "")
        m.toolCalls = [ToolCall(id: id, name: tool, arguments: "{}")]
        return m
    }
    func result(_ id: String, _ tool: String, _ text: String) -> ChatMessage {
        var m = ChatMessage(role: .tool, content: text)
        m.toolCallID = id; m.toolName = tool
        return m
    }

    func items(_ display: ToolCallDisplay, _ messages: [ChatMessage], pending: Set<UUID> = []) -> [Item] {
        ToolRows.group(messages.map { .message($0) }, message: { $0.message }, pending: pending, display: display) { .tools($0, $1, $2) }
    }

    func testSettingDefaultsToShowAndRoundTrips() throws {
        XCTAssertEqual(AppSettings().toolCallDisplay, .show)
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"model":"grok-4"}"#.utf8))
        XCTAssertEqual(old.toolCallDisplay, .show)
        var s = AppSettings(); s.toolCallDisplay = .hidden
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.toolCallDisplay, .hidden)
        let odd = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"model":"grok-4","toolCallDisplay":"sideways"}"#.utf8))
        XCTAssertEqual(odd.toolCallDisplay, .show, "an unknown value falls back to Show")
    }

    @MainActor
    func testSettingPersistsThroughTheApp() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let p = PhaseProvider { _, _, _ in "x" }
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        XCTAssertEqual(app.settings.toolCallDisplay, .show)
        try app.setToolCallDisplay(.collapsed)
        let again = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        XCTAssertEqual(again.settings.toolCallDisplay, .collapsed)
    }

    var routine: [ChatMessage] {
        [ChatMessage(role: .user, content: "check the VM"),
         call("1", "run_command"), result("1", "run_command", "ok"),
         call("2", "read_file"), result("2", "read_file", "contents"),
         ChatMessage(role: .assistant, content: "All good.")]
    }

    func testShowKeepsEveryStepAndItOpens() {
        let out = items(.show, routine)
        XCTAssertEqual(out.count, 3)
        guard case .tools(_, let steps, let open) = out[1] else { return XCTFail() }
        XCTAssertEqual(steps.count, 2); XCTAssertTrue(open)
    }

    func testCollapsedKeepsOnlyTheGroupLine() {
        let out = items(.collapsed, routine)
        XCTAssertEqual(out.count, 3)
        guard case .tools(_, let steps, let open) = out[1] else { return XCTFail() }
        XCTAssertEqual(steps.count, 2, "for the Used N tools count")
        XCTAssertFalse(open, "no step details")
    }

    func testHiddenRemovesRoutineToolsButKeepsTheConversation() {
        let out = items(.hidden, routine)
        XCTAssertEqual(out.compactMap { $0.message?.content }, ["check the VM", "All good."])
        XCTAssertFalse(out.contains { if case .tools = $0 { return true }; return false })
    }

    func testHiddenKeepsPendingApprovalsFailuresAndNotices() {
        var approval = ChatMessage(role: .assistant, content: "", kind: .approval)
        approval.approval = ApprovalInfo(toolName: "run_command", summary: "rm", arguments: #"{"command":"rm -rf x"}"#, toolCallID: "3", status: .pending)
        var notice = ChatMessage(role: .assistant, content: "Stopped after 25 tool steps.")
        notice.kind = .notice
        var error = ChatMessage(role: .assistant, content: "The request failed.")
        error.isError = true
        let msgs = routine + [call("4", "web_fetch"), result("4", "web_fetch", "Error: timed out"), notice, error,
                              call("3", "run_command"), approval]
        let out = items(.hidden, msgs, pending: [approval.id])
        let kept = out.compactMap(\.message)
        XCTAssertTrue(kept.contains { $0.id == approval.id }, "approval card always shows")
        XCTAssertTrue(kept.contains { $0.id == notice.id }, "notice with Continue shows")
        XCTAssertTrue(kept.contains { $0.id == error.id })
        let groups = out.compactMap { if case .tools(_, let s, _) = $0 { return s }; return nil }
        XCTAssertEqual(groups.count, 1, "only the failed step's group")
        XCTAssertEqual(groups.first?.map(\.toolName), ["web_fetch"])
        XCTAssertTrue(groups.first?.allSatisfy(\.failed) ?? false)
    }

    func testDeniedApprovalStillShowsWhenHidden() {
        var approval = ChatMessage(role: .assistant, content: "", kind: .approval)
        approval.approval = ApprovalInfo(toolName: "run_command", summary: "x", arguments: "{}", toolCallID: "5", status: .denied)
        let out = items(.hidden, [call("5", "run_command"), approval])
        guard case .tools(_, let steps, _)? = out.first else { return XCTFail("denied step kept") }
        XCTAssertTrue(steps[0].failed)
    }
}
