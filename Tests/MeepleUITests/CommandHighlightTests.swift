import XCTest
@testable import MeepleUI
@testable import MeepleCore

/// Slash commands highlight exactly like @mentions: bold with the tinted background. Same treatment, so a
/// command reads as something the app understands rather than ordinary text.
final class CommandHighlightTests: XCTestCase {
    private func highlighted(_ s: String) -> [String] {
        let a = MarkdownText.inline(s, highlight: .gray)
        return a.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map { String(a[$0.range].characters) }
    }

    func testKnownCommandIsHighlighted() {
        XCTAssertEqual(highlighted("/compact"), ["/compact"])
    }

    func testUnknownSlashIsNotHighlighted() {
        XCTAssertTrue(highlighted("/notacommand").isEmpty)
    }

    /// Inside a sentence, so the answer text mentioning it also reads as a command.
    func testCommandInASentence() {
        let hits = highlighted("done, run /compact to trim")
        XCTAssertEqual(hits, ["/compact"])
    }

    /// "and/or" must not light up: the slash isn't at a word boundary.
    func testSlashInsideAWordIsIgnored() {
        XCTAssertTrue(highlighted("and/or").isEmpty)
    }

    /// A bare slash with no word after it isn't a command.
    func testBareSlashIsIgnored() {
        XCTAssertTrue(highlighted("/ ").isEmpty)
    }
}
