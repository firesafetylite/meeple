import XCTest
@testable import MeepleCore

/// A fake AI service whose replies wait at a gate the test opens, so tests decide who finishes first.
final class GatedProvider: ChatProvider, @unchecked Sendable {
    let id = "gated"
    private let lock = NSLock()
    private var open: Set<String>
    private var _log: [String] = []
    private var _running = 0
    private var _maxRunning = 0
    private var _requests: [(String, ChatRequest)] = []
    private var attempts: [String: Int] = [:]
    /// (bot name, request, attempt number from 1) -> reply text, or throw to fail that call.
    let reply: @Sendable (String, ChatRequest, Int) throws -> String

    init(openAll: Bool = false, _ reply: @escaping @Sendable (String, ChatRequest, Int) throws -> String) {
        self.reply = reply
        open = openAll ? ["*"] : []
    }

    var log: [String] { lock.withLock { _log } }
    var maxRunning: Int { lock.withLock { _maxRunning } }
    var running: Int { lock.withLock { _running } }
    func starts(_ name: String) -> Int { log.filter { $0 == "start:\(name)" }.count }
    var startCount: Int { log.filter { $0.hasPrefix("start:") }.count }
    func requests(for name: String) -> [ChatRequest] { lock.withLock { _requests.filter { $0.0 == name }.map(\.1) } }
    func openGate(_ name: String) { lock.withLock { _ = open.insert(name) } }
    private func isOpen(_ name: String) -> Bool { lock.withLock { open.contains("*") || open.contains(name) } }

