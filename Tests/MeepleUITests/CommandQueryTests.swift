import XCTest
@testable import MeepleUI
import MeepleCore

/// The command picker's draft parsing, tested without SwiftUI.
final class CommandQueryTests: XCTestCase {
    func testSlashAloneOffersEverything() {
        XCTAssertEqual(CommandQuery.matches(in: "/").map(\.command), [.compact, .clear, .retry])
    }

    func testPrefixNarrowsTheList() {
        XCTAssertEqual(CommandQuery.matches(in: "/co").map(\.command), [.compact])
        XCTAssertTrue(CommandQuery.matches(in: "/zz").isEmpty)
    }

    /// Ordinary text never opens the list.
    func testNormalTextOffersNothing() {
        XCTAssertTrue(CommandQuery.matches(in: "hello").isEmpty)
        XCTAssertTrue(CommandQuery.matches(in: "and/or").isEmpty)
        XCTAssertTrue(CommandQuery.matches(in: "").isEmpty)
    }

    /// Once there's a space the user is typing arguments, so the list gets out of the way.
    func testArgumentsCloseTheList() {
        XCTAssertTrue(CommandQuery.matches(in: "/compact now").isEmpty)
    }

    /// A slash in the middle of a message is not a command.
    func testSlashAfterTextIsIgnored() {
        XCTAssertTrue(CommandQuery.matches(in: "please /compact").isEmpty)
    }

    /// Return on a half-typed command completes it rather than sending.
    func testAutoCompleteOnAPartialCommand() {
        XCTAssertEqual(CommandQuery.autoComplete("/c"), "/compact ")
        XCTAssertEqual(CommandQuery.autoComplete("/"), "/compact ")
    }

    /// Once the draft is exactly a command, Return should send it, not rewrite it.
    func testAutoCompleteLeavesAFinishedCommandAlone() {
        XCTAssertNil(CommandQuery.autoComplete("/compact"))
        XCTAssertNil(CommandQuery.autoComplete("/compact "))
    }

    /// Ordinary text is never rewritten, so Return still sends it.
    func testAutoCompleteIgnoresNormalText() {
        XCTAssertNil(CommandQuery.autoComplete("hello"))
        XCTAssertNil(CommandQuery.autoComplete(""))
        XCTAssertNil(CommandQuery.autoComplete("/zz"))
        XCTAssertNil(CommandQuery.autoComplete("please /compact"))
    }

    func testCompletingReplacesTheFragment() {
        XCTAssertEqual(CommandQuery.complete("/co", with: .compact), "/compact ")
        XCTAssertEqual(CommandQuery.complete("/", with: .compact), "/compact ")
    }
}
