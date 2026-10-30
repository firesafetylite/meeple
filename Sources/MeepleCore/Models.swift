import Foundation

/// One bot the user keeps. Stored as `bots/<id>/bot.json`.
public struct Bot: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// One or two sentences describing what this bot is for.
    public var job: String
    /// Color as "#RRGGBB".
    public var colorHex: String
    /// SF Symbol name.
    public var icon: String
    public var createdAt: Date
    /// Drives the unread dot in the sidebar.
    public var hasUnread: Bool

    public init(id: UUID = UUID(), name: String, job: String,
                colorHex: String = BotPalette.defaultHex, icon: String = BotIcons.defaultIcon,
                createdAt: Date = Date(), hasUnread: Bool = false) {
        self.id = id
        self.name = name
        self.job = job
        self.colorHex = colorHex
        self.icon = icon
        self.createdAt = createdAt.roundedToMilliseconds
        self.hasUnread = hasUnread
    }

    public var systemPrompt: String { SystemPromptBuilder.build(for: self) }
}

public enum BotPalette {
    public static let colors: [String] = [
        "#4F7CFF", "#2EAD6B", "#F2994A", "#EB5757",
        "#9B51E0", "#2BB5D8", "#E2B93B", "#7A7A7A",
    ]
    public static let defaultHex = colors[0]
}

public enum BotIcons {
    public static let all: [String] = [
        "person.fill", "sparkles", "brain.head.profile", "hammer.fill",
        "book.fill", "paintbrush.fill", "chart.bar.fill", "envelope.fill",
        "calendar", "terminal.fill", "music.note", "leaf.fill",
    ]
    public static let defaultIcon = "person.fill"
}

public enum ChatRole: String, Codable, Sendable {
    case system, user, assistant
}

public struct ChatMessage: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var role: ChatRole
    public var content: String
    public var date: Date
    /// True when this assistant message holds an error rather than a real reply.
    /// Error messages are shown but never sent back to the model.
    public var isError: Bool

    public init(id: UUID = UUID(), role: ChatRole, content: String, date: Date = Date(), isError: Bool = false) {
        self.id = id
        self.role = role
        self.content = content
        self.date = date.roundedToMilliseconds
        self.isError = isError
    }
}

/// App-wide settings, stored as `settings.json`. The API key is NOT here; it lives in the Keychain.
public struct AppSettings: Codable, Equatable, Sendable {
    public static let defaultModel = "grok-4"
    public static let defaultBaseURL = "https://api.x.ai/v1"

    public var selectedBotID: UUID?
    public var model: String
    public var baseURL: String
    public var schemaVersion: Int

    public init(selectedBotID: UUID? = nil, model: String = AppSettings.defaultModel,
                baseURL: String = AppSettings.defaultBaseURL, schemaVersion: Int = 1) {
        self.selectedBotID = selectedBotID
        self.model = model
        self.baseURL = baseURL
        self.schemaVersion = schemaVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selectedBotID = try c.decodeIfPresent(UUID.self, forKey: .selectedBotID)
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? AppSettings.defaultModel
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? AppSettings.defaultBaseURL
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
    }
}

public enum SystemPromptBuilder {
    public static func build(for bot: Bot) -> String {
        let name = bot.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let job = bot.job.trimmingCharacters(in: .whitespacesAndNewlines)
        var prompt = "You are \(name.isEmpty ? "an assistant" : name), one of several assistant bots the user keeps in the Meeple app on their Mac."
        if !job.isEmpty {
            prompt += " Your job: \(job)"
            if !(job.hasSuffix(".") || job.hasSuffix("!") || job.hasSuffix("?")) { prompt += "." }
        }
        prompt += " Stay focused on that job, keep answers clear and concise, and say plainly when you are unsure."
        return prompt
    }
}

extension Date {
    /// Dates are saved as whole milliseconds since 1970; rounding up front makes save/load exact.
    public var roundedToMilliseconds: Date { Date(millisecondsSince1970: millisecondsSince1970) }

    public var millisecondsSince1970: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }

    public init(millisecondsSince1970 ms: Int64) {
        self.init(timeIntervalSince1970: Double(ms) / 1000)
    }
}

enum MeepleDateCoding {
    @Sendable static func encode(_ date: Date, _ encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(date.millisecondsSince1970)
    }

    @Sendable static func decode(_ decoder: Decoder) throws -> Date {
        let c = try decoder.singleValueContainer()
        if let ms = try? c.decode(Int64.self) { return Date(millisecondsSince1970: ms) }
        let text = try c.decode(String.self)
        if let d = try? Date(text, strategy: .iso8601) { return d.roundedToMilliseconds }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unreadable date: \(text)")
    }
}
