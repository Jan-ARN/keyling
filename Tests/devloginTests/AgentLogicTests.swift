import XCTest
@testable import devlogin

final class FakeClock {
    var now = Date(timeIntervalSince1970: 1_000_000)
    func advance(_ s: TimeInterval) { now = now.addingTimeInterval(s) }
}

final class PromptBrokerTests: XCTestCase {
    func testCoalescesAndSpacesPrompts() {
        let clock = FakeClock()
        let broker = PromptBroker(now: { clock.now })
        XCTAssertEqual(broker.begin("gh"), .go)
        guard case .wait = broker.begin("gh") else { return XCTFail("a second caller must wait for the first prompt") }
        guard case .wait = broker.begin("other") else { return XCTFail("only one prompt at a time") }
        broker.end("gh", approved: false)
        clock.advance(3)
        XCTAssertEqual(broker.begin("gh"), .wait(until: clock.now.addingTimeInterval(7)))
        clock.advance(7)
        XCTAssertEqual(broker.begin("gh"), .go)
    }

    func testBacksOffAfterThreeDenialsAndResetsOnApproval() {
        let clock = FakeClock()
        let broker = PromptBroker(now: { clock.now })
        for _ in 0..<2 {
            XCTAssertEqual(broker.begin("gh"), .go)
            broker.end("gh", approved: false)
            clock.advance(10)
        }
        XCTAssertEqual(broker.begin("gh"), .go)
        broker.end("gh", approved: false)
        clock.advance(10)
        guard case .refuse = broker.begin("gh") else { return XCTFail("third denial starts a cooldown") }
        clock.advance(21)
        XCTAssertEqual(broker.begin("gh"), .go)
        broker.end("gh", approved: false)
        clock.advance(59)
        guard case .refuse = broker.begin("gh") else { return XCTFail("cooldown doubles") }
        clock.advance(2)
        XCTAssertEqual(broker.begin("gh"), .go)
        broker.end("gh", approved: true)
        clock.advance(10)
        XCTAssertEqual(broker.begin("gh"), .go)
        XCTAssertNil(broker.cooldownUntil)
    }

    func testBackoffIsCappedAtFiveMinutes() {
        let clock = FakeClock()
        let broker = PromptBroker(now: { clock.now })
        for _ in 0..<12 {
            clock.advance(400)
            XCTAssertEqual(broker.begin("gh"), .go)
            broker.end("gh", approved: false)
        }
        XCTAssertEqual(broker.cooldownUntil, clock.now.addingTimeInterval(300))
    }

    func testAbandonedPromptExpires() {
        let clock = FakeClock()
        let broker = PromptBroker(now: { clock.now })
        XCTAssertEqual(broker.begin("gh"), .go)
        clock.advance(PromptBroker.pendingTimeout + 1)
        guard case .wait = broker.begin("gh") else { return XCTFail("an unanswered prompt ends like a denial, then spacing") }
        clock.advance(PromptBroker.spacing)
        XCTAssertEqual(broker.begin("gh"), .go)
    }

    func testParallelRunsShareOnePrompt() throws {
        let broker = PromptBroker()
        let lock = NSLock()
        var prompts = 0
        var open = false
        let group = DispatchGroup()
        for _ in 0..<5 {
            DispatchQueue.global().async(group: group) {
                try? broker.run("gh", satisfied: { lock.withLock { open } }, sleep: { usleep(UInt32($0 * 100_000)) }) {
                    lock.withLock { prompts += 1 }
                    usleep(200_000)
                    lock.withLock { open = true }
                }
            }
        }
        group.wait()
        XCTAssertEqual(prompts, 1)
    }
}

final class WindowStoreTests: XCTestCase {
    private let key = WindowStore.Key(id: "gh", digest: "d1")

    func testIdleExtendsAndExpires() {
        let clock = FakeClock()
        let store = WindowStore(now: { clock.now })
        store.open(key, value: "v", idle: 900)
        clock.advance(800)
        XCTAssertEqual(store.use(key), "v")
        clock.advance(800)
        XCTAssertEqual(store.use(key), "v", "each use extends the window")
        clock.advance(901)
        XCTAssertNil(store.use(key))
    }

