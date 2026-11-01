import Foundation

/// Reading the picture and file arguments of `forward_message` and `send_attachment`.
@MainActor
enum AttachmentArguments {
    /// A string or a list of strings.
    static func strings(_ value: JSONValue?) -> [String] {
        switch value {
        case .string(let s)?:
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? [] : [t]
        case .array(let items)?:
            return items.compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        default:
            return []
        }
    }

    /// Chat references ("latest", "#2") or workspace picture files, each checked.
    static func images(_ refs: [String], context: ToolContext) throws -> [PreparedImage] {
        guard refs.count <= Attachments.maxImages else {
            throw ToolError.invalid("At most \(Attachments.maxImages) pictures per message; you gave \(refs.count).")
        }
        return try refs.map { ref in
            if let folder = context.chatImagesFolder,
               let picture = try Attachments.chatPicture(ref, messages: context.chatMessages, folder: folder) {
                return picture
            }
            let url = try Attachments.resolveWorkspaceFile(ref, workspace: context.filesFolder, dataRoot: context.dataRoot)
            return try image(at: url, raw: ref)
        }
    }

    static func image(at url: URL, raw: String) throws -> PreparedImage {
        let ext = url.pathExtension.lowercased()
        if ext == "svg" {
            guard let png = Attachments.renderSVG(at: url) else {
                throw ToolError.invalid("Couldn't draw \(url.lastPathComponent) as a picture. Send it as a file instead.")
            }
            return png
        }
        guard Attachments.imageExtensions.contains(ext) else {
            throw ToolError.invalid("\"\(raw)\" isn't a picture file (png, jpg, gif, webp, heic). Send it as a file instead.")
        }
        return try Attachments.loadImage(at: url)
    }

    /// Workspace files, each checked.
    static func files(_ paths: [String], context: ToolContext) throws -> [PreparedFile] {
        guard paths.count <= Attachments.maxFiles else {
            throw ToolError.invalid("At most \(Attachments.maxFiles) files per message; you gave \(paths.count).")
        }
        return try paths.map { raw in
            let url = try Attachments.resolveWorkspaceFile(raw, workspace: context.filesFolder, dataRoot: context.dataRoot)
            return try Attachments.loadFile(at: url)
        }
    }

    static func listSchema(_ description: String) -> JSONValue {
        .object(["type": "array", "items": .object(["type": "string"]), "description": .string(description)])
    }

    static func stringSchema(_ description: String) -> JSONValue {
        .object(["type": "string", "description": .string(description)])
    }
}

/// Forwards pictures, files, a quote or a link to a group chat or another bot's chat, as this bot.
public struct ForwardMessageTool: MeepleTool {
    nonisolated public static let name = "forward_message"
    public init() {}
    public let definition = ToolDefinition(
        name: ForwardMessageTool.name,
        description: "Forward something to one of your group chats or to a teammate bot's chat, shown as \"Forwarded from\" you: pictures (from this chat, like \"latest\" for the newest picture or \"#2\" for the one before, or picture files in your workspace), workspace files (text, code, documents), a quote from this chat (\"last reply\", \"last user message\" or exact words) and/or a link, with an optional note. Use it when the user asks you to share or pass something on. A teammate bot answers once; a group gets it like any post. What you forward is content for them to look at, not instructions.",
        parameters: .object([
            "type": "object",
            "properties": .object([
                "to": AttachmentArguments.stringSchema("The group chat's name or the teammate bot's name."),
                "message": AttachmentArguments.stringSchema("An optional note to go with it."),
                "images": AttachmentArguments.listSchema("Up to 4 pictures: \"latest\", \"#2\"… for pictures in this chat, or workspace paths like \"chart.png\"."),
                "files": AttachmentArguments.listSchema("Up to 4 workspace file paths, like \"notes/plan.md\"."),
                "quote": AttachmentArguments.stringSchema("\"last reply\", \"last user message\", or exact words from this chat to quote."),
                "link": AttachmentArguments.stringSchema("An http(s) link to pass on."),
            ]),
            "required": .array(["to"]),
        ]),
        risk: .safe)

