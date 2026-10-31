import Foundation

/// A `.meeple` file: one or more bots as plain JSON. It carries only what a bot *is*
/// (name, job, look, model, teammates by name, memory notes) and, if asked, its chat text.
/// It never carries API keys, connector tokens, secrets.json, connectors.json, settings,
/// workspace files, the activity log or routines; the exporter has no access path to them.
public struct BotExportFile: Codable, Equatable, Sendable {
    public var format: String
    public var schemaVersion: Int
    public var exportedAt: Date
    public var bots: [ExportedBot]

    public init(bots: [ExportedBot], exportedAt: Date = Date()) {
        format = BotExport.format
        schemaVersion = BotExport.schemaVersion
        self.exportedAt = exportedAt
        self.bots = bots
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? ""
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        exportedAt = (try? c.decodeIfPresent(Date.self, forKey: .exportedAt)) ?? Date(timeIntervalSince1970: 0)
        bots = try c.decodeIfPresent([ExportedBot].self, forKey: .bots) ?? []
    }
}

public struct ExportedBot: Codable, Equatable, Sendable {
    public var name: String
    public var job: String
    public var colorHex: String
    public var icon: String
    public var model: String?
    /// Teammates this bot may message, by name (ids mean nothing on another Mac).
    public var teammates: [String]
    public var memory: [ExportedNote]
    /// Present only when the user ticked "Include chat history".
    public var history: [ExportedMessage]?

    public init(name: String, job: String, colorHex: String, icon: String, model: String?,
                teammates: [String], memory: [ExportedNote], history: [ExportedMessage]?) {
        self.name = name; self.job = job; self.colorHex = colorHex; self.icon = icon; self.model = model
        self.teammates = teammates; self.memory = memory; self.history = history
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        job = (try? c.decodeIfPresent(String.self, forKey: .job)) ?? ""
        colorHex = (try? c.decodeIfPresent(String.self, forKey: .colorHex)) ?? BotPalette.defaultHex
        icon = (try? c.decodeIfPresent(String.self, forKey: .icon)) ?? BotIcons.defaultIcon
        model = try? c.decodeIfPresent(String.self, forKey: .model)
        teammates = ((try? c.decodeIfPresent([Lossy<String>].self, forKey: .teammates)) ?? []).compactMap(\.value)
        memory = ((try? c.decodeIfPresent([Lossy<ExportedNote>].self, forKey: .memory)) ?? []).compactMap(\.value)
        history = (try? c.decodeIfPresent([Lossy<ExportedMessage>].self, forKey: .history))?.compactMap(\.value)
        // Count checks need the raw sizes, so damaged entries still count toward the caps.
        rawMemoryCount = (try? c.decodeIfPresent([Skip].self, forKey: .memory))?.count ?? memory.count
        rawHistoryCount = (try? c.decodeIfPresent([Skip].self, forKey: .history))?.count ?? (history?.count ?? 0)
    }

    var rawMemoryCount: Int = 0
    var rawHistoryCount: Int = 0

    enum CodingKeys: String, CodingKey { case name, job, colorHex, icon, model, teammates, memory, history }

    public static func == (a: ExportedBot, b: ExportedBot) -> Bool {
        a.name == b.name && a.job == b.job && a.colorHex == b.colorHex && a.icon == b.icon && a.model == b.model
            && a.teammates == b.teammates && a.memory == b.memory && a.history == b.history
    }
}

public struct ExportedNote: Codable, Equatable, Sendable {
    public var text: String
    public var fromBot: Bool
    public var createdAt: Date?
    public init(text: String, fromBot: Bool, createdAt: Date?) { self.text = text; self.fromBot = fromBot; self.createdAt = createdAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        fromBot = (try? c.decodeIfPresent(Bool.self, forKey: .fromBot)) ?? false
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
    }
}

public struct ExportedMessage: Codable, Equatable, Sendable {
    /// "user" or "assistant".
    public var role: String
    public var text: String
    public var date: Date?
    public init(role: String, text: String, date: Date?) { self.role = role; self.text = text; self.date = date }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decode(String.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        date = try? c.decodeIfPresent(Date.self, forKey: .date)
    }
}

/// Decodes one array element, turning a broken one into nil instead of failing the array.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
/// Decodes anything; used only to count array elements.
struct Skip: Decodable { init(from decoder: Decoder) throws {} }

public enum BotImportError: LocalizedError, Equatable {
    case tooLarge
    case notMeepleFile
    case newerVersion(Int)
    case unsupportedVersion(Int)
    case noBots
    case tooMany(String)
    case damagedBot(Int)

