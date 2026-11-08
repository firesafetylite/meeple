import XCTest
@testable import MeepleCore

/// The pure turn-taking rules.
final class GroupTurnRuleTests: XCTestCase {
    let ann = Bot(name: "Ann", job: "Plans trips and schedules.")
    let ben = Bot(name: "Ben", job: "Writes poems and stories.")
    let cy = Bot(name: "Cy", job: "Checks code for bugs.")
    var all: [Bot] { [ann, ben, cy] }

    func plan(_ text: String, history: [GroupMessage] = [], members: [Bot]? = nil, replyTo: UUID? = nil,
              mode: GroupReplyMode = .relevant) -> GroupTurnPlan {
        GroupTurns.planForUser(text: text, replyToBotID: replyTo, members: members ?? all, history: history, mode: mode)
    }
    func line(_ bot: Bot?, _ text: String) -> GroupMessage {
        GroupMessage(senderBotID: bot?.id, senderName: bot?.name ?? "You", text: text)
    }

    func testNamedBotOnly() {
        XCTAssertEqual(plan("Ben, can you take this one").queue, [ben.id])
        XCTAssertEqual(plan("what do you think cy?").queue, [cy.id])
        XCTAssertEqual(plan("Ann and Cy, thoughts?").queue, [ann.id, cy.id])
        XCTAssertEqual(plan("Ben, can you take this one").mustAnswer, [ben.id])
    }

    func testPlainNameMustBeAWholeWord() {
        XCTAssertTrue(GroupTurns.addressed(in: "Annabel says hi", among: all).isEmpty)
        let m1 = Bot(name: "Meeple 1", job: ""), m10 = Bot(name: "Meeple 10", job: "")
        XCTAssertEqual(GroupTurns.addressed(in: "meeple 10 go", among: [m1, m10]).map(\.name), ["Meeple 10"])
    }

    func testAtMention() {
        let p = plan("@Cy look at this")
        XCTAssertEqual(p.queue, [cy.id])
        XCTAssertEqual(p.cap, GroupTurns.defaultCap)
    }

    func testUnaddressedGetsOneResponder() {
        let p = plan("good morning")
        XCTAssertEqual(p.queue.count, 1)
        XCTAssertEqual(p.queue, [ann.id])       // nobody has spoken: first in turn
        XCTAssertEqual(p.fallback, ann.id)
    }

    /// Picking a responder used to match the message against each bot's job words. The job field is gone,
    /// so nothing can be scored: the first bot in turn answers, whatever the message says.
    func testUnaddressedFallsBackToTurnOrderWithoutJobs() {
        XCTAssertEqual(plan("I need a poem about autumn").queue, [ann.id])
        XCTAssertEqual(plan("found some bugs in my code").queue, [ann.id])
    }

    func testUnaddressedRotatesAfterLastSpeakerWhenNothingElseFits() {
        let history = [line(nil, "hi"), line(ann, "Hello there."), line(nil, "ok"), line(ben, "Sure thing.")]
        // Ben spoke last since the user's previous message: he carries on.
        XCTAssertEqual(plan("cool", history: history).queue, [ben.id])
        // With a user message last, the next bot after the last speaker takes it.
        XCTAssertEqual(plan("cool", history: history + [line(nil, "hmm")]).queue, [cy.id])
    }

    func testReplyingToABotPicksThatBot() {
        XCTAssertEqual(plan("why?", replyTo: cy.id).queue, [cy.id])
    }

    func testEveryoneAsksAll() {
        for text in ["what does everyone think", "each of you give me a name", "all of you, ideas?", "round table: lunch?"] {
            let p = plan(text)
            XCTAssertEqual(p.queue, [ann.id, ben.id, cy.id], text)
            XCTAssertEqual(p.cap, 3, text)
            XCTAssertTrue(p.mustAnswer.isEmpty)
            XCTAssertNotNil(p.fallback)
        }
        XCTAssertFalse(GroupTurns.asksEveryone("I tall you"))
    }

    func testEveryBotModeKeepsTheOldBehavior() {
        let p = plan("hello", mode: .everyone)
        XCTAssertEqual(p.queue, [ann.id, ben.id, cy.id])
        XCTAssertFalse(p.smart)
        XCTAssertEqual(plan("@Ben hi", mode: .everyone).queue, [ben.id])
    }

    func testPausedBotIsExcluded() {
        var pausedCy = cy; pausedCy.paused = true
        let members = [ann, ben, pausedCy]
        XCTAssertEqual(plan("Cy, help", members: members).queue, [])
        XCTAssertEqual(plan("everyone?", members: members).queue, [ann.id, ben.id])
        XCTAssertEqual(plan("found bugs in my code", members: members).queue.count, 1)
        XCTAssertNotEqual(plan("found bugs in my code", members: members).queue, [cy.id])
        XCTAssertEqual(plan("hello", members: members, mode: .everyone).queue, [ann.id, ben.id])
    }