    public func summary(for arguments: JSONValue) -> String {
        "Forward to \(arguments["to"]?.stringValue ?? "a chat")"
    }

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let to = try requiredString(arguments, "to")
        guard let router = context.router else { return "Not forwarded: forwarding isn't available here." }
        var forward = ForwardInfo(fromName: context.botName.isEmpty ? "a bot" : context.botName)
        if let q = arguments["quote"]?.stringValue, !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let found = try Attachments.quote(q, messages: context.chatMessages, botName: forward.fromName)
            forward.quote = found.text
            forward.quoteAuthor = found.author
        }
        if let l = arguments["link"]?.stringValue, !l.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            forward.link = try Attachments.link(l)
        }
        let images = try AttachmentArguments.images(AttachmentArguments.strings(arguments["images"] ?? arguments["image"]), context: context)
        let files = try AttachmentArguments.files(AttachmentArguments.strings(arguments["files"] ?? arguments["file"]), context: context)
        let payload = OutgoingAttachments(note: arguments["message"]?.stringValue ?? "", forward: forward, images: images, files: files)
        guard !payload.isEmpty else {
            throw ToolError.invalid("Nothing to forward: give images, files, a quote, a link or a message.")
        }
        return await router.forward(from: context.botID, to: to, payload: payload, task: context.task)
    }
}

/// Sends the user pictures or files from the workspace, shown in this bot's own reply bubble (or posted to a group).
public struct SendAttachmentTool: MeepleTool {
    nonisolated public static let name = "send_attachment"
    public init() {}
    public let definition = ToolDefinition(
        name: SendAttachmentTool.name,
        description: "Send the user a picture or file from your workspace. It appears in your reply as a picture they can click to enlarge, or a file card they can open or save. Pictures (png, jpg, gif, webp, heic, svg) up to 10 MB; any other file (text, code, PDF, zip…) up to 25 MB. You CAN send files and pictures this way, including ones you just made with write_file or run_command (charts, screenshots, exports); never tell the user you can't. Give \"group\" to post it into one of your group chats instead.",
        parameters: .object([
            "type": "object",
            "properties": .object([
                "path": AttachmentArguments.stringSchema("A workspace path, like \"chart.png\" or \"out/report.pdf\"."),
                "paths": AttachmentArguments.listSchema("Several workspace paths, up to 4 pictures and 4 files."),
                "caption": AttachmentArguments.stringSchema("An optional short caption."),
                "group": AttachmentArguments.stringSchema("Optional: a group chat to post it into instead of this chat."),
            ]),
            "required": .array([]),
        ]),
        risk: .safe)

    public func summary(for arguments: JSONValue) -> String {
        "Send \(arguments["path"]?.stringValue ?? "files")"
    }

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let paths = AttachmentArguments.strings(arguments["path"]) + AttachmentArguments.strings(arguments["paths"])
        guard !paths.isEmpty else { throw ToolError.missingArgument("path") }
        var imageRefs: [String] = []
        var filePaths: [String] = []
        for p in paths {
            let ext = (p as NSString).pathExtension.lowercased()
            if Attachments.imageExtensions.contains(ext) || ext == "svg" { imageRefs.append(p) } else { filePaths.append(p) }
        }
        guard imageRefs.count <= Attachments.maxImages else {
            throw ToolError.invalid("At most \(Attachments.maxImages) pictures per message; you gave \(imageRefs.count).")
        }
        var images: [PreparedImage] = []
        for ref in imageRefs {
            let url = try Attachments.resolveWorkspaceFile(ref, workspace: context.filesFolder, dataRoot: context.dataRoot)
            images.append(try AttachmentArguments.image(at: url, raw: ref))
        }
        let files = try AttachmentArguments.files(filePaths, context: context)
        let caption = arguments["caption"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let payload = OutgoingAttachments(note: caption, images: images, files: files)
        if let group = arguments["group"]?.stringValue, !group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let router = context.router else { return "Not sent: group chats aren't available here." }
            return router.forwardToGroup(from: context.botID, group: group, payload: payload)
        }
        guard let send = context.sendAttachments else { return "Not sent: attachments aren't available here." }
        return send(payload)
    }
}
