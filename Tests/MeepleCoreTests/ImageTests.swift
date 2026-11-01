import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MeepleCore

@MainActor
final class ImageTests: XCTestCase {
    var root: URL!
    var app: AppModel!

    override func setUp() async throws {
        root = try makeTempRoot()
        app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in RecordingProvider(pieces: ["I see it"]) }
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// A solid-colour picture of the given size, as PNG data (with or without transparency).
    func png(_ w: Int, _ h: Int, alpha: Bool = false) -> Data {
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)!
        ctx.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.4, alpha: alpha ? 0.5 : 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    func size(of data: Data) -> (Int, Int) {
        let src = CGImageSourceCreateWithData(data as CFData, nil)!
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        return (p[kCGImagePropertyPixelWidth] as! Int, p[kCGImagePropertyPixelHeight] as! Int)
    }

    func testBigPictureIsShrunkAndSmallOneIsNot() throws {
        let big = try ImageStore.prepare(png(3000, 1500))
        XCTAssertEqual(big.mimeType, "image/jpeg")
        let (w, h) = size(of: big.data)
        XCTAssertEqual(max(w, h), ImageStore.maxPixel)
        XCTAssertEqual(Double(w) / Double(h), 2, accuracy: 0.05)
        let small = try ImageStore.prepare(png(200, 100))
        XCTAssertEqual(size(of: small.data).0, 200)
    }

    func testTransparentPictureStaysPNG() throws {
        XCTAssertEqual(try ImageStore.prepare(png(50, 50, alpha: true)).mimeType, "image/png")
    }

    func testNonImagesAreRefused() {
        XCTAssertThrowsError(try ImageStore.prepare(Data("hello".utf8))) { XCTAssertEqual($0 as? ImageError, .notAnImage) }
        XCTAssertThrowsError(try ImageStore.prepare(Data(count: ImageStore.maxInputBytes + 1))) { XCTAssertEqual($0 as? ImageError, .tooBig) }
    }

    func testPictureIsSentToTheModelAndSavedWithTheChat() async throws {
        let bot = try app.createBot(name: "Ann", job: "")
        let rec = RecordingProvider(pieces: ["I see it"])
        let chat = app.chat(for: bot.id)!
        chat.provider = rec
        XCTAssertNil(chat.attachImage(data: png(64, 64)))
        XCTAssertEqual(chat.pendingImages.count, 1)
        chat.draft = ""
        chat.send()                       // a picture alone is enough to send
        await chat.waitForReply()
        let sent = rec.requests.first!.messages.last { $0.role == .user }!
        XCTAssertEqual(sent.images?.count, 1)
        XCTAssertNotNil(sent.images?.first?.data)
        // On the wire it is an image_url part with a data URL.
        let wire = OpenAICompatibleProvider.wireMessage(sent).jsonString
        XCTAssertTrue(wire.contains("image_url"))
        XCTAssertTrue(wire.contains("data:image/jpeg;base64,"))
        XCTAssertTrue(chat.pendingImages.isEmpty)
        // Saved: the chat file holds the file name, not the picture, and the file exists.
        let saved = try XCTUnwrap(chat.messages.first?.images?.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ImageStore.url(for: saved, in: chat.imagesFolder).path))
        let line = try String(contentsOf: app.storage.chatFile(bot.id), encoding: .utf8)
        XCTAssertTrue(line.contains(saved.fileName))
        XCTAssertFalse(line.contains("base64"))
        let reloaded = MeepleStorage.self
        _ = reloaded
        XCTAssertEqual(try app.storage.loadMessages(botID: bot.id).first?.images?.first?.fileName, saved.fileName)
    }

    func testLimitsAndRemoving() throws {
        let bot = try app.createBot(name: "Ann", job: "")
        let chat = app.chat(for: bot.id)!
        for _ in 0..<ImageStore.maxImagesPerMessage { XCTAssertNil(chat.attachImage(data: png(10, 10))) }
        XCTAssertEqual(chat.attachImage(data: png(10, 10)), ImageError.tooMany.localizedDescription)
        let first = chat.pendingImages[0]
        chat.removePendingImage(first.id)
        XCTAssertEqual(chat.pendingImages.count, ImageStore.maxImagesPerMessage - 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ImageStore.url(for: first, in: chat.imagesFolder).path))
        XCTAssertNotNil(chat.attachImage(data: Data("nope".utf8)))
    }

    func testOnlyTheNewestPicturesAreResent() throws {
        let folder = root.appendingPathComponent("imgs")
        var msgs: [ChatMessage] = []
        for i in 0..<5 {
            let img = try ImageStore.save(png(20, 20), in: folder)
            msgs.append(ChatMessage(role: .user, content: "m\(i)", images: [img]))
        }
        let out = ImageStore.forSending(msgs, folder: folder)
        XCTAssertEqual(out.filter { $0.images != nil }.count, ImageStore.resendLimit)
        XCTAssertNil(out[0].images)
        XCTAssertTrue(out[0].content.contains("attached here"))
        XCTAssertNotNil(out[4].images?.first?.data)
    }

    func testFileNameCannotEscapeTheFolder() {
        let folder = URL(fileURLWithPath: "/tmp/x")
        let evil = ImageAttachment(fileName: "../../etc/passwd", mimeType: "image/png")
        XCTAssertEqual(ImageStore.url(for: evil, in: folder).path, "/tmp/x/passwd")
    }

    func testGroupChatSendsPicturesToEveryBot() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let host = AppModel(storage: app.storage, secrets: InMemorySecretStore()) { _, _ in p }
        let a = try host.createBot(name: "Ann", job: "")
        let b = try host.createBot(name: "Ben", job: "")
        let g = try host.createGroup(name: "Crew", memberIDs: [a.id, b.id], replyMode: .everyone)
        let chat = host.groupChat(for: g.id)!
        XCTAssertNil(chat.attachImage(data: png(40, 40)))
        chat.send(text: "look")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.requests.count, 4, "two private plans, then two replies")
        for r in p.requests {
            let user = r.messages.last { $0.role == .user && $0.content.hasPrefix("You:") }!
            XCTAssertEqual(user.images?.count, 1)
            XCTAssertNotNil(user.images?.first?.data)
        }
        XCTAssertEqual(host.storage.loadGroupMessages(g.id).first?.images?.count, 1)
        host.deleteGroup(id: g.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: host.storage.groupImagesFolder(g.id).path))
    }
}

