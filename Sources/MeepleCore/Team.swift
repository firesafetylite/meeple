import Foundation

/// Limits for bot-to-bot messages and the daily budget. Edited in Settings.
public struct TeamLimits: Codable, Equatable, Sendable {
    /// Hand-offs allowed in one task (one user request and everything it sets off).
    public var maxHopsPerTask: Int
    /// Messages one bot may send to other bots per rolling hour.
    public var maxSendsPerHour: Int
    /// How many times the same text may pass between two bots (within 10 minutes) before both pause.
    public var loopRepeatLimit: Int
    /// Model requests per day across all bots and chats. 0 means no cap.
    public var dailyRequestLimit: Int
    /// Estimated tokens per day (about 4 characters each). 0 means no cap.
    public var dailyTokenLimit: Int

    public static let loopWindow: TimeInterval = 600

    public init(maxHopsPerTask: Int = 5, maxSendsPerHour: Int = 20, loopRepeatLimit: Int = 2,
                dailyRequestLimit: Int = 500, dailyTokenLimit: Int = 1_000_000) {
        self.maxHopsPerTask = maxHopsPerTask
        self.maxSendsPerHour = maxSendsPerHour
        self.loopRepeatLimit = loopRepeatLimit
        self.dailyRequestLimit = dailyRequestLimit
        self.dailyTokenLimit = dailyTokenLimit
    }

    public init(from decoder: Decoder) throws {
        let d = TeamLimits()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        maxHopsPerTask = try c.decodeIfPresent(Int.self, forKey: .maxHopsPerTask) ?? d.maxHopsPerTask
        maxSendsPerHour = try c.decodeIfPresent(Int.self, forKey: .maxSendsPerHour) ?? d.maxSendsPerHour
        loopRepeatLimit = try c.decodeIfPresent(Int.self, forKey: .loopRepeatLimit) ?? d.loopRepeatLimit
        dailyRequestLimit = try c.decodeIfPresent(Int.self, forKey: .dailyRequestLimit) ?? d.dailyRequestLimit
        dailyTokenLimit = try c.decodeIfPresent(Int.self, forKey: .dailyTokenLimit) ?? d.dailyTokenLimit
    }

    /// Clamps every field into a sane range.
    public var sanitized: TeamLimits {
        TeamLimits(maxHopsPerTask: min(max(maxHopsPerTask, 1), 50),
                   maxSendsPerHour: min(max(maxSendsPerHour, 1), 1_000),
                   loopRepeatLimit: min(max(loopRepeatLimit, 1), 20),
                   dailyRequestLimit: max(dailyRequestLimit, 0),
                   dailyTokenLimit: max(dailyTokenLimit, 0))
    }
}

public enum TeamMessageKind: String, Codable, Sendable {
    /// A task one bot sent another.
    case request
    /// The one reply to a request.
    case reply
    /// The router refused or stopped something (limit, pause, not allowed).
    case blocked
}

/// One entry in the router's log, `<data>/team/messages.jsonl`.
public struct TeamMessage: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var taskID: UUID
    public var kind: TeamMessageKind
    public var fromBotID: UUID
    public var toBotID: UUID?
    public var fromName: String
    public var toName: String
    public var text: String
    public var date: Date
    /// Hand-off number within the task (requests only).
    public var hop: Int
    /// The bot whose chat started the task.
    public var originBotID: UUID
    /// For replies: the request answered.
    public var replyTo: UUID?
    /// For forwards: what the loop check compares (the note, quote, link and file names), instead of `text`.
    public var loopText: String?

    public init(id: UUID = UUID(), taskID: UUID, kind: TeamMessageKind, fromBotID: UUID, toBotID: UUID?,
                fromName: String, toName: String, text: String, date: Date = Date(), hop: Int = 0,
                originBotID: UUID, replyTo: UUID? = nil, loopText: String? = nil) {
        self.loopText = loopText
        self.id = id
        self.taskID = taskID
        self.kind = kind
        self.fromBotID = fromBotID
        self.toBotID = toBotID
        self.fromName = fromName
        self.toName = toName
        self.text = text
        self.date = date.roundedToMilliseconds
        self.hop = hop
        self.originBotID = originBotID
        self.replyTo = replyTo
    }
}

