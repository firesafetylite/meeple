import Foundation

/// How bots in a group chat decide to answer.
public enum GroupReplyMode: String, Codable, CaseIterable, Sendable {
    /// Only the bot(s) the message is for answer (the default).
    case relevant
    /// Every bot answers each message in turn (the older behavior).
    case everyone
}

/// Who answers one message in a group chat, and how many bot replies it may set off.
public struct GroupTurnPlan: Equatable, Sendable {
    /// Bots to ask, in order.
    public var queue: [UUID]
    /// Bots that were asked directly: they are told to answer, and one of them answers anyway if everyone passes.
    public var mustAnswer: [UUID]
    /// Most bot replies this message can set off (handoffs by @Name included).
    public var cap: Int
    /// Bots may pass with [PASS] (their own judgment), and near-duplicate replies are dropped.
    public var smart: Bool
    /// If every bot passes, this one answers anyway.
    public var fallback: UUID?

    public init(queue: [UUID], mustAnswer: [UUID], cap: Int, smart: Bool, fallback: UUID? = nil) {
        self.queue = queue; self.mustAnswer = mustAnswer; self.cap = cap; self.smart = smart
        self.fallback = fallback ?? mustAnswer.first
    }
}

/// Pure turn-taking rules for group chats, kept apart from the chat so they can be tested.
public enum GroupTurns {
    public static let passMarker = "[PASS]"
    /// Default most bot replies to one message.
    public static let defaultCap = 2
    /// Replies sharing more than this share of their words with an earlier reply this round are dropped.
    public static let duplicateThreshold = 0.6

    // MARK: Addressing

    /// Bots named in `text`: by @Name, or by their plain name as a whole word, in order of appearance.
    public static func addressed(in text: String, among bots: [Bot]) -> [Bot] {
        let lower = text.lowercased()
        var hits: [(Int, Bot)] = []
        for bot in bots {
            let name = bot.name.trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty, let at = wholeWordRange(of: name, in: lower) else { continue }
            hits.append((lower.distance(from: lower.startIndex, to: at.lowerBound), bot))
        }
        return hits.sorted { $0.0 < $1.0 }.map(\.1)
    }

    static func wholeWordRange(of needle: String, in hay: String) -> Range<String.Index>? {
        var from = hay.startIndex
        while let r = hay.range(of: needle, range: from..<hay.endIndex) {
            from = r.upperBound
            let beforeOK = r.lowerBound == hay.startIndex || !isWordChar(hay[hay.index(before: r.lowerBound)])
            let afterOK = r.upperBound == hay.endIndex || !isWordChar(hay[r.upperBound])
            if beforeOK && afterOK { return r }
        }
        return nil
    }

    private static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

    private static let everyonePhrases = ["everyone", "everybody", "all of you", "each of you", "you all", "y'all", "yall",
                                          "round table", "roundtable", "both of you", "@all", "@everyone", "every bot", "all bots"]

    /// The user is asking every bot ("everyone", "all of you", "each of you", "round table", ...).
    public static func asksEveryone(_ text: String) -> Bool {
        let lower = text.lowercased()
        return everyonePhrases.contains { phrase in
            phrase.hasPrefix("@") ? lower.contains(phrase) : wholeWordRange(of: phrase, in: lower) != nil
        }
    }

    // MARK: Picking who answers

    /// The plan for a message from the user. `history` is the chat before this message; paused bots never answer.
    public static func planForUser(text: String, replyToBotID: UUID?, members: [Bot], history: [GroupMessage],
                                   mode: GroupReplyMode) -> GroupTurnPlan {
        let active = members.filter { !$0.paused }
        guard !active.isEmpty else { return GroupTurnPlan(queue: [], mustAnswer: [], cap: 0, smart: mode == .relevant) }
        let mentioned = Mentions.mentioned(in: text, among: members)
        if mode == .everyone {
            let queue = mentioned.isEmpty ? members : mentioned
            let ids = queue.filter { !$0.paused }.map(\.id)
            return GroupTurnPlan(queue: ids, mustAnswer: [], cap: 8, smart: false)
        }
        if asksEveryone(text) && mentioned.isEmpty {
            let ids = active.map(\.id)
            let fallback = pickResponder(text: text, replyToBotID: replyToBotID, active: active, history: history)
            return GroupTurnPlan(queue: ids, mustAnswer: [], cap: ids.count, smart: true, fallback: fallback)
        }
        let named = mentioned.isEmpty ? addressed(in: text, among: members) : mentioned
        if !named.isEmpty {
            let ids = named.filter { !$0.paused }.map(\.id)
            return GroupTurnPlan(queue: ids, mustAnswer: ids, cap: max(defaultCap, ids.count), smart: true)
        }
        let one = pickResponder(text: text, replyToBotID: replyToBotID, active: active, history: history)
        return GroupTurnPlan(queue: [one], mustAnswer: [one], cap: defaultCap, smart: true)
    }