    /// The screenshot: after "I'm bored" all three offered something; Meeple 3 posed a riddle; the user guessed.
    func testRiddleGuessGoesToTheBotThatAskedIt() {
        let m1 = Bot(name: "Meeple 1", job: ""), m2 = Bot(name: "Meeple 2", job: ""), m3 = Bot(name: "Meeple 3", job: "")
        let history = [
            line(nil, "im bored"),
            line(m1, "Boredom's easy to fix from this side. Want another round of verse, a tiny coding puzzle, a riddle, or just to vent about the day?"),
            line(m2, "If choosing is the boring part, I can just start. Say \"riddle\" or \"puzzle\" and I'll throw one at you."),
            line(m3, "I'll just start so you don't have to pick. Riddle: the more you take, the more you leave behind. What is it?"),
        ]
        let p = GroupTurns.planForUser(text: "tokens?", replyToBotID: nil, members: [m1, m2, m3], history: history, mode: .relevant)
        XCTAssertEqual(p.queue, [m3.id])
        XCTAssertEqual(p.mustAnswer, [m3.id])
    }

    func testPassParsing() {
        XCTAssertNil(GroupTurns.parseReply("[PASS]"))
        XCTAssertNil(GroupTurns.parseReply("  [pass]\n"))
        XCTAssertNil(GroupTurns.parseReply("PASS"))
        XCTAssertNil(GroupTurns.parseReply("PASS."))
        XCTAssertEqual(GroupTurns.parseReply("[PASS] Actually, one thing: try footsteps."), "Actually, one thing: try footsteps.")
        XCTAssertEqual(GroupTurns.parseReply("Good point. [PASS]"), "Good point.")
        XCTAssertEqual(GroupTurns.parseReply("I'll pass on that one, but here's a tip."), "I'll pass on that one, but here's a tip.")
        XCTAssertTrue(GroupTurns.mightBePass("[PA"))
        XCTAssertTrue(GroupTurns.mightBePass("PAS"))
        XCTAssertFalse(GroupTurns.mightBePass("Pasta is great"))
    }

    func testDuplicateDetection() {
        let a = "Not tokens, think of footsteps: the more you take, the more you leave behind."
        let b = "Not tokens! Think of footsteps. The more you take, the more you leave behind!"
        XCTAssertTrue(GroupTurns.isDuplicate(b, of: [a]))
        XCTAssertFalse(GroupTurns.isDuplicate("Want a harder one? I've got a logic puzzle ready.", of: [a]))
        XCTAssertFalse(GroupTurns.isDuplicate(a, of: []))
    }

    func testOldGroupsLoadAsRelevantMode() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","name":"Crew","memberIDs":[],"createdAt":0}"#
        let g = try JSONDecoder().decode(GroupChat.self, from: Data(json.utf8))
        XCTAssertEqual(g.replyMode, .relevant)
    }
}

/// The turn-taking rules running in a real group chat.
@MainActor
final class SmartGroupChatTests: XCTestCase {
    var root: URL!
    var apps: [AppModel] = []
    override func setUp() async throws { root = try makeTempRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func trio(_ p: GroupScriptProvider, mode: GroupReplyMode = .relevant, style: GroupReplyStyle = .allAtOnce) throws -> (AppModel, GroupChat, GroupChatViewModel) {
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        apps.append(app)
        let a = try app.createBot(name: "Ann", job: "Plans.")
        let b = try app.createBot(name: "Ben", job: "Writes.")
        let c = try app.createBot(name: "Cy", job: "Checks.")
        let g = try app.createGroup(name: "Crew", memberIDs: [a.id, b.id, c.id], replyMode: mode, replyStyle: style)
        return (app, g, app.groupChat(for: g.id)!)
    }
    func botNames(_ chat: GroupChatViewModel) -> [String] { chat.messages.filter { $0.senderBotID != nil }.map(\.senderName) }

    func testUnaddressedMessageGetsOneReply() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let (_, _, chat) = try trio(p)
        chat.send(text: "hello")
        await chat.waitUntilIdle()
        XCTAssertEqual(botNames(chat), ["Ann"])
        XCTAssertEqual(p.requests.count, 1, "only one bot is asked")
        XCTAssertTrue(chat.typing.isEmpty)
    }

