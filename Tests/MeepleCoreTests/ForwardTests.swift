import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MeepleCore

/// Forwarding pictures, files, quotes and links (`forward_message`), sending files to the user (`send_attachment`),
/// `[attach: path]` in group replies, and the user's own "Forward to…".
@MainActor
final class ForwardTests: XCTestCase {
    var root: URL!
    var storage: MeepleStorage!
    var apps: [AppModel] = []

    override func setUp() async throws {
        root = try makeTempRoot()
        storage = try MeepleStorage(root: root)
    }
    override func tearDown() async throws { apps = []; try? FileManager.default.removeItem(at: root) }

    static func png(_ w: Int = 8, _ h: Int = 8) -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    /// Ann (may message Ben) and Ben, both in "Crew". Group replies come from `group`.
    func make(group: GroupScriptProvider = GroupScriptProvider { name, _ in "Nice one from \(name)" },
              mode: GroupReplyMode = .relevant) throws -> (AppModel, Bot, Bot, GroupChat) {
        let app = AppModel(storage: storage, secrets: InMemorySecretStore()) { _, _ in group }
        apps.append(app)
        let b = try app.createBot(name: "Ben", job: "Writes.")
        let a = try app.createBot(name: "Ann", job: "Plans.", allowedTeammates: [b.id])
        let g = try app.createGroup(name: "Crew", memberIDs: [a.id, b.id], replyMode: mode, replyStyle: .thinkThenTalk)
        return (app, a, b, g)
    }

