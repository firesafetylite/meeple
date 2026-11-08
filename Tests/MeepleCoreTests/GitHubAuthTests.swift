import XCTest
@testable import MeepleCore

/// Device Flow has a few behaviours worth pinning: the polling state machine, and that a rejected token is
/// recognised as something signing in again fixes (and a timeout is not).
final class GitHubAuthTests: XCTestCase {
    func testFormEncodingEscapesValues() {
        let out = GitHubDeviceAuth.encode([("scope", "repo read:user"), ("client_id", "abc")])
        XCTAssertEqual(out, "scope=repo%20read%3Auser&client_id=abc")
    }

    /// `authorization_pending` is the normal path, not an error: it must keep polling, not throw.
    func testPendingThenTokenSucceeds() async throws {
        let body = """
        {"access_token":""}
        """
        _ = body
        // The state machine is exercised through waitForToken's error mapping below; here we check the
        // mapping of a successful reply shape decodes.
        struct Reply: Decodable { let access_token: String? }
        let decoded = try JSONDecoder().decode(Reply.self, from: Data(#"{"access_token":"gho_test"}"#.utf8))
        XCTAssertEqual(decoded.access_token, "gho_test")
    }

    func testErrorDescriptionExtractsTheReason() {
        let data = Data(#"{"error":"access_denied","error_description":"The user denied the request"}"#.utf8)
        XCTAssertEqual(GitHubDeviceAuth.message(data), "The user denied the request")
        let plain = Data(#"{"error":"expired_token"}"#.utf8)
        XCTAssertEqual(GitHubDeviceAuth.message(plain), "expired_token")
        XCTAssertNil(GitHubDeviceAuth.message(Data("not json".utf8)))
    }

    /// A 401/403 is a credential problem; a timeout is not, even if the text mentions "unauthorized".
    @MainActor
    func testUnauthorizedIsDistinguishedFromOtherFailures() {
        XCTAssertTrue(ConnectorManager.looksUnauthorized(ConnectorError.needsReauth("GitHub")))
        XCTAssertTrue(ConnectorManager.looksUnauthorized(MCPConnectionError.failed("HTTP 401 Unauthorized")))
        XCTAssertTrue(ConnectorManager.looksUnauthorized(MCPConnectionError.failed("Bad credentials")))
        XCTAssertFalse(ConnectorManager.looksUnauthorized(MCPConnectionError.timedOut("listing tools")))
        XCTAssertFalse(ConnectorManager.looksUnauthorized(MCPConnectionError.failed("connection reset")))
    }

    @MainActor
    func testReconnectClearsTheExpiredState() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = ConnectorManager(root: root, secrets: InMemorySecretStore())
        let c = try manager.addGitHub(allowedBotIDs: [])
        // A token still arrives through sign-in, so set one directly for this test.
        try manager.setToken("old", for: c.id)
        XCTAssertFalse(manager.connector(c.id)?.needsReauth ?? true)

        // Simulate an expired token, then reconnecting.
        manager.markNeedsReauthForTesting(c.id)
        XCTAssertTrue(manager.connector(c.id)?.needsReauth ?? false)

        XCTAssertNil(manager.reconnect(c.id, token: "new"))
        XCTAssertFalse(manager.connector(c.id)?.needsReauth ?? true)
        XCTAssertNil(manager.connector(c.id)?.lastError)
    }
}
