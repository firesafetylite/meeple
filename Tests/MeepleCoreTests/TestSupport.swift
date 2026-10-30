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
    private var _calls: [[ChatMessage]] = []
    var calls: [[ChatMessage]] { lock.withLock { _calls } }
    let inner: FakeChatProvider

    init(pieces: [String] = ["Hel", "lo", "!"], delay: Duration = .zero, failWith: ProviderError? = nil) {
        inner = FakeChatProvider(pieces: pieces, delay: delay, failWith: failWith)
    }

    func streamReply(messages: [ChatMessage], model: String) -> AsyncThrowingStream<String, Error> {
        lock.withLock { _calls.append(messages) }
        return inner.streamReply(messages: messages, model: model)
    }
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
