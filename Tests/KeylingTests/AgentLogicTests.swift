import XCTest
@testable import Keyling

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

final class GrantStoreTests: XCTestCase {
    private let sessionA = Grantee(callerClass: .claudeCode, pid: 700, started: 1)
    private let sessionB = Grantee(callerClass: .claudeCode, pid: 800, started: 2)
    private let jan = Grantee(callerClass: .human, pid: 900, started: 3)

    private func key(_ grantee: Grantee, digest: String = "d1") -> GrantStore.Key { .init(id: "gh", digest: digest, grantee: grantee) }

    private func store(_ clock: FakeClock = FakeClock(), idle: @escaping () -> TimeInterval = { 0 }) -> GrantStore {
        GrantStore(now: { clock.now }, idleSeconds: idle, isAlive: { _ in true })
    }

    func testTwoClaudeSessionsNeverShareAGrant() {
        let store = store()
        store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil)
        XCTAssertNil(store.use(key(sessionB)), "another session never rides A's approval")
        store.open(key(sessionB), value: "v", label: "B", presenceIdle: nil)
        XCTAssertEqual(store.use(key(sessionA)), "v", "B's approval leaves A's alone")
        XCTAssertEqual(store.close(id: "gh", grantee: sessionA.key), ["gh"])
        XCTAssertNil(store.use(key(sessionA)))
        XCTAssertEqual(store.use(key(sessionB)), "v", "revoking one grant leaves the other")
        XCTAssertEqual(store.list().map(\.label), ["B"])
    }

    func testAReusedPidInheritsNothing() {
        var running: [pid_t: UInt64] = [700: 1]
        let store = GrantStore(isAlive: { running[$0.pid] == $0.started })
        store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil)
        XCTAssertEqual(store.use(key(sessionA)), "v")
        running[700] = 99
        XCTAssertNil(store.use(key(Grantee(callerClass: .claudeCode, pid: 700, started: 99))), "a new process under the same pid")
        XCTAssertNil(store.use(key(sessionA)), "the session that approved it is gone")
        XCTAssertTrue(store.list().isEmpty)
    }

    func testTheRealStartTimeTellsProcessesApart() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let started = try XCTUnwrap(ProcessStart.of(child.processIdentifier))
        XCTAssertEqual(ProcessStart.of(child.processIdentifier), started, "stable while it runs")
        XCTAssertNotEqual(ProcessStart.of(getpid()), started)
        child.terminate()
        child.waitUntilExit()
        XCTAssertNil(ProcessStart.of(child.processIdentifier), "gone once it exits")
    }

    func testTheUsersGrantEndsAfterIdleTimeAtTheMac() {
        let clock = FakeClock()
        var idle: TimeInterval = 0
        let store = store(clock) { idle }
        store.open(key(jan), value: "v", label: "you", presenceIdle: 900)
        store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil)
        clock.advance(3600)
        idle = 60
        XCTAssertEqual(store.use(key(jan)), "v", "an hour of steady typing keeps it, gh used or not")
        idle = 901
        XCTAssertNil(store.use(key(jan)))
        XCTAssertEqual(store.use(key(sessionA)), "v", "an agent doesn't need the user at the Mac")
    }

    func testIdleTimeCountsFromTheApprovalAtMost() {
        let clock = FakeClock()
        let store = store(clock) { 5000 }
        store.open(key(jan), value: "v", label: "you", presenceIdle: 900)
        XCTAssertEqual(store.use(key(jan)), "v", "Touch ID itself is no keyboard event")
        clock.advance(901)
        XCTAssertNil(store.use(key(jan)))
    }

    func testEightHourCap() {
        let clock = FakeClock()
        let store = store(clock)
        store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil)
        clock.advance(GrantStore.hardCap - 1)
        XCTAssertEqual(store.use(key(sessionA)), "v")
        XCTAssertEqual(store.list().first?.until, clock.now.addingTimeInterval(1))
        clock.advance(2)
        XCTAssertNil(store.use(key(sessionA)))
    }

    func testOtherDigestNeverSeesTheValue() {
        let store = store()
        store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil)
        XCTAssertNil(store.use(key(sessionA, digest: "shadow")))
    }

    func testScreenLockEndsTheUsersGrantButNotTheAgents() {
        let center = NotificationCenter()
        for name in GrantStore.screenLockNotifications {
            let store = store()
            store.closeOnLockAndEnd(center: center)
            store.open(key(jan), value: "v", label: "you", presenceIdle: 900)
            store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil)
            center.post(name: name, object: nil)
            XCTAssertNil(store.use(key(jan)), name.rawValue)
            XCTAssertEqual(store.use(key(sessionA)), "v", "the agent keeps working: \(name.rawValue)")
        }
        for name in GrantStore.endNotifications {
            let store = store()
            store.closeOnLockAndEnd(center: center)
            store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil)
            center.post(name: name, object: nil)
            XCTAssertNil(store.use(key(sessionA)), name.rawValue)
        }
    }

    func testOnlyTheUsersTierAGrantDependsOnPresence() {
        let a = SecretPolicy(id: "gh", requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "GH_TOKEN", windowSeconds: 600)
        var b = a
        b.tier = "B"
        XCTAssertEqual(jan.presenceIdle(a), 600)
        XCTAssertNil(jan.presenceIdle(b), "tier B lasts 8 h for everyone")
        XCTAssertNil(sessionA.presenceIdle(a))
        XCTAssertNil(Grantee(callerClass: .unknown, pid: 1, started: 1).presenceIdle(a))
    }

    func testWritesAreRememberedPerGrant() {
        let store = store()
        store.open(key(jan), value: "v", label: "you", presenceIdle: 900, repos: ["a/b"])
        XCTAssertTrue(store.hasWritten(key(jan), ["a/b"]), "the approval named it")
        XCTAssertFalse(store.hasWritten(key(jan), ["a/b", "c/d"]))
        store.noteWritten(key(jan), ["c/d"], approved: true)
        XCTAssertTrue(store.hasWritten(key(jan), ["a/b", "c/d"]))
        store.open(key(jan), value: "v", label: "you", presenceIdle: 900)
        XCTAssertFalse(store.hasWritten(key(jan), ["a/b"]), "a new grant starts with no repos")
        XCTAssertTrue(store.approvedRepos().isEmpty, "only Claude Code sessions share")
    }

    func testAnApprovedRepoCoversEveryClaudeSessionWithItsOwnGrant() {
        let clock = FakeClock()
        let store = store(clock)
        store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil)
        store.noteWritten(key(sessionA), ["a/b"], approved: true)
        XCTAssertFalse(store.hasWritten(key(sessionB), ["a/b"]), "no grant of its own, no writes")
        store.open(key(sessionB), value: "v", label: "B", presenceIdle: nil)
        XCTAssertTrue(store.hasWritten(key(sessionB), ["a/b"]))
        XCTAssertFalse(store.hasWritten(key(sessionB), ["a/b", "c/d"]), "only the repo the user approved")
        let unknown = Grantee(callerClass: .unknown, pid: 5, started: 5)
        store.open(key(unknown), value: "v", label: "x", presenceIdle: nil)
        XCTAssertFalse(store.hasWritten(key(unknown), ["a/b"]), "other callers don't inherit it")
        store.open(key(jan), value: "v", label: "you", presenceIdle: 900)
        XCTAssertFalse(store.hasWritten(key(jan), ["a/b"]))
        XCTAssertFalse(store.hasWritten(key(sessionB, digest: "resealed"), ["a/b"]), "a new record starts over")
        XCTAssertEqual(store.approvedRepos().map(\.repo), ["a/b"])
        XCTAssertEqual(store.approvedRepos().first?.until, clock.now.addingTimeInterval(GrantStore.repoApprovalLife))

        store.closeAll()
        XCTAssertFalse(store.isIdle, "the agent stays up for the day's repo approvals: they live only in its memory")
        let sessionC = Grantee(callerClass: .claudeCode, pid: 1000, started: 4)
        store.open(key(sessionC), value: "v", label: "C", presenceIdle: nil)
        XCTAssertTrue(store.hasWritten(key(sessionC), ["a/b"]), "sleep ends grants, not the day's repo approvals")
        clock.advance(GrantStore.repoApprovalLife)
        store.open(key(sessionC), value: "v", label: "C", presenceIdle: nil)
        XCTAssertFalse(store.hasWritten(key(sessionC), ["a/b"]), "12 h")
        XCTAssertTrue(store.approvedRepos().isEmpty)
        store.closeAll()
        XCTAssertTrue(store.isIdle)
    }

    func testRepoNamesCompareWithoutCase() {
        let store = store()
        store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil)
        store.noteWritten(key(sessionA), ["Jan-ARN/keyling-jan"], approved: true)
        store.open(key(sessionB), value: "v", label: "B", presenceIdle: nil)
        XCTAssertTrue(store.hasWritten(key(sessionA), ["jan-arn/keyling-jan"]))
        XCTAssertTrue(store.hasWritten(key(sessionB), ["JAN-ARN/Keyling-Jan"]))
        store.forgetRepos(id: "gh", repo: "Jan-ARN/Keyling-Jan")
        XCTAssertTrue(store.approvedRepos().isEmpty)
    }

    func testAStepUpOrTheUnlockPromptShareOnlyWhatTheyApproved() {
        let store = store()
        store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil, repos: ["a/b"])
        store.noteWritten(key(sessionA), ["c/d"], approved: false)
        store.open(key(sessionB), value: "v", label: "B", presenceIdle: nil)
        XCTAssertTrue(store.hasWritten(key(sessionB), ["a/b"]), "the unlock prompt named a/b")
        XCTAssertFalse(store.hasWritten(key(sessionB), ["c/d"]), "a merge approves that merge, not writes")
        XCTAssertTrue(store.hasWritten(key(sessionA), ["c/d"]))
    }

    func testRevokingARepoApproval() {
        let store = store()
        store.open(key(sessionA), value: "v", label: "A", presenceIdle: nil)
        store.noteWritten(key(sessionA), ["a/b", "c/d"], approved: true)
        store.open(key(sessionB), value: "v", label: "B", presenceIdle: nil)
        store.forgetRepos(id: "gh", repo: "a/b")
        XCTAssertFalse(store.hasWritten(key(sessionB), ["a/b"]))
        XCTAssertTrue(store.hasWritten(key(sessionB), ["c/d"]))
        XCTAssertTrue(store.hasWritten(key(sessionA), ["a/b"]), "the session that asked keeps its own")
        store.forgetRepos()
        XCTAssertTrue(store.approvedRepos().isEmpty)
    }

    func testAnUnknownCallerIsItsOwnProcessAndAClaudeCallerItsSession() throws {
        let unknown = CallerInfo(callerClass: .unknown, label: "x", top: 1)
        XCTAssertEqual(Grantee.of(unknown, pid: getpid())?.pid, getpid(), "never launchd or a shared ancestor")
        let claude = CallerInfo(callerClass: .claudeCode, label: "x", top: getppid())
        XCTAssertEqual(Grantee.of(claude, pid: getpid())?.pid, getppid())
        XCTAssertEqual(Grantee.of(claude, pid: getpid())?.started, ProcessStart.of(getppid()))
        XCTAssertNil(Grantee.of(CallerInfo(callerClass: .human, label: "x"), pid: getpid()), "no anchor, no grant")
    }

    func testLabelNamesTheSession() {
        let claude = CallerInfo(callerClass: .claudeCode, label: "x")
        XCTAssertEqual(sessionA.label(claude, cwd: { _ in Home.path + "/workspace/app" }, name: { _ in "claude" }),
                       "Claude Code session in ~/workspace/app")
        XCTAssertEqual(jan.label(claude, cwd: { _ in nil }, name: { _ in "ghostty" }), "you in ghostty")
        let orphan = Grantee(callerClass: .unknown, pid: 5, started: 1)
        XCTAssertEqual(orphan.label(CallerInfo(callerClass: .unknown, label: "python3 ← launchd"), name: { _ in "gh" }), "gh started by python3 ← launchd")
        XCTAssertEqual(orphan.label(CallerInfo(callerClass: .unknown, label: "unknown"), name: { _ in "gh" }), "gh (no parent)")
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

extension PromptTextTests {
    func testAnUnlockThatApprovesAWriteSaysHowFarItReaches() {
        XCTAssertEqual(Proxy.unlockAction("GitHub", writes: .repos(["a/b"]), callerClass: .claudeCode),
                       "use GitHub and write to a/b (all Claude Code sessions, 12 h)")
        XCTAssertEqual(Proxy.unlockAction("GitHub", writes: .repos(["a/b"]), callerClass: .human), "use GitHub and write to a/b")
        XCTAssertEqual(Proxy.unlockAction("GitHub", writes: nil, callerClass: .claudeCode), "use GitHub")
        XCTAssertEqual(Proxy.unlockAction("GitHub", writes: WriteTarget.none, callerClass: .claudeCode), "use GitHub")
    }

    /// A locked session's first write that Keyling can only place once unlocked is named in the
    /// one unlock prompt, for this request alone: no second prompt right after it.
    func testAnUnlockNamesAWriteItCanPlaceOnlyLater() {
        XCTAssertEqual(Proxy.unlockAction("GitHub", writes: .nodes(["I_1"]), callerClass: .claudeCode),
                       "use GitHub and make this one GraphQL write")
        XCTAssertEqual(Proxy.unlockAction("GitHub", writes: .unknown("create repository notes (private)"), callerClass: .claudeCode),
                       "use GitHub and create repository notes (private)")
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
        XCTAssertTrue(a.hasPrefix("klcap_"))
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
                             caller: CallerInfo(callerClass: .human, label: "t"), grantee: Grantee(callerClass: .human, pid: me, started: 1),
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

final class BrokerAnswerTests: XCTestCase {
    func testAWaiterStopsWhenTheUserTurnsOutToBeAway() {
        let clock = FakeClock()
        let broker = PromptBroker(now: { clock.now })
        XCTAssertEqual(broker.begin("first"), .go)
        var away = false
        var asked = false
        XCTAssertThrowsError(try broker.run("second", stop: { away ? CLIError("the user is away") : nil },
                                            sleep: { _ in clock.advance(0.25); away = true }) { asked = true }) {
            XCTAssertEqual("\($0)", "the user is away")
        }
        XCTAssertFalse(asked, "it neither raises a prompt of its own nor runs into the timeout")
    }

    func testADenialAnswersEveryoneWaitingForTheSameQuestion() {
        let broker = PromptBroker()
        let lock = NSLock()
        var prompts = 0
        var errors: [String] = []
        let group = DispatchGroup()
        for n in 0..<3 {
            DispatchQueue.global().async(group: group) {
                do {
                    try broker.run("write-\(n)", topic: "first-write a/b", sleep: { usleep(UInt32($0 * 100_000)) }) {
                        lock.withLock { prompts += 1 }
                        usleep(200_000)
                        throw CLIError("Touch ID was denied", kind: .needsUser)
                    }
                } catch {
                    lock.withLock { errors.append("\(error)") }
                }
            }
        }
        group.wait()
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(errors, Array(repeating: "Touch ID was denied", count: 3))
    }

    func testOnlyThoseAlreadyWaitingTakeTheDenial() throws {
        let clock = FakeClock()
        let broker = PromptBroker(now: { clock.now })
        XCTAssertThrowsError(try broker.run("first", topic: "first-write a/b") { throw CLIError("Touch ID was denied") })
        clock.advance(PromptBroker.spacing)
        var asked = false
        try broker.run("later", topic: "first-write a/b") { asked = true }
        XCTAssertTrue(asked, "a request after the denial gets its own prompt")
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
