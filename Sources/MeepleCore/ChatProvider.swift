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

/// Anything that can stream a chat reply. xAI is the first; others (OpenAI, Anthropic, local
/// models) plug in behind this protocol later.
public protocol ChatProvider: Sendable {
    var id: String { get }
    /// Streams the reply as text pieces. `messages` already includes the system prompt first.
    func streamReply(messages: [ChatMessage], model: String) -> AsyncThrowingStream<String, Error>
}

/// Any OpenAI-compatible `/chat/completions` endpoint with streaming (xAI Grok by default).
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

    public func makeRequest(messages: [ChatMessage], model: String, key: String) throws -> URLRequest {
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
        let body = RequestBody(model: model, stream: true,
                               messages: messages.map { .init(role: $0.role.rawValue, content: $0.content) })
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    public func streamReply(messages: [ChatMessage], model: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let key = try apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                        throw ProviderError.missingAPIKey
                    }
                    let request = try makeRequest(messages: messages, model: model, key: key)
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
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
                    func handle(_ events: [SSEParser.Event]) -> Bool {
                        for event in events {
                            switch event {
                            case .delta(let text): continuation.yield(text)
                            case .done: return true
                            }
                        }
                        return false
                    }
                    // Read raw bytes and cut on newlines ourselves so blank lines and partial
                    // UTF-8 sequences are handled exactly.
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        lineBuffer.append(byte)
                        if byte == UInt8(ascii: "\n") {
                            let text = String(decoding: lineBuffer, as: UTF8.self)
                            lineBuffer.removeAll(keepingCapacity: true)
                            if try handle(parser.feed(text)) { continuation.finish(); return }
                        }
                    }
                    if !lineBuffer.isEmpty { _ = try parser.feed(String(decoding: lineBuffer, as: UTF8.self)) }
                    _ = try handle(parser.finish())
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

    private struct RequestBody: Encodable {
        struct Message: Encodable { let role: String; let content: String }
        let model: String
        let stream: Bool
        let messages: [Message]
    }
}

/// Offline provider for tests and demos (set MEEPLE_FAKE_PROVIDER=1). Echoes back in pieces.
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

    public func streamReply(messages: [ChatMessage], model: String) -> AsyncThrowingStream<String, Error> {
        let lastUser = messages.last(where: { $0.role == .user })?.content ?? ""
        let parts = pieces ?? ["(offline demo) ", "You said: ", lastUser]
        let delay = delay
        let failure = failWith
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for part in parts {
                        if delay > .zero { try await Task.sleep(for: delay) }
                        try Task.checkCancellation()
                        continuation.yield(part)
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
