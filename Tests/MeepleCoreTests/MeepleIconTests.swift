import XCTest
@testable import MeepleCore

final class MeepleIconTests: XCTestCase {
    func testOldSymbolNamesMigrateToDefault() throws {
        XCTAssertEqual(MeepleIcon.migrate(""), .default)
        XCTAssertEqual(MeepleIcon.migrate("meeple:nope:pills"), .default)
        XCTAssertEqual(MeepleIcon.migrate("sparkles"), MeepleIcon.migrate("sparkles"))
        XCTAssertNotEqual(MeepleIcon.migrate("sparkles").body, MeepleIcon.migrate("brain").body)
        XCTAssertEqual(MeepleIcon.default, MeepleIcon(body: .round, eyes: .pills))
        // First-set shapes come back as their head of the same name, or the closest one, keeping the eyes.
        XCTAssertEqual(MeepleIcon.migrate("meeple:square:wink"), MeepleIcon(body: .square, eyes: .wink))
        XCTAssertEqual(MeepleIcon.migrate("meeple:drop:dots").body, .drop)
        XCTAssertEqual(MeepleIcon.migrate("meeple:tall:dots").body, .drop)
        // Retired look-alike shapes map to the closest current head.
        XCTAssertEqual(MeepleIcon.migrate("meeple:egg:pills").body, .drop)
        XCTAssertEqual(MeepleIcon.migrate("meeple:bean:wink"), MeepleIcon(body: .pill, eyes: .wink))
        XCTAssertEqual(MeepleIcon.migrate("meeple:hexagon:pills").body, .diamond)
        XCTAssertEqual(MeepleIcon.migrate("meeple:cloud:pills").body, .mushroom)
        XCTAssertEqual(MeepleIcon.migrate("meeple:flower:pills").body, .flower)   // saved bots keep their shape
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

    /// Removed heads (Blob, Triangle, Star) still load: saved bots move to a stable remaining shape, keeping their eyes.
    func testRemovedShapesMapToRemainingHeads() throws {
        XCTAssertEqual(MeepleIcon.Body.allCases.count, 9)
        XCTAssertNil(MeepleIcon.Body(rawValue: "blob"))
        XCTAssertNil(MeepleIcon.Body(rawValue: "triangle"))
        XCTAssertNil(MeepleIcon.Body(rawValue: "star"))
        XCTAssertEqual(MeepleIcon.migrate("meeple:blob:wink"), MeepleIcon(body: .pill, eyes: .wink))
        XCTAssertEqual(MeepleIcon.migrate("meeple:tiny:pills").body, .pill)
        XCTAssertEqual(MeepleIcon.migrate("meeple:triangle:dots"), MeepleIcon(body: .diamond, eyes: .dots))
        XCTAssertEqual(MeepleIcon.migrate("meeple:star:pills").body, .flower)
        XCTAssertEqual(MeepleIcon.migrate("meeple:puffystar:pills").body, .flower)
        XCTAssertEqual(MeepleIcon.migrate("meeple:bump:pills").body, .flower)
        for raw in ["blob", "triangle", "star"] {
            let json = """
            {"id":"\(UUID().uuidString)","name":"Old","job":"","colorHex":"#9CC8F0","icon":"meeple:\(raw):sleepy","createdAt":0}
            """
            let bot = try JSONDecoder().decode(Bot.self, from: Data(json.utf8))
            let icon = try XCTUnwrap(MeepleIcon(string: bot.icon))
            XCTAssertTrue(MeepleIcon.Body.allCases.contains(icon.body), raw)
            XCTAssertNotEqual(icon.body.rawValue, raw)
            XCTAssertEqual(icon.eyes, .sleepy)
        }
    }

    func testHeadShapesAreVariedAndStablePerBot() {
        XCTAssertGreaterThanOrEqual(Set(MeepleIcon.Body.allCases).count, 8)
        let id = UUID().uuidString
        XCTAssertEqual(MeepleIcon.body(forID: id), MeepleIcon.body(forID: id))
        let spread = Set((0..<200).map { MeepleIcon.body(forID: "bot-\($0)") })
        XCTAssertGreaterThanOrEqual(spread.count, 8)
        // New bots walk through every shape before repeating.
        let firstRound = (0..<MeepleIcon.Body.allCases.count).map { MeepleIcon.suggested(index: $0).body }
        XCTAssertEqual(Set(firstRound).count, MeepleIcon.Body.allCases.count)
        XCTAssertEqual(MeepleIcon.suggested(index: 3), MeepleIcon.suggested(index: 3))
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

    func testCustomColorsAreKeptExactly() {
        XCTAssertEqual(BotPalette.custom("#12ab9f"), "custom:#12AB9F")
        XCTAssertEqual(BotPalette.custom("12AB9F"), "custom:#12AB9F")
        XCTAssertEqual(BotPalette.custom("custom:#12ab9f"), "custom:#12AB9F")
        XCTAssertNil(BotPalette.custom("blue"))
        XCTAssertNil(BotPalette.custom("#12345"))
        // A custom pure blue stays blue; a bare blue still maps to the nearest preset as before.
        XCTAssertEqual(BotPalette.tint(for: "custom:#4F7CFF"), "#4F7CFF")
        XCTAssertEqual(BotPalette.tint(for: "#4F7CFF"), "#9CC8F0")
        XCTAssertEqual(BotPalette.tint(for: "custom:#7A7A7A"), "#7A7A7A")   // grays are allowed too
        XCTAssertEqual(BotPalette.tint(for: "custom:nonsense"), BotPalette.offWhite)
        XCTAssertTrue(BotPalette.isCustom("custom:#4F7CFF"))
        XCTAssertFalse(BotPalette.isCustom("#4F7CFF"))
    }

    func testDarkColorsAreDetectedSoFacesStayVisible() {
        XCTAssertTrue(BotPalette.isDark("custom:#101820"))
        XCTAssertTrue(BotPalette.isDark("custom:#2A1B5C"))
        XCTAssertFalse(BotPalette.isDark("custom:#F4A9C8"))
        for hex in BotPalette.colors.dropFirst() { XCTAssertFalse(BotPalette.isDark(hex), hex) }
    }

    func testNewBotsGetDifferentColors() {
        XCTAssertEqual(BotPalette.colors.count, BotPalette.names.count)
        XCTAssertEqual(Set(BotPalette.colors).count, BotPalette.colors.count)
        var used: [String] = []
        for _ in 0..<BotPalette.colors.count { used.append(BotPalette.suggested(avoiding: used)) }
        XCTAssertEqual(Set(used).count, BotPalette.colors.count)
        // Skips a color already worn, even an older saved one or a custom copy of a preset.
        XCTAssertEqual(BotPalette.suggested(avoiding: [BotPalette.offWhite, "#CFC7EE"]), BotPalette.colors[2])
        XCTAssertEqual(BotPalette.suggested(avoiding: ["custom:#E9E6DF"]), BotPalette.colors[1])
        // All taken: starts over.
        XCTAssertEqual(BotPalette.suggested(avoiding: used + ["x"]), BotPalette.colors[(used.count + 1) % used.count])
    }
}
