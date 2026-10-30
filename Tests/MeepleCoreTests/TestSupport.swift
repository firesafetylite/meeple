import Foundation
@testable import MeepleCore

func makeTempRoot() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("MeepleTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Records what it was asked and replies with fixed pieces.
final class RecordingProvider: ChatProvider, @unchecked Sendable {
    let id = "recording"
    private let lock = NSLock()
    private var _requests: [ChatRequest] = []
    var requests: [ChatRequest] { lock.withLock { _requests } }
    var calls: [[ChatMessage]] { requests.map(\.messages) }
    let inner: FakeChatProvider

    init(pieces: [String] = ["Hel", "lo", "!"], delay: Duration = .zero, failWith: ProviderError? = nil) {
        inner = FakeChatProvider(pieces: pieces, delay: delay, failWith: failWith)
    }

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        lock.withLock { _requests.append(request) }
        return inner.stream(request)
    }
}

/// Plays one scripted round per request (text and/or tool calls), then a plain final answer.
final class ScriptedProvider: ChatProvider, @unchecked Sendable {
    let id = "scripted"
    private let lock = NSLock()
    private var _requests: [ChatRequest] = []
    var requests: [ChatRequest] { lock.withLock { _requests } }
    let rounds: [[StreamEvent]]
    let final: [StreamEvent]
    let delay: Duration

    init(rounds: [[StreamEvent]], final: [StreamEvent] = [.text("Done.")], delay: Duration = .zero) {
        self.rounds = rounds
        self.final = final
        self.delay = delay
    }

    /// The model keeps asking for the same tool forever.
    static func endless(_ name: String, arguments: String = "{}") -> ScriptedProvider {
        let rounds = (0..<50).map { n in [StreamEvent.toolCalls([ToolCall(id: "loop\(n)", name: name, arguments: arguments)])] }
        return ScriptedProvider(rounds: rounds)
    }

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        let n = lock.withLock { () -> Int in _requests.append(request); return _requests.count - 1 }
        let events = n < rounds.count ? rounds[n] : final
        let delay = delay
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for event in events {
                        if delay > .zero { try await Task.sleep(for: delay) }
                        try Task.checkCancellation()
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// A risky tool that counts how often it really ran.
@MainActor
final class SpyRiskyTool: MeepleTool {
    var runs = 0
    let definition = ToolDefinition(name: "spy_risky", description: "test", parameters: .objectSchema([:], required: []), risk: .risky)
    func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        runs += 1
        return "spy ran"
    }
}

func call(_ name: String, _ arguments: String = "{}", id: String = UUID().uuidString) -> StreamEvent {
    .toolCalls([ToolCall(id: id, name: name, arguments: arguments)])
}

/// Polls until a condition holds (or fails after ~2 s).
@MainActor
func waitUntil(_ timeout: Duration = .seconds(2), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let end = clock.now + timeout
    while clock.now < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

/// Stands in for the network so streaming is tested with no real API call.
final class MockURLProtocol: URLProtocol {
    struct Stub {
        var status: Int
        var chunks: [String]
        var headers: [String: String] = ["Content-Type": "text/event-stream"]
    }
    nonisolated(unsafe) static var stub = Stub(status: 200, chunks: [])
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var lastBody: Data?
    nonisolated(unsafe) static var requestCount = 0

    static func reset() {
        stub = Stub(status: 200, chunks: [])
        lastRequest = nil
        lastBody = nil
        requestCount = 0
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        MockURLProtocol.requestCount += 1
        MockURLProtocol.lastRequest = request
        if let body = request.httpBody {
            MockURLProtocol.lastBody = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            stream.close()
            MockURLProtocol.lastBody = data
        }
        let stub = MockURLProtocol.stub
        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in stub.chunks {
            client?.urlProtocol(self, didLoad: Data(chunk.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
