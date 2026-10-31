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
        let g = try host.createGroup(name: "Crew", memberIDs: [a.id, b.id])
        let chat = host.groupChat(for: g.id)!
        XCTAssertNil(chat.attachImage(data: png(40, 40)))
        chat.send(text: "look")
        await chat.waitUntilIdle()
        XCTAssertEqual(p.requests.count, 2)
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