    public var errorDescription: String? {
        switch self {
        case .tooLarge: return "That file is too big to be a Meeple export (the limit is 50 MB)."
        case .notMeepleFile: return "That isn't a Meeple bot file, or it's damaged."
        case .newerVersion(let v): return "That file was made by a newer Meeple (format \(v)). Update Meeple and try again."
        case .unsupportedVersion(let v): return "That file uses an unknown format version (\(v))."
        case .noBots: return "That file has no bots in it."
        case .tooMany(let what): return "That file has too many \(what) to import."
        case .damagedBot(let n): return "Bot \(n) in that file is damaged, so nothing was imported."
        }
    }
}

public enum BotExport {
    public static let format = "meeple.bots"
    public static let schemaVersion = 1
    public static let fileExtension = "meeple"
    public static let maxFileBytes = 50 * 1024 * 1024
    public static let maxBots = 100
    public static let maxHistory = 20_000
    public static let maxMessageLength = 100_000
    public static let maxModelLength = 120
    public static let maxTeammates = 100

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func encode(_ file: BotExportFile) throws -> Data { try encoder().encode(file) }

    /// Checks size, format and counts before anything is created. Unknown fields are ignored.
    public static func decode(_ data: Data) throws -> BotExportFile {
        guard data.count <= maxFileBytes else { throw BotImportError.tooLarge }
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { throw BotImportError.notMeepleFile }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        // Decode the envelope first so a damaged bot can be named.
        struct Envelope: Decodable {
            var format: String?; var schemaVersion: Int?; var bots: [Skip]?
        }
        guard let env = try? d.decode(Envelope.self, from: data), env.format == format else { throw BotImportError.notMeepleFile }
        let version = env.schemaVersion ?? 0
        if version > schemaVersion { throw BotImportError.newerVersion(version) }
        if version < 1 { throw BotImportError.unsupportedVersion(version) }
        let rawCount = env.bots?.count ?? 0
        guard rawCount > 0 else { throw BotImportError.noBots }
        guard rawCount <= maxBots else { throw BotImportError.tooMany("bots") }
        struct Bots: Decodable { var bots: [Lossy<ExportedBot>] }
        guard let list = try? d.decode(Bots.self, from: data) else { throw BotImportError.notMeepleFile }
        if let bad = list.bots.firstIndex(where: { $0.value == nil }) { throw BotImportError.damagedBot(bad + 1) }
        var file = try d.decode(BotExportFile.self, from: data)
        file.bots = list.bots.compactMap(\.value)
        for b in file.bots {
            if b.rawMemoryCount > BotMemory.maxNotes { throw BotImportError.tooMany("memory notes") }
            if b.rawHistoryCount > maxHistory { throw BotImportError.tooMany("messages") }
            if b.teammates.count > maxTeammates { throw BotImportError.tooMany("teammates") }
        }
        return file
    }

    /// Removes control characters (newlines too) and trims.
    static func oneLine(_ s: String, max: Int) -> String {
        let cleaned = String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(max))
    }

    /// Keeps newlines and tabs, drops other control characters.
    static func text(_ s: String, max: Int) -> String {
        let keep = CharacterSet(charactersIn: "\n\t")
        let cleaned = String(String.UnicodeScalarView(s.unicodeScalars.filter {
            keep.contains($0) || !CharacterSet.controlCharacters.contains($0)
        }))
        return String(cleaned.prefix(max))
    }

    /// "Name", then "Name 2", "Name 3"… never matching a name in `taken` (case-insensitive).
    public static func uniqueName(_ base: String, taken: [String], maxLength: Int = AppModel.maxNameLength) -> String {
        let lower = Set(taken.map { $0.lowercased() })
        let clean = base.isEmpty ? "Imported Bot" : base
        if !lower.contains(clean.lowercased()) { return String(clean.prefix(maxLength)) }
        var n = 2
        while true {
            let suffix = " \(n)"
            let candidate = String(clean.prefix(maxLength - suffix.count)).trimmingCharacters(in: .whitespaces) + suffix
            if !lower.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }

    static func cleanColor(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        let hex = t.hasPrefix(BotPalette.customPrefix) ? String(t.dropFirst(BotPalette.customPrefix.count)) : t
        let ok = hex.count == 7 && hex.hasPrefix("#") && hex.dropFirst().allSatisfy(\.isHexDigit)
        return ok ? t : BotPalette.defaultHex
    }
}

