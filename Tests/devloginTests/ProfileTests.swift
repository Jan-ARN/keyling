import Darwin
import XCTest
@testable import devlogin

/// The profile registry, tiers, multi-secret sessions and the fixed-upstream HTTP rules.
final class ProfileTests: XCTestCase {
    func testRegistryFindsEveryProfileAndGhKeepsItsSocket() {
        XCTAssertEqual(ProxyProfile.named("github")?.socketName, "gh.sock")
        XCTAssertNil(ProxyProfile.named("nope"))
        XCTAssertEqual(Set(ProxyProfile.all.map(\.name)).count, ProxyProfile.all.count, "names are unique")
        let sockets = ProxyProfile.all.compactMap(\.socketName)
        XCTAssertEqual(Set(sockets).count, sockets.count, "socket names are unique")
        XCTAssertFalse(ProxyProfile.addable.contains("github"))
    }

    func testGhStillRoutesByHostAndInjectsTokenFormat() {
        let gh = ProxyProfile.github
        XCTAssertNil(gh.upstream(nil))
        XCTAssertEqual(gh.authorization("abc"), "token abc")
        XCTAssertEqual(gh.check(ProxyRequest(method: "GET", host: "evil.example.com", path: "/user", body: []), caller: .human), .unknownHost)
    }

    func testOldRecordsAreTierA() {
        let policy = SecretPolicy(id: "gh", requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "GH_TOKEN", windowSeconds: 900)
        XCTAssertEqual(policy.tierValue, .a)
        var b = policy
        b.tier = "B"
        b.mode = "proxy"
        XCTAssertEqual(AgentServer.idleSeconds(b), Tier.longWindow)
        var a = policy
        a.mode = "proxy"
        XCTAssertEqual(AgentServer.idleSeconds(a), 900)
    }

    func testScreenLockClosesTierAOnlyAndSleepClosesAll() {
        let center = NotificationCenter()
        for name in WindowStore.screenLockNotifications {
            let store = WindowStore()
            store.closeOnLockAndEnd(center: center)
            store.open(.init(id: "a", digest: "d"), value: "v", idle: 900, tier: .a)
            store.open(.init(id: "b", digest: "d"), value: "v", idle: 900, tier: .b)
            store.open(.init(id: "c", digest: "d"), value: "v", idle: 900, tier: .c)
            center.post(name: name, object: nil)
            XCTAssertNil(store.use(.init(id: "a", digest: "d")), name.rawValue)
            XCTAssertEqual(store.use(.init(id: "b", digest: "d")), "v", "B survives \(name.rawValue)")
            XCTAssertEqual(store.use(.init(id: "c", digest: "d")), "v")
        }
        for name in WindowStore.endNotifications {
            let store = WindowStore()
            store.closeOnLockAndEnd(center: center)
            store.open(.init(id: "b", digest: "d"), value: "v", idle: 900, tier: .b)
            center.post(name: name, object: nil)
            XCTAssertNil(store.use(.init(id: "b", digest: "d")), name.rawValue)
        }
    }

    func testLoopbackHostRule() throws {
        let lines = { (host: String) in Array("GET /api/x HTTP/1.1\r\nHost: \(host)\r\n\r\n".utf8) }
        for ok in ["localhost", "localhost:3000", "127.0.0.1", "127.0.0.1:47811", "[::1]:8080"] {
            XCTAssertNoThrow(try HTTPHead.parse(lines(ok), loopbackHost: true), ok)
        }
        for bad in ["api.example.com", "127.0.0.2", "localhost.evil.com", "127.0.0.1.nip.io", "localhost:", "0x7f000001"] {
            XCTAssertThrowsError(try HTTPHead.parse(lines(bad), loopbackHost: true), bad)
        }
        XCTAssertThrowsError(try HTTPHead.parse(lines("localhost:3000")), "the gh rule keeps refusing ports")
    }

    func testUpstreamHeadUsesTheFixedHostAndDropsLocalCookies() throws {
        let head = try HTTPHead.parse(Array("GET /hook/a?wait=true HTTP/1.1\r\nHost: localhost\r\nCookie: s=1\r\nOrigin: http://localhost:3000\r\nAuthorization: Bearer cap\r\n\r\n".utf8),
                                      loopbackHost: true)
        XCTAssertEqual(head.query, "wait=true")
        let out = String(decoding: HTTPHead.upstreamHead(head, host: "discord.com", target: "/api/webhooks/1/t?wait=true", authorization: nil,
                                                         bodyLength: 0, alsoDrop: ["cookie", "origin"]), as: UTF8.self)
        XCTAssertTrue(out.hasPrefix("GET /api/webhooks/1/t?wait=true HTTP/1.1\r\nHost: discord.com\r\n"), out)
        XCTAssertFalse(out.lowercased().contains("cookie"))
        XCTAssertFalse(out.lowercased().contains("origin"))
        XCTAssertFalse(out.contains("Bearer cap"), "the client's capability never goes upstream")
    }

    func testSubjectNamesTheService() {
        XCTAssertEqual(PromptText.subject(id: "gh", profile: "github"), "GitHub")
        XCTAssertEqual(PromptText.subject(id: "tool", profile: nil), "tool")
    }

