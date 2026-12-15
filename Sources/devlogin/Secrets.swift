import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// What a protected secret may be used for. Sealed into the ciphertext as associated data, so
/// editing any field (a longer window, another binary, a new expiry) without Touch ID breaks
/// decryption. Fields added in v2 are optional, so v1 records still decode.
struct SecretPolicy: Codable, Equatable {
    var id: String
    /// The path as given, e.g. /opt/homebrew/bin/gh. Re-resolved by `repin` after an update.
    var requestedPath: String
    /// Absolute, symlink-resolved path of the only program that may receive the secret.
    var binary: String
    /// SHA-256 of that program. A replaced binary is refused until `keyling repin`.
    var binarySHA256: String
    /// Environment variable the secret (env mode) or the capability (proxy mode) goes in.
    var envVar: String
    /// Idle seconds one fingerprint keeps the secret usable. 0 asks every time.
    var windowSeconds: Int

    /// "proxy": the program only ever holds a capability and Keyling adds the real credential.
    /// "env" (or absent, v1): the program gets the secret itself.
    var mode: String?
    var profile: String?
    /// Code directory hash the running program must have (checked by the kernel per connection).
    var cdhash: String?
    var expires: Date?
    var renewURL: String?
    /// Extra write rules the user allowed with `keyling policy allow`.
    var extraAllow: [String]?

    /// Touch ID tier (A, B or C); absent means A (every gh record before tiers).
    var tier: String?
    /// The one host the proxy sends this record's requests to, set at add time (not gh).
    var upstream: String?
    /// prod or dev, for profiles whose policy differs between them.
    var environment: String?
    /// The loopback TCP port the agent listens on for this record (TCP profiles).
    var port: Int?
    /// For a dev server behind the proxy: its own port, the only browser origin allowed.
    var originPort: Int?
    /// PostHog: the projects requests may name.
    var projects: [Int]?
    /// Names of the values in a record that holds several (Discord events); the values stay sealed.
    var valueNames: [String]?

    var isProxy: Bool { mode == "proxy" }
    var tierValue: Tier { tier.flatMap(Tier.init(rawValue:)) ?? .a }
}

/// One protected secret as stored in the keychain. Without this Mac's Secure Enclave and
/// the user's fingerprint the fields are useless, even with the login keychain and its password.
struct SecretRecord: Codable, Equatable {
    var version = 1
    /// Raw JSON of the policy; these exact bytes are the AES-GCM associated data.
    var policy: Data
    /// Secure Enclave key handle (only this Mac's Secure Enclave can use it).
    var enclaveKey: Data
    var ephemeralPublicKey: Data
    var sealed: Data
    /// v1 only, not sealed. v2 keeps both in the policy.
    var expires: Date?
    var renewURL: String?
    /// A BrandIcons slug for the app's tile. Not sealed and not in `digest`: it is only for display,
    /// so changing it needs no Touch ID and leaves an open window open.
    var icon: String?

    func decodedPolicy() throws -> SecretPolicy {
        try JSONDecoder().decode(SecretPolicy.self, from: policy)
    }

