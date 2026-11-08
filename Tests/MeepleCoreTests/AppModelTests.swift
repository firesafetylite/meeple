import XCTest
@testable import MeepleCore

@MainActor
final class AppModelTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    var provider: RecordingProvider!

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        provider = RecordingProvider()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func makeModel(secrets: SecretStore = InMemorySecretStore()) -> AppModel {
        let p = provider!
        return AppModel(storage: storage, secrets: secrets) { _, _ in p }
    }

    func testCreateBotTrimsSavesAndSelects() throws {
        let model = makeModel()
        let bot = try model.createBot(name: "  Planner ", job: " Plans my week. ", colorHex: "#EB5757", icon: "calendar")
        XCTAssertEqual(bot.name, "Planner")
        XCTAssertEqual(bot.job, "Plans my week.")
        XCTAssertEqual(model.selectedBotID, bot.id)
        XCTAssertEqual(storage.loadBots(), [bot])
        XCTAssertEqual(storage.loadSettings().selectedBotID, bot.id)
    }

    func testCreateValidation() {
        let model = makeModel()
        XCTAssertThrowsError(try model.createBot(name: "   ", job: "x")) { XCTAssertEqual($0 as? BotError, .emptyName) }
        XCTAssertThrowsError(try model.createBot(name: String(repeating: "a", count: 41), job: "")) { XCTAssertEqual($0 as? BotError, .nameTooLong) }
        XCTAssertThrowsError(try model.createBot(name: "a", job: String(repeating: "j", count: 301))) { XCTAssertEqual($0 as? BotError, .jobTooLong) }
        XCTAssertTrue(model.bots.isEmpty)
    }

    func testRenamePersists() throws {
        let model = makeModel()
        let bot = try model.createBot(name: "Old", job: "Job.")
        try model.renameBot(id: bot.id, to: "New")
        XCTAssertEqual(model.bot(bot.id)?.name, "New")
        XCTAssertEqual(storage.loadBots().first?.name, "New")
        XCTAssertThrowsError(try model.renameBot(id: bot.id, to: "")) { XCTAssertEqual($0 as? BotError, .emptyName) }
        XCTAssertThrowsError(try model.renameBot(id: UUID(), to: "x")) { XCTAssertEqual($0 as? BotError, .notFound) }
    }

    func testUpdateBotChangesSystemPrompt() throws {
        let model = makeModel()
        let bot = try model.createBot(name: "A", job: "Old job.")
        let chat = try XCTUnwrap(model.chat(for: bot.id))
        try model.updateBot(id: bot.id, name: "Writer", job: "Edits my essays.", colorHex: "#9B51E0", icon: "meeple:ghost:wink")
        XCTAssertEqual(chat.bot.name, "Writer")
        // The job no longer reaches the prompt; the name still does.
        XCTAssertTrue(chat.requestMessages().first!.content.contains("You are Writer"))
        XCTAssertEqual(storage.loadBots().first?.icon, "meeple:ghost:wink")
    }

    func testDeleteRemovesOnlyThatBotAndSelectsAnother() throws {
        let model = makeModel()
        let a = try model.createBot(name: "A", job: "")
        let b = try model.createBot(name: "B", job: "")
        try storage.saveMessages([ChatMessage(role: .user, content: "keep me")], botID: a.id)
        model.select(b.id)
        try model.deleteBot(id: b.id)
        XCTAssertEqual(model.bots.map(\.id), [a.id])
        XCTAssertEqual(model.selectedBotID, a.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.botFolder(b.id).path))
        XCTAssertEqual(storage.loadMessages(botID: a.id).first?.content, "keep me")
        try model.deleteBot(id: a.id)
        XCTAssertNil(model.selectedBotID)
        XCTAssertThrowsError(try model.deleteBot(id: a.id)) { XCTAssertEqual($0 as? BotError, .notFound) }
    }

    func testReloadRestoresBotsAndSelection() throws {
        let model = makeModel()
        let a = try model.createBot(name: "A", job: "")
        _ = try model.createBot(name: "B", job: "")
        model.select(a.id)
        let reloaded = makeModel()
        XCTAssertEqual(reloaded.bots.map(\.name), ["A", "B"])
        XCTAssertEqual(reloaded.selectedBotID, a.id)
    }

    func testEachBotHasItsOwnChat() async throws {
        let model = makeModel()
        let a = try model.createBot(name: "A", job: "")
        let b = try model.createBot(name: "B", job: "")
        let chatA = try XCTUnwrap(model.chat(for: a.id))
        chatA.send(text: "to A")
        await chatA.waitForReply()
        XCTAssertEqual(chatA.messages.count, 2)
        XCTAssertEqual(model.chat(for: b.id)?.messages.count, 0)
        XCTAssertTrue(model.chat(for: a.id) === chatA)
    }

    func testUnreadDotWhenReplyLandsOnAnotherBot() async throws {
        provider = RecordingProvider(delay: .milliseconds(20))
        let model = makeModel()
        let a = try model.createBot(name: "A", job: "")
        let b = try model.createBot(name: "B", job: "")
        model.select(a.id)
        let chatA = try XCTUnwrap(model.chat(for: a.id))
        chatA.send(text: "hi")
        model.select(b.id)              // user switches away while A is replying
        await chatA.waitForReply()
        XCTAssertEqual(model.bot(a.id)?.hasUnread, true)
        XCTAssertEqual(storage.loadBots().first { $0.id == a.id }?.hasUnread, true)
        model.select(a.id)
        XCTAssertEqual(model.bot(a.id)?.hasUnread, false)
    }

    func testNoUnreadWhenBotIsSelected() async throws {
        let model = makeModel()
        let a = try model.createBot(name: "A", job: "")
        let chatA = try XCTUnwrap(model.chat(for: a.id))
        chatA.send(text: "hi")
        await chatA.waitForReply()
        XCTAssertEqual(model.bot(a.id)?.hasUnread, false)
    }

    func testAPIKeyGoesToSecretStoreOnly() throws {
        let secrets = InMemorySecretStore()
        let model = makeModel(secrets: secrets)
        XCTAssertFalse(model.hasAPIKey)
        try model.setAPIKey("  xai-secret  ")
        XCTAssertTrue(model.hasAPIKey)
        XCTAssertEqual(try secrets.read(SecretKeys.xaiAPIKey), "xai-secret")
        _ = try model.createBot(name: "A", job: "")
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let file as URL in enumerator where !file.hasDirectoryPath {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            XCTAssertFalse(text.contains("xai-secret"), "key leaked into \(file.lastPathComponent)")
        }
        try model.removeAPIKey()
        XCTAssertFalse(model.hasAPIKey)
    }

    func testUpdateSettingsPersistsAndFallsBack() throws {
        let model = makeModel()
        try model.updateSettings(model: "grok-x", baseURL: " ")
        XCTAssertEqual(storage.loadSettings().model, "grok-x")
        XCTAssertEqual(storage.loadSettings().baseURL, AppSettings.defaultBaseURL)
    }

    /// The job field is gone from the UI, so it must not reach the prompt either: a value left in an old
    /// bot.json would be an instruction the user could no longer see or edit.
    func testSystemPromptUsesNameAndIgnoresTheOldJobField() {
        let prompt = Bot(name: "Planner", job: "Plans my week").systemPrompt
        XCTAssertTrue(prompt.contains("You are Planner"))
        XCTAssertFalse(prompt.contains("Plans my week"), prompt)
        XCTAssertFalse(prompt.contains("Your job"), prompt)
        XCTAssertTrue(Bot(name: "X", job: "").systemPrompt.contains("You are X"))
    }
}
