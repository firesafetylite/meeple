import Foundation

public enum ProviderError: LocalizedError, Equatable {
    case missingAPIKey
    case invalidBaseURL(String)
    case http(status: Int, body: String)
    case api(String)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey: return "No API key yet. Add your xAI API key in Settings (⌘,)."
        case .invalidBaseURL(let s): return "The server address \"\(s)\" isn't valid. Check Settings."
        case .http(let status, let body):
            let hint = status == 401 || status == 403 ? " Check your API key in Settings." : ""
            return "The AI service answered with error \(status).\(hint)" + (body.isEmpty ? "" : " \(body)")
        case .api(let message): return "The AI service reported an error: \(message)"
        case .badResponse(let message): return message
        }
    }
}

/// What a chat provider is asked for: the conversation (system prompt first), the model, and
/// the tools the model may call.
public struct ChatRequest: Sendable {
    public var messages: [ChatMessage]
    public var model: String
    public var tools: [ToolDefinition]
    /// OpenAI-style `reasoning_effort` ("low", "medium", "high"); nil sends nothing.
    public var reasoningEffort: String?
    /// Most tokens the reply may use (`max_tokens`); nil sends nothing.
    public var maxTokens: Int?
    /// Stable id for the conversation. Providers route follow-ups to the same server with it, which is
    /// what makes prompt caching hit: cache entries are stored per server/machine.
    public var conversationID: String

    public init(messages: [ChatMessage], model: String, tools: [ToolDefinition] = [], reasoningEffort: String? = nil,
                maxTokens: Int? = nil, conversationID: String = "") {
        self.conversationID = conversationID
        self.reasoningEffort = reasoningEffort
        self.maxTokens = maxTokens
        self.messages = messages
        self.model = model
        self.tools = tools
    }
}

/// What comes back while a reply streams. Tool calls are delivered whole, once they're complete.
public enum StreamEvent: Equatable, Sendable {
    case text(String)
    case toolCalls([ToolCall])
    /// What the server charged and how much of it was a cached prefix.
    case usage(prompt: Int, cached: Int)
}

/// Anything that can stream a chat reply. xAI is the first; others (OpenAI, Anthropic, local
/// models) plug in behind this protocol later.
public protocol ChatProvider: Sendable {
    var id: String { get }
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, Error>
}

/// Any OpenAI-compatible `/chat/completions` endpoint with streaming and tool calls (xAI Grok by default).
public struct OpenAICompatibleProvider: ChatProvider {
    public let id: String
    public let baseURL: String
    private let apiKey: @Sendable () throws -> String?
    private let session: URLSession

    public init(id: String = "xai", baseURL: String = AppSettings.defaultBaseURL,
                session: URLSession = .shared, apiKey: @escaping @Sendable () throws -> String?) {
        self.id = id
        self.baseURL = baseURL
        self.session = session
        self.apiKey = apiKey
    }

    public static func wireMessage(_ m: ChatMessage) -> JSONValue {
        var o: [String: JSONValue] = ["role": .string(m.role.rawValue), "content": .string(m.content)]
        if m.role == .user, let images = m.images?.filter({ $0.data != nil }), !images.isEmpty {
            var parts: [JSONValue] = []
            if !m.content.isEmpty { parts.append(["type": "text", "text": .string(m.content)]) }
            for image in images {
                let url = "data:\(image.mimeType);base64,\(image.data!.base64EncodedString())"
                parts.append(["type": "image_url", "image_url": ["url": .string(url)]])
            }
            o["content"] = .array(parts)
        }
        if let calls = m.toolCalls, !calls.isEmpty {
            o["tool_calls"] = .array(calls.map { call in
                ["id": .string(call.id), "type": "function",
                 "function": ["name": .string(ToolWireName.encode(call.name)), "arguments": .string(call.arguments)]]
            })
        }
        if m.role == .tool, let id = m.toolCallID { o["tool_call_id"] = .string(id) }
        return .object(o)
    }

    static func host(_ url: URL) -> String? { url.host?.lowercased() }

    static func speaksXAICache(_ host: String) -> Bool { host == "x.ai" || host.hasSuffix(".x.ai") }

    /// OpenAI caches per machine and takes `prompt_cache_key` to steer a conversation to the same one.
    /// Azure's OpenAI endpoints use the same field.
    static func speaksOpenAICache(_ host: String) -> Bool {
        host == "api.openai.com" || host.hasSuffix(".openai.azure.com") || host.hasSuffix(".openai.com")
    }

    /// A rejected request that looks like it failed over `stream_options`, which some OpenAI-compatible
    /// servers don't accept.
    static func isUsageRejection(status: Int, body: String) -> Bool {
        guard status == 400 || status == 422 else { return false }
        let lower = body.lowercased()
        return lower.contains("stream_options") || lower.contains("include_usage")
    }

    public static func wireTool(_ t: ToolDefinition) -> JSONValue {
        ["type": "function",
         "function": ["name": .string(ToolWireName.encode(t.name)), "description": .string(t.description), "parameters": t.parameters]]
    }