    /// Identifies these exact bytes. The agent caches plaintext per (id, digest), so a record
    /// swapped in by someone else (another keychain, an edited item) never reaches a cached value.
    var digest: String {
        var hasher = SHA256()
        for part in [policy, enclaveKey, ephemeralPublicKey, sealed] {
            withUnsafeBytes(of: UInt32(part.count).bigEndian) { hasher.update(bufferPointer: $0) }
            hasher.update(data: part)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Expiry and renew link: from the sealed policy, or from the unsealed v1 fields.
    var effectiveExpiry: Date? { (try? decodedPolicy())?.expires ?? expires }
    var effectiveRenewURL: String? {
        ((try? decodedPolicy())?.renewURL ?? renewURL).flatMap { RenewURL.isValid($0) ? $0 : nil }
    }
}

/// Where to make a new token. Only https pages on github.com: the link is printed in error
/// text that agents and the user read, so it must never point anywhere else.
enum RenewURL {
    static func isValid(_ s: String) -> Bool {
        guard s.hasPrefix("https://github.com/"),
              s.allSatisfy({ $0.isASCII && !$0.isWhitespace && $0 != "\\" && $0 != "@" }),
              let c = URLComponents(string: s), c.scheme == "https", c.host == "github.com",
              c.user == nil, c.password == nil, c.port == nil
        else { return false }
        return true
    }

    static func validated(_ s: String?) throws -> String? {
        guard let s else { return nil }
        guard isValid(s) else { throw CLIError("the renew link must be an https://github.com/… page") }
        return s
    }
}

/// Reminders before a token runs out, and a clear error once it has.
enum Expiry {
    static let warnDays = 7

    static func parse(_ s: String) throws -> Date? {
        if s == "none" { return nil }
        if s.hasSuffix("d"), let days = Int(s.dropLast()), days > 0 {
            return Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(days * 86_400))
        }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        guard let date = f.date(from: s) else { throw CLIError("expiry must be YYYY-MM-DD, a number of days like 90d, or none") }
        return date
    }

    static func describe(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let days = daysLeft(date)
        let rel = days < 0 ? "expired" : days == 0 ? "expires today" : "in \(days) days"
        return "\(f.string(from: date)) (\(rel))"
    }

    static func daysLeft(_ date: Date) -> Int {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: date)).day ?? 0
    }

    /// Throws once expired. Returns a reminder in the last week, nil otherwise.
    static func check(_ record: SecretRecord, id: String) throws -> String? {
        guard let date = record.effectiveExpiry else { return nil }
        let renew = record.effectiveRenewURL.map { " Make a new one at \($0), then `keyling secret add \(id)` again." } ?? ""
        let days = daysLeft(date)
        if days < 0 { throw CLIError("the \(id) token expired on \(describe(date)).\(renew)") }
        guard days <= warnDays else { return nil }
        return "the \(id) token \(days == 0 ? "expires today" : "expires in \(days) days").\(renew)"
    }

    /// Prints the reminder to stderr at most once a day, so scripts reading output aren't flooded.
    static func remindOncePerDay(_ message: String, id: String) {
        let marker = Support.path("reminded-\(id)")
        let today = String(Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970))
        guard (try? String(contentsOfFile: marker, encoding: .utf8)) != today else { return }
        try? Support.ensureFolder()
        try? today.write(toFile: marker, atomically: true, encoding: .utf8)
        FileHandle.standardError.write(Data("keyling: \(message)\n".utf8))
    }
}

/// ECIES to a Secure Enclave key: a fresh ephemeral key agrees with the recipient, HKDF makes
/// the AES-GCM key, and the policy bytes are the associated data.
enum SecretCrypto {
    /// Kept on purpose after the rename to Keyling: the HKDF info of every sealed secret; changing it breaks decryption.
    private static let info = Data("devlogin secret v1".utf8)

    static func seal(_ value: String, policy: Data, recipient: P256.KeyAgreement.PublicKey) throws
        -> (ephemeral: Data, sealed: Data) {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let key = symmetricKey(try ephemeral.sharedSecretFromKeyAgreement(with: recipient),
                               ephemeral: ephemeral.publicKey.rawRepresentation)
        let box = try AES.GCM.seal(Data(value.utf8), using: key, authenticating: policy)
        return (ephemeral.publicKey.rawRepresentation, box.combined!)
    }

    /// `agree` runs the recipient's half of the key agreement (where Touch ID happens).
    static func open(_ record: SecretRecord, agree: (P256.KeyAgreement.PublicKey) throws -> SharedSecret) throws -> String {
        let ephemeral = try P256.KeyAgreement.PublicKey(rawRepresentation: record.ephemeralPublicKey)
        let key = symmetricKey(try agree(ephemeral), ephemeral: record.ephemeralPublicKey)
        do {
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: record.sealed), using: key, authenticating: record.policy)
            return String(decoding: plain, as: UTF8.self)
        } catch {
            throw CLIError("the stored secret or its policy was changed outside Keyling; remove it and add it again")
        }
    }

    private static func symmetricKey(_ shared: SharedSecret, ephemeral: Data) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral, sharedInfo: info, outputByteCount: 32)
    }
}

enum Secrets {
    /// Kept on purpose after the rename to Keyling: the keychain service of every stored secret.
    static let service = "dev-login-secret"
    /// Swapped for a file store in the DEBUG harness and a memory store in tests.
    static var store: RecordStore = DebugSeams.harness ? FileRecordStore() : KeychainRecordStore() {
        didSet { cache.clear() }
    }
    static let cache = RecordCache()

    // MARK: Sealing

