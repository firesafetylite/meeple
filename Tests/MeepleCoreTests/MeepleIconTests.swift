import XCTest
@testable import MeepleCore

final class MeepleIconTests: XCTestCase {
    func testOldSymbolNamesMigrateToDefault() throws {
        XCTAssertEqual(MeepleIcon.migrate(""), .default)
        XCTAssertEqual(MeepleIcon.migrate("meeple:nope:pills"), .default)
        XCTAssertEqual(MeepleIcon.migrate("sparkles"), MeepleIcon.migrate("sparkles"))
        XCTAssertNotEqual(MeepleIcon.migrate("sparkles").body, MeepleIcon.migrate("brain").body)
        XCTAssertEqual(MeepleIcon.default, MeepleIcon(body: .flower, eyes: .pills))
        // First-set shapes map to the new blobs, keeping the eyes.
        XCTAssertEqual(MeepleIcon.migrate("meeple:triangle:wink"), MeepleIcon(body: .blob, eyes: .wink))
        XCTAssertEqual(MeepleIcon.migrate("meeple:drop:dots").body, .cloud)
        let ghost = MeepleIcon(body: .ghost, eyes: .wink)
        XCTAssertEqual(MeepleIcon.migrate(ghost.string), ghost)

        let json = """
        {"id":"\(UUID().uuidString)","name":"Old","job":"","colorHex":"#FF9500","icon":"brain.head.profile","createdAt":0}
        """
        let bot = try JSONDecoder().decode(Bot.self, from: Data(json.utf8))
        XCTAssertEqual(bot.icon, MeepleIcon.migrate("brain.head.profile").string)
        XCTAssertEqual(bot.colorHex, "#FF9500")   // saved color kept as is
        XCTAssertEqual(BotPalette.tint(for: bot.colorHex), "#F7BE9A")
    }

    func testOldPaletteMapsToTints() {
        XCTAssertEqual(BotPalette.tint(for: "#4F7CFF"), "#9CC8F0")
        XCTAssertEqual(BotPalette.tint(for: "#2EAD6B"), "#9FD6B3")
        XCTAssertEqual(BotPalette.tint(for: "#9B51E0"), "#B9A6F5")
        XCTAssertEqual(BotPalette.tint(for: "#EB5757"), "#F7BE9A")
        XCTAssertEqual(BotPalette.tint(for: "#7A7A7A"), BotPalette.offWhite)
        XCTAssertEqual(BotPalette.tint(for: "#cfc7ee"), "#B9A6F5")   // the earlier, softer lavender
        XCTAssertEqual(BotPalette.tint(for: "#C3DCCB"), "#9FD6B3")
        XCTAssertEqual(BotPalette.tint(for: "junk"), BotPalette.offWhite)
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