    /// A background poller can use an open window but never keeps it open.
    func testBackgroundUseDoesNotExtend() {
        let clock = FakeClock()
        let store = WindowStore(now: { clock.now })
        store.open(key, value: "v", idle: 900)
        for _ in 0..<4 {
            clock.advance(180)
            XCTAssertEqual(store.use(key, extend: false), "v")
        }
        clock.advance(181)
        XCTAssertNil(store.use(key, extend: false), "closes 15 min after the last real use")
    }

    func testHardCap() {
        let clock = FakeClock()
        let store = WindowStore(now: { clock.now })
        store.open(key, value: "v", idle: 900)
        for _ in 0..<33 {
            clock.advance(890)
            _ = store.use(key)
        }
        XCTAssertNil(store.use(key), "8 h cap even while in use")
    }

    func testOtherDigestNeverSeesTheValue() {
        let store = WindowStore()
        store.open(key, value: "v", idle: 900)
        XCTAssertNil(store.use(.init(id: "gh", digest: "shadow")))
    }

    func testCloseIDLeavesTheOthersOpen() {
        let store = WindowStore()
        let other = WindowStore.Key(id: "posthog", digest: "d2")
        store.open(key, value: "v", idle: 900)
        store.open(other, value: "w", idle: 900)
        XCTAssertEqual(store.close(id: "gh"), ["gh"])
        XCTAssertNil(store.use(key))
        XCTAssertEqual(store.use(other), "w")
        XCTAssertEqual(store.close(id: "gh"), [])
    }

    func testLockNotificationsCloseEverything() {
        let center = NotificationCenter()
        for name in WindowStore.lockNotifications {
            let store = WindowStore()
            store.closeOn(center: center)
            store.open(key, value: "v", idle: 900)
            center.post(name: name, object: nil)
            XCTAssertNil(store.use(key), name.rawValue)
        }
    }
}