    /// Encrypts to a fresh Secure Enclave key that needs the current fingerprints to use.
    /// Creating the key and encrypting never prompt.
    static func seal(_ value: String, policy: SecretPolicy) throws -> SecretRecord {
        let policyData = try canonicalJSON(policy)
        if DebugSeams.harness {
            let key = P256.KeyAgreement.PrivateKey()
            let (ephemeral, sealed) = try SecretCrypto.seal(value, policy: policyData, recipient: key.publicKey)
            return SecretRecord(version: 2, policy: policyData, enclaveKey: key.rawRepresentation,
                                ephemeralPublicKey: ephemeral, sealed: sealed)
        }
        guard SecureEnclave.isAvailable else { throw CLIError("this Mac has no Secure Enclave") }
        var error: Unmanaged<CFError>?
        // Tier C opens without a prompt: the key still lives in this Mac's Secure Enclave, only
        // without the fingerprint requirement.
        let flags: SecAccessControlCreateFlags = policy.tierValue == .c ? [.privateKeyUsage] : [.privateKeyUsage, .biometryCurrentSet]
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &error)
        else { throw CLIError("could not create Touch ID access control: \(error!.takeRetainedValue())") }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let (ephemeral, sealed) = try SecretCrypto.seal(value, policy: policyData, recipient: enclave.publicKey)
        return SecretRecord(version: 2, policy: policyData, enclaveKey: enclave.dataRepresentation,
                            ephemeralPublicKey: ephemeral, sealed: sealed)
    }

    /// Decrypts with one Touch ID prompt showing `reason`. Gives up after `timeout` seconds so a
    /// background caller with nobody at the Mac fails instead of hanging.
    static func open(_ record: SecretRecord, reason: String, timeout: TimeInterval = 60) throws -> String {
        if DebugSeams.harness {
            let silent = (try? record.decodedPolicy())?.tierValue == .c
            guard silent || DebugSeams.promptApproves else { throw CLIError("Touch ID was denied") }
            let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: record.enclaveKey)
            return try SecretCrypto.open(record) { try key.sharedSecretFromKeyAgreement(with: $0) }
        }
        let context = LAContext()
        context.localizedReason = reason
        context.localizedCancelTitle = "Deny"
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { context.invalidate() }
        timer.resume()
        defer { timer.cancel() }
        do {
            let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(
                dataRepresentation: record.enclaveKey, authenticationContext: context)
            return try SecretCrypto.open(record) { try enclave.sharedSecretFromKeyAgreement(with: $0) }
        } catch let error as NSError where error.domain == LAErrorDomain {
            let timedOut = error.code == LAError.appCancel.rawValue
            throw CLIError(timedOut ? "nobody confirmed Touch ID within \(Int(timeout)) s" : "Touch ID was denied")
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError("Touch ID was not confirmed (\(error.localizedDescription)). If you added or removed "
                + "a fingerprint, the secret is locked for good: remove it and add it again from your password manager.")
        }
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

    // MARK: Storage

    static func ids() throws -> [String] { try store.ids() }

    /// Always reads the record's bytes. Use it wherever the record decides something: opening a
    /// session, unsealing, changing or removing it.
    static func load(_ id: String) throws -> SecretRecord {
        guard let data = try store.data(id) else { throw missing(id) }
        return try JSONDecoder().decode(SecretRecord.self, from: data)
    }

    /// For display and status polls only: reads attributes, and the bytes only of records that
    /// are new or changed since the last call. Reading bytes is what can make macOS ask for the
    /// keychain password, so a refresh loop must not do it every tick.
    static func cachedAll() throws -> [(id: String, record: SecretRecord)] {
        try cache.all(store: store) { id in try load(id) }
    }

    /// One record, same rules; reads no other record's bytes (an old record of another secret
    /// could otherwise raise a dialog from the agent's status poll).
    static func cachedLoad(_ id: String) throws -> SecretRecord {
        guard let record = try cache.one(id, store: store, load: { try load($0) }) else { throw missing(id) }
        return record
    }

    private static func missing(_ id: String) -> CLIError { CLIError("no secret '\(id)' (run `keyling secret list`)") }

    static func save(_ record: SecretRecord, id: String) throws {
        defer { cache.forget(id) }
        try store.save(JSONEncoder().encode(record), id: id)
    }

    static func delete(_ id: String) throws {
        defer { cache.forget(id) }
        try store.delete(id)
    }
}

/// Decoded records keyed by (id, stamp). Shared by the app's refresh and the agent's socket
/// threads, so every access holds the lock. A record whose bytes can't be read or decoded is
/// left out of the cache and its error is thrown, so the next call tries again.
final class RecordCache {
    private let lock = NSLock()
    private var entries: [String: (stamp: RecordStamp, record: SecretRecord)] = [:]

