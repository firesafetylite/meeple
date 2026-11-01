import XCTest
@testable import MeepleCore

@MainActor
final class ModelPerBotTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    var apps: [AppModel] = []

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func makeApp(_ provider: ChatProvider) -> AppModel {
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in provider }
        apps.append(app)
        return app
    }

    func testFallbackToAppModel() {
        XCTAssertEqual(Bot(name: "A", job: "").effectiveModel(appModel: "app-1"), "app-1")
        XCTAssertEqual(Bot(name: "A", job: "", model: "  ").effectiveModel(appModel: "app-1"), "app-1")
        XCTAssertNil(Bot(name: "A", job: "", model: "").model)
        XCTAssertEqual(Bot(name: "A", job: "", model: " own-2 ").effectiveModel(appModel: "app-1"), "own-2")
    }

    func testOldBotsDecodeWithoutAModel() throws {
        let json = #"{"id":"\#(UUID().uuidString)","name":"Old","job":"x","createdAt":0}"#
        let bot = try JSONDecoder().decode(Bot.self, from: Data(json.utf8))
        XCTAssertNil(bot.model)
        let blank = #"{"id":"\#(UUID().uuidString)","name":"Old","createdAt":0,"model":""}"#
        XCTAssertNil(try JSONDecoder().decode(Bot.self, from: Data(blank.utf8)).model)
    }

    func testRequestsUseTheBotsModelAndClearingFallsBack() async throws {
        let p = RecordingProvider(pieces: ["ok"])
        let app = makeApp(p)
        try app.updateSettings(model: "app-model", baseURL: "")
        let a = try app.createBot(name: "A", job: "")
        let chat = app.chat(for: a.id)!
        chat.send(text: "one"); await chat.waitForReply()
        XCTAssertEqual(p.requests.last?.model, "app-model")

        try app.updateBot(id: a.id, name: "A", job: "", colorHex: a.colorHex, icon: a.icon, model: "bot-model")
        XCTAssertEqual(app.bot(a.id)?.model, "bot-model")
        chat.send(text: "two"); await chat.waitForReply()
        XCTAssertEqual(p.requests.last?.model, "bot-model")

        // Changing the app model doesn't override a bot's own model.
        try app.updateSettings(model: "app-model-2", baseURL: "")
        chat.send(text: "three"); await chat.waitForReply()
        XCTAssertEqual(p.requests.last?.model, "bot-model")

        // "Use app default" clears it.
        try app.updateBot(id: a.id, name: "A", job: "", colorHex: a.colorHex, icon: a.icon, model: "")
        XCTAssertNil(app.bot(a.id)?.model)
        chat.send(text: "four"); await chat.waitForReply()
        XCTAssertEqual(p.requests.last?.model, "app-model-2")
    }

    func testBotModelIsSavedAndUsedOnRelaunch() throws {
        let app1 = makeApp(RecordingProvider())
        let a = try app1.createBot(name: "A", job: "")
        try app1.updateBot(id: a.id, name: "A", job: "", colorHex: a.colorHex, icon: a.icon, model: "grok-own")
        let app2 = makeApp(RecordingProvider())
        XCTAssertEqual(app2.chat(for: a.id)?.model, "grok-own")
    }

    func testGroupChatUsesEachBotsModelAndSkipsPausedBots() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let app = makeApp(p)
        try app.updateSettings(model: "app-model", baseURL: "")
        let a = try app.createBot(name: "Ann", job: "")
        let b = try app.createBot(name: "Ben", job: "")
        let c = try app.createBot(name: "Cy", job: "")
        try app.updateBot(id: b.id, name: "Ben", job: "", colorHex: b.colorHex, icon: b.icon, model: "ben-model")
        try app.setBotPaused(c.id, true)
        let g = try app.createGroup(name: "Crew", memberIDs: [a.id, b.id, c.id], replyMode: .everyone)
        let chat = app.groupChat(for: g.id)!
        chat.send(text: "what should we build next?")
        await chat.waitUntilIdle()
        XCTAssertEqual(chat.messages.map(\.senderName), ["You", "Ann", "Ben"], "a paused bot sits it out")
        // Each bot plans and then replies with its own model.
        XCTAssertEqual(p.requests.filter { $0.maxTokens != nil }.map(\.model).sorted(), ["app-model", "ben-model"])
        XCTAssertEqual(p.requests.filter { $0.maxTokens == nil }.map(\.model), ["app-model", "ben-model"])
    }
}
