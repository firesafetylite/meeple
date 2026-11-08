import Foundation

public enum BotError: LocalizedError, Equatable {
    case emptyName
    case nameTooLong
    case jobTooLong
    case notFound
    case duplicateName
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let text): return text
        case .emptyName: return "Give the bot a name."
        case .nameTooLong: return "Keep the name under \(AppModel.maxNameLength) characters."
        case .jobTooLong: return "Keep the job to one or two sentences (under \(AppModel.maxJobLength) characters)."
        case .notFound: return "That bot no longer exists."
        case .duplicateName: return "Another bot already has that name. Pick a different one so teammates can tell them apart."
        }
    }
}

/// The whole app's state: the bot list, which one is selected, settings, and each bot's chat.
///
/// This is Meeple's core. It knows nothing about windows: replies, tool loops and bot-to-bot
/// tasks keep running whether or not a window is open. The host tells it about presence
/// (`setPresence`) and power (`systemWillSleep` / `systemDidWake`); see Background.swift.
@MainActor
public final class AppModel: ObservableObject {
    nonisolated public static let maxNameLength = 40
    nonisolated public static let maxJobLength = 300

    @Published public private(set) var bots: [Bot] = []
    @Published public private(set) var selectedBotID: UUID?
    @Published public private(set) var groups: [GroupChat] = []
    /// When set, the group chat shows instead of a bot's chat.
    @Published public private(set) var selectedGroupID: UUID?
    private var groupChats: [UUID: GroupChatViewModel] = [:]
    var groupPostTimes: [UUID: [Date]] = [:]
    /// Bots writing a reply in any group chat right now (the sidebar shows them online).
    @Published public private(set) var groupTypingBots: Set<UUID> = []
    @Published public private(set) var settings: AppSettings
    @Published public private(set) var hasAPIKey = false
    @Published public var errorMessage: String?
    /// Pause All: no chat streams and no tool runs until Resume. Not saved; Meeple starts unpaused.
    @Published public private(set) var isPaused = false
    /// True while a Meeple window is visible and Meeple is the active app. Starts true so a core
    /// without a host (tests, scripts) behaves like the old always-in-front app.
    @Published public private(set) var isUIActive = true
    /// Between `systemWillSleep()` and `systemDidWake()`.
    @Published public private(set) var isAsleep = false
    /// For the menu bar: working, waiting, unread. Updated shortly after any chat changes.
    @Published public private(set) var activity = CoreActivity()
    /// Shows macOS notifications; nil means the host can't (e.g. `swift run` without a bundle).
    public var notifier: Notifier?
    private var loopPauses: [UUID: LoopPause] = [:]
    private var activityScheduled = false

    public let storage: MeepleStorage
    public let secrets: SecretStore
    private let makeProvider: (AppSettings, SecretStore) -> ChatProvider
    var chats: [UUID: ChatViewModel] = [:]
    private var memories: [UUID: BotMemory] = [:]
    /// Used for new chats; tests shorten these.
    public var approvalTimeout: Duration = .seconds(120)
    /// Tool steps one reply may use (Settings → "Max tool steps per reply").
    public var maxToolRounds: Int { settings.maxToolSteps }
    /// Bot-to-bot messages go only through this router.
    public let router: TeamRouter
    /// Today's model requests and estimated tokens, shared by every chat and the router.
    public let usage: UsageMeter
    /// MCP connectors (settings in connectors.json, tokens in the private secrets file).
    public let connectors: ConnectorManager
    /// Tool runs, approval answers and bot-to-bot messages (activity.jsonl, capped).
    public let activityLog: ActivityLog
    nonisolated public static let botPausedReason = "You paused this bot."
    /// Saved prompts bots run on a schedule (routines.json). See Routines+App.swift.
    @Published public internal(set) var routines: [Routine] = []
    /// Routines whose run is in progress right now.
    @Published public internal(set) var runningRoutineIDs: Set<UUID> = []
    var routineTimer: Task<Void, Never>?
    /// The clock routines use (tests set it).
    public var routineClock: () -> Date = { Date() }