    static func name(of request: ChatRequest) -> String {
        let system = request.messages.first?.content ?? ""
        guard let r = system.range(of: "You are "), let comma = system[r.upperBound...].firstIndex(of: ",") else { return "?" }
        return String(system[r.upperBound..<comma])
    }

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        let name = Self.name(of: request)
        let attempt: Int = lock.withLock {
            _requests.append((name, request)); _log.append("start:\(name)")
            _running += 1; _maxRunning = max(_maxRunning, _running)
            attempts[name, default: 0] += 1
            return attempts[name]!
        }
        return AsyncThrowingStream { c in
            let task = Task {
                defer { self.lock.withLock { self._running -= 1; self._log.append("end:\(name)") } }
                while !self.isOpen(name) {
                    if Task.isCancelled { c.finish(throwing: CancellationError()); return }
                    try? await Task.sleep(for: .milliseconds(5))
                }
                do {
                    let text = try self.reply(name, request, attempt)
                    c.yield(.text(String(text.prefix(4))))
                    c.yield(.text(String(text.dropFirst(4))))
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}

@MainActor
final class ParallelGroupTests: XCTestCase {
    var root: URL!
    var apps: [AppModel] = []
    override func setUp() async throws { root = try makeTempRoot() }
    override func tearDown() async throws { apps = []; try? FileManager.default.removeItem(at: root) }

    func make(_ p: ChatProvider, names: [String] = ["Ann", "Ben", "Cy"], group: String = "Crew", together: Bool = true,
              mode: GroupReplyMode = .relevant) throws -> (AppModel, GroupChat, GroupChatViewModel) {
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        apps.append(app)
        let ids = try names.map { try app.createBot(name: $0, job: "Helps.").id }
        let g = try app.createGroup(name: group, memberIDs: ids, replyMode: mode, thinkTogether: together)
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

    func testTwoRespondersReallyOverlapAndKeepTheirOrder() async throws {
        let p = GatedProvider { name, _, _ in name == "Ann" ? "Start with the budget and a timeline." : "Ask the designers what users hate most." }
        let (app, g, chat) = try make(p)
        chat.send(text: "Ann and Ben, ideas?")
        // Both have started before either is allowed to finish.
        await until("both started") { p.startCount == 2 }
        XCTAssertEqual(p.running, 2)
        XCTAssertEqual(Set(chat.typing), Set(app.bots.filter { ["Ann", "Ben"].contains($0.name) }.map(\.id)))
        p.openGate("Ben")
        await until("Ben done") { self.bots(chat).contains("Ben") }
        XCTAssertEqual(bots(chat), ["Ben"])
        p.openGate("Ann")
        await chat.waitUntilIdle()
        XCTAssertEqual(bots(chat), ["Ann", "Ben"], "chosen order, not finish order")
        XCTAssertEqual(p.maxRunning, 2)
        // Each saw only the chat up to the user's message, and was told the other is answering too.
        let annReq = p.requests(for: "Ann")[0]
        XCTAssertFalse(annReq.messages.map(\.content).joined().contains("Take from Ben"))
        XCTAssertTrue(annReq.messages[0].content.contains("Ben is answering this same message at the same time"))
        XCTAssertTrue(annReq.messages[0].content.contains("The user asked you specifically"))
        // Saved once each, in the same order.
        let saved = app.storage.loadGroupMessages(g.id)
        XCTAssertEqual(saved.map(\.senderName), ["You", "Ann", "Ben"])
        XCTAssertEqual(Set(saved.map(\.id)).count, saved.count)
        XCTAssertTrue(chat.typing.isEmpty)
        XCTAssertTrue(chat.liveMessageIDs.isEmpty)
    }

    func testDuplicateAcrossParallelRepliesIsDropped() async throws {
        let p = GatedProvider { name, _, _ in
            name == "Cy" ? "A fresh angle from Cy about museums." : "Not tokens, think of footsteps: the more you take the more you leave."
        }
        let (app, g, chat) = try make(p)
        chat.send(text: "all of you: tokens?")
        await until("all started") { p.startCount == 3 }
        p.openGate("Ben")
        await until("Ben posted") { self.bots(chat) == ["Ben"] }
        p.openGate("Ann"); p.openGate("Cy")
        await chat.waitUntilIdle()
        XCTAssertEqual(bots(chat), ["Ben", "Cy"], "Ann finished later with the same answer, so it was dropped")
        XCTAssertEqual(app.storage.loadGroupMessages(g.id).filter { $0.senderBotID != nil }.map(\.senderName), ["Ben", "Cy"])
    }

    func testPassInParallelIsDroppedAndAllPassFallsBack() async throws {
        let p = GatedProvider(openAll: true) { name, req, _ in
            let system = req.messages[0].content
            if system.contains("The user asked you specifically") && !system.contains("same time") { return "Fallback from \(name)" }
            return "[PASS]"
        }
        let (_, _, chat) = try make(p)
        chat.send(text: "everyone, anything?")
        await chat.waitUntilIdle()
        XCTAssertEqual(bots(chat), ["Ann"])
        XCTAssertEqual(chat.messages.last?.text, "Fallback from Ann")
        XCTAssertFalse(chat.messages.contains { $0.text.contains("PASS") })
        XCTAssertEqual(p.startCount, 4)
    }

    func testStopCancelsAllThinkingBots() async throws {
        let p = GatedProvider { name, _, _ in "Hi from \(name)" }
        let (app, g, chat) = try make(p)
        chat.send(text: "everyone, hello there?")
        await until("all started") { p.startCount == 3 }
        chat.stop()
        await chat.waitUntilIdle()
        XCTAssertTrue(bots(chat).isEmpty)
        XCTAssertFalse(chat.isRunning)
        XCTAssertTrue(chat.typing.isEmpty)
        XCTAssertTrue(chat.liveMessageIDs.isEmpty)
        await until("streams closed") { p.running == 0 }
        XCTAssertEqual(app.storage.loadGroupMessages(g.id).map(\.senderName), ["You"])
        XCTAssertEqual(p.startCount, 3, "no fallback after a stop")
    }

    func testErrorInOneBotStaysOnItsBubble() async throws {
        let p = GatedProvider(openAll: true) { name, _, _ in
            if name == "Ben" { throw ProviderError.http(status: 401, body: "") }
            return "Hi from \(name)"
        }
        let (_, _, chat) = try make(p)
        chat.send(text: "Ann and Ben, hello?")
        await chat.waitUntilIdle()
        let botLines = chat.messages.filter { $0.senderBotID != nil }
        XCTAssertEqual(botLines.map(\.senderName), ["Ann", "Ben"])
        XCTAssertFalse(botLines[0].isError)
        XCTAssertEqual(botLines[0].text, "Hi from Ann")
        XCTAssertTrue(botLines[1].isError)
        XCTAssertTrue(botLines[1].text.contains("401"))
    }

    func testRateLimitIsRetriedOnce() async throws {
        let p = GatedProvider(openAll: true) { name, _, attempt in
            if name == "Ben" && attempt == 1 { throw ProviderError.http(status: 429, body: "slow down") }
            return "Hi from \(name)"
        }
        let (_, _, chat) = try make(p)
        chat.rateLimitBackoff = .milliseconds(10)
        chat.send(text: "Ann and Ben, hello?")
        await chat.waitUntilIdle()
        XCTAssertEqual(bots(chat), ["Ann", "Ben"])
        XCTAssertFalse(chat.messages.contains { $0.isError })
        XCTAssertEqual(p.starts("Ben"), 2)
    }

    func testAtMostFourThinkAtOnce() async throws {
        let names = ["Ann", "Ben", "Cy", "Dee", "Eve", "Fay"]
        let p = GatedProvider { name, _, _ in ["Ann": "Octopus hearts", "Ben": "Honey never spoils", "Cy": "Bananas are berries", "Dee": "Venus day is long", "Eve": "Sharks predate trees", "Fay": "Wombat cubes"][name]! }
        let (_, _, chat) = try make(p, names: names)
        chat.send(text: "everyone, say something?")
        await until("four started") { p.startCount == 4 }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(p.startCount, 4, "the fifth waits for a free spot")
        for n in names { p.openGate(n) }
        await chat.waitUntilIdle()
        XCTAssertEqual(p.startCount, 6)
        XCTAssertEqual(p.maxRunning, 4)
        XCTAssertEqual(bots(chat), names)
    }

    func testToggleOffAnswersOneAfterAnother() async throws {
        let p = GatedProvider(openAll: true) { name, _, _ in "Hi from \(name)" }
        let (app, g, chat) = try make(p, together: false)
        XCTAssertFalse(app.groups.first!.thinkTogether)
        chat.send(text: "Ann and Ben, hello?")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.log, ["start:Ann", "end:Ann", "start:Ben", "end:Ben"])
        XCTAssertTrue(p.requests(for: "Ben")[0].messages.map(\.content).contains("Ann: Hi from Ann"))
        XCTAssertEqual(p.maxRunning, 1)
        try app.updateGroup(id: g.id, name: "Crew", memberIDs: g.memberIDs, thinkTogether: true)
        XCTAssertTrue(chat.group.thinkTogether)
        XCTAssertTrue(app.storage.loadGroups().first!.thinkTogether)
    }

    func testOldGroupsLoadWithThinkTogetherOn() throws {
        let json = #"{"id":"\#(UUID().uuidString)","name":"Old","memberIDs":[],"createdAt":0,"hasUnread":false}"#
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom(MeepleDateCoding.decode)
        XCTAssertTrue(try d.decode(GroupChat.self, from: Data(json.utf8)).thinkTogether)
    }

    func testBusyBotIsNotStartedTwice() async throws {
        let p = GatedProvider { name, _, _ in "Hi from \(name)" }
        let (app, _, chat1) = try make(p)
        let ids = app.bots.map(\.id)
        let g2 = try app.createGroup(name: "Other", memberIDs: [ids[0], ids[1]])
        let chat2 = app.groupChat(for: g2.id)!
        chat1.send(text: "@Ann hello")
        await until("Ann started in group 1") { p.starts("Ann") == 1 }
        chat2.send(text: "Ann and Ben, hello?")
        await until("Ben started in group 2") { p.starts("Ben") == 1 }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(p.starts("Ann"), 1, "Ann waits until she is free")
        p.openGate("Ann"); p.openGate("Ben")
        await chat1.waitUntilIdle()
        await chat2.waitUntilIdle()
        XCTAssertEqual(p.starts("Ann"), 2)
        let log = p.log
        XCTAssertLessThan(log.firstIndex(of: "end:Ann")!, log.lastIndex(of: "start:Ann")!)
        XCTAssertEqual(bots(chat2), ["Ann", "Ben"])
    }

    func testParallelRunsPersistEveryMessageExactlyOnce() async throws {
        let p = GatedProvider(openAll: true) { name, req, _ in
            "Round \(req.messages.count) idea \(name) \(UUID().uuidString.prefix(6))"
        }
        let (app, g, chat) = try make(p)
        for _ in 0..<3 { chat.send(text: "everyone, another idea?"); await chat.waitUntilIdle() }
        let saved = app.storage.loadGroupMessages(g.id)
        XCTAssertEqual(saved.count, 12)
        XCTAssertEqual(Set(saved.map(\.id)).count, 12)
        XCTAssertEqual(saved.map(\.id), chat.messages.map(\.id))
        XCTAssertEqual(saved.map(\.senderName), Array(repeating: ["You", "Ann", "Ben", "Cy"], count: 3).flatMap { $0 })
    }

    // MARK: The screenshot cases ("crew" with Meeple 1, 2 and 3)

    func testHi1OnlyCallsMeeple1() async throws {
        let p = GatedProvider(openAll: true) { name, _, _ in name == "Meeple 1" ? "Hey!" : "That's @Meeple 1's cue." }
        let (_, _, chat) = try make(p, names: ["Meeple 1", "Meeple 2", "Meeple 3"], group: "crew")
        chat.send(text: "hi 1")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.log.filter { $0.hasPrefix("start:") }, ["start:Meeple 1"])
        XCTAssertEqual(bots(chat), ["Meeple 1"])
    }

    func testAll3OfYouCallsEachBotOnceAndMentionsNeverRoute() async throws {
        let p = GatedProvider(openAll: true) { name, _, _ in
            switch name {
            case "Meeple 1": return "Octopuses have three hearts. @Meeple 2 got one?"
            case "Meeple 2": return "Honey never spoils. @Meeple 3, your turn."
            default: return "Bananas are berries, strawberries aren't."
            }
        }
        let (_, _, chat) = try make(p, names: ["Meeple 1", "Meeple 2", "Meeple 3"], group: "crew")
        chat.send(text: "hey crew all 3 of you discuss smth random")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.startCount, 3, "\(p.log) \(chat.members.map(\.name)) \(chat.group.name) \(chat.messages.map(\.text))")
        for n in ["Meeple 1", "Meeple 2", "Meeple 3"] { XCTAssertEqual(p.starts(n), 1) }
        XCTAssertEqual(bots(chat), ["Meeple 1", "Meeple 2", "Meeple 3"])
        XCTAssertFalse(chat.messages.contains { $0.senderBotID != nil && $0.text.contains("@Meeple") })
        XCTAssertTrue(p.requests(for: "Meeple 3")[0].messages[0].content.contains("at the same time"))
    }

    func testBotReplyMentionsNeverRouteAndChitChatGetsOneReply() async throws {
        let p = GatedProvider(openAll: true) { name, _, _ in name == "Meeple 1" ? "@Meeple 2 your turn" : "Hey there." }
        let (_, _, chat) = try make(p, names: ["Meeple 1", "Meeple 2", "Meeple 3"], group: "crew")
        chat.send(text: "@Meeple 1 go")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.startCount, 1)
        XCTAssertEqual(chat.messages.last?.text, "Meeple 2 your turn")
        for text in ["so guys", "hi"] {
            let before = p.startCount
            chat.send(text: text)
            await chat.waitUntilIdle()
            XCTAssertEqual(p.startCount - before, 1, "\"\(text)\" gets one reply")
        }
        XCTAssertTrue(p.requests(for: "Meeple 1")[0].messages[0].content.contains("Don't @mention other bots"))
    }
}

