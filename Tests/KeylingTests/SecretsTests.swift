import CryptoKit
import XCTest
@testable import Keyling

final class SecretsTests: XCTestCase {
    private let v1JSON = #"{"binary":"/opt/homebrew/Cellar/gh/2.97.0/bin/gh","binarySHA256":"ab","envVar":"GH_TOKEN","id":"gh","requestedPath":"/opt/homebrew/bin/gh","windowSeconds":900}"#

    private func softwareRecord(_ value: String, policy: Data, key: P256.KeyAgreement.PrivateKey) throws -> SecretRecord {
        let (ephemeral, sealed) = try SecretCrypto.seal(value, policy: policy, recipient: key.publicKey)
        return SecretRecord(version: 2, policy: policy, enclaveKey: key.rawRepresentation, ephemeralPublicKey: ephemeral, sealed: sealed)
    }

    private func open(_ record: SecretRecord, key: P256.KeyAgreement.PrivateKey) throws -> String {
        try SecretCrypto.open(record) { try key.sharedSecretFromKeyAgreement(with: $0) }
    }

    func testV1PolicyStillDecodesAndKeepsItsBytes() throws {
        let policy = try JSONDecoder().decode(SecretPolicy.self, from: Data(v1JSON.utf8))
        XCTAssertFalse(policy.isProxy)
        XCTAssertNil(policy.cdhash)
        let reencoded = String(decoding: try Secrets.canonicalJSON(policy), as: UTF8.self)
        XCTAssertEqual(reencoded.replacingOccurrences(of: "\\/", with: "/"), v1JSON, "v2 fields stay out of a v1 policy")
    }

    func testV2PolicyRoundTrips() throws {
        var policy = try JSONDecoder().decode(SecretPolicy.self, from: Data(v1JSON.utf8))
        policy.mode = "proxy"
        policy.profile = "github"
        policy.cdhash = "00ff"
        policy.expires = Date(timeIntervalSince1970: 1_800_000_000)
        policy.renewURL = "https://github.com/settings/tokens"
        policy.extraAllow = ["POST /repos/*/*/notes"]
        let decoded = try JSONDecoder().decode(SecretPolicy.self, from: Secrets.canonicalJSON(policy))
        XCTAssertEqual(decoded, policy)
        XCTAssertTrue(decoded.isProxy)
    }

    func testEveryPolicyByteIsBoundToTheCiphertextAndTheDigest() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let policy = Data(v1JSON.utf8)
        let record = try softwareRecord("REALFAKE", policy: policy, key: key)
        XCTAssertEqual(try open(record, key: key), "REALFAKE")
        for i in stride(from: 0, to: policy.count, by: 7) {
            var tampered = record
            var bytes = [UInt8](policy)
            bytes[i] ^= 0x01
            tampered.policy = Data(bytes)
            XCTAssertNotEqual(tampered.digest, record.digest)
            XCTAssertThrowsError(try open(tampered, key: key), "byte \(i)")
        }
    }

    func testDigestCoversEveryPart() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let record = try softwareRecord("x", policy: Data(v1JSON.utf8), key: key)
        var a = record; a.enclaveKey.append(0)
        var b = record; b.ephemeralPublicKey[b.ephemeralPublicKey.startIndex] ^= 1
        var c = record; c.sealed[c.sealed.startIndex] ^= 1
        var d = record; d.expires = Date()
        XCTAssertEqual(Set([record.digest, a.digest, b.digest, c.digest]).count, 4)
        XCTAssertEqual(d.digest, record.digest, "unsealed v1 fields are not part of the record identity")
    }

    func testRenewURLValidator() {
        XCTAssertTrue(RenewURL.isValid("https://github.com/settings/tokens"))
        for bad in ["http://github.com/settings/tokens", "https://evil.com/x", "https://github.com.evil.com/x",
                    "https://github.com@evil.com/", "https://user:pw@github.com/x", "https://github.com:8443/x",
                    "https://evil.com\\@github.com/", "https://github.com/x y", "javascript:alert(1)", "https://GITHUB.com/x"] {
            XCTAssertFalse(RenewURL.isValid(bad), bad)
        }
    }

    func testUnsealedV1RenewURLIsNotTrusted() throws {
        var record = try softwareRecord("x", policy: Data(v1JSON.utf8), key: P256.KeyAgreement.PrivateKey())
        record.renewURL = "https://evil.example.com/login"
        XCTAssertNil(record.effectiveRenewURL)
    }
}