    public init(storage: MeepleStorage, secrets: SecretStore,
                makeProvider: ((AppSettings, SecretStore) -> ChatProvider)? = nil) {
        self.storage = storage
        self.secrets = secrets
        self.makeProvider = makeProvider ?? AppModel.liveProvider
        let loaded = storage.loadSettings()
        let meter = UsageMeter(storage: storage, limits: loaded.limits)
        self.settings = loaded
        Workspace.sandboxEnabled = loaded.commandSandbox
        Workspace.allowOutside = loaded.allowOutsideWorkspace
        self.usage = meter
        self.router = TeamRouter(storage: storage, limits: loaded.limits, usage: meter)
        self.connectors = ConnectorManager(root: storage.root, secrets: secrets)
        self.activityLog = ActivityLog(file: storage.root.appendingPathComponent("activity.jsonl"))
        router.activityLog = activityLog
        self.bots = storage.loadBots()
        self.groups = storage.loadGroups()
        router.host = self
        connectors.isPaused = { [weak self] in (self?.isPaused ?? true) || (self?.isAsleep ?? true) }
        if let saved = settings.selectedBotID, bots.contains(where: { $0.id == saved }) {
            selectedBotID = saved
        } else {
            selectedBotID = bots.first?.id
        }
        for pause in storage.loadLoopPauses() where bots.contains(where: { $0.id == pause.botID }) {
            loopPauses[pause.botID] = pause
        }
        refreshAPIKeyState()
        loadRoutinesSkippingMissed(now: Date())
        refreshActivity()
    }

    public static func liveProvider(_ settings: AppSettings, _ secrets: SecretStore) -> ChatProvider {
        if ProcessInfo.processInfo.environment["MEEPLE_FAKE_PROVIDER"] == "1" {
            return FakeChatProvider(delay: .milliseconds(60))
        }
        return OpenAICompatibleProvider(id: "xai", baseURL: settings.baseURL) {
            try secrets.read(SecretKeys.xaiAPIKey)
        }
    }

    /// Model ids the API at `baseURL` offers, using the saved key.
    public func availableModels(baseURL: String) async throws -> [String] {
        try await availableModelInfo(baseURL: baseURL).map(\.id)
    }

    /// Model list with each model's context window, which the provider reports. The windows are kept in
    /// `modelContextWindows` so compaction can size itself without the user entering anything.
    @discardableResult
    public func availableModelInfo(baseURL: String) async throws -> [OpenAICompatibleProvider.ModelInfo] {
        let u = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let secrets = self.secrets
        let provider = OpenAICompatibleProvider(id: "models", baseURL: u.isEmpty ? AppSettings.defaultBaseURL : u) {
            try secrets.read(SecretKeys.xaiAPIKey)
        }
        let info = try await provider.listModelsWithContext()
        var windows = modelContextWindows
        for m in info where m.contextTokens != nil { windows[m.id] = m.contextTokens }
        modelContextWindows = windows
        return info
    }

    /// Context windows learned from the provider, keyed by model id. Not persisted: it is refetched with the
    /// model list, and a stale window would compact at the wrong point.
    @Published public private(set) var modelContextWindows: [String: Int] = [:]

    /// The window for a model, from what the provider reported. Nil when it isn't known yet, which leaves
    /// compaction off rather than guessing a number that could truncate a conversation that would have fit.
    public func contextWindow(for model: String) -> Int? {
        if let exact = modelContextWindows[model] { return exact }
        // A per-bot model override may carry a suffix; try the bare id too.
        let bare = model.split(separator: "/").last.map(String.init) ?? model
        return modelContextWindows[bare]
    }

    public var selectedBot: Bot? { bots.first { $0.id == selectedBotID } }

    public func bot(_ id: UUID) -> Bot? { bots.first { $0.id == id } }

    /// The bot's own model, or the app-wide one.
    public func effectiveModel(for bot: Bot) -> String { bot.effectiveModel(appModel: settings.model) }

