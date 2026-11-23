import CryptoKit
import Foundation
import Security

/// Where sealed secret records live: the login keychain, files in the DEBUG harness, memory in tests.
protocol RecordStore {
    func ids() throws -> [String]
    /// Every id with a stamp that changes whenever its record does. Never reads record data, so
    /// on the keychain it can't prompt: a refresh loop checks stamps and re-reads only what changed.
    func stamps() throws -> [String: RecordStamp]
    func data(_ id: String) throws -> Data?
    func save(_ data: Data, id: String) throws
    func delete(_ id: String) throws
}

/// The keychain's modification date only has whole seconds, so each save also writes a fresh
/// revision: two saves in the same second still look different.
struct RecordStamp: Hashable {
    var modified: Date?
    var revision: Data?

    static func content(_ data: Data) -> RecordStamp { RecordStamp(modified: nil, revision: Data(SHA256.hash(data: data))) }
}

/// The login keychain. Every query is pinned to it, so a keychain someone prepends to the
/// search list can't shadow a record with their own policy and binary.
enum LoginKeychain {
    static let path = Home.url.appendingPathComponent("Library/Keychains/login.keychain-db").path

    static let lockedMessage = "the login keychain is locked. Unlock it once (run `security unlock-keychain` in a terminal, "
        + "or open Keychain Access and unlock \"login\"), then try again."

    /// Asking a locked keychain for anything makes macOS show its password dialog, once per call:
    /// a refresh loop or a busy proxy then floods the screen. Reading the lock state never prompts,
    /// so every query checks it first and fails with a plain message instead.
    static func isLocked(_ keychain: SecKeychain) -> Bool {
        var state: SecKeychainStatus = 0
        guard SecKeychainGetStatus(keychain, &state) == errSecSuccess else { return false }
        return state & SecKeychainStatus(kSecUnlockStateStatus) == 0
    }

    static var isLocked: Bool {
        var keychain: SecKeychain?
        guard SecKeychainOpen(path, &keychain) == errSecSuccess, let keychain else { return false }
        return isLocked(keychain)
    }

    /// Shows macOS's own unlock dialog once. Only ever called from a button the user pressed.
    static func unlockAskingUser() {
        var keychain: SecKeychain?
        guard SecKeychainOpen(path, &keychain) == errSecSuccess, let keychain else { return }
        _ = SecKeychainUnlock(keychain, 0, nil, false)
    }

    static func pinned(_ query: [String: Any]) throws -> [String: Any] {
        var keychain: SecKeychain?
        let status = SecKeychainOpen(path, &keychain)
        guard status == errSecSuccess, let keychain else { throw KeychainError(status) }
        guard !isLocked(keychain) else { throw KeychainError(message: lockedMessage) }
        var q = query
        q[kSecMatchSearchList as String] = [keychain]
        return q
    }

    static func forAdding(_ query: [String: Any]) throws -> [String: Any] {
        var keychain: SecKeychain?
        let status = SecKeychainOpen(path, &keychain)
        guard status == errSecSuccess, let keychain else { throw KeychainError(status) }
        guard !isLocked(keychain) else { throw KeychainError(message: lockedMessage) }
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

    func ids() throws -> [String] { try stamps().keys.sorted() }

    func stamps() throws -> [String: RecordStamp] {
        var q = try LoginKeychain.pinned(query())
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw KeychainError(status) }
        var stamps: [String: RecordStamp] = [:]
        for item in items {
            guard let id = item[kSecAttrAccount as String] as? String else { continue }
            stamps[id] = RecordStamp(modified: item[kSecAttrModificationDate as String] as? Date,
                                     revision: item[kSecAttrGeneric as String] as? Data)
        }
        return stamps
    }

    private static func freshRevision() -> Data { withUnsafeBytes(of: UUID().uuid) { Data($0) } }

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
        let revision = Self.freshRevision()
        let update = SecItemUpdate(try LoginKeychain.pinned(query(id)) as CFDictionary,
                                   [kSecValueData as String: data, kSecAttrGeneric as String: revision] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(update) }
        var q = try LoginKeychain.forAdding(query(id))
        q[kSecValueData as String] = data
        q[kSecAttrGeneric as String] = revision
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

    /// The harness has no keychain to protect: hashing the files is simplest and always right.
    func stamps() throws -> [String: RecordStamp] {
        var stamps: [String: RecordStamp] = [:]
        for id in try ids() { if let data = try data(id) { stamps[id] = .content(data) } }
        return stamps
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
    func stamps() throws -> [String: RecordStamp] { records.mapValues(RecordStamp.content) }
    func data(_ id: String) throws -> Data? { records[id] }
    func save(_ data: Data, id: String) throws { records[id] = data }
    func delete(_ id: String) throws { records[id] = nil }
}
