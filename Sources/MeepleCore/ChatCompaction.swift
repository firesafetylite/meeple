import Foundation

/// Keeps a conversation inside the model's context window without editing what the model already saw.
///
/// Why it matters beyond cost: providers cache a prompt by its unchanged prefix, and every compaction
/// rewrites that prefix, so the cache is rebuilt the first time the history is trimmed. Dropping a block of
/// old messages at once and then leaving the rest alone is far better than shaving slightly on every turn.
///
/// The rule is: never touch the system prompt, never touch the most recent messages, and summarise the
/// oldest exchange into one line so the model keeps the gist without the text.
public enum ChatCompaction {
    /// Rough tokens-to-characters. English is near 4; this is deliberately pessimistic so the budget holds.
    public static let charactersPerToken = 4

    public struct Result: Equatable, Sendable {
        /// Messages to send, in order. The system prompt is not included.
        public var messages: [ChatMessage]
        /// How many messages became the summary line.
        public var folded: Int
        /// The summary itself, when something was folded.
        public var summary: String?
    }

    /// Prompt text for a message, counted the same way the budget is measured.
    static func cost(_ m: ChatMessage) -> Int {
        m.content.count
            + (m.toolCalls ?? []).reduce(0) { $0 + $1.arguments.count }
            + (m.images?.count ?? 0) * 200   // a picture costs tokens too; a flat estimate is enough here
            + (m.files?.count ?? 0) * 200
    }

    /// Folds the oldest messages into a summary once the conversation reaches `triggerShare` of the model's
    /// context window. This is a limit guard, not a cost setting. 85% leaves room for the reply itself and
    /// for a turn that arrives while the summary is being written.
    ///
    /// When it fires it removes roughly half the history in one pass, so it fires rarely. Trimming a little
    /// every turn would rewrite the prompt prefix each time and throw away the provider's cache.
    ///
    /// `keepRecent` is a hard floor: that many trailing messages are always kept verbatim.
    public static func compact(_ history: [ChatMessage], contextWindowTokens: Int, triggerShare: Double = 0.85,
                               keepRecent: Int = 6) -> Result {
        guard contextWindowTokens > 0 else { return Result(messages: history, folded: 0, summary: nil) }
        let trigger = Int(Double(contextWindowTokens) * triggerShare) * charactersPerToken
        let total = history.reduce(0) { $0 + cost($1) }
        guard total > trigger, history.count > keepRecent else {
            return Result(messages: history, folded: 0, summary: nil)
        }

        let foldable = history.count - keepRecent
        var folded = 0
        var running = total
        let target = total / 2
        while folded < foldable, running > target {
            running -= cost(history[folded])
            folded += 1
        }
        guard folded > 0 else { return Result(messages: history, folded: 0, summary: nil) }

        // A tool result without its call (or the reverse) is a malformed pair and some providers reject it,
        // so the cut is moved back until it lands on a boundary.
        while folded < foldable, history[folded].role == .tool { folded += 1 }

        let dropped = history[0..<folded]
        let kept = Array(history[folded...])
        let summary = summarise(Array(dropped))
        guard !summary.isEmpty else { return Result(messages: kept, folded: folded, summary: nil) }

        var note = ChatMessage(role: .system, content: summary)
        note.kind = .text
        return Result(messages: [note] + kept, folded: folded, summary: summary)
    }

    /// One line per older exchange: who said what, trimmed. Long enough to keep the thread, short enough to
    /// be worth folding for.
    public static func summarise(_ dropped: [ChatMessage]) -> String {
        guard !dropped.isEmpty else { return "" }
        var lines: [String] = []
        var speakers: [String: Int] = [:]
        for m in dropped {
            switch m.role {
            case .user, .assistant:
                let text = m.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                // Tools-only assistant turns carry no words; the tool summary below covers them.
                let who = m.role == .user ? "User" : "Assistant"
                lines.append("\(who): \(clip(text, 200))")
            case .tool:
                let name = m.toolName ?? "tool"
                speakers[name, default: 0] += 1
            case .system:
                continue
            }
        }
        var out = "Earlier in this conversation (\(dropped.count) messages, trimmed to fit)."
        if !lines.isEmpty {
            // Keep the first and last few, which carry the most context, and say what was skipped.
            let head = lines.prefix(4)
            let tail = lines.count > 8 ? Array(lines.suffix(4)) : []
            out += "\n" + head.joined(separator: "\n")
            if tail.isEmpty {
                if lines.count > head.count { out += "\n…(\(lines.count - head.count) more lines)" }
            } else {
                out += "\n…(\(lines.count - head.count - tail.count) lines not shown)"
                out += "\n" + tail.joined(separator: "\n")
            }
        }
        if !speakers.isEmpty {
            let tools = speakers.sorted { $0.value > $1.value }.prefix(8)
                .map { "\($0.key)×\($0.value)" }.joined(separator: ", ")
            out += "\nTools used: \(tools)"
        }
        out += "\nThe messages above are not included in full; use what this summary says rather than assuming detail."
        return out
    }

    /// The prompt a transcript would be compacted down to, for commands that need to shrink the stored
    /// history rather than just what's sent. Uses the same rules, so the result is what the model would see.
    public static func foldedTranscript(_ history: [ChatMessage], keepRecent: Int = 6) -> (summary: String, trimmed: Int)? {
        guard history.count > keepRecent + 1 else { return nil }
        let sliced = Array(history.dropLast(keepRecent))
        let summary = summarise(sliced)
        guard !summary.isEmpty else { return nil }
        return (summary, sliced.count)
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        let one = text.replacingOccurrences(of: "\n", with: " ")
        return one.count <= limit ? one : String(one.prefix(limit)) + "…"
    }
}