final class SecretOpsPresenceTests: XCTestCase {
    private var saved: RecordStore!
    private let memory = MemoryRecordStore()
    private let refusing = Presence(confirm: { _ in throw CLIError("no LAContext") },
                                    open: { _, _ in throw CLIError("no LAContext") })

    override func setUp() {
        saved = Secrets.store
        Secrets.store = memory
        let key = P256.KeyAgreement.PrivateKey()
        let policy = #"{"binary":"/bin/ls","binarySHA256":"ab","envVar":"X_TOKEN","id":"tool","requestedPath":"/bin/ls","windowSeconds":900}"#
        let (ephemeral, sealed) = try! SecretCrypto.seal("secret", policy: Data(policy.utf8), recipient: key.publicKey)
        let record = SecretRecord(policy: Data(policy.utf8), enclaveKey: key.rawRepresentation, ephemeralPublicKey: ephemeral, sealed: sealed)
        try! Secrets.save(record, id: "tool")
    }

    override func tearDown() { Secrets.store = saved }

    func testChangesRefuseWithoutTouchID() {
        let before = memory.records
        XCTAssertThrowsError(try SecretOps.remove("tool", presence: refusing))
        XCTAssertThrowsError(try SecretOps.setExpiry("tool", Date(), presence: refusing))
        XCTAssertThrowsError(try SecretOps.setRenewURL("tool", "https://github.com/x", presence: refusing))
        XCTAssertThrowsError(try SecretOps.setWindow("tool", minutes: 600, presence: refusing))
        XCTAssertThrowsError(try SecretOps.add(id: "tool", program: "/bin/ls", envVar: "X_TOKEN", windowMinutes: 15, expires: nil,
                                               renewURL: nil, value: "attacker", presence: refusing))
        XCTAssertEqual(memory.records, before)
    }

    func testExtraRuleUnderAHardDenyIsRefusedBeforeAnyPrompt() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let policy = #"{"binary":"/bin/ls","binarySHA256":"ab","envVar":"GH_TOKEN","id":"gh","requestedPath":"/bin/ls","windowSeconds":900,"mode":"proxy","profile":"github","cdhash":"00"}"#
        let (ephemeral, sealed) = try SecretCrypto.seal("secret", policy: Data(policy.utf8), recipient: key.publicKey)
        try Secrets.save(SecretRecord(policy: Data(policy.utf8), enclaveKey: key.rawRepresentation, ephemeralPublicKey: ephemeral, sealed: sealed), id: "gh")
        var asked = false
        let presence = Presence(confirm: { _ in asked = true }, open: { _, _ in asked = true; return "secret" })
        for rule in ["DELETE /repos/*/*/git/refs/heads/*", "PUT /repos/*/*/contents/*", "POST /user/repos", "POST /repositories/*/hooks"] {
            XCTAssertThrowsError(try SecretOps.allow("gh", rule: rule, presence: presence), rule)
        }
        XCTAssertFalse(asked)
        XCTAssertNil(GitHubPolicy.hardDenyCovering(try RoutePattern.parseExtra("POST /repos/*/*/milestones")))
        XCTAssertNoThrow(try SecretOps.allow("gh", rule: "POST /repos/*/*/milestones", presence: presence))
        XCTAssertTrue(asked)
    }

    func testRenewURLMustBeGitHubBeforeAnyPrompt() {
        var asked = false
        let presence = Presence(confirm: { _ in asked = true }, open: { _, _ in asked = true; return "x" })
        XCTAssertThrowsError(try SecretOps.setRenewURL("tool", "https://evil.example.com", presence: presence))
        XCTAssertFalse(asked)
    }
}

final class MemoryRecordStore: RecordStore {
    var records: [String: Data] = [:]
    func ids() throws -> [String] { records.keys.sorted() }
    func stamps() throws -> [String: RecordStamp] { records.mapValues(RecordStamp.content) }
    func data(_ id: String) throws -> Data? { records[id] }
    func save(_ data: Data, id: String) throws { records[id] = data }
    func delete(_ id: String) throws { records[id] = nil }
}

final class UnlockCallerTests: XCTestCase {
    func testAnUnlockKeylingCanNotTraceIsRefusedNotWasted() throws {
        let refusal = try XCTUnwrap(SecretCLI.unlockRefusal(.unknown, id: "gh"))
        XCTAssertEqual(refusal.kind, .refused)
        XCTAssertTrue(refusal.description.contains("keyling exec gh --"), refusal.description)
        XCTAssertNil(SecretCLI.unlockRefusal(.human, id: "gh"))
        XCTAssertNil(SecretCLI.unlockRefusal(.claudeCode, id: "gh"))
    }
}
