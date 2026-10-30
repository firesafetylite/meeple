import XCTest
@testable import MeepleCore

final class ProviderTests: XCTestCase {
    override func setUp() { MockURLProtocol.reset() }

    func sse(_ pieces: [String]) -> [String] {
        pieces.map { piece in
            let escaped = String(data: try! JSONEncoder().encode(piece), encoding: .utf8)!
            return #"data: {"choices":[{"delta":{"content":\#(escaped)}}]}"# + "\n\n"
        } + ["data: [DONE]\n\n"]
    }

    func collect(_ stream: AsyncThrowingStream<StreamEvent, Error>) async throws -> [String] {
        var out: [String] = []
        for try await event in stream { if case .text(let p) = event { out.append(p) } }
        return out
    }

    let messages = [ChatMessage(role: .system, content: "sys"), ChatMessage(role: .user, content: "hi")]

    func testStreamsPiecesFromMockServer() async throws {
        MockURLProtocol.stub = .init(status: 200, chunks: sse(["Hel", "lo", " there"]))
        let provider = OpenAICompatibleProvider(baseURL: "https://mock.local/v1", session: MockURLProtocol.session()) { "test-key" }
        let pieces = try await collect(provider.stream(ChatRequest(messages: messages, model: "grok-test")))
        XCTAssertEqual(pieces.joined(), "Hello there")

        let request = try XCTUnwrap(MockURLProtocol.lastRequest)
        XCTAssertEqual(request.url?.absoluteString, "https://mock.local/v1/chat/completions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        let body = try XCTUnwrap(MockURLProtocol.lastBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "grok-test")
        XCTAssertEqual(json["stream"] as? Bool, true)
        let sent = try XCTUnwrap(json["messages"] as? [[String: String]])
        XCTAssertEqual(sent, [["role": "system", "content": "sys"], ["role": "user", "content": "hi"]])
    }

    func testStopsAtDone() async throws {
        MockURLProtocol.stub = .init(status: 200, chunks: sse(["a"]) + sse(["ignored"]))
        let provider = OpenAICompatibleProvider(baseURL: "https://mock.local/v1", session: MockURLProtocol.session()) { "k" }
        let pieces = try await collect(provider.stream(ChatRequest(messages: messages, model: "m")))
        XCTAssertEqual(pieces, ["a"])
    }

    func testHTTPErrorIsReportedWithoutKey() async throws {
        MockURLProtocol.stub = .init(status: 401, chunks: [#"{"error":{"message":"Incorrect API key"}}"#],
                                     headers: ["Content-Type": "application/json"])
        let provider = OpenAICompatibleProvider(baseURL: "https://mock.local/v1", session: MockURLProtocol.session()) { "secret-123" }
        do {
            _ = try await collect(provider.stream(ChatRequest(messages: messages, model: "m")))
            XCTFail("expected an error")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .http(status: 401, body: "Incorrect API key"))
            XCTAssertFalse(error.localizedDescription.contains("secret-123"))
        }
    }

    func testMissingKeyMakesNoRequest() async throws {
        let provider = OpenAICompatibleProvider(baseURL: "https://mock.local/v1", session: MockURLProtocol.session()) { nil }
        do {
            _ = try await collect(provider.stream(ChatRequest(messages: messages, model: "m")))
            XCTFail("expected an error")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .missingAPIKey)
        }
        XCTAssertEqual(MockURLProtocol.requestCount, 0)
    }

    func testInvalidBaseURL() async throws {
        let provider = OpenAICompatibleProvider(baseURL: "not a url", session: MockURLProtocol.session()) { "k" }
        do {
            _ = try await collect(provider.stream(ChatRequest(messages: messages, model: "m")))
            XCTFail("expected an error")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .invalidBaseURL("not a url"))
        }
    }

    func testFakeProviderEchoes() async throws {
        let pieces = try await collect(FakeChatProvider().stream(ChatRequest(messages: messages, model: "m")))
        XCTAssertTrue(pieces.joined().contains("hi"))
    }
}
