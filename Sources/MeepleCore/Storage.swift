import Foundation

public enum StorageError: LocalizedError, Equatable {
    case unsafePath(String)

    public var errorDescription: String? {
        switch self {
        case .unsafePath(let p): return "Refusing to touch a path outside the bots folder: \(p)"
        }
    }
}

/// Plain files on disk:
///
///     <root>/settings.json
///     <root>/usage.json                   today's model requests and estimated tokens
///     <root>/team/messages.jsonl          every bot-to-bot message (router log)
///     <root>/team/paused.json             bots paused by the loop check, until the user resumes them
///     <root>/bots/<bot-id>/bot.json       name, job, color, icon, unread
///     <root>/bots/<bot-id>/chat.jsonl     one message per line; a later line with the same id replaces an earlier one
///     <root>/bots/<bot-id>/memory.json    memory notes
///     <root>/bots/<bot-id>/files/         files the bot wrote (with approval)
///
/// Older versions kept the chat in `chat.json`; it is converted on first load and kept as
/// `chat.json.migrated`.
///
/// Default root is ~/Library/Application Support/Meeple (override with MEEPLE_DATA_DIR).
public final class MeepleStorage: @unchecked Sendable {
    public let root: URL
    public var botsDirectory: URL { root.appendingPathComponent("bots", isDirectory: true) }
    private let fm = FileManager.default
    private let encoder: JSONEncoder
    private let lineEncoder: JSONEncoder
    private let decoder: JSONDecoder