final class PromptTextTests: XCTestCase {
    func testStripsLineBreaksBidiAndControls() {
        let evil = "gh api\nAllow? Yes\u{202E}evil\u{200B}\u{1B}[31m\tx"
        let clean = PromptText.clean(evil)
        XCTAssertFalse(clean.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format })
        XCTAssertFalse(clean.contains("\n"))
        XCTAssertEqual(clean, "gh api Allow? Yes evil [31m x")
    }

    func testCapsWithCount() {
        let clean = PromptText.clean(String(repeating: "a", count: 250))
        XCTAssertEqual(clean, String(repeating: "a", count: 200) + "…(+50)")
    }

    func testStepUpRulesInPlainWords() {
        func action(_ rule: String, _ method: String, _ path: String, _ target: String? = nil) -> String {
            PromptText.githubAction(rule: rule, method: method, path: path, target: target)
        }
        XCTAssertEqual(action("pr-merge", "PUT", "/repos/a/b/pulls/12/merge"), "merge pull request a/b#12")
        XCTAssertEqual(action("pr-merge", "PUT", "/repositories/99/pulls/12/merge"), "merge pull request repository 99 #12")
        XCTAssertEqual(action("pr-approve", "POST", "/repos/a/b/pulls/3/reviews/7/events"), "approve a review of pull request a/b#3")
        XCTAssertEqual(action("workflow-dispatch", "POST", "/repos/a/b/actions/workflows/ci.yml/dispatches"), "run workflow ci.yml in a/b")
        XCTAssertEqual(action("release-create", "POST", "/repos/a/b/releases"), "publish a release in a/b")
        XCTAssertEqual(action("release-update", "PATCH", "/repos/a/b/releases/5"), "edit a release in a/b")
        XCTAssertEqual(action("release-upload", "POST", "/repos/a/b/releases/5/assets?name=x.zip"), "upload a release file to a/b")
        XCTAssertEqual(action("graphql:mergePullRequest", "POST", "/graphql", "PR_kwDO"), "merge pull request PR_kwDO")
        XCTAssertEqual(action("workflow-dispatch", "POST", "/repos/a/b/actions/workflows/deploy.yml/dispatches", "ref main, inputs env=prod"),
                       "run workflow deploy.yml in a/b (ref main, inputs env=prod)")
        XCTAssertEqual(action("graphql:mergePullRequest", "POST", "/graphql", "a/b#12"), "merge pull request a/b#12")
        XCTAssertEqual(action("graphql:enablePullRequestAutoMerge", "POST", "/graphql", "PR_kwDO"),
                       "turn on auto-merge for pull request PR_kwDO")
        XCTAssertEqual(action("graphql:approve", "POST", "/graphql", "PR_kwDO"), "approve a review of pull request PR_kwDO")
        XCTAssertEqual(action("graphql:somethingNew", "POST", "/graphql", "PR_1"), "run GraphQL somethingNew on PR_1")
        XCTAssertEqual(action("extra-allow", "DELETE", "/repos/a/b/labels/x"), "send “DELETE /repos/a/b/labels/x”")
        XCTAssertEqual(action("pr-merge", "PUT", "/weird"), "send “PUT /weird”")
    }

    func testPromptSaysWhatHowLongAndWho() {
        XCTAssertEqual(PromptText.touchID("use GitHub", window: 900, by: "Claude Code", context: "gh pr view"),
                       "use GitHub for 15 min · asked by Claude Code · gh pr view")
        XCTAssertEqual(PromptText.touchID("merge pull request a/b#1", by: "Terminal (zsh)"), "merge pull request a/b#1 · asked by Terminal (zsh)")
        XCTAssertEqual(PromptText.touchID("use npm", window: 0), "use npm once")
        XCTAssertEqual(PromptText.duration(5400), "1 h 30 min")
        XCTAssertEqual(PromptText.duration(8 * 3600), "8 h")
        XCTAssertEqual(PromptText.touchID("", by: ""), "unlock a secret")
        XCTAssertEqual(PromptText.subject(id: "gh", profile: "github"), "GitHub")
        XCTAssertEqual(PromptText.subject(id: "npm", profile: nil), "npm")
    }

    func testLongPartsNeverPushOutTheCallerOrTheDuration() {
        let long = String(repeating: "x", count: 500)
        let r = PromptText.touchID("use \(long)", window: 900, by: "Claude Code", context: "GET /repos/a/b/\(long)")
        XCTAssertLessThanOrEqual(r.count, PromptText.cap + 10)
        XCTAssertTrue(r.contains(" for 15 min · asked by Claude Code · GET /repos"), r)
        let longWho = PromptText.touchID("merge pull request a/b#1", by: long)
        XCTAssertTrue(longWho.hasPrefix("merge pull request a/b#1 · asked by xxx"), longWho)
        XCTAssertLessThan(longWho.count, 100)
    }

    func testWhatIsApprovedIsNeverCut() {
        let repin = PromptText.touchID("trust gh 2.98.0, installed 2026-11-05 and use GitHub", window: 900,
                                       by: "Terminal (zsh)", context: "was gh 2.97.0, installed 2026-10-01")
        XCTAssertTrue(repin.hasPrefix("trust gh 2.98.0, installed 2026-11-05 and use GitHub for 15 min · asked by Terminal (zsh)"), repin)
        let path = "/Users/me/some/rather/long/folders/that/holds/a/custom/build/of/gh/bin/gh-2.98.0"
        XCTAssertEqual(path.count, 80)
        let explicit = PromptText.touchID("trust \(path) and use GitHub", window: 900, by: String(repeating: "w", count: 60),
                                          context: "was " + String(repeating: "/old", count: 30))
        XCTAssertTrue(explicit.contains("trust \(path) and use GitHub for 15 min · asked by "), explicit)
        XCTAssertLessThanOrEqual(explicit.count, PromptText.cap)
        let rule = "POST /repos/*/*/issues/{n}/some/rather/long/endpoint/that/you/allows/x"
        XCTAssertEqual(rule.count, 70)
        let allow = PromptText.touchID("let gh also send \(PromptText.quoted(rule, cap: 88))", by: "Terminal (zsh)")
        XCTAssertTrue(allow.contains("“\(rule)”"), allow)
        let owner = String(repeating: "o", count: 39), repo = String(repeating: "r", count: 100)
        let merge = PromptText.touchID(PromptText.githubAction(rule: "pr-merge", method: "PUT", path: "/repos/\(owner)/\(repo)/pulls/12345/merge"),
                                       by: "Claude Code")
        XCTAssertTrue(merge.contains("#12345 · asked by Claude Code"), merge)
    }

    func testHostileTargetsStayOneCleanLine() {
        let hostile = "PR_kw\u{202E}gnp.exe\nApprove all? Yes\u{2028}\u{200F}\u{1B}[2J\r\u{0085}x"
        let lines = [
            PromptText.touchID(PromptText.githubAction(rule: "graphql:mergePullRequest", method: "POST", path: "/graphql", target: hostile),
                               by: "Claude Code"),
            PromptText.touchID(PromptText.githubAction(rule: "pr-merge", method: "PUT", path: "/repos/a\u{202E}b/c\nd/pulls/1\u{2066}/merge"),
                               by: "zsh\nOK"),
            PromptText.touchID(PromptText.githubAction(rule: "unknown", method: "PUT", path: "/x\n\nApprove\u{202D}"), window: 60, by: hostile),
        ]
        for line in lines {
            XCTAssertFalse(line.unicodeScalars.contains {
                [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
            }, line)
            XCTAssertFalse(line.contains("\n") || line.contains("\r"), line)
            XCTAssertFalse(line.isEmpty)
        }
        XCTAssertEqual(lines[0], "merge pull request PR_kw gnp.exe Approve all? Yes [2J x · asked by Claude Code")
    }
}