    func testProxiedEnvironmentDropsNodeAndLoaderVariables() {
        let base = ["PATH": "/usr/bin", "NODE_OPTIONS": "--require /tmp/x.js", "node_extra_ca_certs": "/tmp/ca", "DYLD_INSERT_LIBRARIES": "/x",
                    "HTTPS_PROXY": "http://evil", "HOME": "/Users/x"]
        var policy = SecretPolicy(id: "p", requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "KEYLING_X", windowSeconds: 0)
        policy.profile = "github"
        let env = ExecEnv.proxied(base, grants: [.init(profile: .github, policy: policy, capability: "dlcap_1", port: nil)])
        XCTAssertEqual(env["KEYLING_X"], "dlcap_1")
        XCTAssertEqual(env["PATH"], "/usr/bin")
        for gone in ["NODE_OPTIONS", "node_extra_ca_certs", "DYLD_INSERT_LIBRARIES", "HTTPS_PROXY"] { XCTAssertNil(env[gone], gone) }
    }
}

/// Several secrets in one process: one session each, all bound to the same exec.
final class MultiSessionTests: XCTestCase {
    private func session(_ pid: pid_t, id: String, profile: String) -> SessionTable.Session {
        var policy = SecretPolicy(id: id, requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "X", windowSeconds: 900)
        policy.profile = profile
        return SessionTable.Session(pid: pid, id: id, digest: "d", capability: "c-\(id)", noPrompt: false,
                                    caller: CallerInfo(callerClass: .human, label: "test"), policy: policy,
                                    record: SecretRecord(policy: Data(), enclaveKey: Data(), ephemeralPublicKey: Data(), sealed: Data()))
    }

    private func spawn(_ script: String) throws -> pid_t {
        var pid: pid_t = 0
        let argv = ["/bin/sh", "-c", script].map { strdup($0) } + [nil]
        guard posix_spawn(&pid, "/bin/sh", nil, nil, argv, environ) == 0 else { throw CLIError("spawn failed") }
        return pid
    }

    func testEachProfileGetsItsOwnSessionAndASecondExecEndsAll() throws {
        let pid = try spawn("sleep 0.3; exec /bin/sh -c 'sleep 0.6; exec /bin/sleep 3'")
        defer { kill(pid, SIGKILL); var s: Int32 = 0; waitpid(pid, &s, 0) }
        let table = SessionTable()
        try table.open(session(pid, id: "posthog", profile: "posthog"))
        try table.open(session(pid, id: "discord", profile: "discord"))
        XCTAssertThrowsError(try table.open(session(pid, id: "posthog-2", profile: "posthog")), "one secret per profile")
        usleep(600_000)
        XCTAssertEqual(table.authorize(pid: pid, pidversion: 7, profile: "posthog")?.capability, "c-posthog")
        XCTAssertEqual(table.authorize(pid: pid, pidversion: 7, profile: "discord")?.capability, "c-discord")
        XCTAssertNil(table.authorize(pid: pid, pidversion: 7, profile: "github"), "no session for a profile it didn't ask for")
        XCTAssertEqual(table.sessions(id: "discord").count, 1)
        usleep(900_000)
        XCTAssertNil(table.authorize(pid: pid, pidversion: 7, profile: "posthog"))
        XCTAssertTrue(table.isEmpty, "the second exec ends every session of the pid")
    }
}

final class SecretListTests: XCTestCase {
    func testListShowsWhereEachProfileGoesNeverAValue() {
        var p = SecretPolicy(id: "discord", requestedPath: "/opt/node", binary: "/opt/node", binarySHA256: "", envVar: "KEYLING_DISCORD", windowSeconds: 28800)
        p.mode = "proxy"
        p.profile = "discord"
        p.tier = "C"
        p.upstream = "discord.com"
        p.valueNames = ["agentDone", "prOpened"]
        let line = SecretCLI.listLine(.init(id: "discord", policy: p, unlocked: false))
        XCTAssertEqual(line, "discord  discord → discord.com  2 webhooks: agentDone, prOpened  program /opt/node  tier C, no prompt")
        var i = SecretPolicy(id: "shopapi-dev", requestedPath: "/x/shopapi-real", binary: "/x/shopapi-real", binarySHA256: "", envVar: "SHOP_API_KEY", windowSeconds: 28800)
        i.mode = "proxy"
        i.profile = "shopapi"
        i.tier = "B"
        i.upstream = "api.example.dev"
        i.environment = "dev"
        i.port = 41234
        XCTAssertEqual(SecretCLI.listLine(.init(id: "shopapi-dev", policy: i, unlocked: false)),
                       "shopapi-dev  shopapi → api.example.dev  dev  127.0.0.1:41234  program /x/shopapi-real  tier B, 8 h")
        var gh = SecretPolicy(id: "gh", requestedPath: "/opt/homebrew/bin/gh", binary: "/x", binarySHA256: "", envVar: "GH_TOKEN", windowSeconds: 900)
        gh.mode = "proxy"
        gh.profile = "github"
        XCTAssertEqual(SecretCLI.listLine(.init(id: "gh", policy: gh, unlocked: false)), "gh  proxy → /opt/homebrew/bin/gh  window 15 min")
    }
}
