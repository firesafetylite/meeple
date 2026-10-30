import Foundation
import Combine

public enum BotError: LocalizedError, Equatable {
    case emptyName
    case nameTooLong
    case jobTooLong
    case notFound
    case duplicateName

    public var errorDescription: String? {
        switch self {
        case .emptyName: return "Give the bot a name."
        case .nameTooLong: return "Keep the name under \(AppModel.maxNameLength) characters."
        case .jobTooLong: return "Keep the job to one or two sentences (under \(AppModel.maxJobLength) characters)."
        case .notFound: return "That bot no longer exists."
        case .duplicateName: return "Another bot already has that name. Pick a different one so teammates can tell them apart."
        }
    }
}

/// The whole app's state: the bot list, which one is selected, settings, and each bot's chat.
@MainActor
public final class AppModel: ObservableObject {
    nonisolated public static let maxNameLength = 40
    nonisolated public static let maxJobLength = 300

    @Published public private(set) var bots: [Bot] = []
    @Published public private(set) var selectedBotID: UUID?
    @Published public private(set) var settings: AppSettings
    @Published public private(set) var hasAPIKey = false
    @Published public var errorMessage: String?
    /// Pause All: no chat streams and no tool runs until Resume. Not saved; Meeple starts unpaused.
    @Published public private(set) var isPaused = false

    public let storage: MeepleStorage
    public let secrets: SecretStore
    private let makeProvider: (AppSettings, SecretStore) -> ChatProvider
    private var chats: [UUID: ChatViewModel] = [:]
    private var memories: [UUID: BotMemory] = [:]
    /// Used for new chats; tests shorten these.
    public var approvalTimeout: Duration = .seconds(120)
    public var maxToolRounds = 5
    /// Bot-to-bot messages go only through this router.
    public let router: TeamRouter
    /// Today's model requests and estimated tokens, shared by every chat and the router.
    public let usage: UsageMeter
    /// MCP connectors (settings in connectors.json, tokens in the Keychain).
    public let connectors: ConnectorManager

    public init(storage: MeepleStorage, secrets: SecretStore,
                makeProvider: ((AppSettings, SecretStore) -> ChatProvider)? = nil) {
        self.storage = storage
        self.secrets = secrets
        self.makeProvider = makeProvider ?? AppModel.liveProvider
        let loaded = storage.loadSettings()
        let meter = UsageMeter(storage: storage, limits: loaded.limits)
        self.settings = loaded
        self.usage = meter
        self.router = TeamRouter(storage: storage, limits: loaded.limits, usage: meter)
        self.connectors = ConnectorManager(root: storage.root, secrets: secrets)
        self.bots = storage.loadBots()
        router.host = self
        connectors.isPaused = { [weak self] in self?.isPaused ?? true }
        if let saved = settings.selectedBotID, bots.contains(where: { $0.id == saved }) {
            selectedBotID = saved
        } else {
            selectedBotID = bots.first?.id
        }
        refreshAPIKeyState()
    }

    public static func liveProvider(_ settings: AppSettings, _ secrets: SecretStore) -> ChatProvider {
        if ProcessInfo.processInfo.environment["MEEPLE_FAKE_PROVIDER"] == "1" {
            return FakeChatProvider(delay: .milliseconds(60))
        }
        return OpenAICompatibleProvider(id: "xai", baseURL: settings.baseURL) {
            try secrets.read(SecretKeys.xaiAPIKey)
        }
    }

    public var selectedBot: Bot? { bots.first { $0.id == selectedBotID } }

    public func bot(_ id: UUID) -> Bot? { bots.first { $0.id == id } }

    /// The chat for a bot, created on first use.
    public func chat(for id: UUID) -> ChatViewModel? {
        if let existing = chats[id] { return existing }
        guard let bot = bot(id) else { return nil }
        let vm = ChatViewModel(bot: bot, storage: storage, provider: makeProvider(settings, secrets),
                               model: settings.model, memory: memory(for: id))
        vm.approvalTimeout = approvalTimeout
        vm.maxToolRounds = maxToolRounds
        vm.router = router
        vm.usage = usage
        vm.connectorTools = { [weak self] in self?.connectors.tools(for: id) ?? [] }
        if isPaused { vm.pause() }
        vm.onReplyFinished = { [weak self] botID in self?.replyFinished(botID: botID) }
        vm.onNeedsAttention = { [weak self] botID in self?.replyFinished(botID: botID) }
        chats[id] = vm
        return vm
    }

    /// A bot's memory notes, loaded on first use.
    public func memory(for id: UUID) -> BotMemory? {
        if let existing = memories[id] { return existing }
        guard bot(id) != nil else { return nil }
        let memory = BotMemory(botID: id, storage: storage)
        memories[id] = memory
        return memory
    }

    // MARK: Pause All

    /// Stops every reply now, closes waiting approval cards (their tools don't run) and blocks
    /// new replies and tool runs until `resumeAll()`.
    public func pauseAll() {
        isPaused = true
        for vm in chats.values { vm.pause() }
    }

    public func resumeAll() {
        isPaused = false
        for vm in chats.values { vm.resume() }
    }

    /// Resumes one bot paused by the loop check (Pause All still wins).
    public func resumeBot(_ id: UUID) {
        guard !isPaused else { return }
        chats[id]?.resume()
    }

    // MARK: Bots

