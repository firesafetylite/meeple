import Foundation

public enum StorageError: LocalizedError, Equatable {
    case unsafePath(String)

    public var errorDescription: String? {
        switch self {
        case .unsafePath(let p): return "Refusing to touch a path outside the bots folder: \(p)"
        }
    }
}

/// Plain JSON files on disk:
///
///     <root>/settings.json
///     <root>/bots/<bot-id>/bot.json
///     <root>/bots/<bot-id>/chat.json
///
/// Default root is ~/Library/Application Support/Meeple (override with MEEPLE_DATA_DIR).
public final class MeepleStorage: @unchecked Sendable {
    public let root: URL
    public var botsDirectory: URL { root.appendingPathComponent("bots", isDirectory: true) }
    private let fm = FileManager.default
    private let encoder: JSONEncoder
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
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom(MeepleDateCoding.decode)
        try fm.createDirectory(at: botsDirectory, withIntermediateDirectories: true)
    }

    public func botFolder(_ id: UUID) -> URL {
        botsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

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

    // MARK: Chats

    public func loadMessages(botID: UUID) -> [ChatMessage] {
        let file = botFolder(botID).appendingPathComponent("chat.json")
        guard let data = try? Data(contentsOf: file) else { return [] }
        do {
            return try decoder.decode([ChatMessage].self, from: data)
        } catch {
            // Never silently overwrite a file we can't read: move it aside first.
            let stamp = Int(Date().timeIntervalSince1970)
            let aside = file.deletingLastPathComponent().appendingPathComponent("chat.unreadable-\(stamp).json")
            try? fm.moveItem(at: file, to: aside)
            return []
        }
    }

    public func saveMessages(_ messages: [ChatMessage], botID: UUID) throws {
        let folder = botFolder(botID)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(messages, to: folder.appendingPathComponent("chat.json"))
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