    public func makeRequest(_ chat: ChatRequest, key: String, askingForUsage: Bool = true) throws -> URLRequest {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else {
            throw ProviderError.invalidBaseURL(baseURL)
        }
        url.append(path: "chat/completions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let host = Self.host(url) ?? ""
        // Cache entries live on one server, so the provider needs a stable handle for the conversation to
        // keep follow-ups landing where the prefix is already cached. The name differs per provider.
        if Self.speaksXAICache(host), !chat.conversationID.isEmpty {
            request.setValue(chat.conversationID, forHTTPHeaderField: "x-grok-conv-id")
        }
        var body: [String: JSONValue] = [
            "model": .string(chat.model),
            "stream": true,
            "messages": .array(chat.messages.map(Self.wireMessage)),
        ]
        if Self.speaksOpenAICache(host), !chat.conversationID.isEmpty {
            body["prompt_cache_key"] = .string(chat.conversationID)
        }
        // Token counts arrive in a final chunk, so cache hits are visible instead of guessed at. Asked for
        // everywhere; `stream` retries without it if a server rejects the field.
        if askingForUsage { body["stream_options"] = .object(["include_usage": true]) }
        if !chat.tools.isEmpty { body["tools"] = .array(chat.tools.map(Self.wireTool)) }
        if let effort = chat.reasoningEffort { body["reasoning_effort"] = .string(effort) }
        if let maxTokens = chat.maxTokens { body["max_tokens"] = .number(Double(maxTokens)) }
        request.httpBody = try JSONEncoder().encode(JSONValue.object(body))
        return request
    }

    /// Model ids from `GET {baseURL}/models`, sorted. Throws if the API can't be reached or answers badly.
    public func listModels() async throws -> [String] {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else {
            throw ProviderError.invalidBaseURL(baseURL)
        }
        guard let key = try apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw ProviderError.missingAPIKey
        }
        url.append(path: "models")
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ProviderError.badResponse("The API didn't return a model list.")
        }
        return try Self.parseModelIDs(data)
    }

    /// One entry from the provider's model list. `context_length` is reported by most OpenAI-compatible
    /// servers (this app's included) and is what tells us when a conversation needs compacting.
    public struct ModelInfo: Equatable, Sendable {
        public var id: String
        public var contextTokens: Int?
    }

    public static func parseModelIDs(_ data: Data) throws -> [String] {
        Array(Set(try parseModels(data).map(\.id))).sorted()
    }

    public static func parseModels(_ data: Data) throws -> [ModelInfo] {
        struct List: Decodable {
            struct Item: Decodable {
                let id: String
                let context_length: Int?
            }
            let data: [Item]
        }
        let list = try JSONDecoder().decode(List.self, from: data)
        // Deduplicate by id, keeping the first that carries a window.
        var byID: [String: ModelInfo] = [:]
        for item in list.data {
            let existing = byID[item.id]
            if existing?.contextTokens == nil {
                byID[item.id] = ModelInfo(id: item.id, contextTokens: item.context_length)
            }
        }
        return byID.values.sorted { $0.id < $1.id }
    }

    /// The model list with context windows, where the provider reports them.
    public func listModelsWithContext() async throws -> [ModelInfo] {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else {
            throw ProviderError.invalidBaseURL(baseURL)
        }
        guard let key = try apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw ProviderError.missingAPIKey
        }
        url.append(path: "models")
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ProviderError.badResponse("The API didn't return a model list.")
        }
        return try Self.parseModels(data)
    }

    public func stream(_ chat: ChatRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let key = try apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                        throw ProviderError.missingAPIKey
                    }
                    var request = try makeRequest(chat, key: key)
                    var (bytes, response) = try await session.bytes(for: request)
                    var http = response as? HTTPURLResponse
                    // A server that doesn't know the usage field: drop it and try once more, so the reply
                    // still arrives and the app falls back to its own token estimate.
                    if let status = http?.statusCode, !(200..<300).contains(status) {
                        var probe = Data()
                        for try await byte in bytes {
                            probe.append(byte)
                            if probe.count >= 2_000 { break }
                        }
                        if Self.isUsageRejection(status: status, body: String(decoding: probe, as: UTF8.self)),
                           let retry = try? makeRequest(chat, key: key, askingForUsage: false) {
                            request = retry
                            (bytes, response) = try await session.bytes(for: request)
                            http = response as? HTTPURLResponse
                        } else {
                            throw ProviderError.http(status: status, body: Self.errorSummary(probe))
                        }
                    }
                    guard let http else {
                        throw ProviderError.badResponse("The AI service sent an unexpected response.")
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count >= 2_000 { break }
                        }
                        throw ProviderError.http(status: http.statusCode, body: Self.errorSummary(body))
                    }
                    var parser = SSEParser()
                    var lineBuffer = Data()
                    var partial: [Int: (id: String, name: String, arguments: String)] = [:]

                    func flushToolCalls() {
                        guard !partial.isEmpty else { return }
                        let calls = partial.keys.sorted().map { index -> ToolCall in
                            let p = partial[index]!
                            return ToolCall(id: p.id.isEmpty ? "call_\(index)" : p.id, name: ToolWireName.decode(p.name), arguments: p.arguments)
                        }
                        partial = [:]
                        continuation.yield(.toolCalls(calls))
                    }
                    /// Returns true at `[DONE]`.
                    func handle(_ events: [SSEParser.Event]) -> Bool {
                        for event in events {
                            switch event {
                            case .delta(let text):
                                continuation.yield(.text(text))
                            case .toolCall(let index, let id, let name, let arguments):
                                var p = partial[index] ?? (id: "", name: "", arguments: "")
                                if let id, !id.isEmpty { p.id = id }
                                if let name { p.name += name }
                                if let arguments { p.arguments += arguments }
                                partial[index] = p
                            case .usage(let prompt, let cached):
                                continuation.yield(.usage(prompt: prompt, cached: cached))
                            case .done:
                                return true
                            }
                        }
                        return false
                    }
                    // Read raw bytes and cut on newlines ourselves so blank lines and partial
                    // UTF-8 sequences are handled exactly.
                    var finished = false
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        lineBuffer.append(byte)
                        if byte == UInt8(ascii: "\n") {
                            let text = String(decoding: lineBuffer, as: UTF8.self)
                            lineBuffer.removeAll(keepingCapacity: true)
                            if try handle(parser.feed(text)) { finished = true; break }
                        }
                    }
                    if !finished {
                        if !lineBuffer.isEmpty { _ = try handle(parser.feed(String(decoding: lineBuffer, as: UTF8.self))) }
                        _ = try handle(parser.finish())
                    }
                    flushToolCalls()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Pulls a short human-readable message out of an error body. Never includes request headers.
    static func errorSummary(_ data: Data) -> String {
        struct Wrapped: Decodable { struct E: Decodable { let message: String? }; let error: E? }
        struct Flat: Decodable { let error: String?; let message: String? }
        if let w = try? JSONDecoder().decode(Wrapped.self, from: data), let m = w.error?.message { return m }
        if let f = try? JSONDecoder().decode(Flat.self, from: data), let m = f.error ?? f.message { return m }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(text.prefix(300))
    }
}