    /// The plan when a bot posts on its own (post_to_group): only the bots it names answer.
    public static func planForBotPost(named: [Bot], mode: GroupReplyMode) -> GroupTurnPlan {
        let ids = named.filter { !$0.paused }.map(\.id)
        if mode == .everyone { return GroupTurnPlan(queue: ids, mustAnswer: [], cap: 8, smart: false) }
        return GroupTurnPlan(queue: ids, mustAnswer: ids, cap: max(defaultCap, ids.count), smart: true)
    }

    /// One bot for a message addressed to nobody:
    /// 1. the bot the user is replying to;
    /// 2. the bot whose message just before this one asked something (a riddle, a question);
    /// 3. the bot whose job best matches the message;
    /// 4. the bot that spoke last since the user's previous message;
    /// 5. otherwise the next bot in turn after the last one that spoke (a steady rotation).
    public static func pickResponder(text: String, replyToBotID: UUID?, active: [Bot], history: [GroupMessage]) -> UUID {
        let ids = Set(active.map(\.id))
        if let r = replyToBotID, ids.contains(r) { return r }
        let botLines = history.filter { !$0.isError }
        // Bot messages since the user's previous message.
        var sinceUser: [GroupMessage] = []
        for m in botLines.reversed() {
            if m.isUser { break }
            if let b = m.senderBotID, ids.contains(b) { sinceUser.insert(m, at: 0) }
        }
        if let asker = sinceUser.last(where: { $0.text.contains("?") }), let b = asker.senderBotID { return b }
        if let best = bestJobMatch(text: text, active: active) { return best }
        if let last = sinceUser.last?.senderBotID { return last }
        if let lastSpeaker = botLines.last(where: { $0.senderBotID.map(ids.contains) ?? false })?.senderBotID,
           let i = active.firstIndex(where: { $0.id == lastSpeaker }) {
            return active[(i + 1) % active.count].id
        }
        return active[0].id
    }

    private static let stopWords: Set<String> = ["the", "a", "an", "and", "or", "to", "of", "in", "on", "for", "is", "are", "it",
        "i", "you", "me", "my", "your", "can", "do", "does", "what", "how", "this", "that", "with", "be", "at", "as", "by", "from",
        "about", "so", "but", "just", "we", "us", "our", "they", "he", "she", "him", "her", "them", "if", "not", "no", "yes",
        "please", "help", "want", "need", "make", "get", "some", "any", "all", "one", "who", "why", "when", "where", "which"]

    /// Content words, lowercased, stop words and very short words dropped.
    static func words(_ text: String) -> Set<String> {
        let parts = text.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
        return Set(parts.filter { $0.count > 2 && !stopWords.contains($0) })
    }

    private static func stem(_ w: String) -> String {
        for suf in ["ing", "ers", "er", "es", "s", "ed"] where w.count > suf.count + 3 && w.hasSuffix(suf) {
            return String(w.dropLast(suf.count))
        }
        return w
    }

    /// The single bot whose job shares the most words with `text`, or nil if none matches or it's a tie.
    static func bestJobMatch(text: String, active: [Bot]) -> UUID? {
        let msg = Set(words(text).map(stem))
        guard !msg.isEmpty else { return nil }
        let scored = active.map { bot in (bot.id, Set(words(bot.job).map(stem)).intersection(msg).count) }
        guard let top = scored.max(by: { $0.1 < $1.1 }), top.1 > 0 else { return nil }
        return scored.filter { $0.1 == top.1 }.count == 1 ? top.0 : nil
    }

    // MARK: Reading a reply

    /// What a reply means: nil when the bot passed, else the text to post with any pass marker removed.
    public static func parseReply(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isBarePass(trimmed) { return nil }
        var t = trimmed
        while let r = t.range(of: passMarker, options: .caseInsensitive) { t.removeSubrange(r) }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || isBarePass(t) ? nil : t
    }

    /// The whole reply is a pass ("[PASS]", or the older plain "PASS").
    public static func isBarePass(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: CharacterSet(charactersIn: " .!\n\t*`\"'[]")).uppercased()
        return t == "PASS"
    }

    /// While streaming: the text so far might still turn out to be a bare pass, so don't show it yet.
    public static func mightBePass(_ partial: String) -> Bool {
        let t = partial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !t.isEmpty else { return true }
        if isBarePass(t) { return true }
        return t.count < passMarker.count && (passMarker.hasPrefix(t) || "PASS".hasPrefix(t))
    }

    // MARK: Duplicates

    /// Word-set overlap (Jaccard) between two replies, 0...1.
    public static func similarity(_ a: String, _ b: String) -> Double {
        let wa = Set(a.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init))
        let wb = Set(b.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init))
        guard !wa.isEmpty, !wb.isEmpty else { return 0 }
        return Double(wa.intersection(wb).count) / Double(wa.union(wb).count)
    }

    /// `candidate` says much the same as a reply already posted this round.
    public static func isDuplicate(_ candidate: String, of earlier: [String]) -> Bool {
        earlier.contains { similarity(candidate, $0) > duplicateThreshold }
    }
}
