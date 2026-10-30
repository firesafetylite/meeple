import Foundation
import Combine

/// One bot's chat: its messages, the draft being typed, and the streaming reply.
@MainActor
public final class ChatViewModel: ObservableObject {
    @Published public private(set) var messages: [ChatMessage]
    @Published public var draft: String = ""
    @Published public private(set) var isStreaming = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var bot: Bot

    public var provider: ChatProvider
    public var model: String
    /// Called when a reply finishes (success or error); the app uses it for unread dots.
    public var onReplyFinished: ((UUID) -> Void)?

    private let storage: MeepleStorage
    private var streamTask: Task<Void, Never>?

    public init(bot: Bot, storage: MeepleStorage, provider: ChatProvider, model: String) {
        self.bot = bot
        self.storage = storage
        self.provider = provider
        self.model = model
        self.messages = storage.loadMessages(botID: bot.id)
    }

    public func updateBot(_ bot: Bot) { self.bot = bot }

    /// What is sent to the model: system prompt first, then the conversation (errors skipped).
    public func requestMessages(excluding excluded: UUID? = nil) -> [ChatMessage] {
        let history = messages.filter { !$0.isError && $0.id != excluded && !$0.content.isEmpty }
        return [ChatMessage(role: .system, content: bot.systemPrompt)] + history
    }

    public func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming else { return }
        draft = ""
        send(text: text)
    }

    public func send(text: String) {
        guard !isStreaming else { return }
        lastError = nil
        messages.append(ChatMessage(role: .user, content: text))
        let reply = ChatMessage(role: .assistant, content: "")
        messages.append(reply)
        persist()
        isStreaming = true
        let request = requestMessages(excluding: reply.id)
        let stream = provider.streamReply(messages: request, model: model)
        streamTask = Task { [weak self] in
            await self?.consume(stream, into: reply.id)
        }
    }

    public func stop() {
        streamTask?.cancel()
    }

    /// Waits for the current reply to finish (used by tests).
    public func waitForReply() async {
        await streamTask?.value
    }

    public func clearHistory() {
        guard !isStreaming else { return }
        messages = []
        persist()
    }

    private func consume(_ stream: AsyncThrowingStream<String, Error>, into id: UUID) async {
        do {
            for try await piece in stream {
                if Task.isCancelled { break }
                append(piece, to: id)
            }
        } catch is CancellationError {
            // Stopped by the user; keep what arrived.
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastError = message
            if let i = messages.firstIndex(where: { $0.id == id }) {
                if messages[i].content.isEmpty {
                    messages[i].content = message
                    messages[i].isError = true
                } else {
                    // Keep the partial reply; show the error separately.
                    messages.append(ChatMessage(role: .assistant, content: message, isError: true))
                }
            }
        }
        if let i = messages.firstIndex(where: { $0.id == id }), messages[i].content.isEmpty {
            messages.remove(at: i)  // stopped before anything arrived
        }
        isStreaming = false
        streamTask = nil
        persist()
        onReplyFinished?(bot.id)
    }

    private func append(_ piece: String, to id: UUID) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[i].content += piece
    }

    private func persist() {
        do { try storage.saveMessages(messages, botID: bot.id) }
        catch { lastError = "Couldn't save this chat: \(error.localizedDescription)" }
    }
}
