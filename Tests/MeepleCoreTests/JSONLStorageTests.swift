import XCTest
@testable import MeepleCore

@MainActor
final class JSONLStorageTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "A", job: "")

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func lines() throws -> [String] {
        try String(contentsOf: storage.chatFile(bot.id), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func testAppendAddsLinesAndLaterLineWins() throws {
        var a = ChatMessage(role: .user, content: "one")
        let b = ChatMessage(role: .assistant, content: "two")
        try storage.appendMessages([a, b], botID: bot.id)
        a.content = "one (edited)"
        try storage.appendMessages([a], botID: bot.id)
        XCTAssertEqual(try lines().count, 3)
        XCTAssertEqual(storage.loadMessages(botID: bot.id), [a, b])
    }

    func testSaveRewritesOneLinePerMessage() throws {
        let msgs = (0..<3).map { ChatMessage(role: .user, content: "m\($0)") }
        try storage.appendMessages(msgs + msgs, botID: bot.id)
        try storage.saveMessages(msgs, botID: bot.id)
        XCTAssertEqual(try lines().count, 3)
        XCTAssertEqual(storage.loadMessages(botID: bot.id), msgs)
    }

    func testCutOffLastLineIsSetAsideAndRestKept() throws {
        let good = ChatMessage(role: .user, content: "kept")
        try storage.appendMessages([good], botID: bot.id)
        let handle = try FileHandle(forWritingTo: storage.chatFile(bot.id))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":"half-writ"#.utf8))   // app quit mid-write
        try handle.close()
        XCTAssertEqual(storage.loadMessages(botID: bot.id), [good])
        let names = try FileManager.default.contentsOfDirectory(atPath: storage.botFolder(bot.id).path)
        XCTAssertTrue(names.contains { $0.hasPrefix("chat.unreadable-") && $0.hasSuffix(".jsonl") })
        let next = ChatMessage(role: .assistant, content: "after")
        try storage.appendMessages([next], botID: bot.id)
        XCTAssertEqual(storage.loadMessages(botID: bot.id), [good, next])
    }

    func testAppendAfterFileWithoutTrailingNewline() throws {
        let a = ChatMessage(role: .user, content: "a")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom(MeepleDateCoding.encode)
        try encoder.encode(a).write(to: storage.chatFile(bot.id))   // no newline at end
        let b = ChatMessage(role: .user, content: "b")
        try storage.appendMessages([b], botID: bot.id)
        XCTAssertEqual(storage.loadMessages(botID: bot.id), [a, b])
    }

    func testCompactsWhenManyLinesAreSuperseded() throws {
        var m = ChatMessage(role: .assistant, content: "")
        for i in 0..<80 {
            m.content = "v\(i)"
            try storage.appendMessages([m], botID: bot.id)
        }
        XCTAssertEqual(try lines().count, 80)
        XCTAssertEqual(storage.loadMessages(botID: bot.id), [m])
        XCTAssertEqual(try lines().count, 1)
    }

    func testMigratesLegacyChatJSON() throws {
        // A chat saved by Meeple 0.1 (pretty JSON array, no kind/tool fields).
        let legacy = """
        [
          {"content":"hi","date":1767225600000,"id":"11111111-1111-1111-1111-111111111111","isError":false,"role":"user"},
          {"content":"Hello!","date":1767225601000,"id":"22222222-2222-2222-2222-222222222222","isError":false,"role":"assistant"}
        ]
        """
        let old = storage.legacyChatFile(bot.id)
        try Data(legacy.utf8).write(to: old)
        let messages = storage.loadMessages(botID: bot.id)
        XCTAssertEqual(messages.map(\.content), ["hi", "Hello!"])
        XCTAssertEqual(messages.map(\.kind), [.text, .text])
        XCTAssertEqual(messages[0].date, Date(millisecondsSince1970: 1767225600000))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path + ".migrated"))  // kept, not deleted
        XCTAssertEqual(try lines().count, 2)
        XCTAssertEqual(storage.loadMessages(botID: bot.id), messages)  // second load reads the new file
    }

    func testMigrationLeavesExistingJSONLAlone() throws {
        let current = ChatMessage(role: .user, content: "new")
        try storage.saveMessages([current], botID: bot.id)
        try Data("[]".utf8).write(to: storage.legacyChatFile(bot.id))
        XCTAssertEqual(storage.loadMessages(botID: bot.id), [current])
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.legacyChatFile(bot.id).path))
    }

    func testChatAppendsInsteadOfRewriting() async throws {
        let vm = ChatViewModel(bot: bot, storage: storage, provider: RecordingProvider(pieces: ["ok"]), model: "m")
        vm.send(text: "one")
        await vm.waitForReply()
        let afterFirst = try lines().count
        vm.send(text: "two")
        await vm.waitForReply()
        XCTAssertEqual(try lines().count, afterFirst + 2)
        XCTAssertEqual(storage.loadMessages(botID: bot.id), vm.messages)
    }

    func testClearHistoryEmptiesFile() async throws {
        let vm = ChatViewModel(bot: bot, storage: storage, provider: RecordingProvider(pieces: ["ok"]), model: "m")
        vm.send(text: "one")
        await vm.waitForReply()
        vm.clearHistory()
        XCTAssertEqual(storage.loadMessages(botID: bot.id), [])
    }
}
