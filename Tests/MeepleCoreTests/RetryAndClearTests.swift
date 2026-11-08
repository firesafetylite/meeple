import XCTest
@testable import MeepleCore

/// `/clear`, `/retry`, and the opt-in auto-retry.
@MainActor
final class RetryAndClearTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Helper", job: "")

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    // MARK: /clear

    func testClearEmptiesTheConversationButKeepsMemory() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        try vm.memory.add("Prefers metric units")
        vm.send(text: "hello")
        await vm.waitForReply()
        XCTAssertFalse(vm.messages.isEmpty)

        vm.send(text: "/clear")
        await vm.waitForReply()

        // Only the confirmation remains; nothing from before is still there.
        XCTAssertFalse(vm.messages.contains { $0.content == "hello" })
        XCTAssertFalse(vm.messages.contains { $0.content == "ok" })
        XCTAssertTrue(vm.messages.contains { $0.content.hasPrefix("Cleared this conversation") })
        // Memory and the bot survive, which is the whole point over deleting the bot.
        XCTAssertEqual(vm.memory.notes.map(\.text), ["Prefers metric units"])
        XCTAssertNotNil(storage.loadBots().first { $0.id == bot.id })
        // And it's on disk, not just in memory.
        XCTAssertFalse(storage.loadMessages(botID: bot.id).contains { $0.content == "hello" })
    }

    func testClearRefusesWhileStreaming() async throws {
        let p = ScriptedProvider(rounds: [[.text("thinking")]], final: [.text("done")], delay: .milliseconds(80))
        let vm = ChatViewModel(bot: bot, storage: storage, provider: p, model: "m")
        vm.send(text: "go")
        try await Task.sleep(for: .milliseconds(30))
        vm.clearConversation()
        XCTAssertNotNil(vm.lastError)
        await vm.waitForReply()
    }

    // MARK: /retry

    func testRetryResendsTheLastUserMessage() async throws {
        // One piece per reply; FakeChatProvider concatenates a whole pieces array into a single answer.
        let provider = RecordingProvider(pieces: ["first answer"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "what time is it")
        await vm.waitForReply()
        XCTAssertTrue(vm.messages.contains { $0.content == "first answer" })

        vm.send(text: "/retry")
        await vm.waitForReply()

        // The question was asked again, once for the send and once for the retry.
        XCTAssertEqual(provider.requests.count, 2)
        XCTAssertTrue(vm.messages.contains { $0.role == .user && $0.content == "what time is it" })
        // The command itself is not recorded, so it can't be found and re-sent.
        XCTAssertFalse(vm.messages.contains { $0.content == "/retry" })
        // The resent request carries the user's words, not the bot's discarded reply.
        let last = provider.requests.last!
        XCTAssertTrue(last.messages.contains { $0.role == .user && $0.content == "what time is it" })
        XCTAssertFalse(last.messages.contains { $0.role == .assistant && $0.content == "first answer" })
    }

    func testRetryWithNothingToRetrySaysSo() async throws {
        let vm = ChatViewModel(bot: bot, storage: storage, provider: RecordingProvider(pieces: ["x"]), model: "m")
        vm.send(text: "/retry")
        await vm.waitForReply()
        XCTAssertTrue(vm.messages.last?.content.contains("nothing to retry") ?? false)
    }

    // MARK: Auto-retry

    /// Transient failures are worth another attempt; hard ones are not.
    func testOnlyTransientFailuresAreRetried() {
        XCTAssertTrue(ChatViewModel.worthRetrying(ProviderError.badResponse("429 rate limit")))
        XCTAssertTrue(ChatViewModel.worthRetrying(ProviderError.badResponse("503 overloaded")))
        XCTAssertTrue(ChatViewModel.worthRetrying(ProviderError.badResponse("connection reset")))
        XCTAssertFalse(ChatViewModel.worthRetrying(ProviderError.badResponse("401 Unauthorized")))
        XCTAssertFalse(ChatViewModel.worthRetrying(ProviderError.badResponse("unknown model: nope")))
        XCTAssertFalse(ChatViewModel.worthRetrying(ProviderError.missingAPIKey))
    }

    func testSettingRoundTrips() throws {
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in
            RecordingProvider(pieces: ["x"])
        }
        XCTAssertFalse(app.settings.autoRetryEnabled, "off by default")
        try app.setAutoRetry(true)
        let again = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in
            RecordingProvider(pieces: ["x"])
        }
        XCTAssertTrue(again.settings.autoRetryEnabled)
    }
}
