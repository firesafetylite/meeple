import Foundation

/// One line in the activity history: a tool run, an approval answer or a bot-to-bot message.
/// Never holds file contents, memory notes or full tool output; text is redacted and cut short.
public struct ActivityEntry: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case tool, approval, message, routine, request }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    /// The bot that ran the tool, answered the approval, or sent the message.
    public var botID: UUID?
    public var botName: String
    /// For messages: the receiving bot.
    public var toBotID: UUID?
    public var toName: String?
    public var toolName: String?
    /// The command, file path, or message preview (short, redacted).
    public var summary: String
    /// "ran", "failed", "denied", "timed out", "auto-allowed", "approved", "always allowed", "sent", "replied", "blocked"…
    public var result: String
    /// A short error or reason (failures and blocks only).
    public var detail: String?

    public init(id: UUID = UUID(), date: Date = Date(), kind: Kind, botID: UUID?, botName: String,
                toBotID: UUID? = nil, toName: String? = nil, toolName: String? = nil,
                summary: String, result: String, detail: String? = nil) {
        self.id = id; self.date = date; self.kind = kind; self.botID = botID; self.botName = botName
        self.toBotID = toBotID; self.toName = toName; self.toolName = toolName
        self.summary = summary; self.result = result; self.detail = detail
    }

    public func involves(_ bot: UUID) -> Bool { botID == bot || toBotID == bot }
}

/// The append-only activity history in `activity.jsonl` (in Meeple's data folder), capped.
@MainActor
public final class ActivityLog: ObservableObject {
    nonisolated public static let defaultCap = 5_000
    nonisolated public static let commandLimit = 300
    nonisolated public static let detailLimit = 200
    nonisolated public static let previewLimit = 140

    /// Oldest first.
    @Published public private(set) var entries: [ActivityEntry] = []
    public let file: URL
    public let cap: Int
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Loads the file and trims it to the newest `cap` entries.
    public init(file: URL, cap: Int = ActivityLog.defaultCap) {
        self.file = file
        self.cap = max(1, cap)
        if let data = try? Data(contentsOf: file) {
            entries = data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(ActivityEntry.self, from: Data($0)) }
            if entries.count > self.cap || entries.count < data.split(separator: UInt8(ascii: "\n")).count {
                entries = Array(entries.suffix(self.cap))
                rewrite()
            }
        }
    }

    /// Newest first, optionally only entries that involve one bot.
    public func newestFirst(bot: UUID? = nil) -> [ActivityEntry] {
        let list = bot.map { b in entries.filter { $0.involves(b) } } ?? entries
        return list.reversed()
    }

    /// Adds an entry (its text cleaned and cut short) and appends it to the file.
    public func record(_ raw: ActivityEntry) {
        var entry = raw
        entry.summary = ActivityRedactor.clean(entry.summary, limit: entry.kind == .message ? Self.previewLimit : Self.commandLimit)
        entry.detail = entry.detail.map { ActivityRedactor.clean($0, limit: Self.detailLimit) }
        entries.append(entry)
        if entries.count > cap + cap / 5 {
            entries = Array(entries.suffix(cap))
            rewrite()
            return
        }
        guard var line = try? encoder.encode(entry) else { return }
        line.append(UInt8(ascii: "\n"))
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: file.path) {
            fm.createFile(atPath: file.path, contents: line, attributes: [.posixPermissions: 0o600])
            return
        }
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }

    public func clear() {
        entries = []
        try? FileManager.default.removeItem(at: file)
    }

    private func rewrite() {
        var data = Data()
        for e in entries {
            if let line = try? encoder.encode(e) { data.append(line); data.append(UInt8(ascii: "\n")) }
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: What a tool call looks like in the log

    /// A short description of a tool call that never includes file contents or memory notes.
    nonisolated public static func toolSummary(name: String, arguments: JSONValue?) -> String {
        func s(_ key: String) -> String? {
            guard let v = arguments?[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            return v
        }
        switch name {
        case "run_command": return s("command") ?? "(no command)"
        case "write_file", "read_file", "list_files": return s("path") ?? (name == "list_files" ? "(workspace)" : "(no path)")
        case "write_note_file": return s("name") ?? s("filename") ?? "(note file)"
        case "web_search": return s("query") ?? "(no query)"
        case "web_fetch": return s("url") ?? "(no address)"
        case "remember": return "a memory note"
        case "forget": return "a memory note"
        case "message_bot": return "to " + (s("to") ?? "a teammate")
        case "post_to_group": return "in " + (s("group") ?? "a group chat")
        case "set_thinking": return s("level") ?? ""
        case "forward_message", "send_attachment":
            // Names and counts only: never file contents or picture bytes.
            func list(_ key: String) -> [String] {
                if case .array(let a)? = arguments?[key] { return a.compactMap(\.stringValue) }
                return s(key).map { [$0] } ?? []
            }
            var parts: [String] = []
            let images = list("images") + list("image")
            if !images.isEmpty { parts.append("\(images.count) picture\(images.count == 1 ? "" : "s")") }
            let files = name == "send_attachment" ? list("path") + list("paths") : list("files") + list("file")
            parts += files.map { ($0 as NSString).lastPathComponent }
            if s("quote") != nil { parts.append("a quote") }
            if s("link") != nil { parts.append("a link") }
            let target = name == "forward_message" ? s("to") : s("group")
            let what = parts.isEmpty ? (name == "forward_message" ? "a message" : "a file") : parts.joined(separator: ", ")
            return what + (target.map { " to " + $0 } ?? "")
        default: return ""   // connector tools: their arguments may be private
        }
    }

    nonisolated public static func toolSummary(name: String, argumentsJSON: String) -> String {
        toolSummary(name: name, arguments: try? JSONValue.parse(argumentsJSON))
    }

    /// How an approval answer reads in the log.
    nonisolated public static func word(for status: ApprovalStatus) -> String {
        switch status {
        case .pending: return "waiting"
        case .approved: return "approved"
        case .denied: return "denied"
        case .expired: return "timed out"
        case .stopped: return "stopped"
        case .paused: return "paused"
        case .interrupted: return "interrupted"
        }
    }

    /// "ran", "failed" or "timed out", from a tool's text result.
    nonisolated public static func outcome(of output: String) -> (result: String, detail: String?) {
        if output.hasPrefix("Error") { return ("failed", output) }
        if output.hasPrefix("SEARCH FAILED") { return ("failed", output.split(separator: "\n").first.map(String.init)) }
        if output.hasPrefix("Not run: ") { return ("not run", String(output.dropFirst(9))) }
        for p in ["Not forwarded: ", "Not sent: ", "Not posted: "] where output.hasPrefix(p) {
            return ("not sent", String(output.dropFirst(p.count)))
        }
        if output.hasPrefix("Stopped after") { return ("timed out", nil) }
        if output.hasPrefix("Exit "), !output.hasPrefix("Exit 0.") {
            return ("failed", output.split(separator: "\n").first.map(String.init))
        }
        return ("ran", nil)
    }
}