/// Offline provider for tests and demos (set MEEPLE_FAKE_PROVIDER=1).
/// Echoes back, and understands a few commands so tools can be tried without a key:
/// "remember …", "forget …", "time", "write file …", "ask <bot>: <task>".
public struct FakeChatProvider: ChatProvider {
    public let id = "fake"
    public var pieces: [String]?
    public var delay: Duration
    public var failWith: ProviderError?

    public init(pieces: [String]? = nil, delay: Duration = .milliseconds(0), failWith: ProviderError? = nil) {
        self.pieces = pieces
        self.delay = delay
        self.failWith = failWith
    }

    func plan(for request: ChatRequest) -> [StreamEvent] {
        if let pieces { return pieces.map { .text($0) } }
        let toolNames = Set(request.tools.map(\.name))
        guard let last = request.messages.last else { return [.text("Hello!")] }
        if last.role == .tool {
            return [.text("(offline demo) Tool \(last.toolName ?? "") said: "), .text(last.content)]
        }
        let text = last.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        func call(_ name: String, _ args: JSONValue) -> [StreamEvent] {
            [.text("(offline demo) Using \(name)… "),
             .toolCalls([ToolCall(id: "fake_\(UUID().uuidString.prefix(8))", name: name, arguments: args.jsonString)])]
        }
        if lower.hasPrefix("remember "), toolNames.contains("remember") {
            return call("remember", ["text": .string(String(text.dropFirst(9)))])
        }
        if lower.hasPrefix("forget "), toolNames.contains("forget") {
            return call("forget", ["note": .string(String(text.dropFirst(7)))])
        }
        if lower == "time", toolNames.contains("get_current_time") {
            return call("get_current_time", [:])
        }
        if lower.hasPrefix("ask "), toolNames.contains("message_bot"), let colon = text.firstIndex(of: ":") {
            let name = text[text.index(text.startIndex, offsetBy: 4)..<colon].trimmingCharacters(in: .whitespaces)
            let task = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return call("message_bot", ["to": .string(name), "message": .string(task)])
        }
        if text.hasPrefix("<bot_message"), let start = text.range(of: "\n---\n"), let end = text.range(of: "\n</bot_message>") {
            return [.text("(offline demo) A teammate asked: "), .text(String(text[start.upperBound..<end.lowerBound]))]
        }
        if lower.hasPrefix("write file "), toolNames.contains("write_note_file") {
            return call("write_note_file", ["filename": "demo", "text": .string(String(text.dropFirst(11)))])
        }
        return [.text("(offline demo) "), .text("You said: "), .text(text)]
    }

    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        let events = plan(for: request)
        let delay = delay
        let failure = failWith
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for event in events {
                        if delay > .zero { try await Task.sleep(for: delay) }
                        try Task.checkCancellation()
                        continuation.yield(event)
                    }
                    if let failure { throw failure }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
