import XCTest
@testable import MeepleCore

/// Compaction is a limit guard, not a cost setting: it must stay out of the way until the conversation is
/// near the window, then remove about half in one go so it doesn't fire again next turn.
final class CompactionTests: XCTestCase {
    func msg(_ role: ChatRole, _ text: String) -> ChatMessage {
        ChatMessage(role: role, content: text)
    }

    /// A short conversation is left completely alone.
    func testShortConversationIsUntouched() {
        let history = [msg(.user, "hi"), msg(.assistant, "hello")]
        let r = ChatCompaction.compact(history, contextWindowTokens: 100_000)
        XCTAssertEqual(r.folded, 0)
        XCTAssertEqual(r.messages, history)
        XCTAssertNil(r.summary)
    }

    /// It fires near the limit, not at a target size.
    func testFiresOnlyNearTheWindow() {
        let big = String(repeating: "x", count: 400)   // ~100 tokens each
        let history = (0..<100).map { msg($0.isMultiple(of: 2) ? .user : .assistant, big) }
        // Total ~10k tokens against a 1M window: untouched.
        XCTAssertEqual(ChatCompaction.compact(history, contextWindowTokens: 1_000_000).folded, 0)
        // Same history against a 10k window: over the 75% trigger, so it compacts.
        XCTAssertGreaterThan(ChatCompaction.compact(history, contextWindowTokens: 10_000).folded, 0)
    }

    /// Roughly half goes, so the next turn doesn't have to compact again.
    func testRemovesAboutHalf() {
        let big = String(repeating: "y", count: 400)
        let history = (0..<100).map { msg($0.isMultiple(of: 2) ? .user : .assistant, big) }
        let r = ChatCompaction.compact(history, contextWindowTokens: 10_000)
        XCTAssertGreaterThan(r.folded, 20)
        XCTAssertLessThan(r.folded, 90)
    }

    /// The recent messages are never folded, whatever the size.
    func testKeepsTheRecentTail() {
        let big = String(repeating: "z", count: 400)
        var history = (0..<100).map { msg($0.isMultiple(of: 2) ? .user : .assistant, big) }
        history.append(msg(.user, "THE MOST RECENT MESSAGE"))
        let r = ChatCompaction.compact(history, contextWindowTokens: 5_000, keepRecent: 6)
        XCTAssertTrue(r.messages.contains { $0.content == "THE MOST RECENT MESSAGE" }, "the last message must survive")
    }

    /// A summary replaces what was dropped and says so, so the model knows the text isn't there.
    func testSummaryIsInsertedAndExplainsItself() {
        let big = String(repeating: "q", count: 400)
        let history = (0..<100).map { msg($0.isMultiple(of: 2) ? .user : .assistant, big) }
        let r = ChatCompaction.compact(history, contextWindowTokens: 10_000)
        let first = try? XCTUnwrap(r.messages.first)
        XCTAssertEqual(first?.role, .system)
        XCTAssertTrue(first?.content.contains("Earlier in this conversation") ?? false)
        XCTAssertTrue(first?.content.contains("not included in full") ?? false)
        XCTAssertEqual(r.messages.count, history.count - r.folded + 1)
    }

    /// A cut that would orphan a tool result is moved forward: some providers reject a lone tool message.
    func testCutNeverOrphansAToolResult() {
        var history: [ChatMessage] = []
        for i in 0..<60 {
            history.append(msg(.user, String(repeating: "a", count: 400) + "\(i)"))
            history.append(ChatMessage(role: .tool, content: String(repeating: "b", count: 400), toolCallID: "c\(i)"))
        }
        let r = ChatCompaction.compact(history, contextWindowTokens: 5_000, keepRecent: 4)
        XCTAssertNotEqual(r.messages.first(where: { $0.role != .system })?.role, .tool,
                          "the first kept message must not be a bare tool result")
    }

    /// Zero means unknown, and unknown must not truncate: better a long prompt than losing history.
    func testUnknownWindowDoesNothing() {
        let history = (0..<50).map { _ in msg(.user, String(repeating: "w", count: 400)) }
        XCTAssertEqual(ChatCompaction.compact(history, contextWindowTokens: 0).folded, 0)
    }

    /// The provider's model list carries the window; that's where it comes from, not a setting.
    func testModelListCarriesContextLength() throws {
        let json = #"{"data":[{"id":"a","context_length":1000000},{"id":"b","context_length":128000},{"id":"c"}]}"#
        let models = try OpenAICompatibleProvider.parseModels(Data(json.utf8))
        XCTAssertEqual(models.first { $0.id == "a" }?.contextTokens, 1_000_000)
        XCTAssertEqual(models.first { $0.id == "b" }?.contextTokens, 128_000)
        XCTAssertNil(models.first { $0.id == "c" }?.contextTokens)
    }
}
