import XCTest
@testable import MeepleCore

/// `requestMessages()` runs before every model request, so anything it rebuilds is paid once per tool
/// round. Attachment prompt text used to be read from disk and re-cleaned on every one.
@MainActor
final class PromptTextCacheTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    let bot = Bot(name: "Helper", job: "")

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
        try storage.saveBot(bot)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// The second build of the request must not re-read the file. Proven by changing the file on disk
    /// between calls: a cached build keeps the original text, a re-read picks up the new content.
    func testAttachmentTextIsBuiltOncePerMessage() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        let folder = storage.filesFolder(bot.id)

        // Forward a text file in, which is the real path that stores and attaches one.
        let prepared = PreparedFile(data: Data("ORIGINAL".utf8), displayName: "note.txt")
        _ = vm.receiveForward(OutgoingAttachments(files: [prepared]))
        let stored = try XCTUnwrap(vm.messages.last?.files?.first)
        let url = Attachments.url(for: stored, in: vm.imagesFolder)

        let first = vm.requestMessages()
        XCTAssertTrue(first.contains { $0.content.contains("ORIGINAL") }, "\(first.map(\.content))")

        // Change the file behind the message's back, then build the request again.
        try Data("CHANGED".utf8).write(to: url)
        let second = vm.requestMessages()
        XCTAssertTrue(second.contains { $0.content.contains("ORIGINAL") },
                      "the text was rebuilt instead of reused: \(second.map(\.content))")
        XCTAssertFalse(second.contains { $0.content.contains("CHANGED") })
    }

    /// A message without attachments takes the same path and must not gain a cached entry.
    func testPlainMessagesAreUnaffected() async throws {
        let provider = RecordingProvider(pieces: ["ok"])
        let vm = ChatViewModel(bot: bot, storage: storage, provider: provider, model: "m")
        vm.send(text: "hello")
        await vm.waitForReply()
        XCTAssertTrue(vm.requestMessages().contains { $0.content == "hello" })
    }
}
