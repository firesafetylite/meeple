import XCTest
@testable import MeepleCore

final class QuickLauncherTests: XCTestCase {
    func bot(_ name: String, paused: Bool = false) -> Bot {
        var b = Bot(name: name, job: "")
        b.paused = paused
        return b
    }

    func testFilterIsByNameAndSkipsPausedBots() {
        let a = bot("Scout"), b = bot("Écrivain"), c = bot("Sleepy", paused: true), d = bot("Mascot")
        let all = [a, b, c, d]
        XCTAssertEqual(QuickLauncher.candidates(bots: all, query: "", paused: []).map(\.name), ["Scout", "Écrivain", "Mascot"])
        XCTAssertEqual(QuickLauncher.candidates(bots: all, query: "sc", paused: []).map(\.name), ["Scout", "Mascot"])
        XCTAssertEqual(QuickLauncher.candidates(bots: all, query: "ecri", paused: []).map(\.name), ["Écrivain"])
        XCTAssertEqual(QuickLauncher.candidates(bots: all, query: "sle", paused: []).map(\.name), [])
        XCTAssertEqual(QuickLauncher.candidates(bots: all, query: "", paused: [a.id]).map(\.name), ["Écrivain", "Mascot"])
        XCTAssertEqual(QuickLauncher.candidates(bots: all, query: "cot", paused: []).map(\.name), ["Mascot"])
    }

    func testMoveWraps() {
        XCTAssertEqual(QuickLauncher.move(0, by: 1, count: 3), 1)
        XCTAssertEqual(QuickLauncher.move(2, by: 1, count: 3), 0)
        XCTAssertEqual(QuickLauncher.move(0, by: -1, count: 3), 2)
        XCTAssertEqual(QuickLauncher.move(5, by: 1, count: 0), 0)
    }

    @MainActor
    func testSettingDefaultsOnAndPersists() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try MeepleStorage(root: root)
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in RecordingProvider() }
        XCTAssertTrue(app.settings.quickLauncherEnabled)
        XCTAssertTrue(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).quickLauncherEnabled)
        try app.setQuickLauncherEnabled(false)
        XCTAssertFalse(storage.loadSettings().quickLauncherEnabled)
        _ = try app.createBot(name: "Scout", job: "")
        XCTAssertEqual(app.quickLauncherBots(matching: "").count, 1)
        app.pauseAll()
        XCTAssertTrue(app.quickLauncherBots(matching: "").isEmpty)
    }
}
