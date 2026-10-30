import Foundation
import MCP

/// One tool as a connector's MCP server describes it (cached in connectors.json; no secrets).
public struct MCPToolInfo: Codable, Equatable, Sendable {
    public var name: String
    public var title: String?
    public var description: String
    public var inputSchema: JSONValue
    /// MCP annotations. Missing means "unknown", which Meeple treats as risky.
    public var readOnlyHint: Bool?
    public var destructiveHint: Bool?

    public init(name: String, title: String? = nil, description: String = "", inputSchema: JSONValue = .object([:]),
                readOnlyHint: Bool? = nil, destructiveHint: Bool? = nil) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.readOnlyHint = readOnlyHint
        self.destructiveHint = destructiveHint
    }
}

public struct MCPCallResult: Equatable, Sendable {
    public var text: String
    public var isError: Bool
    public init(text: String, isError: Bool) { self.text = text; self.isError = isError }
}

public enum MCPConnectionError: LocalizedError, Equatable {
    case invalidURL
    case timedOut(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "The connector address isn't a valid http(s) URL."
        case .timedOut(let what): return "The connector didn't answer in time (\(what))."
        case .failed(let message): return message
        }
    }
}

/// The few MCP operations Meeple needs. The app uses `SDKMCPConnection` (official Swift SDK);
/// tests can swap in anything that conforms.
public protocol MCPConnection: AnyObject, Sendable {
    func connect() async throws
    func listTools() async throws -> [MCPToolInfo]
    func callTool(name: String, arguments: JSONValue) async throws -> MCPCallResult
    func close() async
}

/// MCP over Streamable HTTP via the official SDK. The bearer token only lives in memory here
/// and is added as a header on each request; the SDK's logger is left as its no-op default.
public final class SDKMCPConnection: MCPConnection, @unchecked Sendable {
    private let endpoint: URL
    private let client: Client
    private let transport: HTTPClientTransport

    public init(endpoint: URL, token: String?, requestTimeout: TimeInterval = 60) {
        self.endpoint = endpoint
        self.client = Client(name: "Meeple", version: "0.1")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.httpCookieStorage = nil
        config.urlCache = nil
        let bearer = token.flatMap { $0.isEmpty ? nil : "Bearer \($0)" }
        self.transport = HTTPClientTransport(endpoint: endpoint, configuration: config, streaming: false,
                                             requestModifier: { request in
                                                 var r = request
                                                 if let bearer { r.setValue(bearer, forHTTPHeaderField: "Authorization") }
                                                 return r
                                             })
    }

    public func connect() async throws {
        _ = try await client.connect(transport: transport)
    }

    public func listTools() async throws -> [MCPToolInfo] {
        var out: [MCPToolInfo] = []
        var cursor: String?
        for _ in 0..<20 {   // at most 20 pages
            let page = try await client.listTools(cursor: cursor)
            out += page.tools.map(Self.info)
            guard let next = page.nextCursor, !next.isEmpty else { break }
            cursor = next
        }
        return out
    }

    public func callTool(name: String, arguments: JSONValue) async throws -> MCPCallResult {
        let args: [String: Value]
        if case .object = arguments {
            args = try JSONDecoder().decode([String: Value].self, from: JSONEncoder().encode(arguments))
        } else { args = [:] }
        let result = try await client.callTool(name: name, arguments: args)
        return MCPCallResult(text: Self.text(of: result.content), isError: result.isError ?? false)
    }

    public func close() async { await client.disconnect() }

    static func info(_ tool: Tool) -> MCPToolInfo {
        let schema = (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(tool.inputSchema))) ?? .object([:])
        return MCPToolInfo(name: tool.name, title: tool.annotations.title ?? tool.title,
                           description: tool.description ?? "", inputSchema: schema,
                           readOnlyHint: tool.annotations.readOnlyHint, destructiveHint: tool.annotations.destructiveHint)
    }

    static func text(of content: [Tool.Content]) -> String {
        content.map { item -> String in
            switch item {
            case .text(let text, _, _): return text
            case .image(_, let mime, _, _): return "[image \(mime) not shown]"
            case .audio(_, let mime, _, _): return "[audio \(mime) not shown]"
            case .resource(let resource, _, _):
                return resource.text ?? "[resource \(resource.uri) (\(resource.mimeType ?? "binary")) not shown]"
            case .resourceLink(let uri, let name, _, _, _, _): return "[link: \(name) \(uri)]"
            }
        }.joined(separator: "\n")
    }
}

/// Runs `operation` but gives up after `limit` (or when the caller is cancelled), even if the
/// operation itself ignores cancellation. The operation is cancelled either way.
public func withDeadline<T: Sendable>(_ limit: Duration, what: String,
                                      _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    let gate = DeadlineGate<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            gate.install(continuation)
            let work = Task {
                do { gate.finish(.success(try await operation())) } catch { gate.finish(.failure(error)) }
            }
            let timer = Task {
                try? await Task.sleep(for: limit)
                if !Task.isCancelled { gate.finish(.failure(MCPConnectionError.timedOut(what))) }
            }
            gate.onFinish { work.cancel(); timer.cancel() }
        }
    } onCancel: {
        gate.finish(.failure(CancellationError()))
    }
}

private final class DeadlineGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var pending: Result<T, Error>?
    private var done = false
    private var cleanup: (() -> Void)?

    func install(_ c: CheckedContinuation<T, Error>) {
        lock.lock()
        if let pending { done = true; lock.unlock(); c.resume(with: pending); return }
        if done { lock.unlock(); c.resume(throwing: CancellationError()); return }
        continuation = c
        lock.unlock()
    }

    func onFinish(_ f: @escaping () -> Void) {
        lock.lock()
        if done { lock.unlock(); f(); return }
        cleanup = f
        lock.unlock()
    }

    func finish(_ result: Result<T, Error>) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        guard let c = continuation else {
            // Cancelled before the continuation was installed.
            if pending == nil { pending = result }
            lock.unlock(); return
        }
        done = true
        continuation = nil
        let f = cleanup
        cleanup = nil
        lock.unlock()
        c.resume(with: result)
        f?()
    }
}