@MainActor
extension AppModel {
    /// Builds a `.meeple` file for these bots. History is left out unless asked for, and even then
    /// only the words of the user's and the bot's own text messages go in: no images, tool calls,
    /// tool output, approval cards or team messages.
    public func exportBots(ids: [UUID], includeHistory: Bool, now: Date = Date()) throws -> Data {
        let chosen = bots.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { throw BotError.notFound }
        let names = Dictionary(uniqueKeysWithValues: bots.map { ($0.id, $0.name) })
        let list = chosen.map { bot -> ExportedBot in
            let notes = (memory(for: bot.id)?.notes ?? storage.loadMemory(botID: bot.id))
                .map { ExportedNote(text: $0.text, fromBot: $0.source == .bot, createdAt: $0.createdAt) }
            var history: [ExportedMessage]?
            if includeHistory {
                let messages = chats[bot.id]?.messages ?? storage.loadMessages(botID: bot.id)
                history = messages.compactMap { m in
                    guard m.kind == .text, !m.isError, m.team == nil, !m.content.isEmpty,
                          m.role == .user || (m.role == .assistant && (m.toolCalls ?? []).isEmpty) else { return nil }
                    return ExportedMessage(role: m.role == .user ? "user" : "assistant", text: m.content, date: m.date)
                }
            }
            return ExportedBot(name: bot.name, job: bot.job, colorHex: bot.colorHex, icon: bot.icon, model: bot.model,
                               teammates: bot.allowedTeammates.compactMap { names[$0] }, memory: notes, history: history)
        }
        return try BotExport.encode(BotExportFile(bots: list, exportedAt: now))
    }

    /// Adds every bot in the file as a NEW bot with a new id. Existing bots are never changed.
    /// Names that clash get " 2", " 3"… Teammate names point at bots from the same file first,
    /// then at bots already here; names that match nothing are dropped.
    @discardableResult
    public func importBots(from data: Data) throws -> [Bot] {
        let file = try BotExport.decode(data)
        var taken = bots.map(\.name)
        var created: [(bot: Bot, source: ExportedBot)] = []
        var byOldName: [String: UUID] = [:]
        var stamp = max(Date(), (bots.last?.createdAt ?? .distantPast).addingTimeInterval(0.001))
        for item in file.bots {
            let name = BotExport.uniqueName(BotExport.oneLine(item.name, max: AppModel.maxNameLength), taken: taken)
            taken.append(name)
            let model = Bot.cleanModel(item.model.map { BotExport.oneLine($0, max: BotExport.maxModelLength) })
            let bot = Bot(name: name, job: BotExport.text(item.job, max: AppModel.maxJobLength).trimmingCharacters(in: .whitespacesAndNewlines),
                          colorHex: BotExport.cleanColor(item.colorHex), icon: item.icon, createdAt: stamp, model: model)
            stamp = stamp.addingTimeInterval(0.001)
            created.append((bot, item))
            let key = BotExport.oneLine(item.name, max: 200).lowercased()
            if byOldName[key] == nil { byOldName[key] = bot.id }
        }
        let existing = Dictionary(bots.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
        var result: [Bot] = []
        for entry in created {
            var bot = entry.bot
            var seen = Set<UUID>()
            bot.allowedTeammates = entry.source.teammates.compactMap { raw in
                let key = BotExport.oneLine(raw, max: 200).lowercased()
                return byOldName[key] ?? existing[key]
            }.filter { $0 != bot.id && seen.insert($0).inserted }
            try storage.saveBot(bot)
            let notes = entry.source.memory.prefix(BotMemory.maxNotes).compactMap { n -> MemoryNote? in
                let t = BotExport.text(n.text, max: BotMemory.maxNoteLength).trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : MemoryNote(text: t, source: n.fromBot ? .bot : .user, createdAt: n.createdAt ?? Date())
            }
            if !notes.isEmpty { try storage.saveMemory(Array(notes), botID: bot.id) }
            if let history = entry.source.history {
                let messages = history.prefix(BotExport.maxHistory).compactMap { m -> ChatMessage? in
                    let role: ChatRole
                    switch m.role { case "user": role = .user; case "assistant": role = .assistant; default: return nil }
                    let t = BotExport.text(m.text, max: BotExport.maxMessageLength)
                    return t.isEmpty ? nil : ChatMessage(role: role, content: t, date: m.date ?? Date())
                }
                if !messages.isEmpty { try storage.saveMessages(Array(messages), botID: bot.id) }
            }
            appendImportedBot(bot)
            result.append(bot)
        }
        return result
    }
}
