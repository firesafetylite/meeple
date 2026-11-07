import XCTest
@testable import MeepleUI

/// `MarkdownText.parse` indexes into each line. It used to offset 6 characters from the start before
/// checking the line was that long, so a short line starting with "#" trapped and crashed the app while
/// rendering. These are the shapes that did it, plus the neighbours that should still parse.
final class MarkdownCrashTests: XCTestCase {
    func testShortHashLinesDoNotTrap() {
        for line in ["#", "##", "###", "####", "#####", "######", "#######", "# a", "# ", "#\n", "#".repeated(200)] {
            XCTAssertNoThrow(_ = MarkdownText.parse(line), "crashed on \(line.debugDescription)")
        }
    }

    func testShortNumberedLinesDoNotTrap() {
        for line in ["1.", "1", "1. ", "12.", "1.x", "9.9"] {
            XCTAssertNoThrow(_ = MarkdownText.parse(line), "crashed on \(line.debugDescription)")
        }
    }

    func testSingleCharactersDoNotTrap() {
        for ch in ["#", "-", "*", "_", ">", "`", ".", "1", " "] {
            XCTAssertNoThrow(_ = MarkdownText.parse(ch), "crashed on \(ch.debugDescription)")
        }
    }

    func testEmptyAndWhitespace() {
        for s in ["", " ", "\n", "\n\n\n", "\t"] {
            XCTAssertNoThrow(_ = MarkdownText.parse(s))
        }
    }

    /// The parsing that should still work, so the fix didn't flatten real headings.
    func testRealHeadingsStillParse() {
        let blocks = MarkdownText.parse("# Title\nbody")
        XCTAssertEqual(blocks.first?.isHeading(1), true, "\(blocks)")
    }

    func testSevenHashesIsNotAHeading() {
        let blocks = MarkdownText.parse("####### seven")
        XCTAssertEqual(blocks.first?.isHeading(7), false, "\(blocks)")
    }
}

private extension String {
    func repeated(_ n: Int) -> String { String(repeating: self, count: n) }
}

private extension MarkdownText.Block {
    /// Test helper: level when this block is a heading of that level.
    func isHeading(_ level: Int) -> Bool {
        if case .heading(let l, _) = self { return l == level }
        return false
    }
}
