import Foundation

/// How several bots that answer one message take part.
public enum GroupReplyStyle: String, Codable, CaseIterable, Sendable {
    /// Every bot plans privately at the same time, then the ones with something to add speak one at a time,
    /// each seeing the replies before it (the default).
    case thinkThenTalk
    /// Every bot writes its full reply at the same time without seeing the others (the older behavior).
    case allAtOnce
}

/// One bot's private plan before it speaks: whether it wants to reply, and what it would add.
public struct BotThought: Equatable, Sendable {
    public var botID: UUID
    public var reply: Bool
    public var angle: String
    public var draft: String

    public init(botID: UUID, reply: Bool, angle: String = "", draft: String = "") {
        self.botID = botID; self.reply = reply; self.angle = angle; self.draft = draft
    }
}

extension GroupTurns {
    /// Most tokens a private plan may use (it is a single line of JSON).
    public static let planMaxTokens = 300
    /// Plans whose angles share more than this share of their content words are the same idea.
    public static let angleThreshold = 0.5
    /// Most replies bots' @mentions can set off per user message (each mentioned bot answers at most once).
    public static let maxPingReplies = 3

    // MARK: Plans

    /// Reads a plan. Accepts the JSON line asked for (also inside code fences or extra text), or "reply: yes" style
    /// lines. Anything else counts as wanting to reply (a bare [PASS] as not), so a garbled plan never silences a bot.
    public static func parseThought(_ raw: String, botID: UUID) -> BotThought {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
           let obj = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [String: Any] {
            let reply: Bool
            switch obj["reply"] {
            case let b as Bool: reply = b
            case let n as NSNumber: reply = n.boolValue
            case let s as String: reply = ["true", "yes", "y", "1"].contains(s.lowercased())
            default: reply = true
            }
            return BotThought(botID: botID, reply: reply, angle: clip(obj["angle"] as? String ?? ""), draft: clip(obj["draft"] as? String ?? "", 300))
        }
        var reply: Bool?
        var angle = "", draft = ""
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\"*- ")) {
            case "reply": reply = ["true", "yes", "y", "1"].contains(parts[1].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\".,")))
            case "angle": angle = clip(parts[1])
            case "draft": draft = clip(parts[1], 300)
            default: break
            }
        }
        if let reply { return BotThought(botID: botID, reply: reply, angle: angle, draft: draft) }
        if isBarePass(text) { return BotThought(botID: botID, reply: false) }
        return BotThought(botID: botID, reply: true, angle: clip(text), draft: "")
    }

    private static func clip(_ s: String, _ n: Int = 120) -> String {
        String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(n))
    }

    /// Content words of a plan's idea (its angle, or its draft when there is no angle), lightly stemmed.
    static func ideaWords(_ t: BotThought) -> Set<String> {
        let source = t.angle.isEmpty ? t.draft : t.angle
        return Set(words(source).map { w in
            for suf in ["ing", "es", "s", "ed"] where w.count > suf.count + 3 && w.hasSuffix(suf) { return String(w.dropLast(suf.count)) }
            return w
        })
    }

    /// Two plans would say the same thing.
    public static func sameIdea(_ a: BotThought, _ b: BotThought) -> Bool {
        let wa = ideaWords(a), wb = ideaWords(b)
        guard !wa.isEmpty, !wb.isEmpty else { return false }
        return Double(wa.intersection(wb).count) / Double(wa.union(wb).count) > angleThreshold
    }

    /// Who speaks, in order, after everyone planned. Bots the user asked directly (`mustAnswer`) speak first in the
    /// order they were named, whatever they planned. Then the bots that want to reply, in plan order. A plan with the
    /// same idea as one already kept is dropped; between two same-idea plans the more specific one (more content
    /// words) keeps the earlier place. At most `cap` speak (never fewer than the bots asked directly).
    public static func speakers(thoughts: [BotThought], mustAnswer: [UUID], cap: Int) -> [UUID] {
        var kept: [BotThought] = []
        for id in mustAnswer where !kept.contains(where: { $0.botID == id }) {
            kept.append(thoughts.first { $0.botID == id } ?? BotThought(botID: id, reply: true))
        }
        let mustCount = kept.count
        for t in thoughts where t.reply && !kept.contains(where: { $0.botID == t.botID }) {
            if let j = kept.firstIndex(where: { sameIdea($0, t) }) {
                if j >= mustCount && ideaWords(t).count > ideaWords(kept[j]).count { kept[j] = t }
                continue
            }
            kept.append(t)
        }
        return Array(kept.prefix(max(cap, mustCount)).map(\.botID))
    }

    // MARK: Small talk and filler

    private static let smallTalkWords: Set<String> = ["hi", "hey", "hello", "heya", "hiya", "yo", "sup", "wassup", "whatsup", "howdy",
        "so", "ok", "okay", "k", "guys", "all", "crew", "folks", "gang", "squad", "team", "there", "everyone", "morning", "evening",
        "night", "gm", "gn", "good", "lol", "lmao", "haha", "nice", "cool", "thanks", "thank", "you", "ty", "thx", "bye", "cya",
        "again", "back", "im", "i'm", "well", "oh", "ah", "hmm", "y'all", "yall", "bots", "meeples", "what's", "whats", "up"]

    /// A greeting or small talk ("hi", "yo", "so guys", "hey crew", "thanks"): one brief reply from one bot is enough.
    public static func isSmallTalk(_ text: String, members: [Bot] = [], groupName: String? = nil) -> Bool {
        let lower = text.lowercased()
        guard !lower.contains("?") else { return false }
        var allowed = smallTalkWords
        for b in members { allowed.formUnion(nameTokens(b.name)) }
        if let g = groupName { allowed.formUnion(nameTokens(g)) }
        let parts = lower.split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
        guard !parts.isEmpty, parts.count <= 4 else { return false }
        return parts.allSatisfy { allowed.contains($0) || $0.allSatisfy(\.isNumber) }
    }

    private static let metaPatterns = [
        #"\bleaving (it|this|that)( one)? (to|for)\b"#,
        #"\b(that|this)( one)?('s|’s| is) [^.!?\n]{1,40}('s|’s) *([—–\-.!,;]|$)"#,
        #"\bthat'?s [^.!?\n]{1,30}('s|’s) (cue|call|question|turn|one|to (answer|take|handle))\b"#,
        #"\bfor [^.!?\n]{1,30} to (answer|take|handle)\b"#,
        #"\bi'?ll let [^.!?\n]{1,30} (take|handle|answer|field|get|grab)\b"#,
        #"\b(staying|stay|sitting|sit) (this one )?out\b"#,
        #"\bi'?ll (stay|keep) quiet\b"#,
        #"^\W*still here\b"#,
        #"\bnothing (new |more |else )?to add\b"#,
    ]

    /// The reply only says the bot is staying out or that the message is for someone else ("That one's Meeple 1's —
    /// leaving it to him.", "I'll let Ben take it", "Still here… want a fifth fact?"). Such replies are dropped.
    public static func isMetaDeferral(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
        guard !t.isEmpty, t.count <= 200 else { return false }
        return metaPatterns.contains { t.range(of: $0.replacingOccurrences(of: "’", with: "'"), options: [.regularExpression, .caseInsensitive]) != nil }
    }
}