    /// The chat for a bot, created on first use.
    public func chat(for id: UUID) -> ChatViewModel? {
        if let existing = chats[id] { return existing }
        guard let bot = bot(id) else { return nil }
        let vm = ChatViewModel(bot: bot, storage: storage, provider: makeProvider(settings, secrets),
                               model: effectiveModel(for: bot), memory: memory(for: id))
        vm.approvalTimeout = approvalTimeout
        vm.maxToolRounds = maxToolRounds
        vm.router = router
        vm.activityLog = activityLog
        vm.usage = usage
        vm.isAlwaysAllowed = { [weak self] name in
            guard let s = self?.settings else { return false }
            return s.alwaysAllowAll || s.alwaysAllow.contains(name)
        }
        vm.onAlwaysAllow = { [weak self] name in try? self?.setAlwaysAllow(tool: name, true) }
        vm.connectorTools = { [weak self] in self?.connectors.tools(for: id) ?? [] }
        // From what the provider reported for this model; nil leaves compaction off rather than guessing.
        vm.contextWindowTokens = contextWindow(for: effectiveModel(for: bot)) ?? 0
        vm.autoRetryEnabled = settings.autoRetryEnabled
        // The prompt head was pinned before the router and connectors existed, so redo it once the wiring
        // is in place. After this it only changes when the bot, its memory or its teammates do.
        vm.refreshSystemPrompt()
        vm.isSystemAsleep = isAsleep
        vm.thinkingLevel = settings.thinkingLevel
        if isPaused { vm.pause() }
        if let saved = loopPauses[id] { vm.pause(reason: saved.reason) }
        if bot.paused { vm.pause(reason: Self.botPausedReason) }
        vm.onReplyFinished = { [weak self] botID in self?.attention(botID: botID, kind: .replyFinished) }
        vm.onNeedsAttention = { [weak self, weak vm] botID in
            let kind: AttentionKind = vm?.messages.last?.kind == .approval ? .needsApproval : .needsYou
            self?.attention(botID: botID, kind: kind)
        }
        chats[id] = vm
        // A callback rather than a Combine subscription: the core must build without Combine, which only
        // exists on Apple platforms.
        vm.onActivityRelevantChange = { [weak self] in self?.scheduleActivityRefresh() }
        refreshActivity()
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
        refreshActivity()
    }

    /// Resumes everything, including bots the loop check paused, but not bots the user paused one by one.
    public func resumeAll() {
        isPaused = false
        for (id, vm) in chats where bot(id)?.paused != true { vm.resume() }
        if !loopPauses.isEmpty {
            loopPauses.removeAll()
            saveLoopPauses()
        }
        refreshActivity()
    }

    /// Resumes one bot paused by the loop check or by the user (Pause All still wins).
    public func resumeBot(_ id: UUID) {
        if var b = bot(id), b.paused {
            b.paused = false
            do { try save(b) } catch { errorMessage = "Couldn't save that \(b.name) is resumed: \(error.localizedDescription)" }
        }
        guard !isPaused else { return }
        chats[id]?.resume()
        if loopPauses.removeValue(forKey: id) != nil { saveLoopPauses() }
    }

    /// Pauses or resumes one bot directly.
    ///
    /// No UI exposes this any more: the header button, the sidebar menu item and the bot settings toggle
    /// were all removed, so the user has no way to pause a bot. It stays because the group, routine and
    /// team code still honours a paused bot, and the tests exercise those paths with one.
    func setBotPaused(_ id: UUID, _ paused: Bool) throws {
        guard var b = bot(id) else { throw BotError.notFound }
        guard b.paused != paused else { return }
        if !paused { resumeBot(id); return }
        b.paused = true
        try save(b)
        chat(for: id)?.pause(reason: Self.botPausedReason)
        refreshActivity()
    }

    /// Bots paused by the loop check (saved across restarts).
    public var loopPausedBotIDs: Set<UUID> { Set(loopPauses.keys) }

    private func saveLoopPauses() {
        do {
            try storage.saveLoopPauses(loopPauses.values.sorted { $0.date < $1.date })
        } catch {
            errorMessage = "Couldn't save which bots are paused: \(error.localizedDescription)"
        }
    }