/// The app-wide "Smart group replies" switch in Settings.
@MainActor
final class SmartGroupRepliesSettingTests: XCTestCase {
    var root: URL!
    override func setUp() async throws { root = try makeTempRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func make(_ p: ChatProvider) throws -> AppModel {
        AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
    }

    func testSettingIsOnByDefaultAndRoundTrips() throws {
        let p = GatedProvider(openAll: true) { _, _, _ in "x" }
        let app = try make(p)
        XCTAssertTrue(app.settings.smartGroupReplies)
        XCTAssertTrue(app.groupSmartReplies)
        try app.setSmartGroupReplies(false)
        XCTAssertFalse(app.groupSmartReplies)
        XCTAssertFalse(try make(p).settings.smartGroupReplies, "saved and loaded again")
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"model":"grok-4"}"#.utf8))
        XCTAssertTrue(old.smartGroupReplies, "settings saved before the switch existed load as on")
    }

    func testOffMakesEveryActiveBotAnswerEveryMessage() async throws {
        let p = GatedProvider(openAll: true) { name, _, _ in "A distinct reply from \(name) about \(name.count * 7) things" }
        let app = try make(p)
        let ids = try ["Meeple 1", "Meeple 2", "Meeple 3", "Meeple 4"].map { try app.createBot(name: $0, job: "Helps.").id }
        try app.setBotPaused(ids[3], true)
        let g = try app.createGroup(name: "crew", memberIDs: ids, replyMode: .relevant)
        let chat = app.groupChat(for: g.id)!
        try app.setSmartGroupReplies(false)
        for text in ["hi 1", "hi", "@Meeple 2 only you"] {
            let before = p.startCount
            chat.send(text: text)
            await chat.waitUntilIdle()
            XCTAssertEqual(p.startCount - before, 3, "\"\(text)\": every active bot answers")
            XCTAssertEqual(Array(chat.messages.suffix(3).map(\.senderName)), ["Meeple 1", "Meeple 2", "Meeple 3"], text)
        }
        XCTAssertEqual(p.starts("Meeple 4"), 0, "a paused bot never answers")
        // Applies immediately when turned back on: smart rules again.
        try app.setSmartGroupReplies(true)
        let before = p.startCount
        chat.send(text: "hi 1")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.startCount - before, 1)
        XCTAssertEqual(chat.messages.last?.senderName, "Meeple 1")
    }

    func testOffStillThinksAtTheSameTime() async throws {
        let p = GatedProvider { name, _, _ in "Reply \(name) " + String(repeating: name, count: 3) }
        let app = try make(p)
        let ids = try ["Ann", "Ben", "Cy"].map { try app.createBot(name: $0, job: "Helps.").id }
        let g = try app.createGroup(name: "Crew", memberIDs: ids)
        let chat = app.groupChat(for: g.id)!
        try app.setSmartGroupReplies(false)
        chat.send(text: "hi")
        let end = Date().addingTimeInterval(5)
        while p.startCount < 3 && Date() < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(p.running, 3)
        for n in ["Ann", "Ben", "Cy"] { p.openGate(n) }
        await chat.waitUntilIdle()
        XCTAssertEqual(chat.messages.filter { $0.senderBotID != nil }.map(\.senderName), ["Ann", "Ben", "Cy"])
    }
}

