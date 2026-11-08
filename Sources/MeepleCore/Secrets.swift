import Foundation
#if canImport(Security)
import Security
#endif

public enum SecretKeys {
    public static let xaiAPIKey = "xai-api-key"
}

public enum SecretStoreError: LocalizedError {
    case keychain(OSStatus)
    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            #if canImport(Security)
            let text = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
            return "Keychain error \(status): \(text)"
            #else
            return "Keychain error \(status)"
            #endif
        }
    }
}

/// Where secrets (API key, connector tokens) live. The app uses `FileSecretStore` (secrets.json);
/// `KeychainSecretStore` is kept only to copy over a key saved by an older version.
public protocol SecretStore: AnyObject, Sendable {
    func read(_ account: String) throws -> String?
    func write(_ value: String, account: String) throws
    func delete(_ account: String) throws
}

/// Reads a key saved by an older version of Meeple, once, so `FileSecretStore` can copy it across.
///
/// Apple-only, and only needed for that migration: everything else in the app uses `FileSecretStore`, which is
/// plain Foundation and runs anywhere. Guarded so the core still builds on a platform without Security.
#if canImport(Security)
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    public let service: String

    public init(service: String = "app.meeple.Meeple") {
        self.service = service
    }

    private func baseQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func read(_ account: String) throws -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw SecretStoreError.keychain(status) }
        return String(data: data, encoding: .utf8)
    }

    public func write(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let update = SecItemUpdate(baseQuery(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw SecretStoreError.keychain(update) }
        var add = baseQuery(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
    }

    public func delete(_ account: String) throws {
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretStoreError.keychain(status) }
    }
}

#endif

/// For tests and previews. Never persisted.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    private let lock = NSLock()
    public init(_ initial: [String: String] = [:]) { values = initial }
    public func read(_ account: String) throws -> String? { lock.withLock { values[account] } }
    public func write(_ value: String, account: String) throws { lock.withLock { values[account] = value } }
    public func delete(_ account: String) throws { lock.withLock { values[account] = nil } }
}

/// Secrets in a private file (`secrets.json`, readable only by you) inside Meeple's data folder.
/// No Keychain, so macOS never asks for your password. If `legacy` is given, a secret that isn't
/// in the file yet is copied over from it once (one last Keychain prompt), and never asked for again.
public final class FileSecretStore: SecretStore, @unchecked Sendable {
    private struct Contents: Codable {
        var values: [String: String] = [:]
        /// Accounts already looked up in the legacy store, found or not.
        var migrated: [String] = []
    }

    private let url: URL
    private let legacy: SecretStore?
    private let lock = NSLock()

    public init(directory: URL, legacy: SecretStore? = nil) {
        self.url = directory.appendingPathComponent("secrets.json")
        self.legacy = legacy
    }

    private func load() -> Contents {
        guard let data = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(Contents.self, from: data) else { return Contents() }
        return c
    }

    private func save(_ contents: Contents) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(contents)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".secrets.json.tmp")
        fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600])
        if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: temp) }
        else { try fm.moveItem(at: temp, to: url) }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func read(_ account: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        var c = load()
        if let v = c.values[account] { return v }
        guard let legacy, !c.migrated.contains(account) else { return nil }
        c.migrated.append(account)
        if let old = (try? legacy.read(account)) ?? nil, !old.isEmpty { c.values[account] = old }
        try? save(c)
        return c.values[account]
    }

    public func write(_ value: String, account: String) throws {
        lock.lock(); defer { lock.unlock() }
        var c = load()
        c.values[account] = value
        if !c.migrated.contains(account) { c.migrated.append(account) }
        try save(c)
    }

    public func delete(_ account: String) throws {
        lock.lock(); defer { lock.unlock() }
        var c = load()
        c.values[account] = nil
        if !c.migrated.contains(account) { c.migrated.append(account) }
        try save(c)
    }
}
