import Foundation

/// A bot's icon: a meeple body shape plus an eye style, filled with the bot's color.
/// Saved in `Bot.icon` as "meeple:<body>:<eyes>".
public struct MeepleIcon: Equatable, Hashable, Sendable {
    /// Soft, rounded, friendly silhouettes.
    public enum Body: String, CaseIterable, Sendable {
        case triangle, round, square, ghost, classic, tall, tiny, bump, drop
        public var label: String {
            switch self {
            case .triangle: return "Pebble"
            case .round: return "Round"
            case .square: return "Square"
            case .ghost: return "Ghost"
            case .classic: return "Meeple"
            case .tall: return "Tall"
            case .tiny: return "Tiny"
            case .bump: return "Hat"
            case .drop: return "Drop"
            }
        }
    }

    public enum Eyes: String, CaseIterable, Sendable {
        case pills, dots, wide, sleepy, happy, wink
        public var label: String { rawValue.capitalized }
    }

    public var body: Body
    public var eyes: Eyes

    public init(body: Body = .triangle, eyes: Eyes = .pills) {
        self.body = body
        self.eyes = eyes
    }

    public static let `default` = MeepleIcon()

    public var string: String { "meeple:\(body.rawValue):\(eyes.rawValue)" }

    /// Parses "meeple:<body>:<eyes>"; nil for anything else.
    public init?(string: String) {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "meeple",
              let body = Body(rawValue: parts[1]), let eyes = Eyes(rawValue: parts[2]) else { return nil }
        self.init(body: body, eyes: eyes)
    }

    /// Any saved value → a valid icon. Old SF Symbol names (and junk) become the default meeple.
    public static func migrate(_ raw: String) -> MeepleIcon {
        MeepleIcon(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .default
    }

    /// A pleasant different look per new bot.
    public static func suggested(index: Int) -> MeepleIcon {
        let bodies = Body.allCases, eyes = Eyes.allCases
        return MeepleIcon(body: bodies[index % bodies.count], eyes: eyes[(index / bodies.count + index) % eyes.count])
    }
}

/// What the Memory screen shows: notes newest first, a search filter, and how much of the
/// prompt's memory budget the notes use (same rule as `SystemPromptBuilder`).
public enum MemoryBrowser {
    public struct Budget: Equatable, Sendable {
        public var used: Int
        public var limit: Int
        /// Notes that fit in the prompt (newest first).
        public var included: Int
        /// Older notes left out for space.
        public var leftOut: Int
        public var fraction: Double { limit == 0 ? 0 : min(1, Double(used) / Double(limit)) }
        public var isFull: Bool { leftOut > 0 }
    }

    /// The line the model sees for a note.
    public static func promptLine(_ note: MemoryNote) -> String { "- [\(note.shortID)] \(note.text)" }

    public static func budget(_ notes: [MemoryNote], limit: Int = SystemPromptBuilder.memoryCharacterBudget) -> Budget {
        var used = 0, included = 0
        for note in notes.reversed() {
            let n = promptLine(note).count
            if used + n > limit { break }
            used += n
            included += 1
        }
        return Budget(used: used, limit: limit, included: included, leftOut: notes.count - included)
    }

    /// Newest first; a query matches text case- and accent-insensitively (all words must match).
    public static func visible(_ notes: [MemoryNote], query: String) -> [MemoryNote] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let sorted = notes.enumerated().sorted { a, b in
            a.element.createdAt != b.element.createdAt ? a.element.createdAt > b.element.createdAt : a.offset > b.offset
        }.map(\.element)
        guard !words.isEmpty else { return sorted }
        return sorted.filter { note in
            words.allSatisfy { note.text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// The search field appears once there are this many notes.
    public static let searchThreshold = 6
}
