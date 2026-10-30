import Foundation

/// A bot's icon: one of six soft blob shapes (each with its own small face).
/// Saved in `Bot.icon` as "meeple:<body>:<eyes>". The eyes part is kept so older saved values
/// round-trip unchanged, but the face now comes from the shape.
public struct MeepleIcon: Equatable, Hashable, Sendable {
    /// The six mockup blobs (b1 to b6).
    public enum Body: String, CaseIterable, Sendable {
        case flower, blob, cloud, star, ghost, bean
        public var label: String {
            switch self {
            case .flower: return "Flower"
            case .blob: return "Blob"
            case .cloud: return "Cloud"
            case .star: return "Puffy Star"
            case .ghost: return "Ghost"
            case .bean: return "Bean"
            }
        }

        /// Shapes from the first icon set, mapped to the closest new blob.
        public static func legacy(_ raw: String) -> Body? {
            switch raw {
            case "triangle", "round", "tiny": return .blob
            case "square", "tall": return .bean
            case "classic": return .flower
            case "bump": return .star
            case "drop": return .cloud
            default: return nil
            }
        }
    }

    public enum Eyes: String, CaseIterable, Sendable {
        case pills, dots, wide, sleepy, happy, wink
        public var label: String { rawValue.capitalized }
    }

    public var body: Body
    public var eyes: Eyes

    public init(body: Body = .flower, eyes: Eyes = .pills) {
        self.body = body
        self.eyes = eyes
    }

    public static let `default` = MeepleIcon()

    public var string: String { "meeple:\(body.rawValue):\(eyes.rawValue)" }

    /// Parses "meeple:<body>:<eyes>" (old body names map to the new blobs); nil for anything else.
    public init?(string: String) {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "meeple",
              let body = Body(rawValue: parts[1]) ?? Body.legacy(parts[1]) else { return nil }
        self.init(body: body, eyes: Eyes(rawValue: parts[2]) ?? .pills)
    }

    /// Any saved value -> a valid icon. Old SF Symbol names get a stable blob of their own
    /// (so bots that had different symbols still look different); empty or junk -> default.
    public static func migrate(_ raw: String) -> MeepleIcon {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let icon = MeepleIcon(string: s) { return icon }
        guard !s.isEmpty, !s.hasPrefix("meeple:"), s.allSatisfy({ $0.isLetter || $0 == "." }) else { return .default }
        let sum = s.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return MeepleIcon(body: Body.allCases[sum % Body.allCases.count])
    }

    /// A different look per new bot.
    public static func suggested(index: Int) -> MeepleIcon {
        MeepleIcon(body: Body.allCases[index % Body.allCases.count])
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
