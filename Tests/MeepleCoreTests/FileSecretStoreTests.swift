import XCTest
@testable import MeepleCore

final class FileSecretStoreTests: XCTestCase {
    func testWriteReadDeleteAndPrivatePermissions() throws {
        let dir = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileSecretStore(directory: dir)
        XCTAssertNil(try store.read("a"))
        try store.write("secret", account: "a")
        XCTAssertEqual(try FileSecretStore(directory: dir).read("a"), "secret", "survives a restart")
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("secrets.json").path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try store.delete("a")
        XCTAssertNil(try store.read("a"))
    }

    func testLegacyValueIsCopiedOnceAndNotAskedAgain() throws {
        let dir = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: dir) }
        let legacy = CountingStore(["k": "old"])
        let store = FileSecretStore(directory: dir, legacy: legacy)
        XCTAssertEqual(try store.read("k"), "old")
        XCTAssertEqual(try store.read("k"), "old")
        XCTAssertNil(try store.read("missing"))
        XCTAssertNil(try store.read("missing"))
        XCTAssertEqual(legacy.reads, 2, "one legacy look-up per account, ever")
        try store.delete("k")
        XCTAssertNil(try store.read("k"), "a deleted secret doesn't come back from the old store")
    }
}

private final class CountingStore: SecretStore, @unchecked Sendable {
    var values: [String: String]; var reads = 0
    init(_ v: [String: String]) { values = v }
    func read(_ account: String) throws -> String? { reads += 1; return values[account] }
    func write(_ value: String, account: String) throws { values[account] = value }
    func delete(_ account: String) throws { values[account] = nil }
}