/// Addressing rules for the screenshot cases.
final class AddressingTests: XCTestCase {
    let m1 = Bot(name: "Meeple 1", job: ""), m2 = Bot(name: "Meeple 2", job: ""), m3 = Bot(name: "Meeple 3", job: "")
    var all: [Bot] { [m1, m2, m3] }
    func names(_ text: String) -> [String] { GroupTurns.addressed(in: text, among: all).map(\.name) }

    func testShortFormsAddressOneBot() {
        XCTAssertEqual(names("hi 1"), ["Meeple 1"])
        XCTAssertEqual(names("1"), ["Meeple 1"])
        XCTAssertEqual(names("hey 2"), ["Meeple 2"])
        XCTAssertEqual(names("yo meeple 3"), ["Meeple 3"])
        XCTAssertEqual(names("m1 thoughts?"), ["Meeple 1"])
        XCTAssertEqual(names("what does bot 2 think"), ["Meeple 2"])
        XCTAssertEqual(names("meeple1 hi"), ["Meeple 1"])
        XCTAssertEqual(names("hey 1 and 3, thoughts?"), ["Meeple 1", "Meeple 3"])
    }

    func testNumbersInsideASentenceDontAddress() {
        XCTAssertTrue(names("what's 2+2").isEmpty)
        XCTAssertTrue(names("I have 3 cats").isEmpty)
        XCTAssertTrue(names("hi").isEmpty)
    }

    func testWholeGroupPhrases() {
        for t in ["hey crew all 3 of you discuss smth random", "everyone?", "all of you", "you three, go", "each of you",
                  "both of you", "what do you guys think", "ok crew what should we build today"] {
            XCTAssertTrue(GroupTurns.asksEveryone(t, groupName: "crew"), t)
        }
        for t in ["so guys", "hi", "hi crew", "I have 3 cats", "thank you 2"] {
            XCTAssertFalse(GroupTurns.asksEveryone(t, groupName: "crew"), t)
        }
        let p = GroupTurns.planForUser(text: "hey crew all 3 of you discuss smth random", replyToBotID: nil, members: all,
                                       history: [], mode: .relevant, groupName: "crew")
        XCTAssertEqual(p.queue, all.map(\.id))
        let one = GroupTurns.planForUser(text: "hi 1", replyToBotID: nil, members: all, history: [], mode: .relevant, groupName: "crew")
        XCTAssertEqual(one.queue, [m1.id])
    }
}
