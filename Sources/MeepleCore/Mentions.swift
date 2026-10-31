import Foundation

/// @Name mentions: finding them in a message, and suggesting names while the user types one.
public enum Mentions {
    /// Bots named with @Name in `text`, in the order they first appear. "@Ann" never matches inside "@Annabel".
    public static func mentioned(in text: String, among bots: [Bot], excluding: UUID? = nil) -> [Bot] {
        let lower = text.lowercased()
        var hits: [(Int, Bot)] = []
        for bot in bots where bot.id != excluding {
            let name = bot.name.trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty else { continue }
            let needle = "@" + name
            var from = lower.startIndex
            while let r = lower.range(of: needle, range: from..<lower.endIndex) {
                from = r.upperBound
                if r.upperBound < lower.endIndex, lower[r.upperBound].isLetter || lower[r.upperBound].isNumber { continue }
                hits.append((lower.distance(from: lower.startIndex, to: r.lowerBound), bot))
                break
            }
        }
        return hits.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// The part of an @-mention being typed at the end of `text` ("" right after the @), or nil.
    public static func activeQuery(in text: String) -> String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        if at != text.startIndex {
            let before = text[text.index(before: at)]
            guard before.isWhitespace else { return nil }
        }
        let query = String(text[text.index(after: at)...])
        guard !query.contains("\n"), query.count <= AppModel.maxNameLength else { return nil }
        return query
    }

    /// Bots whose name starts with what was typed after the @.
    public static func suggestions(query: String, among bots: [Bot]) -> [Bot] {
        let q = query.lowercased()
        return bots.filter { $0.name.lowercased().hasPrefix(q) }
    }

    /// `text` with the half-typed mention at its end replaced by the full "@Name ".
    public static func complete(_ text: String, with bot: Bot) -> String {
        guard activeQuery(in: text) != nil, let at = text.lastIndex(of: "@") else { return text }
        return String(text[..<at]) + "@" + bot.name + " "
    }
}
