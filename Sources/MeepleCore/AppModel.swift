import Foundation
import Combine

public enum BotError: LocalizedError, Equatable {
    case emptyName
    case nameTooLong
    case jobTooLong
    case notFound

    public var errorDescription: String? {
        switch self {
        case .emptyName: return "Give the bot a name."
        case .nameTooLong: return "Keep the name under \(AppModel.maxNameLength) characters."
        case .jobTooLong: return "Keep the job to one or two sentences (under \(AppModel.maxJobLength) characters)."
        case .notFound: return "That bot no longer exists."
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

    public init(storage: MeepleStorage, secrets: SecretStore,
                makeProvider: ((AppSettings, SecretStore) -> ChatProvider)? = nil) {
        self.storage = storage
        self.secrets = secrets
        self.makeProvider = makeProvider ?? AppModel.liveProvider
        self.settings = storage.loadSettings()
        self.bots = storage.loadBots()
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

    // MARK: Bots

    @discardableResult
    public func createBot(name: String, job: String, colorHex: String = BotPalette.defaultHex,
                          icon: String = BotIcons.defaultIcon) throws -> Bot {
        let (cleanName, cleanJob) = try validate(name: name, job: job)
        var bot = Bot(name: cleanName, job: cleanJob, colorHex: colorHex, icon: icon)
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
        bot.name = cleanName
        try save(bot)
    }

    /// Edit name, job, color and icon together (the edit sheet).
    public func updateBot(id: UUID, name: String, job: String, colorHex: String, icon: String) throws {
        guard var bot = bot(id) else { throw BotError.notFound }
        let (cleanName, cleanJob) = try validate(name: name, job: job)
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