    @discardableResult
    public func createBot(name: String, job: String, colorHex: String = BotPalette.defaultHex,
                          icon: String = BotIcons.defaultIcon, allowedTeammates: [UUID] = []) throws -> Bot {
        let (cleanName, cleanJob) = try validate(name: name, job: job)
        try checkUniqueName(cleanName, except: nil)
        var bot = Bot(name: cleanName, job: cleanJob, colorHex: colorHex, icon: icon,
                      allowedTeammates: cleanTeammates(allowedTeammates, for: nil))
        // Keep creation order stable even when two bots are made in the same instant.
        if let last = bots.last?.createdAt, bot.createdAt <= last { bot.createdAt = last.addingTimeInterval(0.001) }
        try storage.saveBot(bot)
        bots.append(bot)
        select(bot.id)
        return bot
    }

    public func renameBot(id: UUID, to name: String) throws {
        guard var bot = bot(id) else { throw BotError.notFound }
        let (cleanName, _) = try validate(name: name, job: bot.job)
        try checkUniqueName(cleanName, except: id)
        bot.name = cleanName
        try save(bot)
    }

    /// Edit name, job, color and icon together (the edit sheet).
    public func updateBot(id: UUID, name: String, job: String, colorHex: String, icon: String,
                          allowedTeammates: [UUID]? = nil) throws {
        guard var bot = bot(id) else { throw BotError.notFound }
        let (cleanName, cleanJob) = try validate(name: name, job: job)
        try checkUniqueName(cleanName, except: id)
        if let allowedTeammates { bot.allowedTeammates = cleanTeammates(allowedTeammates, for: id) }
        bot.name = cleanName
        bot.job = cleanJob
        bot.colorHex = colorHex
        bot.icon = icon
        try save(bot)
    }

    /// Deletes one bot and only that bot's folder. The UI must confirm first.
    public func deleteBot(id: UUID) throws {
        guard let index = bots.firstIndex(where: { $0.id == id }) else { throw BotError.notFound }
        chats[id]?.stop()
        try storage.deleteBot(id: id)
        chats[id] = nil
        memories[id] = nil
        bots.remove(at: index)
        connectors.forgetBot(id)
        for var other in bots where other.allowedTeammates.contains(id) {
            other.allowedTeammates.removeAll { $0 == id }
            try? save(other)
        }
        if selectedBotID == id {
            let next = bots.indices.contains(index) ? bots[index] : bots.last
            select(next?.id)
        }
    }

    public func select(_ id: UUID?) {
        guard id == nil || bot(id!) != nil else { return }
        selectedBotID = id
        if let id, var bot = bot(id), bot.hasUnread {
            bot.hasUnread = false
            try? save(bot)
        }
        settings.selectedBotID = id
        try? storage.saveSettings(settings)
    }

    func replyFinished(botID: UUID) {
        guard botID != selectedBotID, var bot = bot(botID), !bot.hasUnread else { return }
        bot.hasUnread = true
        try? save(bot)
    }

    private func save(_ bot: Bot) throws {
        try storage.saveBot(bot)
        if let i = bots.firstIndex(where: { $0.id == bot.id }) { bots[i] = bot }
        chats[bot.id]?.updateBot(bot)
    }

    /// Teammates are found by name, so names must be unique (ignoring case).
    private func checkUniqueName(_ name: String, except id: UUID?) throws {
        if bots.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            throw BotError.duplicateName
        }
    }

    private func cleanTeammates(_ ids: [UUID], for id: UUID?) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { $0 != id && bot($0) != nil && seen.insert($0).inserted }
    }

    private func validate(name: String, job: String) throws -> (String, String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanJob = job.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw BotError.emptyName }
        guard cleanName.count <= AppModel.maxNameLength else { throw BotError.nameTooLong }
        guard cleanJob.count <= AppModel.maxJobLength else { throw BotError.jobTooLong }
        return (cleanName, cleanJob)
    }

    // MARK: Settings and API key

    public func updateSettings(model: String, baseURL: String) throws {
        var next = settings
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        next.model = m.isEmpty ? AppSettings.defaultModel : m
        next.baseURL = u.isEmpty ? AppSettings.defaultBaseURL : u
        try storage.saveSettings(next)
        settings = next
        for vm in chats.values {
            vm.model = next.model
            vm.provider = makeProvider(next, secrets)
        }
    }

    /// Saves the team limits and daily budget (values are clamped to sane ranges).
    public func updateLimits(_ limits: TeamLimits) throws {
        var next = settings
        next.limits = limits.sanitized
        try storage.saveSettings(next)
        settings = next
        router.limits = next.limits
        usage.limits = next.limits
    }

    /// Saves the key to the Keychain only. Never written to disk or logs by Meeple.
    public func setAPIKey(_ key: String) throws {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            try secrets.delete(SecretKeys.xaiAPIKey)
        } else {
            try secrets.write(clean, account: SecretKeys.xaiAPIKey)
        }
        refreshAPIKeyState()
    }

    public func removeAPIKey() throws {
        try secrets.delete(SecretKeys.xaiAPIKey)
        refreshAPIKeyState()
    }

    public func refreshAPIKeyState() {
        let key = (try? secrets.read(SecretKeys.xaiAPIKey)) ?? nil
        hasAPIKey = !(key ?? "").isEmpty
    }
}

extension AppModel: TeamHost {
    public var teamBots: [Bot] { bots }
    public var teamIsPaused: Bool { isPaused }
    public func teamChat(for id: UUID) -> ChatViewModel? { chat(for: id) }
    public func teamPause(_ ids: [UUID], reason: String) {
        for id in ids { chat(for: id)?.pause(reason: reason) }
    }
}