    func all(store: RecordStore, load: (String) throws -> SecretRecord) throws -> [(id: String, record: SecretRecord)] {
        let stamps = try store.stamps()
        let known = lock.withLock { entries }
        var fresh: [String: (stamp: RecordStamp, record: SecretRecord)] = [:]
        for (id, stamp) in stamps {
            if let hit = known[id], hit.stamp == stamp {
                fresh[id] = hit
            } else {
                fresh[id] = (stamp, try load(id))
            }
        }
        // Ids that disappeared are dropped by replacing the whole table.
        lock.withLock { entries = fresh }
        return fresh.keys.sorted().map { ($0, fresh[$0]!.record) }
    }

    func one(_ id: String, store: RecordStore, load: (String) throws -> SecretRecord) throws -> SecretRecord? {
        guard let stamp = try store.stamps()[id] else {
            forget(id)
            return nil
        }
        if let hit = lock.withLock({ entries[id] }), hit.stamp == stamp { return hit.record }
        let record = try load(id)
        lock.withLock { entries[id] = (stamp, record) }
        return record
    }

    func forget(_ id: String) { lock.withLock { entries[id] = nil } }
    func clear() { lock.withLock { entries.removeAll() } }
    var count: Int { lock.withLock { entries.count } }
}

/// Confirms the user is present: Touch ID for changes, and for opening a record. Injected so tests
/// can check that commands refuse without it.
struct Presence {
    var confirm: (_ reason: String) throws -> Void
    var open: (_ record: SecretRecord, _ reason: String) throws -> String

    static let touchID = Presence(confirm: TouchID.confirm, open: { try Secrets.open($0, reason: $1) })
}

enum TouchID {
    /// A Touch ID confirmation that decrypts nothing (for deletes and step-up writes).
    static func confirm(_ reason: String) throws {
        if DebugSeams.harness {
            guard DebugSeams.promptApproves else { throw CLIError("Touch ID was denied") }
            return
        }
        let context = LAContext()
        context.localizedCancelTitle = "Deny"
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) else {
            throw CLIError("Touch ID is not available (\(authError?.localizedDescription ?? "unknown"))")
        }
        let done = DispatchSemaphore(value: 0)
        var result: Error? = CLIError("Touch ID was denied")
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { ok, error in
            result = ok ? nil : CLIError(error.map { "Touch ID was not confirmed (\($0.localizedDescription))" } ?? "Touch ID was denied")
            done.signal()
        }
        if done.wait(timeout: .now() + 60) == .timedOut {
            context.invalidate()
            throw CLIError("nobody confirmed Touch ID within 60 s")
        }
        if let result { throw result }
    }
}

/// What the CLI and the app both do with secrets, so they can't drift apart.
enum SecretOps {
    struct Info: Identifiable, Equatable {
        var id: String
        var policy: SecretPolicy
        var expires: Date?
        var renewURL: String?
        var unlocked: Bool
        /// When the unlock window closes if unused; nil when locked.
        var unlockedUntil: Date? = nil
        var icon: String? = nil
    }

    /// For display: served from the record cache (see Secrets.cachedAll).
    static func all() throws -> [Info] {
        let open = Agent.unlockedWindows()
        return try Secrets.cachedAll().map { id, record in
            return Info(id: id, policy: try record.decodedPolicy(), expires: record.effectiveExpiry,
                        renewURL: record.effectiveRenewURL, unlocked: open[id] != nil, unlockedUntil: open[id] ?? nil,
                        icon: record.icon)
        }
    }

    static func defaultRenewURL(binary: String) -> String? {
        isGh(binary) ? "https://github.com/settings/tokens" : nil
    }

    static func isGh(_ binary: String) -> Bool { URL(fileURLWithPath: binary).lastPathComponent == "gh" }

    /// The pin for a program: path, file hash and, for proxy mode, its cdhash.
    static func pin(_ policy: inout SecretPolicy, program: String) throws {
        policy.requestedPath = program
        policy.binary = try Secrets.resolvedPath(program)
        policy.binarySHA256 = try Secrets.sha256(ofFile: policy.binary)
        if policy.isProxy {
            guard let cdhash = CodeHash.ofFile(policy.binary) else { throw CLIError("\(policy.binary) has no valid code signature") }
            policy.cdhash = cdhash
        }
    }

