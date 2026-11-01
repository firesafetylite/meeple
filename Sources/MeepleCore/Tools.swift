import Foundation

public enum ToolRisk: String, Codable, Sendable {
    /// Runs without asking (reads the clock, edits the bot's own memory).
    case safe
    /// Always needs the user to click Approve on a card in the chat first.
    case risky
}

public struct ToolDefinition: Equatable, Sendable {
    public var name: String
    public var description: String
    /// JSON schema for the arguments.
    public var parameters: JSONValue
    public var risk: ToolRisk

    public init(name: String, description: String, parameters: JSONValue, risk: ToolRisk) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.risk = risk
    }
}

public enum ToolError: LocalizedError, Equatable {
    case missingArgument(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .missingArgument(let name): return "Missing argument \"\(name)\"."
        case .invalid(let message): return message
        }
    }
}

/// What a tool may touch: only the bot it runs for.
@MainActor
public struct ToolContext {
    public let botID: UUID
    public let memory: BotMemory
    /// The only folder file-writing tools may write into (inside the bot's own folder).
    public let filesFolder: URL
    /// Meeple's whole data folder. Commands can't read it (it holds every bot's chats and the keys file).
    public var dataRoot: URL?
    public var now: () -> Date = { Date() }
    public var timeZone: TimeZone = .current
    /// The app's message router (for `message_bot`).
    public weak var router: TeamRouter?
    /// The bot-to-bot task this tool call belongs to.
    public var task: TaskContext?
    /// Lets `set_thinking` change how hard the chat asks the model to think. The model name decides how it applies.
    public var setThinking: ((ThinkingLevel) -> String)?
    /// The bot's own name (for "Forwarded from …").
    public var botName: String = ""
    /// The current chat's messages and its attachments folder (for "latest picture" or "last reply" references).
    public var chatMessages: [ChatMessage] = []
    public var chatImagesFolder: URL?
    /// Queues pictures and files to show in this reply's bubble; returns what to tell the bot.
    public var sendAttachments: ((OutgoingAttachments) -> String)?

    public init(botID: UUID, memory: BotMemory, filesFolder: URL) {
        self.botID = botID
        self.memory = memory
        self.filesFolder = filesFolder
    }
}

@MainActor
public protocol MeepleTool {
    var definition: ToolDefinition { get }
    /// Plain description for the approval card.
    func summary(for arguments: JSONValue) -> String
    func run(_ arguments: JSONValue, context: ToolContext) async throws -> String
}

extension MeepleTool {
    public func summary(for arguments: JSONValue) -> String {
        "\(definition.name) \(arguments.jsonString)"
    }

    func requiredString(_ arguments: JSONValue, _ key: String) throws -> String {
        guard let value = arguments[key]?.stringValue,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError.missingArgument(key)
        }
        return value
    }
}

@MainActor
public struct ToolRegistry {
    public var tools: [any MeepleTool]

    public init(_ tools: [any MeepleTool]) { self.tools = tools }

    public static func standard() -> ToolRegistry {
        ToolRegistry([RememberTool(), ForgetTool(), CurrentTimeTool(), WriteNoteFileTool(), ListFilesTool(), ReadFileTool(), WriteFileTool(), RunCommandTool(), WebSearchTool(), WebFetchTool(), MessageBotTool(), SetThinkingTool(), PostToGroupTool(), ForwardMessageTool(), SendAttachmentTool()])
    }

    public static var none: ToolRegistry { ToolRegistry([]) }

    public var definitions: [ToolDefinition] { tools.map(\.definition) }

    public func tool(named name: String) -> (any MeepleTool)? {
        tools.first { $0.definition.name == name }
    }
}

// MARK: Built-in tools

public struct RememberTool: MeepleTool {
    public init() {}
    public let definition = ToolDefinition(
        name: "remember",
        description: "Save one short, lasting fact or preference to your memory so you still know it in later chats.",
        parameters: .objectSchema(["text": "The note to remember, one short sentence."], required: ["text"]),
        risk: .safe)

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let text = try requiredString(arguments, "text")
        let before = context.memory.notes.count
        let note = try context.memory.add(text, source: .bot)
        if context.memory.notes.count == before { return "Already in memory as [\(note.shortID)]; nothing new saved." }
        return "Saved to memory as [\(note.shortID)]."
    }
}

