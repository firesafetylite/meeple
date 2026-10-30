import Foundation
import Combine

/// One bot's chat: its messages, the draft being typed, and the reply in progress.
///
/// A reply can take several rounds: the model streams text and may ask for tools; Meeple runs
/// them (risky ones only after the user clicks Approve on a card) and sends the results back,
/// up to `maxToolRounds` times per reply.
@MainActor
public final class ChatViewModel: ObservableObject {
    @Published public private(set) var messages: [ChatMessage]
    @Published public var draft: String = ""
    /// True for the whole reply, including while waiting on an approval card.
    @Published public private(set) var isStreaming = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var bot: Bot
    /// Set by Pause All. While paused nothing streams and no tool runs.
    @Published public private(set) var isPaused = false

    public var provider: ChatProvider
    public var model: String
    public let memory: BotMemory
    public var tools: ToolRegistry
    public var maxToolRounds = 5
    public var approvalTimeout: Duration = .seconds(120)
    /// Called when a reply finishes (success or error); the app uses it for unread dots.
    public var onReplyFinished: ((UUID) -> Void)?
    /// Called when an approval card appears and waits for the user.
    public var onNeedsAttention: ((UUID) -> Void)?

    private let storage: MeepleStorage
    private var replyTask: Task<Void, Never>?
    private var haltStatus: ApprovalStatus?
    private var pendingApprovals: [UUID: CheckedContinuation<ApprovalStatus, Never>] = [:]
    private var approvalTimers: [UUID: Task<Void, Never>] = [:]
    /// What is already on disk, so saving only appends what changed.
    private var saved: [UUID: ChatMessage] = [:]

    public init(bot: Bot, storage: MeepleStorage, provider: ChatProvider, model: String,
                memory: BotMemory? = nil, tools: ToolRegistry? = nil) {
        self.bot = bot
        self.storage = storage
        self.provider = provider
        self.model = model
        self.memory = memory ?? BotMemory(botID: bot.id, storage: storage)
        self.tools = tools ?? .standard()
        var loaded = storage.loadMessages(botID: bot.id)
        for m in loaded { saved[m.id] = m }
        // A card still "waiting" from a previous run can never be answered now.
        for i in loaded.indices where loaded[i].approval?.status == .pending {
            loaded[i].approval?.status = .expired
        }
        self.messages = loaded
        persist()
    }

    public func updateBot(_ bot: Bot) { self.bot = bot }

    public var systemPrompt: String {
        SystemPromptBuilder.build(for: bot, memory: memory.notes, toolNames: tools.definitions.map(\.name))
    }

    /// What is sent to the model: system prompt first, then the conversation. Errors, approval
    /// cards and half-finished tool exchanges are left out.
    public func requestMessages() -> [ChatMessage] {
        let history = messages.filter { !$0.isError && $0.kind == .text }
        let answered = Set(history.filter { $0.role == .tool }.compactMap(\.toolCallID))
        var asked = Set<String>()
        var out: [ChatMessage] = [ChatMessage(role: .system, content: systemPrompt)]
        for var m in history {
            switch m.role {
            case .assistant:
                if let calls = m.toolCalls {
                    let kept = calls.filter { answered.contains($0.id) }
                    kept.forEach { asked.insert($0.id) }
                    m.toolCalls = kept.isEmpty ? nil : kept
                }
                if m.toolCalls == nil && m.content.isEmpty { continue }
            case .tool:
                guard let id = m.toolCallID, asked.contains(id) else { continue }
            case .system:
                continue
            case .user:
                if m.content.isEmpty { continue }
            }
            out.append(m)
        }
        return out
    }

