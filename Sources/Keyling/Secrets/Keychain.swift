import Foundation
import Security

struct KeychainError: Error, CustomStringConvertible {
    let description: String
    /// The keychain's own code; nil for a message Keyling wrote itself.
    var status: OSStatus? = nil

    init(_ status: OSStatus) {
        self.status = status
        description = Self.plain(status) ?? (SecCopyErrorMessageString(status, nil) as String?) ?? "keychain error \(status)"
    }

    init(message: String) { description = message }

    /// Set when Keyling removed a login but an older build's original stays in the keychain
    /// (hidden from Keyling): the removal worked, the message only says what is left to clean up.
    var removedFromKeyling = false

    static func leftover(_ id: String) -> KeychainError {
        var error = KeychainError(message: "Removed \(id) from Keyling. An older Keyling build saved it, so macOS won't let this one "
            + "delete it from the keychain: delete \"\(Keychain.service) / \(id)\" in Keychain Access.")
        error.removedFromKeyling = true
        return error
    }

    /// The codes people actually hit, said plainly with what to do next.
    static func plain(_ status: OSStatus) -> String? {
        switch status {
        case errSecInteractionNotAllowed:
            return "macOS didn't let Keyling ask for the keychain just now. Unlock your Mac or the login keychain and try again."
        case errSecUserCanceled:
            return "The keychain request was cancelled. Try again and click Allow if you want Keyling to use it."
        case errSecAuthFailed:
            return "The keychain password was wrong or access was denied. Try again with your Mac login password."
        case errSecInvalidOwnerEdit:
            return "This item was saved by an older Keyling build, so macOS won't let this one change it. Delete it in Keychain Access and add it again."
        default:
            return nil
        }
    }
}

/// One generic-password item per account in the login keychain, under one service. Every
/// query is pinned to the login keychain (see LoginKeychain).
///
/// A login an older build saved (signed with another certificate) makes macOS ask for the
/// keychain password twice on every read, and this build can neither delete nor quietly edit
/// it. So after one successful read Keyling saves its own copy under `ownedService` and reads
/// that from then on. The original is never deleted first: if the copy fails, nothing is lost.
enum Keychain {
    /// The keychain service of every stored login; changing it orphans them.
    static let service = "dev-login"
    /// Copies this build owns of logins an older build saved. Preferred over the original.
    static let ownedService = "keyling-login"
    /// Marker items (no secret in them) for originals that were removed in Keyling but that
    /// macOS wouldn't let this build delete: they stay hidden until the user deletes them by hand.
    static let hiddenService = "keyling-login-hidden"