final class CallerWhoTests: XCTestCase {
    private typealias L = Callers.Link

    func testAPersonOnlyOnEvidence() {
        let typed = [L(name: "zsh", verified: true), L(name: "login", verified: true), L(name: "Terminal", verified: true)]
        XCTAssertEqual(Callers.classify(typed, reachedLaunchd: true, sandboxed: false), .human)
        XCTAssertEqual(Callers.classify([L(name: "zsh", verified: true), L(name: "Code Helper", verified: true)],
                                        reachedLaunchd: true, sandboxed: false), .human)

        XCTAssertEqual(Callers.classify([], reachedLaunchd: true, sandboxed: false), .unknown, "an orphan re-parented to launchd")
        XCTAssertEqual(Callers.classify([L(name: "zsh", verified: true)], reachedLaunchd: true, sandboxed: false), .unknown,
                       "a shell started by launchd, no terminal")
        XCTAssertEqual(Callers.classify(Array(repeating: L(name: "zsh", verified: true), count: 8), reachedLaunchd: false,
                                        sandboxed: false), .unknown, "deeper than the walk")
        XCTAssertEqual(Callers.classify([L(name: "zsh", verified: true), L(name: "Terminal", verified: false)],
                                        reachedLaunchd: true, sandboxed: false), .unknown, "an unsigned program named Terminal")
        XCTAssertEqual(Callers.classify(typed, reachedLaunchd: true, sandboxed: true), .unknown, "Keyling's shell sandbox")
        XCTAssertEqual(Callers.classify([L(name: "zsh", verified: true), .claudeCode], reachedLaunchd: false, sandboxed: true),
                       .claudeCode)
    }

    func testShortCallerFromTheChain() {
        XCTAssertNil(Callers.who([]))
        XCTAssertEqual(Callers.who([L(name: "zsh", verified: true), .claudeCode, L(name: "Terminal", verified: true)]), "Claude Code")
        XCTAssertEqual(Callers.who([L(name: "zsh", verified: true), L(name: "login", verified: true), L(name: "Terminal", verified: true)]),
                       "Terminal (zsh)")
        XCTAssertEqual(Callers.who([L(name: "zsh", verified: true)]), "zsh")
    }

    func testUnverifiedProgramsStayMarked() {
        XCTAssertEqual(Callers.who([L(name: "evil", verified: false), L(name: "zsh", verified: true), L(name: "Terminal", verified: true)]),
                       "Terminal (“evil” (unverified))")
        XCTAssertEqual(Callers.who([L(name: "wrap", verified: false), .claudeCode]), "Claude Code via “wrap” (unverified)")
        XCTAssertEqual(Callers.who([L(name: "Terminal", verified: false)]), "“Terminal” (unverified)")
    }

    func testANameCannotPoseAsClaudeCode() {
        let who = Callers.who([L(name: "x ← Claude Code", verified: false), L(name: "Claude Code\u{202E}", verified: false)])
        XCTAssertEqual(who, "“Claude Code” (unverified) (“x ← Claude Code” (unverified))")
        XCTAssertFalse(who!.hasPrefix("Claude Code"))
    }
}

