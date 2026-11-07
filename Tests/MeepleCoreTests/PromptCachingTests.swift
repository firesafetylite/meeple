import XCTest
@testable import MeepleCore

/// The prompt has to stay byte-identical for a conversation, or the provider throws away the cached
/// prefix. It also has to pick up an edit on the next turn. These pin both halves down.
@MainActor
final class PromptCachingTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Helper", job: "Keeps notes")

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testPromptIsIdenticalAcrossTurns() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "one"); await vm.waitForReply()
        vm.send(text: "two"); await vm.waitForReply()
        let prompts = provider.calls.map { $0.first?.content }
        XCTAssertEqual(prompts.count, 2)
        XCTAssertEqual(prompts[0], prompts[1], "the cached prefix must not change between turns")
    }

    func testPromptIsIdenticalBetweenToolRounds() async throws {
        // Two rounds in one reply: the prefix must hold across them too.
        let provider = ScriptedProvider(rounds: [[.toolCalls([ToolCall(id: "c1", name: "remember", arguments: #"{"text":"Likes tea"}"#)])]])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "I like tea"); await vm.waitForReply()
        XCTAssertGreaterThanOrEqual(provider.requests.count, 2)
        let first = provider.requests[0].messages.first?.content
        let second = provider.requests[1].messages.first?.content
        XCTAssertEqual(first, second, "a tool round must not rewrite the prefix")
    }

    func testNewMemoryChangesThePromptOnTheNextTurn() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "one"); await vm.waitForReply()
        try vm.memory.add("Prefers metric units")
        vm.send(text: "two"); await vm.waitForReply()
        XCTAssertFalse(provider.calls[0].first?.content.contains("Prefers metric units") ?? true)
        XCTAssertTrue(provider.calls[1].first?.content.contains("Prefers metric units") ?? false)
    }

    func testEditingTheBotChangesThePrompt() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "one"); await vm.waitForReply()
        var edited = bot
        edited.job = "Something else entirely"
        vm.updateBot(edited)
        vm.send(text: "two"); await vm.waitForReply()
        XCTAssertTrue(provider.calls[1].first?.content.contains("Something else entirely") ?? false)
    }

    func testConversationIDIsStablePerBot() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "one"); await vm.waitForReply()
        vm.send(text: "two"); await vm.waitForReply()
        let ids = provider.requests.map(\.conversationID)
        XCTAssertEqual(ids, [bot.id.uuidString.lowercased(), bot.id.uuidString.lowercased()])
    }
}
