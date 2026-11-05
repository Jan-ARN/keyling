import CryptoKit
import XCTest
@testable import devlogin

final class DiscordPolicyTests: XCTestCase {
    private let token = String(repeating: "T", count: 68)
    private var policy: SecretPolicy {
        var p = SecretPolicy(id: "discord", requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "KEYLING_DISCORD", windowSeconds: 0)
        p.mode = "proxy"
        p.profile = "discord"
        p.tier = "C"
        p.upstream = "discord.com"
        p.valueNames = ["prOpened", "agentDone"]
        return p
    }

    private func check(_ method: String, _ path: String, query: String? = nil, body: String = "{}") -> PolicyDecision {
        ProxyProfile.discord.check(ProxyRequest(method: method, host: "discord.com", path: path, body: Array(body.utf8), query: query),
                                   caller: .human, policy: policy)
    }

    private func allowed(_ d: PolicyDecision) -> Bool { if case .allow = d { return true } else { return false } }

    func testOnlyPostToAKnownHook() {
        XCTAssertTrue(allowed(check("POST", "/hook/prOpened")))
        XCTAssertTrue(allowed(check("POST", "/hook/agentDone", query: "wait=true")))
        for (method, path, query) in [("GET", "/hook/prOpened", nil), ("PATCH", "/hook/prOpened", nil), ("DELETE", "/hook/prOpened", nil),
                                      ("POST", "/hook/unknown", nil), ("POST", "/hook/prOpened/messages/1", nil),
                                      ("GET", "/hook/prOpened/messages/1", nil), ("POST", "/api/webhooks/1/x", nil),
                                      ("POST", "/hook/prOpened", "wait=true&thread_id=1"), ("POST", "/hook/prOpened", "thread_id=1"),
                                      ("POST", "/hook", nil)] as [(String, String, String?)] {
            XCTAssertFalse(allowed(check(method, path, query: query)), "\(method) \(path)?\(query ?? "")")
        }
    }

    func testValueIsNormalizedToIdAndTokenOnly() throws {
        let raw = #"{"prOpened":"https://discord.com/api/webhooks/123456789012345678/\#(token)","agentDone":"https://canary.discord.com/api/webhooks/223456789012345678/\#(token)"}"#
        let value = try DiscordPolicy.normalizeValue(raw)
        XCTAssertEqual(DiscordPolicy.names(value), ["agentDone", "prOpened"])
        XCTAssertFalse(value.contains("https"))
        let head = try HTTPHead.parse(Array("POST /hook/prOpened?wait=true HTTP/1.1\r\nHost: localhost\r\nContent-Length: 2\r\n\r\n".utf8), loopbackHost: true)
        XCTAssertEqual(try DiscordPolicy.upstreamTarget(head, value), "/api/webhooks/123456789012345678/\(token)?wait=true")
        let other = try HTTPHead.parse(Array("POST /hook/nope HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), loopbackHost: true)
        XCTAssertThrowsError(try DiscordPolicy.upstreamTarget(other, value))
    }

    func testBadWebhooksAreRefusedWithoutEchoingThem() {
        for raw in [#"{"a":"https://evil.example.com/api/webhooks/123456789012345678/\#(token)"}"#,
                    #"{"a":"https://discord.com.evil.com/api/webhooks/123456789012345678/\#(token)"}"#,
                    #"{"a":"https://discord.com/api/webhooks/123456789012345678/\#(token)/messages/1"}"#,
                    #"{"a b":"https://discord.com/api/webhooks/123456789012345678/\#(token)"}"#,
                    #"{"a":1}"#, "[]", "{}", "not json"] {
            XCTAssertThrowsError(try DiscordPolicy.normalizeValue(raw), raw) { error in
                XCTAssertFalse("\(error)".contains(self.token), "the error never repeats the webhook")
            }
        }
    }

    func testBodiesAreOneObjectAndCapped() throws {
        XCTAssertThrowsError(try DiscordPolicy.canonicalBody(ProxyRequest(method: "POST", host: "discord.com", path: "/hook/a", body: Array("[]".utf8))))
        XCTAssertEqual(ProxyProfile.discord.bodyCap("discord.com", "/hook/a"), 64 * 1024)
        XCTAssertNil(ProxyProfile.discord.authorization("x"), "no header: the secret goes in the path")
        XCTAssertEqual(ProxyProfile.discord.upstream(nil), "discord.com")
    }
}

/// A tier C record opens without a fingerprint, so changing one must ask for it on its own.
final class TierCPresenceTests: XCTestCase {
    private var saved: RecordStore!
    private let memory = MemoryRecordStore()

    override func setUp() {
        saved = Secrets.store
        Secrets.store = memory
        let key = P256.KeyAgreement.PrivateKey()
        let policy = #"{"binary":"/bin/ls","binarySHA256":"ab","envVar":"KEYLING_DISCORD","id":"discord","requestedPath":"/bin/ls","windowSeconds":28800,"mode":"proxy","profile":"discord","tier":"C","cdhash":"00"}"#
        let (ephemeral, sealed) = try! SecretCrypto.seal("{}", policy: Data(policy.utf8), recipient: key.publicKey)
        try! Secrets.save(SecretRecord(policy: Data(policy.utf8), enclaveKey: key.rawRepresentation, ephemeralPublicKey: ephemeral, sealed: sealed), id: "discord")
    }

    override func tearDown() { Secrets.store = saved }

    func testChangeAsksEvenThoughOpeningDoesNot() {
        let silentOpen = Presence(confirm: { _ in throw CLIError("denied") }, open: { _, _ in "{}" })
        let before = memory.records
        XCTAssertThrowsError(try SecretOps.setExpiry("discord", Date(), presence: silentOpen))
        XCTAssertThrowsError(try SecretOps.remove("discord", presence: silentOpen))
        XCTAssertEqual(memory.records, before)
    }
}