    public func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming, !isPaused else { return }
        draft = ""
        send(text: text)
    }

    public func send(text: String) {
        guard !isStreaming else { return }
        guard !isPaused else {
            lastError = "Meeple is paused. Resume to send messages."
            return
        }
        lastError = nil
        haltStatus = nil
        messages.append(ChatMessage(role: .user, content: text))
        persist()
        isStreaming = true
        replyTask = Task { [weak self] in await self?.runReply() }
    }

    /// Stops this chat's reply. A waiting approval card is closed and its tool does not run.
    public func stop() { halt(.stopped) }

    /// Pause All: stops this chat now and refuses new replies and tool runs until resumed.
    public func pause() {
        isPaused = true
        halt(.paused)
    }

    public func resume() { isPaused = false }

    /// Waits for the current reply to finish (used by tests).
    public func waitForReply() async { await replyTask?.value }

    public func clearHistory() {
        guard !isStreaming else { return }
        messages = []
        do {
            try storage.saveMessages([], botID: bot.id)
            saved = [:]
        } catch { lastError = "Couldn't save this chat: \(error.localizedDescription)" }
    }

    // MARK: Approval (only ever called by the user's click on a card)

    public var pendingApprovalIDs: [UUID] { Array(pendingApprovals.keys) }

    public func approve(_ cardID: UUID) { resolveApproval(cardID, .approved) }
    public func deny(_ cardID: UUID) { resolveApproval(cardID, .denied) }

    private func resolveApproval(_ cardID: UUID, _ status: ApprovalStatus) {
        guard let continuation = pendingApprovals.removeValue(forKey: cardID) else { return }  // one answer only
        approvalTimers.removeValue(forKey: cardID)?.cancel()
        if let i = messages.firstIndex(where: { $0.id == cardID }) {
            messages[i].approval?.status = status
        }
        persist()
        continuation.resume(returning: status)
    }

    private func waitForApproval(_ cardID: UUID) async -> ApprovalStatus {
        let timeout = approvalTimeout
        return await withCheckedContinuation { continuation in
            pendingApprovals[cardID] = continuation
            approvalTimers[cardID] = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self?.resolveApproval(cardID, .expired)
            }
        }
    }

    private func halt(_ status: ApprovalStatus) {
        guard isStreaming else { return }
        if haltStatus == nil { haltStatus = status }
        for id in Array(pendingApprovals.keys) { resolveApproval(id, status) }
        replyTask?.cancel()
    }

    // MARK: The reply loop

    private var blockedStatus: ApprovalStatus? {
        haltStatus ?? (isPaused ? .paused : nil)
    }

    private func runReply() async {
        var toolRounds = 0
        while blockedStatus == nil {
            let reply = ChatMessage(role: .assistant, content: "")
            messages.append(reply)
            let request = ChatRequest(messages: requestMessages(), model: model, tools: tools.definitions)
            var calls: [ToolCall] = []
            var failed = false
            do {
                for try await event in provider.stream(request) {
                    if Task.isCancelled || blockedStatus != nil { break }
                    switch event {
                    case .text(let piece): append(piece, to: reply.id)
                    case .toolCalls(let more): calls += more
                    }
                }
            } catch is CancellationError {
            } catch {
                if blockedStatus == nil && !Task.isCancelled {
                    record(error, into: reply.id)
                    failed = true
                }
            }
            if failed || Task.isCancelled || blockedStatus != nil || calls.isEmpty {
                removeIfEmpty(reply.id)
                break
            }
            if toolRounds >= maxToolRounds {
                removeIfEmpty(reply.id)
                let note = "Stopped after \(maxToolRounds) tool steps in one reply."
                messages.append(ChatMessage(role: .assistant, content: note, isError: true))
                lastError = note
                break
            }
            if let i = messages.firstIndex(where: { $0.id == reply.id }) { messages[i].toolCalls = calls }
            persist()
            for call in calls {
                let result = await execute(call)
                messages.append(ChatMessage(role: .tool, content: result, toolCallID: call.id, toolName: call.name))
                persist()
            }
            toolRounds += 1
        }
        isStreaming = false
        replyTask = nil
        persist()
        onReplyFinished?(bot.id)
    }

    private func execute(_ call: ToolCall) async -> String {
        if let status = blockedStatus { return "Not run: " + status.notRunReason }
        guard let tool = tools.tool(named: call.name) else {
            return "Error: there is no tool called \"\(call.name)\"."
        }
        guard let arguments = try? JSONValue.parse(call.arguments), case .object = arguments else {
            return "Error: the arguments were not a valid JSON object."
        }
        if tool.definition.risk == .risky {
            let card = ChatMessage(role: .assistant, content: "", kind: .approval,
                                   approval: ApprovalInfo(toolName: call.name, summary: tool.summary(for: arguments),
                                                          arguments: arguments.jsonString, toolCallID: call.id))
            messages.append(card)
            persist()
            onNeedsAttention?(bot.id)
            let status = await waitForApproval(card.id)
            guard status == .approved else { return "Not run: " + status.notRunReason }
            if let status = blockedStatus { return "Not run: " + status.notRunReason }
        }
        do {
            let context = ToolContext(botID: bot.id, memory: memory, filesFolder: storage.filesFolder(bot.id))
            return try await tool.run(arguments, context: context)
        } catch {
            return "Error: " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func append(_ piece: String, to id: UUID) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].content += piece
    }

    private func record(_ error: Error, into id: UUID) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        lastError = message
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        if messages[i].content.isEmpty {
            messages[i].content = message
            messages[i].isError = true
        } else {
            messages.append(ChatMessage(role: .assistant, content: message, isError: true))
        }
    }

    private func removeIfEmpty(_ id: UUID) {
        if let i = messages.firstIndex(where: { $0.id == id }),
           messages[i].content.isEmpty, messages[i].toolCalls == nil {
            messages.remove(at: i)
        }
    }

    /// Appends new or changed messages to chat.jsonl; rewrites the file only if one was removed.
    private func persist() {
        let current = Set(messages.map(\.id))
        do {
            if saved.keys.contains(where: { !current.contains($0) }) {
                let keep = messages.filter { !($0.role == .assistant && $0.content.isEmpty && $0.toolCalls == nil && $0.kind == .text) }
                try storage.saveMessages(keep, botID: bot.id)
                saved = Dictionary(keep.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
            } else {
                let changed = messages.filter { saved[$0.id] != $0 && !($0.role == .assistant && $0.content.isEmpty && $0.toolCalls == nil && $0.kind == .text) }
                try storage.appendMessages(changed, botID: bot.id)
                for m in changed { saved[m.id] = m }
            }
        } catch {
            lastError = "Couldn't save this chat: \(error.localizedDescription)"
        }
    }
}