public struct SetThinkingTool: MeepleTool {
    public static let name = "set_thinking"
    public init() {}
    public let definition = ToolDefinition(
        name: SetThinkingTool.name,
        description: "Choose how hard you think about the rest of this request. Use \"high\" for hard problems (math, debugging, multi-step planning, anything you could easily get wrong), \"medium\" for ordinary work, and \"low\" or \"off\" for quick, simple replies. It lasts until the user's next message, and it works with every model.",
        parameters: .objectSchema(["level": "One of: off, low, medium, high."], required: ["level"]),
        risk: .safe)

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let raw = try requiredString(arguments, "level").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let level = ThinkingLevel(rawValue: raw), level != .auto else {
            throw ToolError.invalid("Level must be one of: off, low, medium, high.")
        }
        guard let apply = context.setThinking else { return "Thinking level noted: \(level.title)." }
        return apply(level)
    }
}

public struct ForgetTool: MeepleTool {
    public init() {}
    public let definition = ToolDefinition(
        name: "forget",
        description: "Remove one note from your memory. Pass the note id shown in brackets, or the note's exact text.",
        parameters: .objectSchema(["note": "The note id (e.g. 1a2b3c4d) or its exact text."], required: ["note"]),
        risk: .safe)

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let key = try requiredString(arguments, "note")
        guard let note = context.memory.note(matching: key) else {
            let notes = context.memory.notes
            let list = notes.prefix(10).map { "[\($0.shortID)] \($0.text.count > 60 ? String($0.text.prefix(60)) + "…" : $0.text)" }
            throw ToolError.invalid("No memory note matches \"\(key)\", so nothing was removed. "
                + (notes.isEmpty ? "Your memory is empty." : "Your notes: " + list.joined(separator: "; ") + "."))
        }
        try context.memory.remove(id: note.id)
        return "Removed [\(note.shortID)] from memory."
    }
}

public struct CurrentTimeTool: MeepleTool {
    public init() {}
    public let definition = ToolDefinition(
        name: "get_current_time",
        description: "Get the current date, time and time zone on the user's Mac.",
        parameters: .objectSchema([:], required: []),
        risk: .safe)

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let now = context.now()
        var style = Date.FormatStyle(date: .complete, time: .standard)
        style.timeZone = context.timeZone
        let iso = Date.ISO8601FormatStyle(timeZone: context.timeZone).format(now)
        return "\(now.formatted(style)) (\(context.timeZone.identifier), \(iso))"
    }
}

/// Demo risky tool: writes a text file, but only inside this bot's own `files` folder.
public struct WriteNoteFileTool: MeepleTool {
    public static let maxCharacters = 20_000

    public init() {}
    public let definition = ToolDefinition(
        name: "write_note_file",
        description: "Quickly save a short plain text note. For code, scripts or any other kind of file, use write_file instead. Needs the user's approval.",
        parameters: .objectSchema(["filename": "A short file name, letters and numbers only.",
                                   "text": "The text to write."], required: ["filename", "text"]),
        risk: .risky)

    /// Letters, digits, spaces, dashes and underscores only; always ends in .txt.
    public static func safeFileName(_ raw: String) -> String {
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.lowercased().hasSuffix(".txt") { base = String(base.dropLast(4)) }
        let allowed = base.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-" || $0 == "_"
        }
        var name = String(String.UnicodeScalarView(allowed)).trimmingCharacters(in: .whitespaces)
        if name.count > 60 { name = String(name.prefix(60)) }
        if name.isEmpty { name = "note" }
        return name + ".txt"
    }

    public func summary(for arguments: JSONValue) -> String {
        let name = Self.safeFileName(arguments["filename"]?.stringValue ?? "")
        let text = arguments["text"]?.stringValue ?? ""
        let preview = text.count > 200 ? String(text.prefix(200)) + "…" : text
        return "Write the file “\(name)” (\(text.count) characters) in this bot's Meeple folder:\n\(preview)"
    }

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let text = arguments["text"]?.stringValue ?? ""
        guard text.count <= Self.maxCharacters else { throw ToolError.invalid("Text is too long (max \(Self.maxCharacters) characters).") }
        let name = Self.safeFileName(try requiredString(arguments, "filename"))
        let folder = context.filesFolder.standardizedFileURL
        let file = folder.appendingPathComponent(name).standardizedFileURL
        guard file.deletingLastPathComponent().path == folder.path else {
            throw ToolError.invalid("Refusing to write outside the bot's folder.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file, options: .atomic)
        return "Saved \(name) (\(text.count) characters) in this bot's files folder."
    }
}
