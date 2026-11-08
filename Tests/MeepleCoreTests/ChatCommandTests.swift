import XCTest
@testable import MeepleCore

/// `/compact` is handled locally: it must answer in the transcript without a model request, and it must
/// actually change what gets sent afterwards.
@MainActor
final class ChatCommandTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Helper", job: "")

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testParsing() {
        XCTAssertEqual(ChatCommand(typed: "/compact"), .compact)
        XCTAssertEqual(ChatCommand(typed: "  /COMPACT  "), .compact)
        XCTAssertEqual(ChatCommand(typed: "/compact now please"), .compact)
        XCTAssertNil(ChatCommand(typed: "/"))
        XCTAssertNil(ChatCommand(typed: "hello"))
        XCTAssertNil(ChatCommand(typed: "/nope"))
        XCTAssertNil(ChatCommand(typed: "a /compact in the middle"))
    }

    func testCompletionMatchesWhileTyping() {
        XCTAssertEqual(ChatCommand.matching("/"), [.compact, .clear, .retry])
        XCTAssertEqual(ChatCommand.matching("/co"), [.compact])
        XCTAssertEqual(ChatCommand.matching("/x"), [])
        XCTAssertEqual(ChatCommand.matching("hello"), [])
    }

    /// The point: no request is made.
    func testCommandDoesNotCallTheModel() async throws {
        let provider = RecordingProvider(pieces: ["never"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "/compact")
        await vm.waitForReply()
        XCTAssertTrue(provider.requests.isEmpty, "a command must not reach the model")
        XCTAssertFalse(vm.isStreaming)
        // The command is in the transcript, and so is the app's answer.
        XCTAssertEqual(vm.messages.first?.content, "/compact")
        XCTAssertEqual(vm.messages.first?.role, .user)
        XCTAssertEqual(vm.messages.last?.role, .assistant)
        XCTAssertTrue(vm.messages.last?.content.contains("context window") ?? false)
    }

    /// With nothing worth trimming it says so, rather than claiming to have done work.
    func testNothingToTrim() async throws {
        let provider = RecordingProvider(pieces: ["x"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "hi")
        await vm.waitForReply()
        vm.send(text: "/compact")
        await vm.waitForReply()
        XCTAssertTrue(vm.messages.last?.content.hasPrefix("Nothing to trim") ?? false,
                      vm.messages.last?.content ?? "")
    }

    /// After a fold, the trimmed messages stop being sent and the summary takes their place.
    func testCompactChangesWhatIsSent() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        // Fill the transcript with something worth trimming.
        let filler = String(repeating: "f", count: 2_000)
        for i in 0..<40 {
            vm.send(text: "message \(i) \(filler)")
            await vm.waitForReply()
        }
        let before = vm.requestMessages()
        XCTAssertTrue(before.contains { $0.content.contains(filler) })

        vm.send(text: "/compact")
        await vm.waitForReply()

        let after = vm.requestMessages()
        XCTAssertLessThan(after.count, before.count, "the request should be shorter after compacting")
        XCTAssertTrue(after.contains { $0.role == .system && $0.content.contains("Earlier in this conversation") },
                      "a summary should stand in for the trimmed messages")
        // The transcript itself keeps everything: only the request is trimmed.
        XCTAssertTrue(vm.messages.contains { $0.content.contains(filler) })
    }
}