    // MARK: Presence, notifications, sleep (inputs from the host)

    /// The host reports whether a Meeple window is on screen and Meeple is the active app.
    public func setPresence(windowVisible: Bool, appActive: Bool) {
        let active = windowVisible && appActive
        guard active != isUIActive else { return }
        isUIActive = active
        if active, let id = selectedBotID, var bot = bot(id), bot.hasUnread {
            bot.hasUnread = false
            try? save(bot)
        }
        if active, let id = selectedGroupID { setGroupUnread(id, false) }
        refreshActivity()
    }

    /// Turning notifications on asks macOS for permission (only then). Returns a message to show
    /// if permission was refused or notifications aren't available.
    @discardableResult
    public func setNotificationsEnabled(_ on: Bool) async -> String? {
        var problem: String?
        var allowed = on
        if on {
            if let notifier {
                if !(await notifier.requestPermission()) {
                    allowed = false
                    problem = "macOS didn't allow notifications. Turn them on for Meeple in System Settings ▸ Notifications, then try again."
                }
            } else {
                allowed = false
                problem = "Notifications only work from the built Meeple.app."
            }
        }
        var next = settings
        next.notificationsEnabled = allowed
        do {
            try storage.saveSettings(next)
            settings = next
        } catch {
            problem = "Couldn't save settings: \(error.localizedDescription)"
        }
        return problem
    }

    /// A notification was clicked: show that bot. This never answers an approval card;
    /// cards resolve only from a click on the card inside the app.
    public func openFromNotification(botID: UUID) {
        if bot(botID) != nil { select(botID) }
    }

    /// The user pressed Approve or Deny on a "needs approval" notification. Resolves only that exact
    /// card in that bot's chat, the same way a click on the card does. A stale card (already answered,
    /// timed out, closed by a pause or a restart), a paused bot, Pause All or an unknown bot: nothing happens.
    @discardableResult
    public func answerFromNotification(botID: UUID, approvalID: UUID, approve: Bool) -> NotificationAnswer {
        guard bot(botID) != nil, let vm = chats[botID] else { return .ignored }
        guard vm.pendingApprovalIDs.contains(approvalID),
              vm.messages.contains(where: { $0.id == approvalID && $0.approval?.status == .pending }) else { return .ignored }
        if approve {
            guard !isPaused, !vm.isPaused, !isAsleep else { return .ignored }
            vm.approve(approvalID)
            return .approved
        }
        vm.deny(approvalID)
        return .denied
    }

    /// The Mac is about to sleep: replies talking to the network stop with a visible message,
    /// and nothing new starts until wake. Waiting approval cards keep their deadlines.
    public func systemWillSleep() {
        isAsleep = true
        for vm in chats.values {
            vm.isSystemAsleep = true
            vm.interruptForSleep()
        }
        refreshActivity()
    }

    /// The Mac woke: close approval cards whose time ran out during sleep, and allow work again.
    public func systemDidWake(now: Date = Date()) {
        isAsleep = false
        for vm in chats.values {
            vm.isSystemAsleep = false
            vm.expireOverdueApprovals(now: now)
        }
        refreshActivity()
    }

    private func attention(botID: UUID, kind: AttentionKind) {
        if botID != selectedBotID || !isUIActive, var bot = bot(botID), !bot.hasUnread {
            bot.hasUnread = true
            try? save(bot)
        }
        guard settings.notificationsEnabled, !isUIActive, let notifier, let bot = bot(botID) else { return }
        if kind == .replyFinished {
            // Only the end of a reply the user asked for, not each teammate step or a stopped reply.
            guard let vm = chats[botID], vm.lastHalt == nil, vm.currentTask?.originBotID == botID else { return }
        }
        var approvalID: UUID?
        var label: String?
        if kind == .needsApproval, let vm = chats[botID],
           let card = vm.messages.last(where: { $0.kind == .approval && $0.approval?.status == .pending }),
           let info = card.approval, vm.pendingApprovalIDs.contains(card.id) {
            approvalID = card.id
            label = BotNotification.toolLabel(name: info.toolName, argumentsJSON: info.arguments)
        }
        notifier.post(BotNotification(botID: botID, kind: kind, botName: bot.name, approvalID: approvalID, toolLabel: label))
    }