    public static func defaultRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["MEEPLE_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Meeple", isDirectory: true)
    }

    public init(root: URL) throws {
        self.root = root.standardizedFileURL
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom(MeepleDateCoding.encode)
        lineEncoder = JSONEncoder()
        lineEncoder.outputFormatting = [.sortedKeys]
        lineEncoder.dateEncodingStrategy = .custom(MeepleDateCoding.encode)
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom(MeepleDateCoding.decode)
        try fm.createDirectory(at: botsDirectory, withIntermediateDirectories: true)
    }

    public func botFolder(_ id: UUID) -> URL {
        botsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func chatFile(_ id: UUID) -> URL { botFolder(id).appendingPathComponent("chat.jsonl") }
    public func legacyChatFile(_ id: UUID) -> URL { botFolder(id).appendingPathComponent("chat.json") }
    public func memoryFile(_ id: UUID) -> URL { botFolder(id).appendingPathComponent("memory.json") }
    public func imagesFolder(botID id: UUID) -> URL { botFolder(id).appendingPathComponent("images", isDirectory: true) }
    public func groupImagesFolder(_ id: UUID) -> URL {
        root.appendingPathComponent("groups", isDirectory: true).appendingPathComponent("\(id.uuidString)-images", isDirectory: true)
    }
    public func filesFolder(_ id: UUID) -> URL { botFolder(id).appendingPathComponent("files", isDirectory: true) }

    // MARK: Bots

    public func loadBots() -> [Bot] {
        guard let entries = try? fm.contentsOfDirectory(at: botsDirectory, includingPropertiesForKeys: nil) else { return [] }
        var bots: [Bot] = []
        for folder in entries where folder.hasDirectoryPath {
            let file = folder.appendingPathComponent("bot.json")
            guard let data = try? Data(contentsOf: file),
                  let bot = try? decoder.decode(Bot.self, from: data),
                  bot.id.uuidString == folder.lastPathComponent else { continue }
            bots.append(bot)
        }
        return bots.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }

    public func saveBot(_ bot: Bot) throws {
        let folder = botFolder(bot.id)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(bot, to: folder.appendingPathComponent("bot.json"))
    }

    /// Removes exactly one bot's folder, and nothing else.
    public func deleteBot(id: UUID) throws {
        let folder = botFolder(id).standardizedFileURL
        guard folder.deletingLastPathComponent().standardizedFileURL.path == botsDirectory.standardizedFileURL.path,
              folder.lastPathComponent == id.uuidString else {
            throw StorageError.unsafePath(folder.path)
        }
        if fm.fileExists(atPath: folder.path) {
            try fm.removeItem(at: folder)
        }
    }

    // MARK: Chats (JSON lines)

    public func loadMessages(botID: UUID) -> [ChatMessage] {
        migrateLegacyChatIfNeeded(botID: botID)
        let file = chatFile(botID)
        guard let data = try? Data(contentsOf: file) else { return [] }
        var order: [UUID] = []
        var latest: [UUID: ChatMessage] = [:]
        var lineCount = 0
        var badLines = 0
        for line in data.split(separator: UInt8(ascii: "\n")) {
            if line.allSatisfy({ $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }) { continue }
            lineCount += 1
            guard let message = try? decoder.decode(ChatMessage.self, from: Data(line)) else {
                badLines += 1
                continue
            }
            if latest[message.id] == nil { order.append(message.id) }
            latest[message.id] = message
        }
        let messages = order.compactMap { latest[$0] }
        if badLines > 0 {
            // Keep an untouched copy before tidying, so nothing is ever lost.
            let stamp = Int(Date().timeIntervalSince1970)
            let aside = file.deletingLastPathComponent().appendingPathComponent("chat.unreadable-\(stamp).jsonl")
            if (try? fm.copyItem(at: file, to: aside)) != nil { try? saveMessages(messages, botID: botID) }
        } else if lineCount > max(64, messages.count * 2) {
            try? saveMessages(messages, botID: botID)   // compact superseded lines
        }
        return messages
    }

    /// The state of a manual /compact: which messages were folded out of the prompt, and the summary that
    /// stands in for them. Saved next to the chat so a relaunch keeps the smaller prompt instead of quietly
    /// putting every folded message back.
    public struct ChatFold: Codable, Equatable, Sendable {
        public var messageIDs: [UUID]
        public var summary: String
        public init(messageIDs: [UUID], summary: String) {
            self.messageIDs = messageIDs
            self.summary = summary
        }
    }

    public func chatFoldFile(_ id: UUID) -> URL { botFolder(id).appendingPathComponent("chat-fold.json") }

    public func loadChatFold(botID: UUID) -> ChatFold? {
        guard let data = try? Data(contentsOf: chatFoldFile(botID)) else { return nil }
        return try? JSONDecoder.meeple.decode(ChatFold.self, from: data)
    }

    public func saveChatFold(_ fold: ChatFold?, botID: UUID) throws {
        let file = chatFoldFile(botID)
        guard let fold else {
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            return
        }
        try fm.createDirectory(at: botFolder(botID), withIntermediateDirectories: true)
        try JSONEncoder.meeple.encode(fold).write(to: file, options: .atomic)
    }

    /// Appends new or changed messages as lines. Cheap, and safe if the app quits mid-write.
    public func appendMessages(_ messages: [ChatMessage], botID: UUID) throws {
        guard !messages.isEmpty else { return }
        let folder = botFolder(botID)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var payload = Data()
        for message in messages {
            payload.append(try lineEncoder.encode(message))
            payload.append(0x0A)
        }
        let file = chatFile(botID)
        guard fm.fileExists(atPath: file.path) else {
            try payload.write(to: file, options: .atomic)
            return
        }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([0x0A]) { payload.insert(0x0A, at: 0) }
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: payload)
    }

    /// Rewrites the whole chat (used for clearing and tidying).
    public func saveMessages(_ messages: [ChatMessage], botID: UUID) throws {
        let folder = botFolder(botID)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var payload = Data()
        for message in messages {
            payload.append(try lineEncoder.encode(message))
            payload.append(0x0A)
        }
        try payload.write(to: chatFile(botID), options: .atomic)
    }

    private func migrateLegacyChatIfNeeded(botID: UUID) {
        let legacy = legacyChatFile(botID)
        guard fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: chatFile(botID).path),
              let data = try? Data(contentsOf: legacy) else { return }
        if let messages = try? decoder.decode([ChatMessage].self, from: data) {
            do {
                try saveMessages(messages, botID: botID)
                try fm.moveItem(at: legacy, to: legacy.appendingPathExtension("migrated"))
            } catch {
                try? fm.removeItem(at: chatFile(botID))   // only the file we just wrote; legacy stays
            }
        } else {
            let stamp = Int(Date().timeIntervalSince1970)
            try? fm.moveItem(at: legacy, to: legacy.deletingLastPathComponent().appendingPathComponent("chat.unreadable-\(stamp).json"))
        }
    }

    // MARK: Memory

    public func loadMemory(botID: UUID) -> [MemoryNote] {
        let file = memoryFile(botID)
        guard let data = try? Data(contentsOf: file) else { return [] }
        do {
            return try decoder.decode([MemoryNote].self, from: data)
        } catch {
            let stamp = Int(Date().timeIntervalSince1970)
            try? fm.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("memory.unreadable-\(stamp).json"))
            return []
        }
    }

    public func saveMemory(_ notes: [MemoryNote], botID: UUID) throws {
        let folder = botFolder(botID)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(notes, to: memoryFile(botID))
    }

    // MARK: Team router log (JSON lines, append-only)

    public var teamFile: URL { root.appendingPathComponent("team", isDirectory: true).appendingPathComponent("messages.jsonl") }

    public func appendTeamMessage(_ message: TeamMessage) throws {
        let file = teamFile
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var payload = try lineEncoder.encode(message)
        payload.append(0x0A)
        guard fm.fileExists(atPath: file.path) else {
            try payload.write(to: file, options: .atomic)
            return
        }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([0x0A]) { payload.insert(0x0A, at: 0) }
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: payload)
    }

    /// Unreadable lines are skipped (the file is never rewritten).
    public func loadTeamMessages() -> [TeamMessage] {
        guard let data = try? Data(contentsOf: teamFile) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(TeamMessage.self, from: Data($0)) }
    }

    // MARK: Loop pauses

    private var loopPauseFile: URL { root.appendingPathComponent("team/paused.json") }

    /// Bots the loop check paused, with the reason shown in their chat. Unreadable → none.
    public func loadLoopPauses() -> [LoopPause] {
        guard let data = try? Data(contentsOf: loopPauseFile) else { return [] }
        return (try? decoder.decode([LoopPause].self, from: data)) ?? []
    }

    public func saveLoopPauses(_ pauses: [LoopPause]) throws {
        try FileManager.default.createDirectory(at: loopPauseFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(pauses, to: loopPauseFile)
    }

    // MARK: Daily usage

    public func loadUsage() -> DailyUsage? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("usage.json")) else { return nil }
        return try? decoder.decode(DailyUsage.self, from: data)
    }

    public func saveUsage(_ usage: DailyUsage) throws {
        try write(usage, to: root.appendingPathComponent("usage.json"))
    }

    // MARK: Settings

    public func loadSettings() -> AppSettings {
        let file = root.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: file),
              let settings = try? decoder.decode(AppSettings.self, from: data) else { return AppSettings() }
        return settings
    }

    public func saveSettings(_ settings: AppSettings) throws {
        try write(settings, to: root.appendingPathComponent("settings.json"))
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
    }
}
