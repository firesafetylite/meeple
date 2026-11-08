import XCTest
@testable import MeepleUI
import MeepleCore

/// The command picker's draft parsing, tested without SwiftUI.
final class CommandQueryTests: XCTestCase {
    func testSlashAloneOffersEverything() {
        XCTAssertEqual(CommandQuery.matches(in: "/").map(\.command), [.compact])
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

    func testCompletingReplacesTheFragment() {
        XCTAssertEqual(CommandQuery.complete("/co", with: .compact), "/compact ")
        XCTAssertEqual(CommandQuery.complete("/", with: .compact), "/compact ")
    }
}
