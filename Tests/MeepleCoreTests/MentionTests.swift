import XCTest
@testable import MeepleCore

@MainActor
final class MentionTests: XCTestCase {
    var root: URL!
    var app: AppModel!

    override func setUp() async throws {
        root = try makeTempRoot()
        app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in RecordingProvider(pieces: ["ok"]) }
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testActiveQueryAndCompletion() {
        XCTAssertEqual(Mentions.activeQuery(in: "hi @"), "")
        XCTAssertEqual(Mentions.activeQuery(in: "hi @Be"), "Be")
        XCTAssertEqual(Mentions.activeQuery(in: "@Be"), "Be")
        XCTAssertNil(Mentions.activeQuery(in: "mail me at bob@example.com"))
        XCTAssertNil(Mentions.activeQuery(in: "no mention here"))
        let ben = Bot(name: "Ben Smith", job: "")
        XCTAssertEqual(Mentions.suggestions(query: "ben s", among: [ben, Bot(name: "Ann", job: "")]).map(\.name), ["Ben Smith"])
        XCTAssertEqual(Mentions.complete("ask @Be", with: ben), "ask @Ben Smith ")
        XCTAssertEqual(Mentions.complete("no mention", with: ben), "no mention")
    }

    func testMentionLetsAChatBotMessageABotItWasNotAllowedToAndOnlyForThatRequest() async throws {
        let b = try app.createBot(name: "B", job: "Writes.")
        let a = try app.createBot(name: "A", job: "Plans.")
        let args = JSONValue.object(["to": .string("B"), "message": .string("hello")]).jsonString
        let chatA = app.chat(for: a.id)!, chatB = app.chat(for: b.id)!
        chatA.provider = ScriptedProvider(rounds: [[call("message_bot", args, id: "1")]], final: [.text("A done.")])
        chatB.provider = ScriptedProvider(rounds: [], final: [.text("B says hi")])

        // Without a mention the tool isn't even offered.
        XCTAssertFalse(chatA.offeredTools.contains { $0.name == "message_bot" })

        chatA.send(text: "Ask @B to say hi")
        XCTAssertTrue(chatA.offeredTools.contains { $0.name == "message_bot" })
        XCTAssertTrue(chatA.systemPrompt.contains("names other bots with @: B"))
        await chatA.waitForReply()
        XCTAssertTrue(chatA.messages.last { $0.role == .tool }!.content.hasPrefix("Reply from B"))
        XCTAssertEqual(chatB.messages.last?.content, "B says hi")

        // The next message without a mention is back to normal.
        chatA.provider = ScriptedProvider(rounds: [[call("message_bot", args, id: "2")]], final: [.text("Nope.")])
        chatA.send(text: "and again")
        XCTAssertFalse(chatA.offeredTools.contains { $0.name == "message_bot" })
        XCTAssertFalse(chatA.systemPrompt.contains("names other bots with @"))
        await chatA.waitForReply()
    }

    func testMentioningYourselfOrANonBotDoesNothing() async throws {
        let a = try app.createBot(name: "A", job: "")
        _ = try app.createBot(name: "B", job: "")
        let chatA = app.chat(for: a.id)!
        chatA.send(text: "@A @Nobody hello")
        XCTAssertTrue(chatA.currentMentions.isEmpty)
        await chatA.waitForReply()
    }
}
