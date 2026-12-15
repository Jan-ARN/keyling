import CryptoKit
import XCTest
@testable import devlogin

/// The tile icon is the app's alone: stored with the login or secret, never in what agents read.
final class ItemIconTests: XCTestCase {
    private let accounts: [Account] = {
        var owner = AccountMeta()
        owner.email = "dev-owner@example.com"
        owner.role = "owner"
        owner.servers = ["dev-owner.example.com", "api.example.dev"]
        owner.description = "Owner of the dev workspace"
        var prod = AccountMeta()
        prod.email = "support-readonly@example.com"
        prod.environment = .prod
        prod.platform = .web
        prod.agentAllowed = false
        return [Account(id: "dev-owner", name: "Dev owner", meta: owner),
                Account(id: "prod-support", name: "Prod support", meta: prod)]
    }()

    private func withIcons(_ accounts: [Account]) -> [Account] {
        accounts.enumerated().map { index, account in
            var a = account
            a.meta.icon = BrandIcons.all[index % BrandIcons.all.count].slug
            return a
        }
    }

    func testListOutputIgnoresTheIcon() throws {
        let plain = accounts
        let iconed = withIcons(plain)
        XCTAssertNotEqual(plain, iconed)
        for json in [false, true] {
            XCTAssertEqual(Data(try listOutput(iconed, json: json).utf8), Data(try listOutput(plain, json: json).utf8))
        }
        XCTAssertFalse(try listOutput(iconed, json: true).contains("icon"))
    }

    func testListOutputIsUnchanged() throws {
        XCTAssertEqual(try listOutput(accounts, json: false), """
            dev-owner  (dev)  dev-owner@example.com
                role: owner, server: dev-owner.example.com, api.example.dev
                Owner of the dev workspace
            prod-support  (prod)  support-readonly@example.com  [not for agents]
                web only

            """)
        XCTAssertEqual(try listOutput([], json: false), "No logins stored. Add one in the Keyling app.\n")
    }

    @MainActor
    func testSecretListLineIgnoresTheIcon() {
        for secret in RenderPagesTests.secrets {
            var iconed = secret
            iconed.icon = "github"
            XCTAssertEqual(SecretCLI.listLine(iconed), SecretCLI.listLine(secret))
        }
    }

    func testOldLoginsDecodeWithoutAnIcon() throws {
        let old = #"{"email":"a@example.com","environment":"dev","role":"","description":"","servers":[],"server":"","platform":"both","agentAllowed":true}"#
        let meta = try JSONDecoder().decode(AccountMeta.self, from: Data(old.utf8))
        XCTAssertNil(meta.icon)
        let encoded = String(decoding: try JSONEncoder().encode(meta), as: UTF8.self)
        XCTAssertFalse(encoded.contains("icon"), encoded)
    }

    func testLoginIconRoundTrips() throws {
        var meta = AccountMeta()
        meta.icon = "posthog"
        let back = try JSONDecoder().decode(AccountMeta.self, from: JSONEncoder().encode(meta))
        XCTAssertEqual(back.icon, "posthog")
    }

    func testOldSecretRecordsDecodeWithoutAnIcon() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let record = SecretRecord(policy: Data("{}".utf8), enclaveKey: key.rawRepresentation, ephemeralPublicKey: Data([1]), sealed: Data([2]))
        let json = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        XCTAssertFalse(json.contains("icon"), json)
        XCTAssertNil(try JSONDecoder().decode(SecretRecord.self, from: Data(json.utf8)).icon)
    }
}

final class SecretIconStoreTests: XCTestCase {
    private var saved: RecordStore!
    private let memory = MemoryRecordStore()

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

    /// No Touch ID, nothing sealed changes, and the digest an open window is keyed by stays the same.
    func testSettingAnIconKeepsTheSealedPartsAndTheDigest() throws {
        let before = try Secrets.load("tool")
        try SecretOps.setIcon("tool", "github")
        let after = try Secrets.load("tool")
        XCTAssertEqual(after.icon, "github")
        XCTAssertEqual(after.digest, before.digest)
        XCTAssertEqual(after.policy, before.policy)
        XCTAssertEqual(after.sealed, before.sealed)
        try SecretOps.setIcon("tool", nil)
        XCTAssertNil(try Secrets.load("tool").icon)
    }

    func testAPolicyChangeKeepsTheIcon() throws {
        try SecretOps.setIcon("tool", "docker")
        let presence = Presence(confirm: { _ in }, open: { _, _ in "secret" })
        _ = try SecretOps.setWindow("tool", minutes: 60, presence: presence)
        XCTAssertEqual(try Secrets.load("tool").icon, "docker")
        XCTAssertEqual(try Secrets.load("tool").decodedPolicy().windowSeconds, 3600)
    }
}