    func testNamedBotOnlyAnswers() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let (_, _, chat) = try trio(p)
        chat.send(text: "Cy, what do you think?")
        await chat.waitUntilIdle()
        XCTAssertEqual(botNames(chat), ["Cy"])
        XCTAssertTrue(p.requests[0].messages[0].content.contains("The latest message is for you"))
    }

    func testEveryoneAsksAllAndPassersPostNothing() async throws {
        let p = GroupScriptProvider { name, _ in name == "Ben" ? "[PASS]" : "Idea from \(name): \(name == "Ann" ? "picnic" : "museum")" }
        let (app, g, chat) = try trio(p)
        chat.send(text: "everyone, weekend ideas?")
        await chat.waitUntilIdle()
        XCTAssertEqual(botNames(chat), ["Ann", "Cy"])
        XCTAssertEqual(p.requests.count, 3)
        XCTAssertTrue(p.requests[1].messages[0].content.contains(GroupTurns.passMarker))
        XCTAssertEqual(app.storage.loadGroupMessages(g.id).filter { $0.senderBotID != nil }.count, 2)
        XCTAssertTrue(chat.typing.isEmpty)
    }

    func testPassWithTextIsPostedWithoutTheMarker() async throws {
        let p = GroupScriptProvider { _, _ in "[PASS] Try footsteps." }
        let (_, _, chat) = try trio(p)
        chat.send(text: "@Ben hint?")
        await chat.waitUntilIdle()
        XCTAssertEqual(chat.messages.last?.text, "Try footsteps.")
    }

    func testFallbackWhenEveryonePasses() async throws {
        // Everyone passes on the first ask; the fallback ask (told to answer) gets a reply.
        let p = GroupScriptProvider { name, req in
            let system = req.messages[0].content
            return system.contains("The latest message is for you") && !system.contains("Before you reply") && name == "Ann"
                ? (req.messages.count > 0 ? "Fallback from Ann" : "") : "[PASS]"
        }
        let (_, _, chat) = try trio(p)
        // Asked everyone: nobody is told they must answer, all three pass, then Ann (first in turn) answers anyway.
        chat.send(text: "everyone: anything?")
        await chat.waitUntilIdle()
        XCTAssertEqual(botNames(chat), ["Ann"])
        XCTAssertEqual(chat.messages.last?.text, "Fallback from Ann")
        XCTAssertEqual(p.requests.count, 4)
    }

    func testNamedBotThatPassesIsAskedAgain() async throws {
        let counter = Counter()
        let p = GroupScriptProvider { _, _ in counter.next() == 1 ? "[PASS]" : "Fine, here's my answer." }
        let (_, _, chat) = try trio(p)
        chat.send(text: "Ben?")
        await chat.waitUntilIdle()
        XCTAssertEqual(botNames(chat), ["Ben"])
        XCTAssertEqual(p.requests.count, 2)
    }

    func testPingPongStopsAtOneTurnPerBot() async throws {
        let p = GroupScriptProvider { name, _ in name == "Ann" ? "@Ben ping" : (name == "Ben" ? "@Ann pong" : "[PASS]") }
        let (_, _, chat) = try trio(p)
        chat.send(text: "@Ann go")
        await chat.waitUntilIdle()
        // Ben answers Ann's ping once; Ann answers Ben's once, but her repeat is dropped. Then it stops.
        XCTAssertEqual(botNames(chat), ["Ann", "Ben"])
        XCTAssertEqual(p.requests.count, 3)
        XCTAssertEqual(chat.messages.last?.text, "@Ann pong", "the @ stays so it shows as a mention")
    }

    func testDuplicateReplyIsDropped() async throws {
        let p = GroupScriptProvider { name, _ in
            name == "Cy" ? "A fresh angle from Cy about museums." : "Not tokens, think of footsteps: the more you take the more you leave."
        }
        let (app, g, chat) = try trio(p, style: .thinkThenTalk)
        chat.send(text: "all of you: tokens?")
        await chat.waitUntilIdle()
        XCTAssertEqual(botNames(chat), ["Ann", "Cy"])
        XCTAssertEqual(app.storage.loadGroupMessages(g.id).filter { $0.senderBotID != nil }.map(\.senderName), ["Ann", "Cy"])
    }

    func testPausedBotNeverReplies() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let (app, _, chat) = try trio(p)
        let ben = app.bots.first { $0.name == "Ben" }!
        try app.setBotPaused(ben.id, true)
        chat.send(text: "@Ben hello")
        await chat.waitUntilIdle()
        XCTAssertTrue(botNames(chat).isEmpty)
        chat.send(text: "everyone hello")
        await chat.waitUntilIdle()
        XCTAssertFalse(botNames(chat).contains("Ben"))
        XCTAssertEqual(botNames(chat), ["Ann", "Cy"])
    }

    func testRiddleScreenshotOnlyTheAskerAnswers() async throws {
        let p = GroupScriptProvider { name, req in
            let last = req.messages.last?.content ?? ""
            if last.contains("bored") { return name == "Cy" ? "Riddle: the more you take, the more you leave behind. What is it?" : "[PASS]" }
            return "Not tokens. Think footsteps."
        }
        let (_, _, chat) = try trio(p, mode: .relevant)
        chat.send(text: "everyone, I'm bored")
        await chat.waitUntilIdle()
        XCTAssertEqual(botNames(chat), ["Cy"])
        let before = p.requests.count
        chat.send(text: "tokens?")
        await chat.waitUntilIdle()
        XCTAssertEqual(botNames(chat), ["Cy", "Cy"])
        XCTAssertEqual(p.requests.count - before, 1)
    }

    func testModeCanBeChanged() throws {
        let (app, g, chat) = try trio(GroupScriptProvider { _, _ in "x" })
        try app.updateGroup(id: g.id, name: "Crew", memberIDs: g.memberIDs, replyMode: .everyone)
        XCTAssertEqual(chat.group.replyMode, .everyone)
        XCTAssertEqual(app.storage.loadGroups().first?.replyMode, .everyone)
        try app.updateGroup(id: g.id, name: "Crew 2", memberIDs: g.memberIDs)
        XCTAssertEqual(app.groups.first?.replyMode, .everyone, "leaving it out keeps the mode")
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}