    /// Validates, pins the program and seals the value. Replacing an existing id needs Touch ID,
    /// so nobody can quietly swap in their own token.
    @discardableResult
    static func add(id: String, program: String, envVar: String, windowMinutes: Int, expires: Date?,
                    renewURL: String?, value: String, presence: Presence = .touchID) throws -> SecretPolicy {
        try add(id: id, program: program, envVar: envVar, windowMinutes: windowMinutes, expires: expires,
                renewURL: renewURL, value: value, options: nil, presence: presence)
    }

    /// `options` names a proxy profile (posthog, discord, or one an add-on brings) and what it needs;
    /// nil keeps the old behaviour: gh goes through its proxy, anything else gets the value in `envVar`.
    @discardableResult
    static func add(id: String, program: String, envVar: String?, windowMinutes: Int, expires: Date?,
                    renewURL: String?, value: String, options: ProfileOptions?, presence: Presence = .touchID) throws -> SecretPolicy {
        guard !id.isEmpty, id == slugify(id) else { throw CLIError("id may only contain lowercase letters, digits and dashes") }
        let profile: ProxyProfile? = try options.map {
            guard let p = ProxyProfile.named($0.profile), p.name != ProxyProfile.github.name else {
                throw CLIError("unknown profile \($0.profile); use one of \(ProxyProfile.addable.joined(separator: ", "))")
            }
            return p
        }
        let envVar = envVar ?? profile?.defaultEnvVar ?? ""
        guard envVar.range(of: "^[A-Z_][A-Z0-9_]*$", options: .regularExpression) != nil else {
            throw CLIError("the variable must be a name like GH_TOKEN")
        }
        guard (0...24 * 60).contains(windowMinutes) else { throw CLIError("minutes must be 0…1440") }
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CLIError("no token given") }
        let binary = try Secrets.resolvedPath(program)
        var policy = SecretPolicy(id: id, requestedPath: program, binary: binary, binarySHA256: "", envVar: envVar,
                                  windowSeconds: windowMinutes * 60)
        if let profile, let options {
            policy.mode = "proxy"
            policy.profile = profile.name
            policy.tier = (options.tier ?? profile.defaultTier).rawValue
            try profile.configure(&policy, options)
            if policy.tierValue != .a { policy.windowSeconds = Int(Tier.longWindow) }
            trimmed = try profile.normalizeValue(trimmed)
            policy.valueNames = profile.valueNames(trimmed)
            guard renewURL == nil else { throw CLIError("--renew-url is for GitHub tokens only") }
        } else if isGh(binary) {
            policy.mode = "proxy"
            policy.profile = ProxyProfile.github.name
            policy.renewURL = try RenewURL.validated(renewURL ?? defaultRenewURL(binary: binary))
        } else {
            policy.renewURL = try RenewURL.validated(renewURL)
        }
        policy.expires = expires
        try pin(&policy, program: program)
        let existing = try? Secrets.load(id)
        if existing != nil { try presence.confirm(PromptText.touchID("replace the stored \(id) token", by: Callers.who())) }
        var record = try Secrets.seal(trimmed, policy: policy)
        record.icon = existing?.icon
        try Secrets.save(record, id: id)
        _ = Agent.lock()
        return policy
    }

    /// Re-seals under a changed policy after Touch ID. Moves v1's unsealed expiry and renew link
    /// into the sealed policy. Returns the new policy, record and the value (for a combined unlock).
    @discardableResult
    /// `window`: the prompt also says how long the secret then stays unlocked (repin unlocks).
    static func change(_ id: String, presence: Presence = .touchID, keepOpen: Bool = true, window: Bool = false,
                       context: String? = nil, reason: (SecretPolicy) -> String,
                       _ edit: (inout SecretPolicy) throws -> Void) throws -> (SecretPolicy, SecretRecord, String) {
        let record = try Secrets.load(id)
        var policy = try record.decodedPolicy()
        if policy.expires == nil { policy.expires = record.expires }
        if policy.renewURL == nil { policy.renewURL = record.renewURL.flatMap { RenewURL.isValid($0) ? $0 : nil } }
        try edit(&policy)
        let prompt = PromptText.touchID(reason(policy), window: window ? policy.windowSeconds : nil, by: Callers.who(), context: context)
        // A tier C record opens without a fingerprint, so a change to it asks for one on its own.
        if (try record.decodedPolicy()).tierValue == .c || policy.tierValue == .c { try presence.confirm(prompt) }
        let value = try presence.open(record, prompt)
        var resealed = try Secrets.seal(value, policy: policy)
        resealed.icon = record.icon
        let wasOpen = Agent.isOpen(id, digest: record.digest)
        try Secrets.save(resealed, id: id)
        _ = Agent.lock()
        // The change was just confirmed with Touch ID: a window that was open stays open, now for
        // the new record, so the next gh call doesn't ask again. A closed one stays closed.
        if keepOpen, wasOpen { try? Agent.remember(id, digest: resealed.digest, value: value, note: "kept open after a confirmed change") }
        return (policy, resealed, value)
    }

    static func setWindow(_ id: String, minutes: Int, presence: Presence = .touchID) throws -> SecretPolicy {
        guard (0...24 * 60).contains(minutes) else { throw CLIError("minutes must be 0…1440") }
        return try change(id, presence: presence, reason: { "keep \(id) unlocked for \(PromptText.duration($0.windowSeconds)) after each use" }) {
            $0.windowSeconds = minutes * 60
        }.0
    }

    /// Trusts the program as it is now. gh moves to proxy mode on its first repin.
    static func repin(_ id: String, program: String?, presence: Presence = .touchID,
                      reason: ((SecretPolicy) -> String)? = nil, context: String? = nil,
                      window: Bool = false) throws -> (SecretPolicy, SecretRecord, String) {
        // The repin caller opens the window itself (one notification), so change() doesn't.
        try change(id, presence: presence, keepOpen: false, window: window, context: context,
                   reason: reason ?? { "trust \($0.binary) with the \(id) token" }) {
            if isGh($0.binary), $0.mode == nil {
                $0.mode = "proxy"
                $0.profile = ProxyProfile.github.name
            }
            try pin(&$0, program: program ?? $0.requestedPath)
        }
    }

    static func setExpiry(_ id: String, _ date: Date?, presence: Presence = .touchID) throws {
        try change(id, presence: presence, reason: { _ in "change when the \(id) token expires" }) { $0.expires = date }
    }

    /// Only for profiles with prod and dev rules (`environmentNote`); prod is the stricter.
    static func setEnvironment(_ id: String, _ environment: String, presence: Presence = .touchID) throws {
        guard ["prod", "dev"].contains(environment) else { throw CLIError("the environment is prod or dev") }
        try change(id, presence: presence, reason: { _ in "use the \(environment) rules for \(id)" }) {
            guard $0.profile.flatMap(ProxyProfile.named)?.environmentNote != nil else {
                throw CLIError("\(id) has one set of rules, no prod and dev")
            }
            $0.environment = environment
        }
    }

    static func setRenewURL(_ id: String, _ url: String?, presence: Presence = .touchID) throws {
        let valid = try RenewURL.validated(url)
        try change(id, presence: presence, reason: { _ in "change where the \(id) token is renewed" }) { $0.renewURL = valid }
    }

    static func allow(_ id: String, rule: String, presence: Presence = .touchID) throws -> SecretPolicy {
        let pattern = try RoutePattern.parseExtra(rule)
        let policy = try Secrets.load(id).decodedPolicy()
        if let profile = policy.profile.flatMap(ProxyProfile.named), let deny = profile.shadowsExtra(pattern) {
            throw CLIError("Keyling never allows \(rule): it is covered by the hard deny \(deny), which no extra rule can open")
        }
        let canonical = "\(pattern.methods.sorted().joined(separator: "|")) /\(pattern.segments.joined(separator: "/"))"
        return try change(id, presence: presence, reason: { _ in "let \(id) also send \(PromptText.quoted(canonical, cap: 88))" }) {
            guard $0.isProxy else { throw CLIError("\(id) is not a proxy secret") }
            $0.extraAllow = Array(Set(($0.extraAllow ?? []) + [canonical])).sorted()
        }.0
    }

    /// The tile's brand mark, nil for the letter. Display only, so no Touch ID and no reseal.
    static func setIcon(_ id: String, _ slug: String?) throws {
        var record = try Secrets.load(id)
        guard record.icon != slug else { return }
        record.icon = slug
        try Secrets.save(record, id: id)
    }

    static func remove(_ id: String, presence: Presence = .touchID) throws {
        _ = try Secrets.load(id)
        try presence.confirm(PromptText.touchID("delete the stored \(id) token", by: Callers.who()))
        try Secrets.delete(id)
        _ = Agent.lock()
    }
}
