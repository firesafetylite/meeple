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

    func testToolCallDeltasAreAssembledFromMockServer() async throws {
        let lines = [
            #"data: {"choices":[{"delta":{"content":"Let me check. "}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"remember","arguments":""}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"text\":"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"call_b","function":{"name":"get_current_time","arguments":"{}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"tea\"}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#,
            "data: [DONE]",
        ]
        // Split the stream at odd places, like a real network would.
        let whole = lines.map { $0 + "\n\n" }.joined()
        var chunks: [String] = []
        var rest = Substring(whole)
        while !rest.isEmpty { chunks.append(String(rest.prefix(37))); rest = rest.dropFirst(37) }
        MockURLProtocol.stub = .init(status: 200, chunks: chunks)
        let provider = OpenAICompatibleProvider(baseURL: "https://mock.local/v1", session: MockURLProtocol.session()) { "k" }
        var events: [StreamEvent] = []
        for try await e in provider.stream(ChatRequest(messages: messages, model: "m")) { events.append(e) }
        XCTAssertEqual(events, [
            .text("Let me check. "),
            .toolCalls([ToolCall(id: "call_a", name: "remember", arguments: #"{"text":"tea"}"#),
                        ToolCall(id: "call_b", name: "get_current_time", arguments: "{}")]),
        ])
    }

    func testRequestBodyCarriesToolsAndToolMessages() async throws {
        MockURLProtocol.stub = .init(status: 200, chunks: sse(["ok"]))
        let provider = OpenAICompatibleProvider(baseURL: "https://mock.local/v1", session: MockURLProtocol.session()) { "k" }
        let history = [
            ChatMessage(role: .system, content: "sys"),
            ChatMessage(role: .user, content: "hi"),
            ChatMessage(role: .assistant, content: "", toolCalls: [ToolCall(id: "c1", name: "get_current_time", arguments: "{}")]),
            ChatMessage(role: .tool, content: "noon", toolCallID: "c1", toolName: "get_current_time"),
        ]
        let tools = await MainActor.run { ToolRegistry.standard().definitions }
        _ = try await collect(provider.stream(ChatRequest(messages: history, model: "m", tools: tools)))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(MockURLProtocol.lastBody)) as? [String: Any])
        let sentTools = try XCTUnwrap(json["tools"] as? [[String: Any]])
        XCTAssertEqual(sentTools.count, 15)  // remember, forget, get_current_time, write_note_file, list_files, read_file, write_file, run_command, web_search, web_fetch, message_bot, set_thinking, post_to_group
        XCTAssertEqual(sentTools[0]["type"] as? String, "function")
        let fn = try XCTUnwrap(sentTools[0]["function"] as? [String: Any])
        XCTAssertEqual(fn["name"] as? String, "remember")
        XCTAssertNotNil(fn["parameters"] as? [String: Any])
        let msgs = try XCTUnwrap(json["messages"] as? [[String: Any]])
        let calls = try XCTUnwrap(msgs[2]["tool_calls"] as? [[String: Any]])
        XCTAssertEqual(calls[0]["id"] as? String, "c1")
        XCTAssertEqual((calls[0]["function"] as? [String: Any])?["name"] as? String, "get_current_time")
        XCTAssertEqual(msgs[3]["role"] as? String, "tool")
        XCTAssertEqual(msgs[3]["tool_call_id"] as? String, "c1")
        XCTAssertNil(msgs[1]["tool_call_id"])
    }

    func testNoToolsKeyWhenNoTools() async throws {
        MockURLProtocol.stub = .init(status: 200, chunks: sse(["ok"]))
        let provider = OpenAICompatibleProvider(baseURL: "https://mock.local/v1", session: MockURLProtocol.session()) { "k" }
        _ = try await collect(provider.stream(ChatRequest(messages: messages, model: "m")))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(MockURLProtocol.lastBody)) as? [String: Any])
        XCTAssertNil(json["tools"])
    }

    func testFakeProviderDemoCallsTools() async throws {
        let tools = await MainActor.run { ToolRegistry.standard().definitions }
        var events: [StreamEvent] = []
        for try await e in FakeChatProvider().stream(ChatRequest(messages: [ChatMessage(role: .user, content: "remember I like tea")], model: "m", tools: tools)) {
            events.append(e)
        }
        guard case .toolCalls(let calls)? = events.last else { return XCTFail("expected a tool call") }
        XCTAssertEqual(calls.first?.name, "remember")
        XCTAssertEqual(try JSONValue.parse(calls.first!.arguments)["text"], "I like tea")
    }
}