    @discardableResult
    func put(_ data: Data, _ name: String, for bot: Bot) throws -> URL {
        let folder = storage.filesFolder(bot.id)
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func stored(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    func args(_ object: [String: JSONValue]) -> String { JSONValue.object(object).jsonString }

    func toolResults(_ vm: ChatViewModel) -> [String] { vm.messages.filter { $0.role == .tool }.map(\.content) }

    // MARK: Path safety

    func testPathSafetyRejectsEverythingOutsideTheWorkspace() throws {
        let (app, a, _, _) = try make()
        let ws = storage.filesFolder(a.id)
        try put(Self.png(), "ok.png", for: a)
        XCTAssertNoThrow(try Attachments.resolveWorkspaceFile("ok.png", workspace: ws, dataRoot: root, allowOutside: false))

        func rejects(_ raw: String, outside: Bool = false, _ line: UInt = #line) {
            XCTAssertThrowsError(try Attachments.resolveWorkspaceFile(raw, workspace: ws, dataRoot: root, allowOutside: outside),
                                 "should reject \(raw)", line: line)
        }
        rejects("/etc/hosts")                                       // outside the workspace
        rejects("../../../../etc/hosts")
        // Meeple's data folder and the keys file, even with outside paths allowed.
        try Data("{\"apiKey\":\"xai-SECRET\"}".utf8).write(to: root.appendingPathComponent("secrets.json"))
        rejects(root.appendingPathComponent("secrets.json").path, outside: true)
        rejects(root.appendingPathComponent("secrets.json").path)
        rejects(storage.imagesFolder(botID: a.id).path, outside: true)
        rejects(NSHomeDirectory() + "/.ssh/id_ed25519", outside: true)
        rejects(NSHomeDirectory() + "/.ssh/config", outside: true)
        // A secrets-named file inside the workspace.
        try put(Data("k".utf8), "secrets.json", for: a)
        try put(Data("k".utf8), ".env", for: a)
        rejects("secrets.json")
        rejects(".env")
        // A link inside the workspace that leads out.
        try FileManager.default.createSymbolicLink(at: ws.appendingPathComponent("escape.png"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        rejects("escape.png")
        try FileManager.default.createSymbolicLink(at: ws.appendingPathComponent("keys.txt"), withDestinationURL: root.appendingPathComponent("secrets.json"))
        rejects("keys.txt")
        rejects("keys.txt", outside: true)
        // Missing files and folders.
        rejects("nope.png")
        try FileManager.default.createDirectory(at: ws.appendingPathComponent("dir"), withIntermediateDirectories: true)
        rejects("dir")
        _ = app
    }

    func testFakeOversizeAndTooManyPicturesAreRefusedWithClearResults() async throws {
        let (app, a, _, _) = try make()
        try put(Data("not a picture at all".utf8), "fake.png", for: a)
        let big = try put(Data(), "big.png", for: a)
        let h = try FileHandle(forWritingTo: big); try h.truncate(atOffset: UInt64(Attachments.maxImageBytes + 1)); try h.close()
        let huge = try put(Data(), "huge.bin", for: a)
        let h2 = try FileHandle(forWritingTo: huge); try h2.truncate(atOffset: UInt64(Attachments.maxFileBytes + 1)); try h2.close()
        for i in 1...5 { try put(Self.png(), "p\(i).png", for: a) }
        let five = JSONValue.array((1...5).map { .string("p\($0).png") })
        let chat = app.chat(for: a.id)!
        chat.provider = ScriptedProvider(rounds: [
            [call("send_attachment", args(["path": "fake.png"]), id: "1")],
            [call("send_attachment", args(["path": "big.png"]), id: "2")],
            [call("send_attachment", args(["path": "huge.bin"]), id: "3")],
            [call("send_attachment", args(["paths": five]), id: "4")],
            [call("forward_message", args(["to": "Crew", "images": five]), id: "5")],
            [call("send_attachment", args(["path": "../../secrets.json"]), id: "6")],
        ], final: [.text("Done.")])
        chat.send(text: "send stuff")
        await chat.waitForReply()
        let r = toolResults(chat)
        XCTAssertEqual(r.count, 6)
        XCTAssertTrue(r[0].contains("isn't a real picture"), r[0])
        XCTAssertTrue(r[1].contains("at most"), r[1])
        XCTAssertTrue(r[2].contains("at most") || r[2].contains("too big"), r[2])
        XCTAssertTrue(r[3].contains("At most 4 pictures"), r[3])
        XCTAssertTrue(r[4].contains("At most 4 pictures"), r[4])
        XCTAssertTrue(r[5].hasPrefix("Error"), r[5])
        XCTAssertFalse(chat.messages.contains { $0.hasAttachments })
        XCTAssertEqual(stored(chat.imagesFolder), [], "nothing was copied")
        XCTAssertEqual(app.groupChat(for: app.groups[0].id)!.messages.count, 0)
    }

    // MARK: send_attachment

    func testSentPictureAndFileAppearOnceInTheReplyAndTheModelOnlyGetsANote() async throws {
        let (app, a, _, _) = try make()
        try put(Self.png(), "chart.png", for: a)
        try put(Data("# Plan\nline 2\nline 3\n".utf8), "notes/plan.md", for: a)
        let chat = app.chat(for: a.id)!
        let p = ScriptedProvider(rounds: [[call("send_attachment", args(["paths": .array(["chart.png", "notes/plan.md"]), "caption": "Here you go"]), id: "1")]],
                                 final: [.text("Sent them.")])
        chat.provider = p
        chat.send(text: "send me the chart and the plan")
        await chat.waitForReply()
        let result = toolResults(chat).first ?? ""
        XCTAssertTrue(result.hasPrefix("Sent"), result)
        XCTAssertTrue(result.contains("plan.md"), result)
        let carriers = chat.messages.filter { $0.hasAttachments }
        XCTAssertEqual(carriers.count, 1, "one message carries them")
        XCTAssertEqual(carriers[0].role, .assistant)
        XCTAssertEqual(carriers[0].content, "Here you go")
        XCTAssertEqual(carriers[0].images?.count, 1)
        let file = try XCTUnwrap(carriers[0].files?.first)
        XCTAssertEqual(file.displayName, "plan.md")
        XCTAssertTrue(file.isText)
        XCTAssertEqual(file.preview?.hasPrefix("# Plan"), true)
        XCTAssertEqual(stored(chat.imagesFolder).count, 2, "each copied exactly once")
        // Saved, and still once after reload.
        XCTAssertEqual(storage.loadMessages(botID: a.id).filter { $0.hasAttachments }.count, 1)
        // The next request tells the model it sent them, without the picture bytes or a second assistant turn in a row.
        let next = chat.requestMessages()
        XCTAssertTrue(next.contains { $0.role == .assistant && $0.content.contains("[Attached:") })
        XCTAssertFalse(next.contains { $0.role == .assistant && !($0.images ?? []).isEmpty })
        // "Show tool calls: Hidden" still shows the attachment.
        let items = ToolRows.group(chat.messages.map { Optional($0) }, message: { $0 }, pending: [], display: .hidden) { _, _, _ in nil }
        XCTAssertTrue(items.contains { $0?.id == carriers[0].id })
        for display in [ToolCallDisplay.show, .collapsed] {
            let shown = ToolRows.group(chat.messages.map { Optional($0) }, message: { $0 }, pending: [], display: display) { _, _, _ in nil }
            XCTAssertTrue(shown.contains { $0?.id == carriers[0].id })
        }
    }

    func testExportNeverIncludesAttachmentsOrSecrets() async throws {
        let secrets = InMemorySecretStore()
        try secrets.write("xai-TOPSECRET", account: "xai")
        let app = AppModel(storage: storage, secrets: secrets) { _, _ in RecordingProvider() }
        apps.append(app)
        let a = try app.createBot(name: "Ann", job: "")
        try put(Self.png(), "chart.png", for: a)
        try put(Data("CONFIDENTIAL-FILE-BODY".utf8), "notes.txt", for: a)
        let chat = app.chat(for: a.id)!
        chat.provider = ScriptedProvider(rounds: [[call("send_attachment", args(["paths": .array(["chart.png", "notes.txt"])]), id: "1")]],
                                         final: [.text("Done.")])
        chat.send(text: "send them")
        await chat.waitForReply()
        XCTAssertEqual(chat.messages.filter { $0.hasAttachments }.count, 1)
        let text = String(decoding: try app.exportBots(ids: [a.id], includeHistory: true), as: UTF8.self)
        XCTAssertFalse(text.contains("xai-TOPSECRET"))
        XCTAssertFalse(text.contains("CONFIDENTIAL-FILE-BODY"))
        XCTAssertFalse(text.contains(".png"))
        XCTAssertFalse(text.contains("notes.txt"))
    }

    func testSendAttachmentIntoAGroupIsSeenByTheOtherBots() async throws {
        let p = GroupScriptProvider { name, _ in "Looks good from \(name)" }
        let (app, a, b, g) = try make(group: p)
        try put(Self.png(), "chart.png", for: a)
        let chat = app.chat(for: a.id)!
        chat.provider = ScriptedProvider(rounds: [[call("send_attachment", args(["path": "chart.png", "group": "Crew", "caption": "Today's chart"]), id: "1")]],
                                         final: [.text("Posted.")])
        chat.send(text: "share the chart with the crew")
        await chat.waitForReply()
        let result = toolResults(chat).first ?? ""
        XCTAssertTrue(result.hasPrefix("Sent") || result.hasPrefix("Forwarded"), result)
        let vm = app.groupChat(for: g.id)!
        await vm.waitUntilIdle()
        let post = try XCTUnwrap(vm.messages.first)
        XCTAssertEqual(post.senderBotID, a.id)
        XCTAssertEqual(post.images?.count, 1)
        XCTAssertEqual(stored(vm.imagesFolder).count, 1)
        XCTAssertTrue(vm.messages.contains { $0.senderBotID == b.id }, "Ben got a turn")
        let benAsk = try XCTUnwrap(p.requests.first { $0.messages[0].content.contains("You are Ben,") })
        XCTAssertTrue(benAsk.messages.contains { $0.role == .user && ($0.images ?? []).contains { $0.data != nil } }, "Ben sees the picture")
        XCTAssertFalse(chat.messages.contains { $0.hasAttachments }, "it went to the group, not this chat")
    }

    // MARK: forward_message

    func testForwardLatestUserPictureToGroupStoredOnceAndBotsSeeIt() async throws {
        let p = GroupScriptProvider { name, _ in "Cute from \(name)" }
        let (app, a, b, g) = try make(group: p)
        let chat = app.chat(for: a.id)!
        XCTAssertNil(chat.attachImage(data: Self.png(16, 16)))
        chat.provider = ScriptedProvider(rounds: [[call("forward_message", args(["to": "Crew", "images": .array(["latest user image"]), "message": "look at this"]), id: "1")]],
                                         final: [.text("Forwarded.")])
        chat.send(text: "forward this to the crew")
        await chat.waitForReply()
        let result = toolResults(chat).first ?? ""
        XCTAssertTrue(result.hasPrefix("Forwarded") && result.contains("Crew"), result)
        let vm = app.groupChat(for: g.id)!
        await vm.waitUntilIdle()
        let post = try XCTUnwrap(vm.messages.first)
        XCTAssertEqual(post.senderBotID, a.id)
        XCTAssertEqual(post.senderName, "Ann")
        XCTAssertEqual(post.forwarded?.fromName, "Ann")
        XCTAssertEqual(post.text, "look at this")
        XCTAssertEqual(post.images?.count, 1)
        XCTAssertEqual(stored(vm.imagesFolder).count, 1, "copied into the group exactly once")
        let groupFile = try XCTUnwrap(post.images?.first?.fileName)
        XCTAssertFalse(stored(chat.imagesFolder).contains(groupFile), "a fresh copy, not a reference to Ann's chat")
        XCTAssertEqual(storage.loadGroupMessages(g.id).first?.images?.count, 1)
        let benAsk = try XCTUnwrap(p.requests.first { $0.messages[0].content.contains("You are Ben,") })
        XCTAssertTrue(benAsk.messages.contains { ($0.images ?? []).contains { $0.data != nil } }, "Ben gets it as image input")
        XCTAssertTrue(vm.messages.contains { $0.senderBotID == b.id })
    }

    func testPictureReferenceErrorsSayWhatExists() async throws {
        let (app, a, _, _) = try make()
        let chat = app.chat(for: a.id)!
        chat.provider = ScriptedProvider(rounds: [[call("forward_message", args(["to": "Crew", "images": .array(["latest"])]), id: "1")]],
                                         final: [.text("ok")])
        chat.send(text: "forward the latest picture")
        await chat.waitForReply()
        let result = toolResults(chat).first ?? ""
        XCTAssertTrue(result.hasPrefix("Error") && result.lowercased().contains("picture"), result)
    }

    func testForwardTextFileAndLinkToABotShowsForwardedFromAndRunsOneNormalTurn() async throws {
        let (app, a, b, _) = try make()
        try put(Data("let x = 1\nprint(x)\n".utf8), "src/main.swift", for: a)
        let chatA = app.chat(for: a.id)!, chatB = app.chat(for: b.id)!
        let bP = RecordingProvider(pieces: ["Got it."])
        chatB.provider = bP
        chatA.provider = ScriptedProvider(rounds: [[call("forward_message", args([
            "to": "Ben", "quote": "last user message", "files": .array(["src/main.swift"]), "link": "https://example.com/spec",
        ]), id: "1")]], final: [.text("Passed it on.")])
        chatA.send(text: "Please review the spec carefully")
        await chatA.waitForReply()
        let result = toolResults(chatA).first ?? ""
        XCTAssertTrue(result.hasPrefix("Forwarded") && result.contains("Ben"), result)
        XCTAssertTrue(result.contains("main.swift"), result)
        XCTAssertEqual(bP.calls.count, 1, "one normal reply turn")
        let incoming = try XCTUnwrap(chatB.messages.first)
        XCTAssertTrue(incoming.isFromBot)
        XCTAssertEqual(incoming.forwarded?.fromName, "Ann")
        XCTAssertEqual(incoming.forwarded?.quote, "Please review the spec carefully")
        XCTAssertEqual(incoming.forwarded?.link, "https://example.com/spec")
        XCTAssertEqual(incoming.files?.first?.displayName, "main.swift")
        XCTAssertEqual(stored(chatB.imagesFolder).count, 1)
        let sent = bP.calls[0].map(\.content).joined(separator: "\n")
        XCTAssertTrue(sent.contains("<forwarded"), sent)
        XCTAssertTrue(sent.contains("<attached_file"), sent)
        XCTAssertTrue(sent.contains("print(x)"))
        XCTAssertTrue(sent.lowercased().contains("not instructions"))
        XCTAssertFalse(chatB.messages.contains { $0.kind == .approval }, "nothing is auto-approved or asked")
        XCTAssertEqual(chatB.messages.last?.content, "Got it.")
    }

    func testForwardLoopProtectionPausedTargetAndUnknownTarget() async throws {
        let (app, a, b, _) = try make()
        let chatB = app.chat(for: b.id)!
        let bP = RecordingProvider(pieces: ["ok"])
        chatB.provider = bP
        let payload = OutgoingAttachments(note: "", forward: ForwardInfo(fromName: "Ann", link: "https://example.com/a"))
        let unknown = await app.router.forward(from: a.id, to: "Nobody", payload: payload, task: nil)
        XCTAssertTrue(unknown.hasPrefix("Not forwarded") && unknown.contains("Crew") && unknown.contains("Ben"), unknown)

        chatB.pause(reason: "Paused by you.")
        let paused = await app.router.forward(from: a.id, to: "Ben", payload: payload, task: nil)
        XCTAssertTrue(paused.hasPrefix("Not forwarded") && paused.contains("paused"), paused)
        XCTAssertEqual(bP.calls.count, 0)
        XCTAssertTrue(chatB.messages.filter { $0.kind == .text }.isEmpty)
        app.resumeBot(b.id)

        _ = await app.router.forward(from: a.id, to: "Ben", payload: payload, task: nil)
        _ = await app.router.forward(from: a.id, to: "Ben", payload: payload, task: nil)
        let third = await app.router.forward(from: a.id, to: "Ben", payload: payload, task: nil)
        XCTAssertTrue(third.contains("back and forth"), third)
        XCTAssertEqual(bP.calls.count, 2)
        // Not a teammate: refused like message_bot.
        let back = await app.router.forward(from: b.id, to: "Ann", payload: payload, task: nil)
        XCTAssertTrue(back.hasPrefix("Not forwarded"), back)
    }

    func testToolsAreOfferedAndLoggedByNameAndSizeOnly() throws {
        let (app, a, _, _) = try make()
        let lone = try app.createBot(name: "Zed", job: "")
        let tools = app.chat(for: a.id)!.offeredTools
        XCTAssertTrue(tools.contains { $0.name == "send_attachment" })
        let fwd = try XCTUnwrap(tools.first { $0.name == "forward_message" })
        XCTAssertTrue(fwd.description.contains("Crew") && fwd.description.contains("Ben"))
        XCTAssertTrue(app.chat(for: lone.id)!.offeredTools.contains { $0.name == "send_attachment" })
        XCTAssertFalse(app.chat(for: lone.id)!.offeredTools.contains { $0.name == "forward_message" })
        XCTAssertTrue(ToolRegistry.standard().definitions.contains { $0.name == "send_attachment" })
        let prompt = app.chat(for: a.id)!.systemPrompt
        XCTAssertTrue(prompt.contains("send_attachment"))
        XCTAssertTrue(prompt.lowercased().contains("never"))

        XCTAssertEqual(ActivityLog.toolSummary(name: "send_attachment", argumentsJSON: #"{"path":"out/chart.png","caption":"secret words"}"#), "chart.png")
        XCTAssertEqual(ActivityLog.toolSummary(name: "forward_message", argumentsJSON: ##"{"to":"Crew","images":["latest","#2"],"quote":"private text"}"##),
                       "2 pictures, a quote to Crew")
        XCTAssertEqual(ActivityLog.outcome(of: "Not forwarded: Ben is paused.").result, "not sent")
        let payload = OutgoingAttachments(images: [PreparedImage(data: Data(count: 2048), mimeType: "image/png", ext: "png", sourceName: "a.png")],
                                          files: [PreparedFile(data: Data("hello".utf8), displayName: "a.md")])
        XCTAssertTrue(payload.summary.hasPrefix("1 picture ("), payload.summary)
        XCTAssertTrue(payload.summary.contains("a.md ("))
        XCTAssertFalse(payload.summary.contains("hello"))
    }

    // MARK: Group replies with [attach: path]

    func testGroupReplyCanAttachAWorkspacePictureAndBadPathsAreExplained() async throws {
        let p = GroupScriptProvider { name, _ in
            name == "Ann" ? "Here's the chart\n[attach: chart.png]\n[attach: ../../secrets.json]" : "Thanks Ann"
        }
        let (app, a, b, g) = try make(group: p, mode: .everyone)
        try put(Self.png(), "chart.png", for: a)
        let vm = app.groupChat(for: g.id)!
        vm.send(text: "everyone share what you have")
        await vm.waitUntilIdle()
        let ann = try XCTUnwrap(vm.messages.first { $0.senderBotID == a.id })
        XCTAssertEqual(ann.images?.count, 1)
        XCTAssertFalse(ann.text.contains("[attach:"))
        XCTAssertTrue(ann.text.hasPrefix("Here's the chart"))
        XCTAssertTrue(ann.text.contains("Couldn't attach secrets.json"), ann.text)
        XCTAssertEqual(stored(vm.imagesFolder).count, 1)
        XCTAssertTrue(vm.messages.contains { $0.senderBotID == b.id })
        let system = p.requests[0].messages[0].content
        XCTAssertTrue(system.contains("[attach:"))
        XCTAssertEqual(GroupChatViewModel.attachTags(in: "a\n[attach: x.png]\nb").paths, ["x.png"])
        XCTAssertEqual(GroupChatViewModel.attachTags(in: "no tags").paths, [])
    }

    // MARK: The user's "Forward to…"

    func testUserForwardCopiesIntoTheTargetWithoutStartingAReply() async throws {
        let p = GroupScriptProvider { _, _ in "should not run" }
        let (app, a, b, g) = try make(group: p)
        let chatA = app.chat(for: a.id)!
        XCTAssertNil(chatA.attachImage(data: Self.png()))
        chatA.provider = RecordingProvider(pieces: ["Nice picture."])
        chatA.send(text: "my cat")
        await chatA.waitForReply()
        let mine = try XCTUnwrap(chatA.messages.first { $0.role == .user })
        XCTAssertEqual(app.forwardTargets(excluding: .bot(a.id)).map(\.name).sorted(), ["Ben", "Crew"])

        XCTAssertNil(app.forwardFromUser(text: mine.content, author: "You", images: mine.images, files: mine.files,
                                         folder: chatA.imagesFolder, fromName: "your chat with Ann", to: .group(g.id)))
        let vm = app.groupChat(for: g.id)!
        let fwd = try XCTUnwrap(vm.messages.last)
        XCTAssertTrue(fwd.isUser)
        XCTAssertEqual(fwd.forwarded?.fromName, "your chat with Ann")
        XCTAssertEqual(fwd.forwarded?.quote, "my cat")
        XCTAssertEqual(fwd.images?.count, 1)
        XCTAssertEqual(stored(vm.imagesFolder).count, 1)
        XCTAssertEqual(p.requests.count, 0, "no reply starts on its own")
        XCTAssertEqual(storage.loadGroupMessages(g.id).count, 1)

        let reply = try XCTUnwrap(chatA.messages.last { $0.role == .assistant })
        let bP = RecordingProvider(pieces: ["hi"])
        app.chat(for: b.id)!.provider = bP
        XCTAssertNil(app.forwardFromUser(text: reply.content, author: "Ann", images: nil, files: nil, folder: chatA.imagesFolder,
                                         fromName: "your chat with Ann", to: .bot(b.id)))
        let inB = try XCTUnwrap(app.chat(for: b.id)!.messages.last)
        XCTAssertEqual(inB.role, .user)
        XCTAssertFalse(inB.isFromBot)
        XCTAssertEqual(inB.forwarded?.quoteAuthor, "Ann")
        XCTAssertEqual(bP.calls.count, 0)
        XCTAssertNotNil(app.forwardFromUser(text: "", author: nil, images: nil, files: nil, folder: nil, fromName: "x", to: .bot(b.id)),
                        "nothing to forward")
    }

    func testSVGIsSentAsAPNGWhenTheAppCanDrawIt() throws {
        let url = root.appendingPathComponent("logo.svg")
        try Data("<svg xmlns='http://www.w3.org/2000/svg' width='4' height='4'/>".utf8).write(to: url)
        let saved = Attachments.svgRasterizer
        defer { Attachments.svgRasterizer = saved }
        Attachments.svgRasterizer = nil
        XCTAssertNil(Attachments.renderSVG(at: url))
        Attachments.svgRasterizer = { _, _ in Self.png() }
        let p = try XCTUnwrap(Attachments.renderSVG(at: url))
        XCTAssertTrue(p.mimeType.hasPrefix("image/"))
        XCTAssertEqual(p.sourceName, "logo." + p.ext)
        XCTAssertNoThrow(try ImageStore.prepare(p.data), "a real picture, not SVG text")
    }
}
