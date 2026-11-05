import Foundation
import Security

struct KeychainError: Error, CustomStringConvertible {
    let description: String

    init(_ status: OSStatus) {
        description = (SecCopyErrorMessageString(status, nil) as String?) ?? "keychain error \(status)"
    }

    init(message: String) { description = message }
}

/// One generic-password item per account in the login keychain, all under one service. Every
/// query is pinned to the login keychain (see LoginKeychain).
enum Keychain {
    /// Kept on purpose after the rename to Keyling: the keychain service of every stored login.
    static let service = "dev-login"

    private static func query(_ id: String? = nil) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let id { q[kSecAttrAccount as String] = id }
        return q
    }

    /// Reads attributes only; never asks for the password, so it never prompts.
    static func list() throws -> [Account] {
        var q = try LoginKeychain.pinned(query())
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw KeychainError(status) }
        return items.compactMap(account(from:))
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func get(_ id: String) throws -> Account {
        guard let account = try list().first(where: { $0.id == id }) else {
            throw KeychainError(message: "no account '\(id)' (run `keyling list`)")
        }
        return account
    }

    static func password(_ id: String) throws -> String {
        var q = try LoginKeychain.pinned(query(id))
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let pw = String(data: data, encoding: .utf8) else {
            throw KeychainError(status)
        }
        return pw
    }

    static func add(_ account: Account, password: String) throws {
        var q = try LoginKeychain.forAdding(query(account.id))
        q.merge(attributes(account)) { $1 }
        q[kSecValueData as String] = Data(password.utf8)
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status) }
    }

    /// Pass `password: nil` to keep the stored one; rewriting it would reset the item's access list.
    static func update(_ id: String, to account: Account, password: String?) throws {
        var attrs = attributes(account)
        attrs[kSecAttrAccount as String] = account.id
        if let password { attrs[kSecValueData as String] = Data(password.utf8) }
        let status = SecItemUpdate(try LoginKeychain.pinned(query(id)) as CFDictionary, attrs as CFDictionary)
        guard status == errSecSuccess else { throw KeychainError(status) }
    }

    static func delete(_ id: String) throws {
        let status = SecItemDelete(try LoginKeychain.pinned(query(id)) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }

    private static func attributes(_ account: Account) -> [String: Any] {
        [
            kSecAttrLabel as String: account.name.isEmpty ? account.id : account.name,
            // Kept on purpose after the rename to Keyling, like the label of stored secrets: matches the items already there.
            kSecAttrDescription as String: "Dev Login account",
            kSecAttrGeneric as String: (try? JSONEncoder().encode(account.meta)) ?? Data(),
        ]
    }

    private static func account(from attrs: [String: Any]) -> Account? {
        guard let id = attrs[kSecAttrAccount as String] as? String else { return nil }
        let meta = (attrs[kSecAttrGeneric as String] as? Data)
            .flatMap { try? JSONDecoder().decode(AccountMeta.self, from: $0) } ?? AccountMeta()
        return Account(id: id, name: attrs[kSecAttrLabel as String] as? String ?? id, meta: meta)
    }
}
