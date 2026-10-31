import XCTest
@testable import MeepleCore

/// Replies come from a closure that sees the bot's name (from its system prompt) and the request.
final class GroupScriptProvider: ChatProvider, @unchecked Sendable {
    let id = "group-script"
    private let lock = NSLock()
    private var _requests: [ChatRequest] = []
    var requests: [ChatRequest] { lock.withLock { _requests } }
    let reply: @Sendable (String, ChatRequest) -> String
    init(_ reply: @escaping @Sendable (String, ChatRequest) -> String) { self.reply = reply }

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        lock.withLock { _requests.append(request) }
        let system = request.messages.first?.content ?? ""
        let name = ["Ann", "Ben", "Cy"].first { system.contains("You are \($0),") } ?? "?"
        let text = reply(name, request)
        return AsyncThrowingStream { c in
            c.yield(.text(String(text.prefix(3))))
            c.yield(.text(String(text.dropFirst(3))))
            c.finish()
        }
    }
}

@MainActor
final class GroupChatTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    var apps: [AppModel] = []   // the chat only holds its app weakly
    func makeApp(_ provider: GroupScriptProvider) -> AppModel {
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in provider }
        apps.append(app)
        return app
    }

    func trio(_ app: AppModel, mode: GroupReplyMode = .relevant) throws -> (GroupChat, GroupChatViewModel) {
        let a = try app.createBot(name: "Ann", job: "Plans.")
        let b = try app.createBot(name: "Ben", job: "Writes.")
        let c = try app.createBot(name: "Cy", job: "Checks.")
        let g = try app.createGroup(name: "Crew", memberIDs: [a.id, b.id, c.id], replyMode: mode)
        return (g, app.groupChat(for: g.id)!)
    }

    func testEveryBotAnswersTheUserInOrderAndSeesTheOthers() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let app = makeApp(p)
        let (_, chat) = try trio(app, mode: .everyone)
        chat.send(text: "hello all")
        await chat.waitUntilIdle()
        XCTAssertEqual(chat.messages.map(\.senderName), ["You", "Ann", "Ben", "Cy"])
        XCTAssertEqual(chat.messages.map(\.text), ["hello all", "Hi from Ann", "Hi from Ben", "Hi from Cy"])
        // Cy's request carried Ann's and Ben's lines, labelled by speaker.
        let last = p.requests.last!.messages.map(\.content).joined(separator: "\n")
        XCTAssertTrue(last.contains("Ann: Hi from Ann"))
        XCTAssertTrue(last.contains("Ben: Hi from Ben"))
        XCTAssertTrue(last.contains("You: hello all"))
        XCTAssertFalse(chat.isRunning)
    }

    func testOwnEarlierMessagesAreSentBackAsAssistantTurns() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let (_, chat) = try trio(makeApp(p))
        chat.send(text: "one"); await chat.waitUntilIdle()
        chat.send(text: "two"); await chat.waitUntilIdle()
        let annSecond = p.requests.last { ($0.messages.first?.content ?? "").contains("You are Ann,") }!
        XCTAssertTrue(annSecond.messages.contains { $0.role == .assistant && $0.content == "Hi from Ann" })
        XCTAssertFalse(annSecond.messages.contains { $0.role == .user && $0.content == "Ann: Hi from Ann" })
    }

    func testMentioningOneBotInYourMessageOnlyWakesThatBot() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let (_, chat) = try trio(makeApp(p))
        chat.send(text: "@Ben can you check this?")
        await chat.waitUntilIdle()
        XCTAssertEqual(chat.messages.map(\.senderName), ["You", "Ben"])
    }

    func testBotsReplyToEachOtherWhenOneNamesAnother() async throws {
        let p = GroupScriptProvider { name, req in
            let transcript = req.messages.dropFirst().map(\.content).joined(separator: "\n")
            switch name {
            case "Ann": return transcript.contains("Cy:") ? "PASS" : "Over to you @Cy, what do you think?"
            case "Cy": return "Thanks @Ann, I agree."
            default: return "PASS"
            }
        }
        let (_, chat) = try trio(makeApp(p))
        chat.send(text: "@Ann start")
        await chat.waitUntilIdle()
        XCTAssertEqual(chat.messages.map(\.senderName), ["You", "Ann", "Cy"])
        XCTAssertEqual(chat.messages[1].text, "Over to you @Cy, what do you think?")
        XCTAssertEqual(chat.messages[2].text, "Thanks @Ann, I agree.")
    }

    func testPassIsNeverShownOrSaved() async throws {
        let p = GroupScriptProvider { name, _ in name == "Ben" ? "PASS" : "Hi from \(name)" }
        let app = makeApp(p)
        let (g, chat) = try trio(app, mode: .everyone)
        chat.send(text: "hey")
        await chat.waitUntilIdle()
        XCTAssertEqual(chat.messages.map(\.senderName), ["You", "Ann", "Cy"])
        XCTAssertEqual(storage.loadGroupMessages(g.id).map(\.senderName), ["You", "Ann", "Cy"])
    }

    func testTwoBotsPingingEachOtherStopAtTheTurnLimit() async throws {
        let p = GroupScriptProvider { name, _ in name == "Ann" ? "@Ben ping" : (name == "Ben" ? "@Ann pong" : "PASS") }
        let (_, chat) = try trio(makeApp(p), mode: .everyone)
        chat.maxBotTurns = 5
        chat.send(text: "@Ann go")
        await chat.waitUntilIdle()
        XCTAssertEqual(chat.messages.filter { $0.senderBotID != nil }.count, 5)
        XCTAssertTrue(chat.messages.last!.isError)
        XCTAssertTrue(chat.messages.last!.text.contains("paused"))
    }

    func testMessagesSurviveARestart() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let app = makeApp(p)
        let (g, chat) = try trio(app)
        chat.send(text: "remember me"); await chat.waitUntilIdle()
        let again = makeApp(p)
        XCTAssertEqual(again.groups.map(\.name), ["Crew"])
        XCTAssertEqual(again.groupChat(for: g.id)!.messages.map(\.text), chat.messages.map(\.text))
    }

    func testPauseAllAndBudgetStopTheGroup() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let app = makeApp(p)
        let (_, chat) = try trio(app)
        app.pauseAll()
        chat.send(text: "anyone?"); await chat.waitUntilIdle()
        XCTAssertEqual(p.requests.count, 0)
        XCTAssertTrue(chat.messages.last!.isError)
    }

    func testGroupNeedsAtLeastTwoBotsAndANameAndDeletingABotUpdatesIt() throws {
        let app = makeApp(GroupScriptProvider { _, _ in "x" })
        let a = try app.createBot(name: "Ann", job: "")
        let b = try app.createBot(name: "Ben", job: "")
        let c = try app.createBot(name: "Cy", job: "")
        XCTAssertThrowsError(try app.createGroup(name: "Solo", memberIDs: [a.id]))
        XCTAssertThrowsError(try app.createGroup(name: " ", memberIDs: [a.id, b.id]))
        let g = try app.createGroup(name: "Trio", memberIDs: [a.id, b.id, c.id])
        try app.deleteBot(id: c.id)
        XCTAssertEqual(app.groups.first?.memberIDs, [a.id, b.id])
        try app.deleteBot(id: b.id)
        XCTAssertTrue(app.groups.isEmpty)           // down to one bot, so the group goes
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.groupMessagesFile(g.id).path))
    }

    func testMentionMatchingIsExactOnTheName() {
        let ann = Bot(name: "Ann", job: ""), annabel = Bot(name: "Annabel", job: "")
        let hits = GroupChatViewModel.mentioned(in: "hi @Annabel and @ann.", among: [ann, annabel], excluding: nil)
        XCTAssertEqual(hits.map(\.name), ["Annabel", "Ann"])
        XCTAssertEqual(GroupChatViewModel.mentioned(in: "@Annabel", among: [ann, annabel], excluding: nil).map(\.name), ["Annabel"])
    }

    func testDeletingAGroupRemovesOnlyItsMessages() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let app = makeApp(p)
        let (g, chat) = try trio(app)
        chat.send(text: "hi"); await chat.waitUntilIdle()
        app.deleteGroup(id: g.id)
        XCTAssertTrue(storage.loadGroupMessages(g.id).isEmpty)
        XCTAssertEqual(app.bots.count, 3)
    }
}
