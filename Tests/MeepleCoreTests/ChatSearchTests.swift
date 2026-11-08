import XCTest
@testable import MeepleCore

@MainActor
final class ChatSearchTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    func testCaseInsensitiveGroupedAndNewestFirst() {
        let a = Bot(name: "Alpha", job: "")
        let b = Bot(name: "Beta", job: "")
        let g = GroupChat(name: "Crew", memberIDs: [a.id, b.id])
        let sections = ChatSearch.search("pizza", bots: [
            .init(bot: a, messages: [
                ChatMessage(role: .user, content: "Order a PIZZA", date: at(1)),
                ChatMessage(role: .assistant, content: "Pizza ordered", date: at(5)),
                ChatMessage(role: .assistant, content: "unrelated", date: at(9)),
            ]),
            .init(bot: b, messages: [ChatMessage(role: .assistant, content: "no match", date: at(20))]),
        ], groups: [
            .init(group: g, messages: [GroupMessage(senderBotID: b.id, senderName: "Beta", text: "pizza time", date: at(10))]),
        ])
        XCTAssertEqual(sections.map(\.title), ["Crew", "Alpha"])
        XCTAssertTrue(sections[0].isGroup)
        XCTAssertEqual(sections[0].hits.first?.speaker, "Beta")
        XCTAssertEqual(sections[1].hits.map(\.snippet), ["Pizza ordered", "Order a PIZZA"])
        XCTAssertEqual(sections[1].hits.map(\.speaker), ["Alpha", "You"])
        XCTAssertEqual(sections[1].target, .bot(a.id))
    }

    func testSkipsToolResultsApprovalCardsAndSystem() {
        let a = Bot(name: "Alpha", job: "")
        let info = ApprovalInfo(toolName: "run_command", summary: "secret thing", arguments: "{}", toolCallID: "1")
        let sections = ChatSearch.search("secret", bots: [.init(bot: a, messages: [
            ChatMessage(role: .tool, content: "secret output", toolCallID: "1", toolName: "run_command"),
            ChatMessage(role: .assistant, content: "Run secret thing?", kind: .approval, approval: info),
            ChatMessage(role: .system, content: "secret prompt"),
        ])], groups: [])
        XCTAssertTrue(sections.isEmpty)
    }

    func testBotNamesMatch() {
        let a = Bot(name: "Research Helper", job: "Finds papers")
        let sections = ChatSearch.search("helper", bots: [.init(bot: a, messages: [])], groups: [])
        XCTAssertEqual(sections.count, 1)
        XCTAssertNil(sections[0].hits[0].messageID)
        // The snippet used to append the bot's job; job text no longer exists.
        XCTAssertEqual(sections[0].hits[0].snippet, "Research Helper")
    }

    func testCapKeepsNewest() {
        let a = Bot(name: "A", job: "")
        let msgs = (0..<300).map { ChatMessage(role: .assistant, content: "hit \($0)", date: at(Double($0))) }
        let sections = ChatSearch.search("hit", bots: [.init(bot: a, messages: msgs)], groups: [])
        XCTAssertEqual(sections[0].hits.count, ChatSearch.defaultLimit)
        XCTAssertEqual(sections[0].hits.first?.snippet, "hit 299")
        XCTAssertEqual(sections[0].hits.last?.snippet, "hit 100")
    }

    func testEmptyQueryAndSnippet() {
        XCTAssertTrue(ChatSearch.search("   ", bots: [.init(bot: Bot(name: "A", job: ""), messages: [])], groups: []).isEmpty)
        let long = String(repeating: "a", count: 100) + " needle\nhere " + String(repeating: "b", count: 100)
        let s = ChatSearch.snippet(long, "NEEDLE", radius: 10)!
        XCTAssertEqual(s, "…aaaaaaaaa needle here bbbb…")
        XCTAssertNil(ChatSearch.snippet("abc", "x"))
    }

    func testAppModelSearchesSavedChatsAndOpensResult() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try MeepleStorage(root: root)
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in RecordingProvider(pieces: ["ok"]) }
        let a = try app.createBot(name: "Alpha", job: "")
        let b = try app.createBot(name: "Beta", job: "")
        try storage.saveMessages([ChatMessage(role: .assistant, content: "the Quarterly report")], botID: a.id)
        let g = try app.createGroup(name: "Crew", memberIDs: [a.id, b.id])
        try storage.appendGroupMessage(GroupMessage(senderBotID: nil, senderName: "You", text: "quarterly plans"), groupID: g.id)

        let sections = app.search("QUARTERLY")
        XCTAssertEqual(Set(sections.map(\.title)), ["Alpha", "Crew"])
        app.open(.bot(a.id))
        XCTAssertEqual(app.selectedBotID, a.id)
        XCTAssertNil(app.selectedGroupID)
        app.open(.group(g.id))
        XCTAssertEqual(app.selectedGroupID, g.id)
    }
}
