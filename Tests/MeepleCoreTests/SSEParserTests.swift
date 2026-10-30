import XCTest
@testable import MeepleCore

final class SSEParserTests: XCTestCase {
    func chunk(_ text: String) -> String {
        let escaped = String(data: try! JSONEncoder().encode(text), encoding: .utf8)!
        return #"data: {"id":"1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"content":\#(escaped)},"finish_reason":null}]}"#
    }

    func testDeltaLine() throws {
        XCTAssertEqual(try SSEParser.parseLine(chunk("Hello")), [.delta("Hello")])
    }

    func testDoneLine() throws {
        XCTAssertEqual(try SSEParser.parseLine("data: [DONE]"), [.done])
        XCTAssertEqual(try SSEParser.parseLine("data:[DONE]"), [.done])
    }

    func testIgnoredLines() throws {
        XCTAssertEqual(try SSEParser.parseLine(""), [])
        XCTAssertEqual(try SSEParser.parseLine(": keep-alive"), [])
        XCTAssertEqual(try SSEParser.parseLine("event: message"), [])
        XCTAssertEqual(try SSEParser.parseLine(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#), [])
        XCTAssertEqual(try SSEParser.parseLine(#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#), [])
    }

    func testCarriageReturnAndNoSpace() throws {
        XCTAssertEqual(try SSEParser.parseLine(#"data:{"choices":[{"delta":{"content":"a"}}]}"# + "\r"), [.delta("a")])
    }

    func testUnicodeAndNewlinesInContent() throws {
        XCTAssertEqual(try SSEParser.parseLine(chunk("héllo 👋\nnext")), [.delta("héllo 👋\nnext")])
    }

    func testErrorPayloadThrows() {
        XCTAssertThrowsError(try SSEParser.parseLine(#"data: {"error":{"message":"rate limited"}}"#)) { error in
            XCTAssertEqual(error as? ProviderError, .api("rate limited"))
        }
    }

    func testMalformedJSONThrows() {
        XCTAssertThrowsError(try SSEParser.parseLine("data: {oops"))
    }

    func testFeedHandlesSplitChunks() throws {
        var parser = SSEParser()
        let stream = chunk("Hel") + "\n\n" + chunk("lo") + "\n\ndata: [DONE]\n\n"
        var events: [SSEParser.Event] = []
        var i = stream.startIndex
        while i < stream.endIndex {   // feed 7 characters at a time
            let j = stream.index(i, offsetBy: 7, limitedBy: stream.endIndex) ?? stream.endIndex
            events += try parser.feed(String(stream[i..<j]))
            i = j
        }
        events += try parser.finish()
        XCTAssertEqual(events, [.delta("Hel"), .delta("lo"), .done])
    }

    func testFinishHandlesLastLineWithoutNewline() throws {
        var parser = SSEParser()
        XCTAssertEqual(try parser.feed(chunk("x")), [])
        XCTAssertEqual(try parser.finish(), [.delta("x")])
    }

    func testToolCallDelta() throws {
        let line = #"data: {"choices":[{"delta":{"tool_calls":[{"index":2,"id":"call_x","function":{"name":"remember","arguments":"{\"te"}}]}}]}"#
        XCTAssertEqual(try SSEParser.parseLine(line), [.toolCall(index: 2, id: "call_x", name: "remember", arguments: #"{"te"#)])
    }
}