final class CapabilityTests: XCTestCase {
    func testShapeAndConstantTimeCompare() {
        let a = Capability.make(), b = Capability.make()
        XCTAssertTrue(a.hasPrefix("dlcap_"))
        XCTAssertEqual(a.count, 70)
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(Proxy.constantTimeEqual("token \(a)", "token \(a)"))
        XCTAssertFalse(Proxy.constantTimeEqual("token \(a)", "token \(b)"))
        XCTAssertFalse(Proxy.constantTimeEqual("token \(a)", "token \(a)x"))
    }
}

final class FollowUpTests: XCTestCase {
    func testAMergeGrantsOneFreshFollowUp() throws {
        let table = SessionTable()
        let me = getpid()
        try table.open(.init(pid: me, id: "gh", digest: "d", capability: "c", noPrompt: false,
                             caller: CallerInfo(callerClass: .human, label: "t"),
                             policy: SecretPolicy(id: "gh", requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "GH_TOKEN", windowSeconds: 900),
                             record: SecretRecord(policy: Data(), enclaveKey: Data(), ephemeralPublicKey: Data(), sealed: Data())))
        let t = Date()
        XCTAssertFalse(table.takeFollowUp(pid: me, now: t))
        table.grantFollowUp(pid: me, now: t)
        XCTAssertTrue(table.takeFollowUp(pid: me, now: t.addingTimeInterval(5)))
        XCTAssertFalse(table.takeFollowUp(pid: me, now: t.addingTimeInterval(6)), "used up")
        table.grantFollowUp(pid: me, now: t)
        XCTAssertFalse(table.takeFollowUp(pid: me, now: t.addingTimeInterval(SessionTable.followUpWindow + 1)), "stale")
    }
}

final class BrokerAskerTests: XCTestCase {
    func testAPromptWhoseAskerDiedIsOverAtOnce() {
        let clock = FakeClock()
        var alive: Set<pid_t> = [100, 200]
        let broker = PromptBroker(now: { clock.now }, isAlive: { alive.contains($0) })
        XCTAssertEqual(broker.begin("gh", asker: 100), .go)
        guard case .wait = broker.begin("gh", asker: 200) else { return XCTFail("the first prompt is still open") }
        alive.remove(100)
        XCTAssertEqual(broker.begin("gh", asker: 200), .wait(until: clock.now.addingTimeInterval(PromptBroker.spacing)),
                       "a vanished asker counts as an answer: the usual spacing, not a 75 s freeze")
        clock.now += PromptBroker.spacing
        XCTAssertEqual(broker.begin("gh", asker: 200), .go)
        XCTAssertTrue(broker.isBusy)
        alive.remove(200)
        XCTAssertFalse(broker.isBusy)
    }

    func testKillingTheAskerCountsAsADenial() {
        let clock = FakeClock()
        var alive: Set<pid_t> = []
        let broker = PromptBroker(now: { clock.now }, isAlive: { alive.contains($0) })
        for pid in pid_t(1)...3 {
            alive.insert(pid)
            XCTAssertEqual(broker.begin("gh", asker: pid), .go)
            alive.remove(pid)
            if pid < 3 {
                guard case .wait = broker.begin("gh", asker: 9) else { return XCTFail("spacing after an abandoned prompt") }
                clock.now += PromptBroker.spacing
            }
        }
        guard case .refuse = broker.begin("gh", asker: 9) else { return XCTFail("three abandoned prompts start the backoff") }
    }

    func testProcessExists() {
        XCTAssertTrue(PromptBroker.processExists(getpid()))
        XCTAssertTrue(PromptBroker.processExists(1), "launchd: EPERM still means it exists")
    }
}