/// The task a chat is working on, so further hand-offs stay in the same task.
public struct TaskContext: Equatable, Sendable {
    public var taskID: UUID
    public var originBotID: UUID
    /// Started by a routine. Carried to teammates, so nothing in the chain is auto-approved.
    public var scheduled: Bool

    public init(taskID: UUID, originBotID: UUID, scheduled: Bool = false) {
        self.taskID = taskID
        self.originBotID = originBotID
        self.scheduled = scheduled
    }
}

// MARK: Daily budget

public struct DailyUsage: Codable, Equatable, Sendable {
    public var day: String
    public var requests: Int
    public var tokens: Int
    /// Tokens the server reported, and how many of those came from a cached prompt prefix. `tokens` stays
    /// the local estimate, which counts things the server never sees (approval cards, errors).
    public var reportedPromptTokens: Int
    public var cachedPromptTokens: Int

    public init(day: String, requests: Int = 0, tokens: Int = 0,
                reportedPromptTokens: Int = 0, cachedPromptTokens: Int = 0) {
        self.day = day
        self.requests = requests
        self.tokens = tokens
        self.reportedPromptTokens = reportedPromptTokens
        self.cachedPromptTokens = cachedPromptTokens
    }

    /// Share of the reported prompt tokens that came from cache, 0...1. Nil until the server reports.
    public var cacheHitRate: Double? {
        reportedPromptTokens > 0 ? Double(cachedPromptTokens) / Double(reportedPromptTokens) : nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(String.self, forKey: .day)
        requests = try c.decodeIfPresent(Int.self, forKey: .requests) ?? 0
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens) ?? 0
        reportedPromptTokens = try c.decodeIfPresent(Int.self, forKey: .reportedPromptTokens) ?? 0
        cachedPromptTokens = try c.decodeIfPresent(Int.self, forKey: .cachedPromptTokens) ?? 0
    }
}

/// Counts model requests and estimated tokens per local day, for both chats and the router.
@MainActor
public final class UsageMeter: ObservableObject {
    @Published public private(set) var usage: DailyUsage
    public var limits: TeamLimits
    public var now: () -> Date = { Date() }
    private let storage: MeepleStorage?

    public init(storage: MeepleStorage?, limits: TeamLimits) {
        self.storage = storage
        self.limits = limits
        self.usage = storage?.loadUsage() ?? DailyUsage(day: "")
        rollOver()
    }

    public static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func estimateTokens(characters: Int) -> Int { (characters + 3) / 4 }

    private func rollOver() {
        let today = Self.dayKey(now())
        if usage.day != today { usage = DailyUsage(day: today) }
    }

    /// A plain explanation if today's budget is used up, else nil.
    public func blockReason() -> String? {
        rollOver()
        if limits.dailyRequestLimit > 0 && usage.requests >= limits.dailyRequestLimit {
            return "Today's budget is used up (\(usage.requests) of \(limits.dailyRequestLimit) model requests). Raise the daily limit in Settings or wait until tomorrow."
        }
        if limits.dailyTokenLimit > 0 && usage.tokens >= limits.dailyTokenLimit {
            return "Today's budget is used up (about \(usage.tokens) of \(limits.dailyTokenLimit) tokens). Raise the daily limit in Settings or wait until tomorrow."
        }
        return nil
    }

    /// Exact counts from the server, for one request.
    public func record(promptTokens: Int, cachedTokens: Int) {
        rollOver()
        usage.reportedPromptTokens += promptTokens
        usage.cachedPromptTokens += cachedTokens
        try? storage?.saveUsage(usage)
    }

    public func record(requestCharacters: Int, replyCharacters: Int) {
        rollOver()
        usage.requests += 1
        usage.tokens += Self.estimateTokens(characters: requestCharacters + replyCharacters)
        try? storage?.saveUsage(usage)
    }
}
