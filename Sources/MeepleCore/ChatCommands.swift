import Foundation

/// Slash commands typed into a chat: `/compact`, and whatever else earns a place later.
///
/// A command is handled locally and never reaches the model. It's still recorded as the user's message, so
/// the chat reads as a normal turn and the transcript shows what was asked for, but the reply is produced by
/// the app rather than a completion.
public enum ChatCommand: String, CaseIterable, Sendable {
    case compact
    case clear
    case retry

    public var summary: String {
        switch self {
        case .compact: return "Trim older messages now, before the context limit"
        case .clear: return "Delete this conversation, keeping the bot and its memory"
        case .retry: return "Throw away the last reply and try again"
        }
    }

    /// What the box hints at while the user is typing, so the command is discoverable.
    public var usage: String { "/" + rawValue }

    public init?(typed: String) {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard t.hasPrefix("/") else { return nil }
        let name = String(t.dropFirst()).split(separator: " ").first.map(String.init) ?? ""
        // A bare "/" is not a command: it's someone about to type one, or a message that starts with a slash.
        guard !name.isEmpty else { return nil }
        self.init(rawValue: name)
    }

    /// Every command whose name starts with what's typed so far, for a completion list.
    public static func matching(_ typed: String) -> [ChatCommand] {
        let t = typed.trimmingCharacters(in: .whitespaces).lowercased()
        guard t.hasPrefix("/"), !t.contains(" ") else { return [] }
        let fragment = String(t.dropFirst())
        return allCases.filter { fragment.isEmpty || $0.rawValue.hasPrefix(fragment) }
    }
}

/// Whether a word (without its slash) is a command this build understands. Separate from `ChatCommand` so a
/// view layer can ask without constructing one, and so an unknown `/thing` stays ordinary text.
public enum ChatCommandName {
    public static func isKnown(_ word: String) -> Bool {
        ChatCommand(rawValue: word.lowercased()) != nil
    }
}

public extension ChatCommand {
    /// What the app says in reply. Plain text, shown as the bot's message: a command's outcome is a fact about
    /// the chat, not something the model produced.
    func reply(folded: Int = 0, kept: Int = 0, botName: String = "The bot") -> String {
        switch self {
        case .compact:
            if folded == 0 {
                return "Nothing to trim: this conversation is already well inside the model's context window."
            }
            return "Trimmed \(folded) older message\(folded == 1 ? "" : "s") into a summary and kept the last \(kept). The conversation still has the gist; the full text of the trimmed messages is no longer sent to the model."
        case .clear:
            return "Cleared this conversation. \(botName)'s memory and settings are untouched."
        case .retry:
            return "Retrying the last message."
        }
    }
}
