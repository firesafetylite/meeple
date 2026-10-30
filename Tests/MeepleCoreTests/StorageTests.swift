import XCTest
@testable import MeepleCore

final class StorageTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!

    override func setUpWithError() throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testCreatesBotsFolder() {
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.botsDirectory.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }

    func testBotRoundTrip() throws {
        let bot = Bot(name: "Planner", job: "Plans my week.", colorHex: "#2EAD6B", icon: "calendar", hasUnread: true)
        try storage.saveBot(bot)
        XCTAssertEqual(storage.loadBots(), [bot])
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.botFolder(bot.id).appendingPathComponent("bot.json").path))
    }

    func testBotsLoadInCreationOrder() throws {
        let a = Bot(name: "A", job: "", createdAt: Date(timeIntervalSince1970: 100))
        let b = Bot(name: "B", job: "", createdAt: Date(timeIntervalSince1970: 200))
        try storage.saveBot(b)
        try storage.saveBot(a)
        XCTAssertEqual(storage.loadBots().map(\.name), ["A", "B"])
    }

    func testMessagesRoundTripPerBot() throws {
        let a = Bot(name: "A", job: "")
        let b = Bot(name: "B", job: "")
        try storage.saveBot(a)
        try storage.saveBot(b)
        let msgs = [ChatMessage(role: .user, content: "hi"), ChatMessage(role: .assistant, content: "hello")]
        try storage.saveMessages(msgs, botID: a.id)
        XCTAssertEqual(storage.loadMessages(botID: a.id), msgs)
        XCTAssertEqual(storage.loadMessages(botID: b.id), [])
    }

    func testSettingsDefaultsAndRoundTrip() throws {
        XCTAssertEqual(storage.loadSettings(), AppSettings())
        var s = AppSettings()
        s.model = "grok-test"
        s.selectedBotID = UUID()
        try storage.saveSettings(s)
        XCTAssertEqual(storage.loadSettings(), s)
    }

    func testSettingsToleratesMissingKeys() throws {
        try Data(#"{"model":"m1"}"#.utf8).write(to: root.appendingPathComponent("settings.json"))
        let s = storage.loadSettings()
        XCTAssertEqual(s.model, "m1")
        XCTAssertEqual(s.baseURL, AppSettings.defaultBaseURL)
    }

    func testSettingsFileHasNoAPIKey() throws {
        try storage.saveSettings(AppSettings())
        let text = try String(contentsOf: root.appendingPathComponent("settings.json"), encoding: .utf8)
        XCTAssertFalse(text.lowercased().contains("key"))
    }

    func testDeleteRemovesOnlyThatBot() throws {
        let a = Bot(name: "A", job: "")
        let b = Bot(name: "B", job: "")
        try storage.saveBot(a)
        try storage.saveBot(b)
        try storage.saveMessages([ChatMessage(role: .user, content: "x")], botID: a.id)
        try storage.saveSettings(AppSettings())
        try storage.deleteBot(id: a.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.botFolder(a.id).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.botFolder(b.id).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("settings.json").path))
        XCTAssertEqual(storage.loadBots().map(\.id), [b.id])
    }

    func testDeleteMissingBotIsHarmless() throws {
        XCTAssertNoThrow(try storage.deleteBot(id: UUID()))
    }

    func testUnreadableChatIsMovedAsideNotLost() throws {
        let bot = Bot(name: "A", job: "")
        try storage.saveBot(bot)
        let file = storage.botFolder(bot.id).appendingPathComponent("chat.json")
        try Data("not json".utf8).write(to: file)
        XCTAssertEqual(storage.loadMessages(botID: bot.id), [])
        let names = try FileManager.default.contentsOfDirectory(atPath: storage.botFolder(bot.id).path)
        XCTAssertTrue(names.contains { $0.hasPrefix("chat.unreadable-") })
    }

    func testJunkFoldersAreSkipped() throws {
        try FileManager.default.createDirectory(at: storage.botsDirectory.appendingPathComponent("junk"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: storage.botsDirectory.appendingPathComponent("junk/bot.json"))
        let bot = Bot(name: "A", job: "")
        try storage.saveBot(bot)
        XCTAssertEqual(storage.loadBots().map(\.id), [bot.id])
    }
}
