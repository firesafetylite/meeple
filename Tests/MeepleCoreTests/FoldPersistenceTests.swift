import XCTest
@testable import MeepleCore

/// A manual /compact used to be forgotten on relaunch, so the full history went back into the prompt. That
/// made the command nearly useless given how often the app is restarted.
@MainActor
final class FoldPersistenceTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Helper", job: "")

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func fill(_ vm: ChatViewModel, count: Int) async {
        let filler = String(repeating: "f", count: 1_500)
        for i in 0..<count {
            vm.send(text: "message \(i) \(filler)")
            await vm.waitForReply()
        }
    }

    func testFoldSurvivesRelaunch() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        await fill(vm, count: 30)
        vm.send(text: "/compact")
        await vm.waitForReply()
        XCTAssertGreaterThan(vm.compactedMessageIDs.count, 0, "the command should have folded something")

        let before = vm.requestMessages().count

        // A fresh view model, as after relaunching the app.
        let again = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        XCTAssertEqual(again.compactedMessageIDs, vm.compactedMessageIDs, "the fold must be restored")
        XCTAssertNotNil(again.foldingSummary)
        XCTAssertEqual(again.requestMessages().count, before, "the prompt should stay the smaller size")
    }

    func testFoldFileIsRemovedWhenCleared() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        await fill(vm, count: 20)
        vm.send(text: "/compact")
        await vm.waitForReply()
        XCTAssertNotNil(storage.loadChatFold(botID: bot.id))

        try storage.saveChatFold(nil, botID: bot.id)
        XCTAssertNil(storage.loadChatFold(botID: bot.id))
    }

    /// No fold means no file, so a bot that never compacted has nothing extra on disk.
    func testNoFoldMeansNoFile() async throws {
        _ = ChatViewModel(bot: bot, storage: storage, provider: RecordingProvider(pieces: ["ok"]), model: "m")
        XCTAssertNil(storage.loadChatFold(botID: bot.id))
    }
}
