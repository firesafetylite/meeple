import XCTest
@testable import MeepleCore

final class ThinkingTests: XCTestCase {
    func testParsesModelList() throws {
        let data = Data(#"{"data":[{"id":"b"},{"id":"a"},{"id":"a"}]}"#.utf8)
        XCTAssertEqual(try OpenAICompatibleProvider.parseModelIDs(data), ["a", "b"])
    }

    func testAutoScalesAndOffSendsNothing() {
        XCTAssertEqual(ThinkingLevel.auto.effort(model: "o3-mini", lastUserText: "hi", usesTools: false, toolRounds: 0), "low")
        XCTAssertEqual(ThinkingLevel.auto.effort(model: "o3-mini", lastUserText: "hi", usesTools: true, toolRounds: 0), "medium")
        XCTAssertEqual(ThinkingLevel.auto.effort(model: "o3-mini", lastUserText: "hi", usesTools: true, toolRounds: 1), "high")
        XCTAssertNil(ThinkingLevel.off.effort(model: "o3-mini", lastUserText: "hi", usesTools: false, toolRounds: 0))
        XCTAssertNil(ThinkingLevel.high.effort(model: "gpt-4o", lastUserText: "hi", usesTools: false, toolRounds: 0))
        XCTAssertEqual(ThinkingLevel.high.effort(model: "gpt-5", lastUserText: "hi", usesTools: false, toolRounds: 0), "high")
    }

    func testOldSettingsDefaultToAuto() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(s.thinkingLevel, .auto)
    }
}
