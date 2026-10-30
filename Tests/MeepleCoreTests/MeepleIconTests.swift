import XCTest
@testable import MeepleCore

final class MeepleIconTests: XCTestCase {
    func testOldSymbolNamesMigrateToDefault() throws {
        XCTAssertEqual(MeepleIcon.migrate("sparkles"), .default)
        XCTAssertEqual(MeepleIcon.migrate(""), .default)
        XCTAssertEqual(MeepleIcon.default, MeepleIcon(body: .triangle, eyes: .pills))
        let ghost = MeepleIcon(body: .ghost, eyes: .wink)
        XCTAssertEqual(MeepleIcon.migrate(ghost.string), ghost)

        let json = """
        {"id":"\(UUID().uuidString)","name":"Old","job":"","colorHex":"#FF9500","icon":"brain.head.profile","createdAt":0}
        """
        let bot = try JSONDecoder().decode(Bot.self, from: Data(json.utf8))
        XCTAssertEqual(bot.icon, MeepleIcon.default.string)
    }

    func testBudgetLeavesOutOldestAndSearchMatchesAllWords() {
        let now = Date()
        let notes = (0..<12).map { i in
            MemoryNote(id: UUID(), text: (i == 11 ? "Café hours " : "") + String(repeating: "x", count: 480),
                       source: .user, createdAt: now.addingTimeInterval(Double(i)), updatedAt: now.addingTimeInterval(Double(i)))
        }
        let b = MemoryBrowser.budget(notes, limit: SystemPromptBuilder.memoryCharacterBudget)
        XCTAssertTrue(b.isFull)
        XCTAssertEqual(b.included + b.leftOut, 12)
        XCTAssertLessThanOrEqual(b.used, b.limit)
        XCTAssertEqual(MemoryBrowser.visible(notes, query: "cafe HOURS").count, 1)
        XCTAssertEqual(MemoryBrowser.visible(notes, query: "").first?.id, notes.last?.id)
    }
}
