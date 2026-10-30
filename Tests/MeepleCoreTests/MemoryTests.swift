import XCTest
@testable import MeepleCore

@MainActor
final class MemoryTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Helper", job: "Answers questions.")

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testAddSavesInBotFolderAndReloads() throws {
        let memory = BotMemory(botID: bot.id, storage: storage)
        try memory.add("  Likes tea  ")
        try memory.add("Lives in Chicago", source: .bot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.memoryFile(bot.id).path))
        XCTAssertEqual(storage.memoryFile(bot.id).deletingLastPathComponent().standardizedFileURL, storage.botFolder(bot.id).standardizedFileURL)
        let again = BotMemory(botID: bot.id, storage: storage)
        XCTAssertEqual(again.notes.map(\.text), ["Likes tea", "Lives in Chicago"])
        XCTAssertEqual(again.notes.map(\.source), [.user, .bot])
        XCTAssertEqual(again.notes, memory.notes)
    }

    func testMemoryIsPerBot() throws {
        let other = Bot(name: "Other", job: "")
        try storage.saveBot(other)
        try BotMemory(botID: bot.id, storage: storage).add("mine")
        XCTAssertEqual(BotMemory(botID: other.id, storage: storage).notes, [])
    }

    func testValidationAndDedupe() throws {
        let memory = BotMemory(botID: bot.id, storage: storage)
        XCTAssertThrowsError(try memory.add("   ")) { XCTAssertEqual($0 as? MemoryError, .empty) }
        XCTAssertThrowsError(try memory.add(String(repeating: "x", count: BotMemory.maxNoteLength + 1))) {
            XCTAssertEqual($0 as? MemoryError, .tooLong)
        }
        let a = try memory.add("Likes tea")
        let b = try memory.add("likes TEA")
        XCTAssertEqual(a.id, b.id)
        XCTAssertEqual(memory.notes.count, 1)
    }

    func testUpdateAndRemove() throws {
        let memory = BotMemory(botID: bot.id, storage: storage)
        let note = try memory.add("Old")
        try memory.update(id: note.id, text: "New")
        XCTAssertEqual(BotMemory(botID: bot.id, storage: storage).notes.map(\.text), ["New"])
        XCTAssertThrowsError(try memory.update(id: note.id, text: " "))
        try memory.remove(id: note.id)
        XCTAssertEqual(BotMemory(botID: bot.id, storage: storage).notes, [])
        XCTAssertThrowsError(try memory.remove(id: note.id)) { XCTAssertEqual($0 as? MemoryError, .notFound) }
    }

    func testMatchingByShortIDOrText() throws {
        let memory = BotMemory(botID: bot.id, storage: storage)
        let tea = try memory.add("Likes tea")
        XCTAssertEqual(memory.note(matching: tea.shortID)?.id, tea.id)
        XCTAssertEqual(memory.note(matching: "[\(tea.shortID)]")?.id, tea.id)
        XCTAssertEqual(memory.note(matching: "likes tea")?.id, tea.id)
        XCTAssertNil(memory.note(matching: "coffee"))
        XCTAssertNil(memory.note(matching: ""))
    }

    func testUnreadableMemoryIsMovedAside() throws {
        try Data("garbage".utf8).write(to: storage.memoryFile(bot.id))
        XCTAssertEqual(BotMemory(botID: bot.id, storage: storage).notes, [])
        let names = try FileManager.default.contentsOfDirectory(atPath: storage.botFolder(bot.id).path)
        XCTAssertTrue(names.contains { $0.hasPrefix("memory.unreadable-") })
    }

    func testPromptListsNotesWithIDs() throws {
        let memory = BotMemory(botID: bot.id, storage: storage)
        let a = try memory.add("Likes tea")
        let b = try memory.add("Has a dog named Rex")
        let prompt = SystemPromptBuilder.build(for: bot, memory: memory.notes, toolNames: ["remember", "forget"])
        XCTAssertTrue(prompt.contains("Memory notes:"))
        XCTAssertTrue(prompt.contains("- [\(a.shortID)] Likes tea"))
        XCTAssertTrue(prompt.contains("- [\(b.shortID)] Has a dog named Rex"))
        XCTAssertTrue(prompt.contains("remember tool"))
        XCTAssertTrue(SystemPromptBuilder.build(for: bot, memory: [], toolNames: []).contains("Memory notes: none yet."))
        XCTAssertFalse(SystemPromptBuilder.build(for: bot).contains("Memory notes"))
    }

    func testPromptKeepsNewestNotesWithinBudget() {
        let notes = (0..<100).map { MemoryNote(text: "note \($0) " + String(repeating: "x", count: 100)) }
        let prompt = SystemPromptBuilder.build(for: bot, memory: notes)
        XCTAssertTrue(prompt.contains("note 99 "))
        XCTAssertFalse(prompt.contains("note 0 "))
        XCTAssertTrue(prompt.contains("older notes left out"))
        XCTAssertLessThan(prompt.count, SystemPromptBuilder.memoryCharacterBudget + 1_500)
    }

    func testChatPromptIncludesMemory() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        try vm.memory.add("Prefers metric units")
        vm.send(text: "hi")
        await vm.waitForReply()
        let system = try XCTUnwrap(provider.calls.first?.first)
        XCTAssertEqual(system.role, .system)
        XCTAssertTrue(system.content.contains("Prefers metric units"))
    }

    func testAppModelSharesOneMemoryAndDeleteRemovesIt() throws {
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in RecordingProvider() }
        let chat = try XCTUnwrap(app.chat(for: bot.id))
        XCTAssertTrue(app.memory(for: bot.id) === chat.memory)
        try chat.memory.add("x")
        try app.deleteBot(id: bot.id)
        XCTAssertNil(app.memory(for: bot.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.memoryFile(bot.id).path))
    }
}
