import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// What a protected secret may be used for. Sealed into the ciphertext as associated data, so
/// editing any field (a longer window, another binary) without Touch ID breaks decryption.
struct SecretPolicy: Codable, Equatable {
    var id: String
    /// The path as given, e.g. /opt/homebrew/bin/gh. Re-resolved by `repin` after an update.
    var requestedPath: String
    /// Absolute, symlink-resolved path of the only program that may receive the secret.
    var binary: String
    /// SHA-256 of that program. A replaced binary is refused until `devlogin secret repin`.
    var binarySHA256: String
    /// Environment variable the secret is handed over in, e.g. GH_TOKEN.
    var envVar: String
    /// How long one fingerprint keeps the secret usable. 0 asks every time.
    var windowSeconds: Int
}

/// One protected secret as stored in the keychain. Without this Mac's Secure Enclave and
/// Jan's fingerprint the fields are useless, even with the login keychain and its password.
struct SecretRecord: Codable {
    var version = 1
    /// Raw JSON of the policy; these exact bytes are the AES-GCM associated data.
    var policy: Data
    /// Secure Enclave key handle (only this Mac's Secure Enclave can use it).
    var enclaveKey: Data
    var ephemeralPublicKey: Data
    var sealed: Data

    func decodedPolicy() throws -> SecretPolicy {
        try JSONDecoder().decode(SecretPolicy.self, from: policy)
    }
}

enum Secrets {
    static let service = "dev-login-secret"
    private static let info = Data("devlogin secret v1".utf8)

    // MARK: Sealing

    /// Encrypts to a fresh Secure Enclave key that needs the current fingerprints to use.
    /// Creating the key and encrypting never prompt.
    static func seal(_ value: String, policy: SecretPolicy) throws -> SecretRecord {
        guard SecureEnclave.isAvailable else { throw CLIError("this Mac has no Secure Enclave") }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], &error)
        else { throw CLIError("could not create Touch ID access control: \(error!.takeRetainedValue())") }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let key = try symmetricKey(ephemeral.sharedSecretFromKeyAgreement(with: enclave.publicKey),
                                   ephemeral: ephemeral.publicKey.rawRepresentation)
        let policyData = try canonicalJSON(policy)
        let box = try AES.GCM.seal(Data(value.utf8), using: key, authenticating: policyData)
        return SecretRecord(policy: policyData, enclaveKey: enclave.dataRepresentation,
                            ephemeralPublicKey: ephemeral.publicKey.rawRepresentation, sealed: box.combined!)
    }

    /// Decrypts with one Touch ID prompt showing `reason`. Gives up after `timeout` seconds so a
    /// background caller with nobody at the Mac fails instead of hanging.
    static func open(_ record: SecretRecord, reason: String, timeout: TimeInterval = 60) throws -> String {
        let context = LAContext()
        context.localizedReason = reason
        context.localizedCancelTitle = "Deny"
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { context.invalidate() }
        timer.resume()
        defer { timer.cancel() }
        let key: SymmetricKey
        do {
            let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(
                dataRepresentation: record.enclaveKey, authenticationContext: context)
            let ephemeral = try P256.KeyAgreement.PublicKey(rawRepresentation: record.ephemeralPublicKey)
            key = try symmetricKey(enclave.sharedSecretFromKeyAgreement(with: ephemeral),
                                   ephemeral: record.ephemeralPublicKey)
        } catch let error as NSError where error.domain == LAErrorDomain {
            let timedOut = error.code == LAError.appCancel.rawValue
            throw CLIError(timedOut ? "nobody confirmed Touch ID within \(Int(timeout)) s" : "Touch ID was denied")
        } catch {
            throw CLIError("Touch ID was not confirmed (\(error.localizedDescription)). If you added or removed "
                + "a fingerprint, the secret is locked for good: remove it and add it again from 1Password.")
        }
        do {
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: record.sealed), using: key,
                                         authenticating: record.policy)
            return String(decoding: plain, as: UTF8.self)
        } catch {
            throw CLIError("the stored secret or its policy was changed outside Dev Login; remove it and add it again")
        }
    }

    private static func symmetricKey(_ shared: SharedSecret, ephemeral: Data) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral, sharedInfo: info, outputByteCount: 32)
    }

    static func canonicalJSON(_ policy: SecretPolicy) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(policy)
    }

    // MARK: Binary pinning

    static func resolvedPath(_ path: String) throws -> String {
        guard path.hasPrefix("/") else { throw CLIError("give the program as an absolute path, not \(path)") }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard FileManager.default.isExecutableFile(atPath: resolved) else { throw CLIError("\(resolved) is not executable") }
        return resolved
    }

    static func sha256(ofFile path: String) throws -> String {
        let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Keychain storage

    private static func query(_ id: String? = nil) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let id { q[kSecAttrAccount as String] = id }
        return q
    }

    static func ids() throws -> [String] {
        var q = query()
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw KeychainError(status) }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    static func load(_ id: String) throws -> SecretRecord {
        var q = query(id)
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { throw CLIError("no secret '\(id)' (run `devlogin secret list`)") }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status) }
        return try JSONDecoder().decode(SecretRecord.self, from: data)
    }

    static func save(_ record: SecretRecord, id: String) throws {
        let data = try JSONEncoder().encode(record)
        let update = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(update) }
        var q = query(id)
        q[kSecValueData as String] = data
        q[kSecAttrLabel as String] = "Dev Login secret: \(id)"
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status) }
    }

    static func delete(_ id: String) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status) }
    }
}