    private static func query(_ id: String? = nil, service: String = service) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let id { q[kSecAttrAccount as String] = id }
        return q
    }

    /// Attributes only; never asks for a password, so it never prompts.
    private static func items(_ service: String, id: String? = nil) throws -> [[String: Any]] {
        var q = try LoginKeychain.pinned(query(id, service: service))
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw KeychainError(status) }
        return items
    }

    /// Reads attributes only; never asks for the password, so it never prompts.
    static func list() throws -> [Account] {
        let owned = try items(ownedService).compactMap(account(from:)).filter { isTrustedCopy($0.id) }
        let originals = try items(service).compactMap(account(from:))
        let hidden = Set(try items(hiddenService).compactMap { $0[kSecAttrAccount as String] as? String })
        return merged(owned: owned, originals: originals, hidden: hidden)
    }

    /// One row per id: this build's copy wins over the original, and a hidden original is left out.
    static func merged(owned: [Account], originals: [Account], hidden: Set<String>) -> [Account] {
        var byID: [String: Account] = [:]
        for account in originals where !hidden.contains(account.id) { byID[account.id] = account }
        for account in owned { byID[account.id] = account }
        return byID.values.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    static func get(_ id: String) throws -> Account {
        guard let account = try list().first(where: { $0.id == id }) else { throw notFound(id) }
        return account
    }

    private static func notFound(_ id: String) -> KeychainError { KeychainError(message: "no account '\(id)' (run `keyling list`)") }

    static func password(_ id: String) throws -> String {
        if try ownedCopy(id), let pw = try readPassword(id, service: ownedService) { return pw }
        guard try !isHidden(id), let pw = try readPassword(id, service: service) else { throw notFound(id) }
        adoptIfForeign(id, password: pw)
        return pw
    }

    /// nil only when there is no such item. A cancelled or refused dialog throws, so it is never
    /// followed by a second read (and a second dialog) of the other copy.
    private static func readPassword(_ id: String, service: String) throws -> String? {
        var q = try LoginKeychain.pinned(query(id, service: service))
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let pw = String(data: data, encoding: .utf8) else {
            throw KeychainError(status)
        }
        return pw
    }

    private static func exists(_ id: String, service: String) throws -> Bool { try !items(service, id: id).isEmpty }
    private static func isHidden(_ id: String) throws -> Bool { try exists(id, service: hiddenService) }

    /// Whether `ownedService` holds a copy this build can trust for `id`.
    private static func ownedCopy(_ id: String) throws -> Bool {
        guard try exists(id, service: ownedService) else { return false }
        guard isTrustedCopy(id) else {
            AgentNotify.log("login \(id): ignored a \(ownedService) item this build's team didn't save")
            return false
        }
        return true
    }

    /// Any process running as the user can add an item under `ownedService`. With a team, a copy counts
    /// only when its partition list names that team, so a planted item can't stand in for a login
    /// (or catch a new password in update). Prompt-free. Without a team there is nothing to check.
    private static func isTrustedCopy(_ id: String) -> Bool { isFromThisTeam(id, service: ownedService) }

    static func isFromThisTeam(_ id: String, service: String) -> Bool {
        guard let team = ownTeam else { return true }
        guard let partitions = (try? partitions(of: id, service: service)) ?? nil else { return false }
        return partitions.contains("teamid:" + team)
    }

    // MARK: Items made by an older signature

    /// After a read of the original succeeded (the user has just approved this build), saves a copy
    /// this build owns, so the next read is silent. Only adds: the original stays untouched.
    private static func adoptIfForeign(_ id: String, password: String) {
        guard isForeign(id) else { return }
        do {
            guard let original = try items(service, id: id).first.flatMap(account(from:)) else { return }
            try addItem(original, password: password, service: ownedService)
            AgentNotify.log("login \(id): saved a copy this build owns; the older build's item is left as it was")
        } catch let error as KeychainError where error.status == errSecDuplicateItem {
            return
        } catch {
            AgentNotify.log("login \(id): could not save a copy this build owns (\(error))")
        }
    }

    /// The original lacks this build's team in its partition list. Never true for an unsigned or
    /// ad-hoc build, which has no team: there is nothing to adopt into.
    private static func isForeign(_ id: String) -> Bool {
        guard let team = ownTeam, let partitions = (try? partitions(of: id, service: service)) ?? nil else { return false }
        return !partitions.contains("teamid:" + team)
    }

    /// The team this build is signed by; nil for an unsigned or ad-hoc build.
    private static let ownTeam: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// The teams macOS lets read the item without asking; nil if it has no such list. Reads the
    /// access list only, so it never prompts.
    private static func partitions(of id: String, service: String) throws -> [String]? {
        var q = try LoginKeychain.pinned(query(id, service: service))
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnRef as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let result,
              CFGetTypeID(result) == SecKeychainItemGetTypeID() else { return nil }
        var access: SecAccess?
        var acls: CFArray?
        guard SecKeychainItemCopyAccess(result as! SecKeychainItem, &access) == errSecSuccess, let access,
              SecAccessCopyACLList(access, &acls) == errSecSuccess else { return nil }
        for acl in (acls as? [SecACL]) ?? [] {
            guard ((SecACLCopyAuthorizations(acl) as? [String]) ?? []).contains("ACLAuthorizationPartitionID") else { continue }
            var apps: CFArray?
            var description: CFString?
            var selector = SecKeychainPromptSelector()
            guard SecACLCopyContents(acl, &apps, &description, &selector) == errSecSuccess,
                  let data = partitionData((description as String?) ?? ""),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { return nil }
            return plist["Partitions"] as? [String]
        }
        return nil
    }

    /// The partition list is stored as a property list written out in hex.
    static func partitionData(_ hex: String) -> Data? {
        guard hex.count.isMultiple(of: 2) else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    /// New logins go under `service`. An id whose old original is still there, hidden, can't:
    /// that slot is taken, so the login goes under `ownedService`, which wins in list().
    static func add(_ account: Account, password: String) throws {
        do {
            try addItem(account, password: password, service: service)
        } catch let error as KeychainError where error.status == errSecDuplicateItem {
            guard try isHidden(account.id) else { throw error }
            try addItem(account, password: password, service: ownedService)
            return
        }
        // The user deleted the hidden original by hand; its marker has nothing left to hide.
        try? unhide(account.id)
    }

    private static func addItem(_ account: Account, password: String, service: String) throws {
        var q = try LoginKeychain.forAdding(query(account.id, service: service))
        q.merge(attributes(account)) { $1 }
        q[kSecValueData as String] = Data(password.utf8)
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status) }
    }

    /// Pass `password: nil` to keep the stored one; rewriting it would reset the item's access list.
    /// Edits this build's copy when there is one. An older build's original is never edited with
    /// a new password (that asks for the keychain password): a copy is saved instead.
    static func update(_ id: String, to account: Account, password: String?) throws {
        if try ownedCopy(id) {
            try updateItem(id, service: ownedService, to: account, password: password)
            if account.id != id { retireRenamed(id) }
            return
        }
        if let password, isForeign(id) {
            try addItem(account, password: password, service: ownedService)
            if account.id != id { retireRenamed(id) }
            return
        }
        try updateItem(id, service: service, to: account, password: password)
    }

    private static func updateItem(_ id: String, service: String, to account: Account, password: String?) throws {
        var attrs = attributes(account)
        attrs[kSecAttrAccount as String] = account.id
        if let password { attrs[kSecValueData as String] = Data(password.utf8) }
        let status = SecItemUpdate(try LoginKeychain.pinned(query(id, service: service)) as CFDictionary, attrs as CFDictionary)
        guard status == errSecSuccess else { throw KeychainError(status) }
    }

    /// After a rename the original under the old id would show up as a second login.
    private static func retireRenamed(_ id: String) {
        do {
            if try !retireOriginal(id) {
                AgentNotify.log("login \(id): renamed; the older build's item stays in the keychain, hidden (delete \(service) / \(id) in Keychain Access)")
            }
        } catch {
            AgentNotify.log("login \(id): renamed, but the old item could not be removed or hidden (\(error))")
        }
    }

    /// Removes both this build's copy and the original. When macOS won't let this build delete
    /// the original, it is hidden and the error says how to delete it by hand.
    static func delete(_ id: String) throws {
        let owned = SecItemDelete(try LoginKeychain.pinned(query(id, service: ownedService)) as CFDictionary)
        guard owned == errSecSuccess || owned == errSecItemNotFound else { throw KeychainError(owned) }
        guard try retireOriginal(id) else { throw KeychainError.leftover(id) }
    }

    /// Deletes the original under `service`; true when it is gone. One an older build owns can't be
    /// deleted (errSecInvalidOwnerEdit): it is hidden instead and this returns false. If hiding
    /// fails too this throws, since the login would otherwise come back with its old password.
    private static func retireOriginal(_ id: String) throws -> Bool {
        let status = SecItemDelete(try LoginKeychain.pinned(query(id)) as CFDictionary)
        switch status {
        case errSecSuccess, errSecItemNotFound:
            try? unhide(id)
            return true
        case errSecInvalidOwnerEdit:
            try hide(id)
            return false
        default:
            throw KeychainError(status)
        }
    }

    private static func hide(_ id: String) throws {
        var q = try LoginKeychain.forAdding(query(id, service: hiddenService))
        q[kSecAttrLabel as String] = "Keyling: hidden old login \(id)"
        q[kSecAttrDescription as String] = "Keyling marker, holds no password"
        q[kSecValueData as String] = Data("hidden".utf8)
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw KeychainError(status) }
    }

    private static func unhide(_ id: String) throws {
        let status = SecItemDelete(try LoginKeychain.pinned(query(id, service: hiddenService)) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }

    /// Keychain Access's "Kind" for a login. Older items say "Dev Login account" until they are next saved.
    static let accountDescription = "Keyling account"

    private static func attributes(_ account: Account) -> [String: Any] {
        [
            kSecAttrLabel as String: account.name.isEmpty ? account.id : account.name,
            kSecAttrDescription as String: accountDescription,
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
