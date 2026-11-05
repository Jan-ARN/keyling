import Foundation
import Security

/// Where sealed secret records live: the login keychain, files in the DEBUG harness, memory in tests.
protocol RecordStore {
    func ids() throws -> [String]
    func data(_ id: String) throws -> Data?
    func save(_ data: Data, id: String) throws
    func delete(_ id: String) throws
}

/// The login keychain. Every query is pinned to it, so a keychain someone prepends to the
/// search list can't shadow a record with their own policy and binary.
enum LoginKeychain {
    static let path = Home.url.appendingPathComponent("Library/Keychains/login.keychain-db").path

    static func pinned(_ query: [String: Any]) throws -> [String: Any] {
        var keychain: SecKeychain?
        let status = SecKeychainOpen(path, &keychain)
        guard status == errSecSuccess, let keychain else { throw KeychainError(status) }
        var q = query
        q[kSecMatchSearchList as String] = [keychain]
        return q
    }

    static func forAdding(_ query: [String: Any]) throws -> [String: Any] {
        var keychain: SecKeychain?
        let status = SecKeychainOpen(path, &keychain)
        guard status == errSecSuccess, let keychain else { throw KeychainError(status) }
        var q = query
        q[kSecUseKeychain as String] = keychain
        return q
    }
}

struct KeychainRecordStore: RecordStore {
    private func query(_ id: String? = nil) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Secrets.service]
        if let id { q[kSecAttrAccount as String] = id }
        return q
    }

    func ids() throws -> [String] {
        var q = try LoginKeychain.pinned(query())
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw KeychainError(status) }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    func data(_ id: String) throws -> Data? {
        var q = try LoginKeychain.pinned(query(id))
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status) }
        return data
    }

    func save(_ data: Data, id: String) throws {
        let update = SecItemUpdate(try LoginKeychain.pinned(query(id)) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(update) }
        var q = try LoginKeychain.forAdding(query(id))
        q[kSecValueData as String] = data
        // Kept on purpose after the rename to Keyling: matches the label of the items already there.
        q[kSecAttrLabel as String] = "Dev Login secret: \(id)"
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status) }
    }

    func delete(_ id: String) throws {
        let status = SecItemDelete(try LoginKeychain.pinned(query(id)) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }
}

/// DEBUG harness only: one JSON file per record under the harness support folder.
struct FileRecordStore: RecordStore {
    private var folder: URL { Support.folder.appendingPathComponent("records", isDirectory: true) }
    private func file(_ id: String) -> URL { folder.appendingPathComponent("\(slugify(id)).json") }

    func ids() throws -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }

    func data(_ id: String) throws -> Data? { try? Data(contentsOf: file(id)) }

    func save(_ data: Data, id: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: file(id), options: .atomic)
    }

    func delete(_ id: String) throws { try? FileManager.default.removeItem(at: file(id)) }
}

final class MemoryRecordStore: RecordStore {
    var records: [String: Data] = [:]
    func ids() throws -> [String] { records.keys.sorted() }
    func data(_ id: String) throws -> Data? { records[id] }
    func save(_ data: Data, id: String) throws { records[id] = data }
    func delete(_ id: String) throws { records[id] = nil }
}