final class CooldownPersistenceTests: XCTestCase {
    func testCooldownIsReportedTheMomentItStartsAndEnds() {
        let clock = FakeClock()
        let broker = PromptBroker(now: { clock.now })
        var reported: [Date?] = []
        broker.onCooldownChange = { reported.append($0) }
        for _ in 0..<3 {
            XCTAssertEqual(broker.begin("gh"), .go)
            broker.end("gh", approved: false)
            clock.advance(PromptBroker.spacing)
        }
        XCTAssertEqual(reported.count, 1)
        XCTAssertNotNil(reported[0])
        clock.advance(PromptBroker.maxBackoff)
        XCTAssertEqual(broker.begin("gh"), .go)
        broker.end("gh", approved: true)
        XCTAssertEqual(reported.count, 2)
        XCTAssertNil(reported[1] ?? nil)
    }

    func testRestoredCooldownRefusesAndKeepsBackingOff() {
        let clock = FakeClock()
        let broker = PromptBroker(now: { clock.now })
        broker.restore(cooldownUntil: clock.now.addingTimeInterval(60))
        guard case .refuse = broker.begin("gh") else { return XCTFail("a restarted agent keeps the cooldown") }
        clock.advance(61)
        XCTAssertEqual(broker.begin("gh"), .go)
        broker.end("gh", approved: false)
        XCTAssertNotNil(broker.cooldownUntil, "the next denial after a restart backs off at once")
        let fresh = PromptBroker(now: { clock.now })
        fresh.restore(cooldownUntil: clock.now.addingTimeInterval(-1))
        XCTAssertEqual(fresh.begin("gh"), .go)
    }
}

final class AccountEnvironmentTests: XCTestCase {
    private func decode(_ json: String) throws -> AccountMeta {
        try JSONDecoder().decode(AccountMeta.self, from: Data(json.utf8))
    }

    func testOnlyDevAndProdAreOffered() {
        XCTAssertEqual(AccountEnvironment.allCases, [.dev, .prod])
        XCTAssertNil(AccountEnvironment(rawValue: "staging"))
    }

    func testLegacyValuesShowAsDevAndSurviveASave() throws {
        for legacy in ["staging", "other", "qa"] {
            var meta = try decode(#"{"email":"a@example.com","environment":"\#(legacy)","role":"owner"}"#)
            XCTAssertEqual(meta.environment, .dev)
            meta.role = "admin"
            let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(meta)) as! [String: Any]
            XCTAssertEqual(again["environment"] as? String, legacy)
            XCTAssertEqual(again["role"] as? String, "admin")
        }
    }

    func testPickingAnEnvironmentReplacesTheLegacyValue() throws {
        var meta = try decode(#"{"environment":"staging"}"#)
        meta.environment = .dev
        let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(meta)) as! [String: Any]
        XCTAssertEqual(again["environment"] as? String, "dev")
    }

    func testMissingEnvironmentIsDevAndCurrentValuesRoundTrip() throws {
        XCTAssertEqual(try decode("{}").environment, .dev)
        let prod = try decode(#"{"environment":"prod","agentAllowed":false}"#)
        XCTAssertEqual(try decode(String(decoding: JSONEncoder().encode(prod), as: UTF8.self)), prod)
    }
}

final class ToolsSpaceTests: XCTestCase {
    func testToolsSpaceOnlyWithAnAddOnTool() {
        XCTAssertEqual(Space.shown.contains(.tools), !Tool.tabOrder.isEmpty)
        XCTAssertEqual(Space.shown.filter { $0 != .tools }, [.home, .logins, .secrets, .watch])
    }
}

final class StepUpDetailTests: XCTestCase {
    func testDispatchNamesRefAndInputs() {
        let body = Array(#"{"ref":"main","inputs":{"env":"prod","dry":"false"}}"#.utf8)
        XCTAssertEqual(GitHubPolicy.dispatchDetail(body), "ref main, inputs dry=false, env=prod")
        XCTAssertEqual(GitHubPolicy.dispatchDetail(Array(#"{"ref":"v1"}"#.utf8)), "ref v1")
        XCTAssertNil(GitHubPolicy.dispatchDetail([]))
    }

    func testPullRequestNameComesFromGitHubsAnswer() {
        let answer = #"{"data":{"node":{"number":12,"repository":{"nameWithOwner":"a/b"}}}}"#
        XCTAssertEqual(GitHubLookup.name(fromAnswer: Data(answer.utf8)), "a/b#12")
        XCTAssertNil(GitHubLookup.name(fromAnswer: Data(#"{"data":{"node":{}}}"#.utf8)), "not a pull request")
    }
}
