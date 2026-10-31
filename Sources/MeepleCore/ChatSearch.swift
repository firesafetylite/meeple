import Foundation

/// Search across every bot chat and group chat (and bot names). Pure, so it is easy to test.
public enum ChatSearch {
    nonisolated public static let defaultLimit = 200
    nonisolated public static let snippetRadius = 60

    public enum Target: Hashable, Sendable {
        case bot(UUID)
        case group(UUID)
    }

    public struct Hit: Identifiable, Equatable, Sendable {
        /// The message id, or the bot id for a name match.
        public var id: UUID
        public var target: Target
        /// Nil for a bot name match.
        public var messageID: UUID?
        public var speaker: String
        public var snippet: String
        public var date: Date
    }

    public struct Section: Identifiable, Equatable, Sendable {
        public var target: Target
        public var title: String
        public var isGroup: Bool
        /// Newest first.
        public var hits: [Hit]
        public var id: Target { target }
    }

    public struct BotChat: Sendable {
        public var bot: Bot
        public var messages: [ChatMessage]
        public init(bot: Bot, messages: [ChatMessage]) { self.bot = bot; self.messages = messages }
    }

    public struct GroupChatData: Sendable {
        public var group: GroupChat
        public var messages: [GroupMessage]
        public init(group: GroupChat, messages: [GroupMessage]) { self.group = group; self.messages = messages }
    }

    /// Chats with hits, the one with the newest hit first; at most `limit` hits in all (the newest ones).
    public static func search(_ query: String, bots: [BotChat], groups: [GroupChatData],
                              limit: Int = defaultLimit) -> [Section] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var all: [Hit] = []
        var titles: [Target: (String, Bool)] = [:]

        for chat in bots {
            let target = Target.bot(chat.bot.id)
            titles[target] = (chat.bot.name, false)
            if chat.bot.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                let latest = chat.messages.last?.date ?? chat.bot.createdAt
                all.append(Hit(id: chat.bot.id, target: target, messageID: nil, speaker: "Bot",
                               snippet: chat.bot.job.isEmpty ? chat.bot.name : "\(chat.bot.name): \(clip(chat.bot.job))", date: latest))
            }
            for m in chat.messages where searchable(m) {
                guard let snippet = snippet(m.content, q) else { continue }
                let speaker = m.role == .user ? (m.isFromBot ? (m.team?.otherBotName ?? "Bot") : "You")
                            : m.kind == .notice ? "Meeple" : chat.bot.name
                all.append(Hit(id: m.id, target: target, messageID: m.id, speaker: speaker, snippet: snippet, date: m.date))
            }
        }
        for chat in groups {
            let target = Target.group(chat.group.id)
            titles[target] = (chat.group.name, true)
            for m in chat.messages where !m.isError {
                guard let snippet = snippet(m.text, q) else { continue }
                all.append(Hit(id: m.id, target: target, messageID: m.id, speaker: m.isUser ? "You" : m.senderName,
                               snippet: snippet, date: m.date))
            }
        }

        let kept = all.sorted { $0.date > $1.date }.prefix(max(0, limit))
        var order: [Target] = []
        var byTarget: [Target: [Hit]] = [:]
        for hit in kept {
            if byTarget[hit.target] == nil { order.append(hit.target) }
            byTarget[hit.target, default: []].append(hit)
        }
        return order.map { t in
            Section(target: t, title: titles[t]?.0 ?? "", isGroup: titles[t]?.1 ?? false, hits: byTarget[t] ?? [])
        }
    }

    /// Text the user can see as a chat line: no tool results, approval cards or system prompts.
    static func searchable(_ m: ChatMessage) -> Bool {
        m.role != .tool && m.role != .system && m.kind != .approval && !m.content.isEmpty
    }

    /// A one-line excerpt around the first match, or nil when there is none.
    public static func snippet(_ text: String, _ query: String, radius: Int = snippetRadius) -> String? {
        guard let r = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let start = text.index(r.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(r.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        var s = String(text[start..<end])
            .replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        s = s.trimmingCharacters(in: .whitespaces)
        if start > text.startIndex { s = "…" + s }
        if end < text.endIndex { s += "…" }
        return s
    }

    private static func clip(_ s: String) -> String { s.count > 120 ? String(s.prefix(119)) + "…" : s }
}