@MainActor
final class ThinkingToolTests: XCTestCase {
    var root: URL!
    override func setUp() async throws { root = try makeTempRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func run(model: String, level: String) async throws -> (ScriptedProvider, ChatViewModel) {
        let provider = ScriptedProvider(rounds: [[.toolCalls([ToolCall(id: "t1", name: "set_thinking", arguments: #"{"level":"\#(level)"}"#)])]])
        let app = AppModel(storage: try MeepleStorage(root: root.appendingPathComponent(UUID().uuidString)), secrets: InMemorySecretStore()) { _, _ in provider }
        let bot = try app.createBot(name: "Ann\(UUID().uuidString.prefix(4))", job: "")
        let chat = app.chat(for: bot.id)!
        chat.model = model
        chat.provider = provider
        chat.send(text: "Solve this hard thing")
        await chat.waitForReply()
        return (provider, chat)
    }

    func testEffortModelsDoNotGetTheTool() async throws {
        let (p, chat) = try await run(model: "o3-mini", level: "high")
        // Models with their own effort setting don't get the tool.
        XCTAssertFalse(p.requests[0].tools.contains { $0.name == "set_thinking" })
        XCTAssertFalse(p.requests[0].messages[0].content.contains("set_thinking"))
        XCTAssertNotNil(p.requests[0].reasoningEffort)
        XCTAssertNil(chat.thinkingOverride)
    }

    func testModelsWithoutAnEffortSettingAreAskedInThePromptInstead() async throws {
        let (p, _) = try await run(model: "grok-4", level: "high")
        XCTAssertTrue(p.requests[0].tools.contains { $0.name == "set_thinking" })
        XCTAssertNil(p.requests[1].reasoningEffort)
        XCTAssertFalse(p.requests[0].messages[0].content.contains("step by step before you answer"))
        XCTAssertTrue(p.requests[1].messages[0].content.contains("step by step before you answer"))
        let result = p.requests[1].messages.last { $0.role == .tool }?.content ?? ""
        XCTAssertTrue(result.contains("no effort dial"))
    }

    func testChoiceEndsWithTheNextUserMessageAndBadLevelsAreRefused() async throws {
        let (p, chat) = try await run(model: "grok-4", level: "high")
        chat.send(text: "thanks")
        XCTAssertNil(chat.thinkingOverride)
        await chat.waitForReply()
        let (_, bad) = try await run(model: "grok-4", level: "extreme")
        XCTAssertNil(bad.thinkingOverride)
        _ = p
    }

    func testAutoAddsNothingForPlainModels() {
        XCTAssertNil(ThinkingLevel.auto.promptGuidance(model: "grok-4"))
        XCTAssertNil(ThinkingLevel.high.promptGuidance(model: "o3-mini"))
        XCTAssertNotNil(ThinkingLevel.low.promptGuidance(model: "grok-4"))
    }
}

@MainActor
final class ReplyAndReactionTests: XCTestCase {
    var root: URL!
    override func setUp() async throws { root = try makeTempRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testQuoteIsOneShortLine() {
        let q = ReplyQuote.make(name: "Ann", text: "line one\nline two")!
        XCTAssertEqual(q.text, "line one line two")
        let long = ReplyQuote.make(name: "Ann", text: String(repeating: "word ", count: 80))!
        XCTAssertLessThanOrEqual(long.text.count, ReplyQuote.maxLength + 1)
        XCTAssertTrue(long.text.hasSuffix("…"))
        XCTAssertEqual(ReplyQuote.make(name: "Ann", text: "", hasPictures: true)?.text, "Picture")
        XCTAssertNil(ReplyQuote.make(name: "Ann", text: "  "))
    }

    func testReplyIsSavedAndTheModelSeesWhichMessageWasMeant() async throws {
        let rec = RecordingProvider(pieces: ["ok"])
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in rec }
        let bot = try app.createBot(name: "Ann", job: "")
        let chat = app.chat(for: bot.id)!
        chat.provider = rec
        chat.send(text: "first")
        await chat.waitForReply()
        let answer = chat.messages.last { $0.role == .assistant }!
        chat.startReply(to: answer)
        XCTAssertEqual(chat.replyingTo?.name, "Ann")
        chat.send(text: "and this?")
        XCTAssertNil(chat.replyingTo)
        await chat.waitForReply()
        let sent = rec.requests.last!.messages.last { $0.role == .user }!
        XCTAssertTrue(sent.content.hasPrefix("(In reply to Ann: “ok”)"))
        XCTAssertTrue(sent.content.hasSuffix("and this?"))
        // The chat itself keeps the plain text plus the quote.
        let mine = chat.messages.last { $0.role == .user }!
        XCTAssertEqual(mine.content, "and this?")
        XCTAssertEqual(mine.replyTo?.text, "ok")
        XCTAssertEqual(mine.replyTo?.botID, bot.id)
        XCTAssertEqual(try app.storage.loadMessages(botID: bot.id).last { $0.role == .user }?.replyTo?.text, "ok")
    }

    func testReactionsToggleAndAreSaved() async throws {
        let rec = RecordingProvider(pieces: ["hi"])
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in rec }
        let bot = try app.createBot(name: "Ann", job: "")
        let chat = app.chat(for: bot.id)!
        chat.provider = rec
        chat.send(text: "yo")
        await chat.waitForReply()
        let id = chat.messages.last { $0.role == .assistant }!.id
        chat.react(to: id, with: "🎉")
        XCTAssertEqual(chat.messages.first { $0.id == id }?.reaction, "🎉")
        XCTAssertEqual(try app.storage.loadMessages(botID: bot.id).first { $0.id == id }?.reaction, "🎉")
        chat.react(to: id, with: "👍")
        XCTAssertEqual(chat.messages.first { $0.id == id }?.reaction, "👍")
        chat.react(to: id, with: "👍")
        XCTAssertNil(chat.messages.first { $0.id == id }?.reaction)
        // Reactions never go to the model.
        chat.react(to: id, with: "❤️")
        chat.send(text: "again")
        await chat.waitForReply()
        XCTAssertFalse(rec.requests.last!.messages.contains { $0.content.contains("❤️") })
    }

    func testGroupReplyAndReaction() async throws {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        let a = try app.createBot(name: "Ann", job: "")
        let b = try app.createBot(name: "Ben", job: "")
        let g = try app.createGroup(name: "Crew", memberIDs: [a.id, b.id])
        let chat = app.groupChat(for: g.id)!
        chat.send(text: "hello")
        await chat.waitUntilIdle()
        let annMsg = chat.messages.first { $0.senderName == "Ann" }!
        chat.startReply(to: annMsg)
        chat.send(text: "@Ben what do you think?")
        await chat.waitUntilIdle()
        let benRequest = p.requests.last { $0.messages[0].content.contains("You are Ben,") }!
        XCTAssertTrue(benRequest.messages.contains { $0.content.contains("(In reply to Ann: “Hi from Ann”)") })
        chat.react(to: annMsg.id, with: "😂")
        XCTAssertEqual(app.storage.loadGroupMessages(g.id).first { $0.id == annMsg.id }?.reaction, "😂")
        XCTAssertEqual(app.storage.loadGroupMessages(g.id).last { $0.isUser }?.replyTo?.name, "Ann")
        XCTAssertEqual(app.storage.loadGroupMessages(g.id).last { $0.isUser }?.replyTo?.botID, a.id)
    }

    func testOldMessagesWithoutTheseFieldsStillLoad() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","role":"user","content":"hi","date":788918400}"#
        let m = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        XCTAssertNil(m.reaction)
        XCTAssertNil(m.replyTo)
    }
}

@MainActor
final class PostToGroupTests: XCTestCase {
    var root: URL!
    override func setUp() async throws { root = try makeTempRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func makeApp() throws -> (AppModel, Bot, Bot, Bot, GroupChat) {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        let a = try app.createBot(name: "Ann", job: "")
        let b = try app.createBot(name: "Ben", job: "")
        let outsider = try app.createBot(name: "Zed", job: "")
        let g = try app.createGroup(name: "Crew", memberIDs: [a.id, b.id])
        return (app, a, b, outsider, g)
    }

    func testToolOnlyOfferedToBotsInAGroup() throws {
        let (app, a, _, outsider, _) = try makeApp()
        XCTAssertTrue(app.chat(for: a.id)!.offeredTools.contains { $0.name == "post_to_group" })
        XCTAssertTrue(app.chat(for: a.id)!.offeredTools.first { $0.name == "post_to_group" }!.description.contains("Crew"))
        XCTAssertFalse(app.chat(for: outsider.id)!.offeredTools.contains { $0.name == "post_to_group" })
    }

    func testPlainPostAppearsAsTheBotAndTheGroupGetsATurn() async throws {
        let (app, a, b, _, g) = try makeApp()
        let result = app.teamPost(from: a.id, toGroup: "crew", text: "Build is green, deploy at five.")
        XCTAssertTrue(result.hasPrefix("Posted") && result.contains("may answer"), result)
        let vm = app.groupChat(for: g.id)!
        await vm.waitUntilIdle()
        XCTAssertEqual(vm.messages.first?.text, "Build is green, deploy at five.")
        XCTAssertEqual(vm.messages.first?.senderBotID, a.id)
        XCTAssertEqual(vm.messages.dropFirst().map(\.senderBotID), [b.id], "the other member gets one turn")
        XCTAssertEqual(app.storage.loadGroupMessages(g.id).count, 2)
    }

    func testMentionedMemberAnswersABotPostOnce() async throws {
        let (app, a, b, _, g) = try makeApp()
        let result = app.teamPost(from: a.id, toGroup: "Crew", text: "@Ben can you check this?")
        XCTAssertTrue(result.hasPrefix("Posted") && result.contains("Ben"), result)
        let vm = app.groupChat(for: g.id)!
        await vm.waitUntilIdle()
        XCTAssertEqual(vm.messages.filter { $0.senderBotID == b.id }.count, 1, "the pinged bot gets one turn")
        XCTAssertEqual(vm.messages.count, 2)
    }

    func testWithPingingOffMentionsDontRouteButTheGroupStillGetsATurn() async throws {
        let (app, a, b, _, g) = try makeApp()
        try app.setBotsCanPing(false)
        let result = app.teamPost(from: a.id, toGroup: "Crew", text: "@Ben can you check this?")
        XCTAssertTrue(result.hasPrefix("Posted") && result.contains("can't ping"), result)
        let vm = app.groupChat(for: g.id)!
        await vm.waitUntilIdle()
        XCTAssertEqual(vm.messages.filter { $0.senderBotID == b.id }.count, 1)
        XCTAssertEqual(vm.messages.count, 2)
    }

    func testNonMembersAndUnknownGroupsAreRefused() throws {
        let (app, a, _, outsider, g) = try makeApp()
        XCTAssertTrue(app.teamPost(from: outsider.id, toGroup: "Crew", text: "hi").hasPrefix("Not posted"))
        let unknown = app.teamPost(from: a.id, toGroup: "Nope", text: "hi")
        XCTAssertTrue(unknown.hasPrefix("Not posted") && unknown.contains("Crew"), unknown)
        XCTAssertTrue(app.groupChat(for: g.id)!.messages.isEmpty)
    }

    func testPostsPerHourAreLimited() throws {
        let (app, a, _, _, g) = try makeApp()
        for i in 0..<GroupChatViewModel.postsPerHour {
            XCTAssertTrue(app.teamPost(from: a.id, toGroup: "Crew", text: "post \(i)").hasPrefix("Posted"))
        }
        XCTAssertTrue(app.teamPost(from: a.id, toGroup: "Crew", text: "one too many").hasPrefix("Not posted"))
        XCTAssertEqual(app.groupChat(for: g.id)!.messages.count, GroupChatViewModel.postsPerHour)
    }
}

@MainActor
final class GroupUnreadAndOnlineTests: XCTestCase {
    var root: URL!
    override func setUp() async throws { root = try makeTempRoot() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func makeApp() throws -> (AppModel, Bot, GroupChat) {
        let p = GroupScriptProvider { name, _ in "Hi from \(name)" }
        let app = AppModel(storage: try MeepleStorage(root: root), secrets: InMemorySecretStore()) { _, _ in p }
        let a = try app.createBot(name: "Ann", job: "")
        let b = try app.createBot(name: "Ben", job: "")
        let g = try app.createGroup(name: "Crew", memberIDs: [a.id, b.id])
        app.setPresence(windowVisible: true, appActive: true)
        return (app, a, g)
    }

    func testNewBotMessageInAnotherChatMarksTheGroupUnreadUntilOpened() async throws {
        let (app, a, g) = try makeApp()
        app.selectGroup(nil)
        _ = app.teamPost(from: a.id, toGroup: "Crew", text: "news")
        XCTAssertTrue(app.groups.first { $0.id == g.id }!.hasUnread)
        XCTAssertTrue(app.storage.loadGroups().first { $0.id == g.id }!.hasUnread)
        XCTAssertEqual(app.activity.unread, 1)
        app.selectGroup(g.id)
        XCTAssertFalse(app.groups.first { $0.id == g.id }!.hasUnread)
        XCTAssertFalse(app.storage.loadGroups().first { $0.id == g.id }!.hasUnread)
    }

    func testMessageInTheOpenGroupIsNotUnread() async throws {
        let (app, a, g) = try makeApp()
        app.selectGroup(g.id)
        _ = app.teamPost(from: a.id, toGroup: "Crew", text: "news")
        XCTAssertFalse(app.groups.first { $0.id == g.id }!.hasUnread)
        // But if the window isn't in front, it still counts.
        app.setPresence(windowVisible: true, appActive: false)
        _ = app.teamPost(from: a.id, toGroup: "Crew", text: "more news")
        XCTAssertTrue(app.groups.first { $0.id == g.id }!.hasUnread)
    }

    func testOldGroupFilesWithoutTheFlagStillLoad() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","name":"Old","memberIDs":[],"createdAt":788918400}"#
        let g = try JSONDecoder().decode(GroupChat.self, from: Data(json.utf8))
        XCTAssertFalse(g.hasUnread)
    }

    func testBotsInAGroupReplyShowOnlineInTheSidebarState() async throws {
        let (app, _, g) = try makeApp()
        let vm = app.groupChat(for: g.id)!
        var seen = Set<UUID>()
        let cancel = app.$groupTypingBots.sink { seen.formUnion($0) }
        vm.send(text: "hello everyone")
        await vm.waitUntilIdle()
        cancel.cancel()
        XCTAssertEqual(seen.count, 2)
        XCTAssertTrue(app.groupTypingBots.isEmpty)
    }
}