    private func scheduleActivityRefresh() {
        guard !activityScheduled else { return }
        activityScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.activityScheduled = false
                self?.refreshActivity()
            }
        }
    }

    /// Recomputes `activity` now (the menu bar normally gets it shortly after any change).
    public func refreshActivity() {
        var next = CoreActivity()
        for vm in chats.values {
            if vm.isWaitingForApproval { next.waitingForApproval += 1 } else if vm.isStreaming { next.working += 1 }
        }
        next.unread = bots.filter(\.hasUnread).count + groups.filter(\.hasUnread).count
        next.paused = isPaused
        next.asleep = isAsleep
        if next != activity { activity = next }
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

    /// Import: adds a bot whose files are already saved. Never replaces an existing one.
    func appendImportedBot(_ bot: Bot) {
        guard self.bot(bot.id) == nil else { return }
        bots.append(bot)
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
                          allowedTeammates: [UUID]? = nil, model: String? = nil) throws {
        guard var bot = bot(id) else { throw BotError.notFound }
        let (cleanName, cleanJob) = try validate(name: name, job: job)
        try checkUniqueName(cleanName, except: id)
        if let allowedTeammates { bot.allowedTeammates = cleanTeammates(allowedTeammates, for: id) }
        bot.name = cleanName
        bot.job = cleanJob
        bot.colorHex = colorHex
        bot.icon = MeepleIcon.migrate(icon).string
        // nil leaves the model alone; "" goes back to the app default.
        if let model { bot.model = Bot.cleanModel(model) }
        try save(bot)
    }

    /// Deletes one bot and only that bot's folder. The UI must confirm first.
    public func deleteBot(id: UUID) throws {
        guard let index = bots.firstIndex(where: { $0.id == id }) else { throw BotError.notFound }
        chats[id]?.stop()
        try storage.deleteBot(id: id)
        chats[id] = nil
        chats[id]?.onActivityRelevantChange = nil
        memories[id] = nil
        if loopPauses.removeValue(forKey: id) != nil { saveLoopPauses() }
        bots.remove(at: index)
        connectors.forgetBot(id)
        removeMember(id)
        removeRoutines(forBot: id)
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
        selectedGroupID = nil
        selectedBotID = id
        if let id, var bot = bot(id), bot.hasUnread {
            bot.hasUnread = false
            try? save(bot)
        }
        settings.selectedBotID = id
        try? storage.saveSettings(settings)
    }

    // MARK: Search (⇧⌘F)

    /// Searches every bot chat, group chat and bot name. Open chats use what's in memory; others load from disk.
    public func search(_ query: String, limit: Int = ChatSearch.defaultLimit) -> [ChatSearch.Section] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let botChats = bots.map { b in
            ChatSearch.BotChat(bot: b, messages: chats[b.id]?.messages ?? storage.loadMessages(botID: b.id))
        }
        let groupData = groups.map { g in
            ChatSearch.GroupChatData(group: g, messages: groupChats[g.id]?.messages ?? storage.loadGroupMessages(g.id))
        }
        return ChatSearch.search(query, bots: botChats, groups: groupData, limit: limit)
    }

    /// Opens the chat a search result belongs to.
    public func open(_ target: ChatSearch.Target) {
        switch target {
        case .bot(let id): select(id)
        case .group(let id): selectGroup(id)
        }
    }

    // MARK: Group chats

    public static let maxGroupMembers = 8

    /// Where you can forward a message: every bot's chat and every group, minus the chat it came from.
    public func forwardTargets(excluding: ForwardTarget? = nil) -> [ForwardTarget.Option] {
        let options = groups.map { ForwardTarget.Option(target: .group($0.id), name: $0.name) }
            + bots.map { ForwardTarget.Option(target: .bot($0.id), name: $0.name) }
        return options.filter { $0.target != excluding }
    }

    /// Forwards one of your chat's messages (its words, pictures and files, copied) into a bot's chat or a group.
    /// Returns a problem to show, or nil when it worked.
    @discardableResult
    public func forwardFromUser(text: String, author: String?, images: [ImageAttachment]?, files: [FileAttachment]?,
                                folder: URL?, fromName: String, to target: ForwardTarget) -> String? {
        let payload: OutgoingAttachments
        do {
            payload = try .forwarding(text: text, author: author, images: images, files: files, folder: folder, fromName: fromName)
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        switch target {
        case .bot(let id):
            guard let chat = chat(for: id) else { return "That bot is gone." }
            return chat.receiveForward(payload)
        case .group(let id):
            guard let chat = groupChat(for: id) else { return "That group is gone." }
            return chat.receiveForward(payload)
        }
    }

    /// The chat for a group, created on first use.
    public func groupChat(for id: UUID) -> GroupChatViewModel? {
        if let existing = groupChats[id] { return existing }
        guard let group = groups.first(where: { $0.id == id }) else { return nil }
        let vm = GroupChatViewModel(group: group, storage: storage, host: self)
        groupChats[id] = vm
        return vm
    }

    @discardableResult
    public func createGroup(name: String, memberIDs: [UUID], replyMode: GroupReplyMode = .relevant,
                            replyStyle: GroupReplyStyle = .thinkThenTalk) throws -> GroupChat {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let members = memberIDs.filter { bot($0) != nil }
        guard !trimmed.isEmpty else { throw BotError.invalid("Give the group chat a name.") }
        guard members.count >= 2 else { throw BotError.invalid("Pick at least two bots for a group chat.") }
        guard members.count <= Self.maxGroupMembers else { throw BotError.invalid("A group chat can have up to \(Self.maxGroupMembers) bots.") }
        let group = GroupChat(name: String(trimmed.prefix(Self.maxNameLength)), memberIDs: members, replyMode: replyMode,
                              replyStyle: replyStyle)
        groups.append(group)
        try storage.saveGroups(groups)
        selectGroup(group.id)
        return group
    }

    public func updateGroup(id: UUID, name: String, memberIDs: [UUID], replyMode: GroupReplyMode? = nil,
                            replyStyle: GroupReplyStyle? = nil) throws {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let members = memberIDs.filter { bot($0) != nil }
        guard !trimmed.isEmpty else { throw BotError.invalid("Give the group chat a name.") }
        guard members.count >= 2 else { throw BotError.invalid("Pick at least two bots for a group chat.") }
        groups[i].name = String(trimmed.prefix(Self.maxNameLength))
        groups[i].memberIDs = members
        if let replyMode { groups[i].replyMode = replyMode }
        if let replyStyle { groups[i].replyStyle = replyStyle }
        try storage.saveGroups(groups)
        groupChats[id]?.update(groups[i])
    }

    public func deleteGroup(id: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groupChats[id]?.stop()
        groupChats[id] = nil
        storage.deleteGroupMessages(id)
        groups.remove(at: index)
        try? storage.saveGroups(groups)
        if selectedGroupID == id { selectedGroupID = nil }
    }

    public func selectGroup(_ id: UUID?) {
        guard id == nil || groups.contains(where: { $0.id == id }) else { return }
        selectedGroupID = id
        if let id { setGroupUnread(id, false) }
    }

    func setGroupUnread(_ id: UUID, _ unread: Bool) {
        guard let i = groups.firstIndex(where: { $0.id == id }), groups[i].hasUnread != unread else { return }
        groups[i].hasUnread = unread
        try? storage.saveGroups(groups)
        groupChats[id]?.update(groups[i])
        refreshActivity()
    }

    /// A bot that was deleted leaves its groups; a group left with one bot is removed.
    private func removeMember(_ botID: UUID) {
        var changed = false
        for group in groups where group.memberIDs.contains(botID) {
            if group.memberIDs.count <= 2 {
                deleteGroup(id: group.id)
            } else if let i = groups.firstIndex(where: { $0.id == group.id }) {
                groups[i].memberIDs.removeAll { $0 == botID }
                groupChats[group.id]?.update(groups[i])
                changed = true
            }
        }
        if changed { try? storage.saveGroups(groups) }
    }

    private func save(_ bot: Bot) throws {
        try storage.saveBot(bot)
        if let i = bots.firstIndex(where: { $0.id == bot.id }) { bots[i] = bot }
        chats[bot.id]?.updateBot(bot)
        chats[bot.id]?.model = effectiveModel(for: bot)
        refreshActivity()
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

    public func updateSettings(model: String, baseURL: String, thinkingLevel: ThinkingLevel? = nil) throws {
        var next = settings
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        next.model = m.isEmpty ? AppSettings.defaultModel : m
        next.baseURL = u.isEmpty ? AppSettings.defaultBaseURL : u
        if let thinkingLevel { next.thinkingLevel = thinkingLevel }
        try storage.saveSettings(next)
        settings = next
        for vm in chats.values {
            vm.model = vm.bot.effectiveModel(appModel: next.model)
            vm.thinkingLevel = next.thinkingLevel
            vm.provider = makeProvider(next, secrets)
        }
    }

    /// "Max tool steps per reply". Applies to every open chat from its next tool step check.
    public func setMaxToolSteps(_ steps: Int) throws {
        var next = settings
        next.maxToolSteps = AppSettings.clampToolSteps(steps)
        try storage.saveSettings(next)
        settings = next
        for vm in chats.values { vm.maxToolRounds = next.maxToolSteps }
    }

    /// "Retry failed messages": a failed request is tried again before the error is shown.
    public func setAutoRetry(_ on: Bool) throws {
        var next = settings
        next.autoRetryEnabled = on
        try storage.saveSettings(next)
        settings = next
        for vm in chats.values { vm.autoRetryEnabled = on }
    }

    /// Lets file tools use paths outside the bot's workspace.
    public func setAllowOutsideWorkspace(_ on: Bool) throws {
        var next = settings
        next.allowOutsideWorkspace = on
        try storage.saveSettings(next)
        settings = next
        Workspace.allowOutside = on
    }

    /// Always allow (or ask again for) one tool.
    public func setAlwaysAllow(tool: String, _ on: Bool) throws {
        var next = settings
        next.alwaysAllow.removeAll { $0 == tool }
        if on { next.alwaysAllow.append(tool) }
        try storage.saveSettings(next)
        settings = next
    }

    /// Master switch: never show approval cards.
    public func setAlwaysAllowAll(_ on: Bool) throws {
        var next = settings
        next.alwaysAllowAll = on
        try storage.saveSettings(next)
        settings = next
    }

    /// Turns "Smart group replies" on or off for every group chat. Takes effect from the next message.
    public func setSmartGroupReplies(_ on: Bool) throws {
        var next = settings
        next.smartGroupReplies = on
        try storage.saveSettings(next)
        settings = next
    }

    /// Turns "Think before replying" on or off for every group chat. Off saves the private planning calls.
    public func setThinkBeforeReplying(_ on: Bool) throws {
        var next = settings
        next.thinkBeforeReplying = on
        try storage.saveSettings(next)
        settings = next
    }

    /// "Show tool calls": how much tool activity chats show. The Activity Log keeps everything either way.
    public func setToolCallDisplay(_ display: ToolCallDisplay) throws {
        var next = settings
        next.toolCallDisplay = display
        try storage.saveSettings(next)
        settings = next
    }

    /// Turns "Bots can ping each other" on or off for every group chat. Takes effect from the next reply.
    public func setBotsCanPing(_ on: Bool) throws {
        var next = settings
        next.botsCanPing = on
        try storage.saveSettings(next)
        settings = next
    }

    /// Turns the global quick launcher hotkey on or off.
    public func setQuickLauncherEnabled(_ on: Bool) throws {
        var next = settings
        next.quickLauncherEnabled = on
        try storage.saveSettings(next)
        settings = next
    }

    /// Turns the command sandbox for bot shell commands on or off.
    public func setCommandSandbox(_ on: Bool) throws {
        var next = settings
        next.commandSandbox = on
        try storage.saveSettings(next)
        settings = next
        Workspace.sandboxEnabled = on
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

    /// Saves the key to the secret store (a private file). Never written to logs.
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
        for id in ids {
            chat(for: id)?.pause(reason: reason)
            loopPauses[id] = LoopPause(botID: id, reason: reason)
        }
        saveLoopPauses()
    }
}


extension AppModel {
    public func teamGroupNames(for botID: UUID) -> [String] {
        groups.filter { $0.memberIDs.contains(botID) }.map(\.name)
    }

    public func teamPost(from botID: UUID, toGroup name: String, text: String) -> String {
        groupPost(from: botID, toGroup: name, text: text, attachments: nil)
    }

    public func teamForward(from botID: UUID, toGroup name: String, payload: OutgoingAttachments) -> String {
        let result = groupPost(from: botID, toGroup: name, text: payload.note, attachments: payload)
        if result.hasPrefix("Not posted: ") {
            return (payload.forward != nil ? "Not forwarded: " : "Not sent: ") + result.dropFirst("Not posted: ".count)
        }
        return result
    }

    private func groupPost(from botID: UUID, toGroup name: String, text: String, attachments: OutgoingAttachments?) -> String {
        guard let bot = bot(botID) else { return "Not posted: unknown bot." }
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let mine = groups.filter { $0.memberIDs.contains(botID) }
        let matches = mine.filter { $0.name.lowercased() == wanted }
        guard let group = matches.first ?? mine.first(where: { $0.name.lowercased().contains(wanted) && !wanted.isEmpty }) else {
            let names = mine.map(\.name)
            return "Not posted: you are not in a group chat called \"\(name)\"." + (names.isEmpty ? "" : " Your group chats: \(names.joined(separator: ", ")).")
        }
        let cutoff = Date().addingTimeInterval(-3600)
        let recent = groupPostTimes[botID, default: []].filter { $0 > cutoff }
        guard recent.count < GroupChatViewModel.postsPerHour else {
            return "Not posted: you have already posted \(GroupChatViewModel.postsPerHour) times in the last hour. Wait before posting again."
        }
        guard let vm = groupChat(for: group.id) else { return "Not posted: that group chat isn't available." }
        let result = vm.postFromBot(bot, text: text, attachments: attachments)
        if result.hasPrefix("Posted") || result.hasPrefix("Forwarded") || result.hasPrefix("Sent") {
            groupPostTimes[botID] = recent + [Date()]
        }
        return result
    }
}

extension AppModel: GroupHost {
    public func groupMessageArrived(_ groupID: UUID) {
        if groupID != selectedGroupID || !isUIActive { setGroupUnread(groupID, true) }
    }

    public func groupTypingChanged() {
        let now = Set(groupChats.values.flatMap(\.typing))
        if now != groupTypingBots { groupTypingBots = now }
    }

    public func groupBotIsBusy(_ botID: UUID, outside groupID: UUID) -> Bool {
        groupChats.contains { $0.key != groupID && $0.value.typing.contains(botID) }
    }

    public var groupBots: [Bot] { bots }
    public var groupIsPaused: Bool { isPaused }
    public var groupIsAsleep: Bool { isAsleep }
    public var groupModel: String { settings.model }
    public var groupThinkingLevel: ThinkingLevel { settings.thinkingLevel }
    public var groupSmartReplies: Bool { settings.smartGroupReplies }
    public var groupBotsCanPing: Bool { settings.botsCanPing }
    public var groupThinkFirst: Bool { settings.thinkBeforeReplying }
    public var groupUsage: UsageMeter { usage }
    public func groupProvider() -> ChatProvider { makeProvider(settings, secrets) }
    public func groupMemoryNotes(for botID: UUID) -> [MemoryNote] { memory(for: botID)?.notes ?? [] }
}
