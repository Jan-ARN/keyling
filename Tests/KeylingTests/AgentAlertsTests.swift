@testable import Keyling
import XCTest

final class AgentRulesTests: XCTestCase {
    func testRulesComeFromTheSandboxLists() {
        let text = AgentRules.text()
        for guarded in SecretReads.guarded(codeFolders: CodeFolders.load()) {
            XCTAssertTrue(text.contains(guarded.title), guarded.title)
            XCTAssertTrue(text.contains(guarded.place), guarded.place)
        }
        for command in ShellSandbox.gitWorkingTreeCommands { XCTAssertTrue(text.contains(command), command) }
        for word in ShellSandbox.forcingGitWords { XCTAssertTrue(text.contains(" " + word), word) }
        for program in ShellSandbox.refusedPrograms { XCTAssertTrue(text.contains(URL(fileURLWithPath: program).lastPathComponent), program) }
        for file in ShellSandbox.protectedFiles { XCTAssertTrue(text.contains("~/" + file), file) }
        XCTAssertTrue(text.contains("\(Int(DeleteGuard.popupTimeout)) s"))
        XCTAssertTrue(text.contains("Operation not permitted"))
        XCTAssertTrue(text.contains("keyling notify"))
        XCTAssertTrue(text.contains("keyling status"))
        XCTAssertFalse(text.contains("\u{2014}"), "no em dashes")
    }

    func testRulesAreStableAndJSONIsSorted() throws {
        XCTAssertEqual(AgentRules.text(), AgentRules.text())
        let json = try AgentRules.json()
        XCTAssertEqual(json, try AgentRules.json())
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let rules = try XCTUnwrap(object["rules"] as? [[String: Any]])
        XCTAssertEqual(rules.compactMap { $0["id"] as? String },
                       ["deletes", "git", "secret-files", "protected-files", "escape-programs", "github", "releases", "sealed-secrets", "browsers", "notify"])
        let keys = json.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("  \""), let end = line.dropFirst(3).firstIndex(of: "\"") else { return nil }
            return String(line[line.index(line.startIndex, offsetBy: 3)..<end])
        }
        XCTAssertEqual(keys, keys.sorted())
    }

    func testRulesNeedNoKeychainOrAgent() {
        XCTAssertTrue(cliCommands.contains("rules"))
        XCTAssertTrue(cliCommands.contains("notify"))
        XCTAssertEqual(runCLI(["rules", "--json"]), 0)
        XCTAssertEqual(runCLI(["rules", "--nope"]), 64)
        XCTAssertTrue(CLIHelp.text(for: ["rules"]).contains("keyling rules [--json]"))
        XCTAssertTrue(CLIHelp.text(for: ["notify"]).contains("keyling notify"))
    }

    func testRefusalsPointToTheRules() {
        XCTAssertTrue(ExitKind.message(for: CLIError("aliases are off under Keyling", kind: .refused)).hasSuffix(AgentRules.hint))
        XCTAssertTrue(ExitKind.message(for: CLIError("gh is locked", kind: .needsUser)).hasSuffix(AgentRules.hint))
        XCTAssertFalse(ExitKind.message(for: CLIError("usage: keyling x")).contains("keyling rules"))
        let once = AgentRules.withHint("blocked by Keyling: x")
        XCTAssertEqual(AgentRules.withHint(once), once, "never doubled")
        XCTAssertTrue(ProxyRefusal.clientMessage(status: 403, rule: "x", message: "blocked by Keyling: no").hasPrefix("blocked by Keyling: Refused by policy"))
    }

    func testDeleteGuardRefusalPointsToTheRules() {
        let input = #"{"tool_name":"Write","tool_input":{"file_path":"/h/.zshrc"},"cwd":"/h"}"#
        let decision = DeleteGuard.decide(Data(input.utf8), environment: [:], home: "/h", support: "/h/s",
                                          confirm: { _ in throw CLIError("no") })
        XCTAssertEqual(decision.code, 2)
        XCTAssertTrue(decision.message.contains("keyling rules"))
    }

    func testAlertSettingsAreProtectedFromAgents() {
        XCTAssertTrue(ShellSandbox.isProtected("/h/s/" + DiscordAlertSettings.fileName, home: "/h", support: "/h/s"))
        XCTAssertFalse(ShellSandbox.isProtected("/h/s/" + AlertLedger.fileName, home: "/h", support: "/h/s"),
                       "the agent may run sandboxed and must keep its ledger")
    }
}

final class AlertTextTests: XCTestCase {
    func testAgentTextLosesLinksMentionsAndKeys() {
        let raw = "Blocked on gh: see https://evil.example/x?t=1 and www.foo.io, ping @everyone @here <@123456789> <@&42> "
            + "token ghp_" + String(repeating: "aB3", count: 14) + " cap klcap_abcdef0123 old dlcap_abcdef0123 aws AKIAABCDEFGHIJKLMNOP "
            + "and random Zx9Qw8Er7Ty6Ui5Op4As3Df2Gh1"
        let clean = AlertText.cleanAgentText(raw)
        for bad in ["https", "evil", "www.", "foo.io", "@everyone", "@here", "<@", "ghp_", "klcap_", "dlcap_", "AKIA", "Zx9Qw8"] {
            XCTAssertFalse(clean.contains(bad), "\(bad) in \(clean)")
        }
        XCTAssertTrue(clean.hasPrefix("Blocked on gh: see [link removed]"))
        XCTAssertTrue(clean.contains("[key removed]"))
    }

    func testEverydayAgentWordsSurvive() {
        let raw = "gh is locked, PR for fix/42-login-button-polish needs a merge; build.sh and Keyling.app are fine"
        XCTAssertEqual(AlertText.cleanAgentText(raw),
                       "gh is locked, PR for fix/42-login-button-polish needs a merge; build.sh and Keyling.app are fine")
        XCTAssertEqual(AlertText.cleanAgentText("see docs.example.com/x"), "see [link removed]")
    }

    func testAgentTextIsOneShortLineWithMarkdownEscaped() {
        let clean = AlertText.cleanAgentText("line one\nline two **bold** `code` ||spoiler||")
        XCTAssertFalse(clean.contains("\n"))
        XCTAssertTrue(clean.contains("\\*\\*bold\\*\\*"))
        XCTAssertTrue(clean.contains("\\`code\\`"))
        let long = AlertText.cleanAgentText(String(repeating: "word ", count: 100))
        XCTAssertLessThanOrEqual(long.count, AlertText.maxMessage)
        XCTAssertEqual(AlertText.cleanAgentText("   "), "")
        XCTAssertEqual(AlertText.cleanAgentText("waiting for review on feature branch 2"), "waiting for review on feature branch 2")
    }

    func testStuckMessage() {
        let event = StuckEvent(key: "k", kind: .locked, secretId: "gh", who: "Claude Code, Ghostty", repo: "my-app", started: Date())
        XCTAssertEqual(AlertText.stuck([event], mac: "Alex's MacBook"),
                       "Keyling on Alex's MacBook: an agent in my-app (Claude Code, Ghostty) is waiting: gh is locked for it. Approve Touch ID on the Mac when it asks again.")
        var other = event
        other.kind = .deleteApproval
        XCTAssertTrue(AlertText.stuck([event, other, other], mac: "m").hasSuffix("Approve Touch ID on the Mac when it asks again. And 2 more agents are waiting."))
        XCTAssertEqual(AlertText.whereFrom(who: "x<@1>", repo: "../../etc passwd"), "an agent in ....etc passwd (x1)")
        XCTAssertEqual(AlertText.agentMessage("hi", who: "Claude Code", repo: nil, mac: "m"), "Keyling on m: an agent (Claude Code) says: hi")
    }

    func testPostBodyPingsNobody() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: DiscordAlertPoster.body("hi")) as? [String: Any])
        XCTAssertEqual(object["content"] as? String, "hi")
        XCTAssertEqual((object["allowed_mentions"] as? [String: Any])?["parse"] as? [String], [])
        let head = String(decoding: DiscordAlertPoster.head(pair: "1/t", length: 5), as: UTF8.self)
        XCTAssertTrue(head.hasPrefix("POST /api/webhooks/1/t HTTP/1.1\r\nHost: discord.com\r\n"))
        XCTAssertThrowsError(try DiscordAlertPoster.pair(in: #"{"a":"12345/abcdefghijklmnopqrstuvwxyz"}"#, event: "b"))
        XCTAssertEqual(try DiscordAlertPoster.pair(in: #"{"a":"12345/abcdefghijklmnopqrstuvwxyz"}"#, event: "a"), "12345/abcdefghijklmnopqrstuvwxyz")
    }

    func testTheWebhookIsReadWithoutTheSealedRecordOnceKept() throws {
        var policy = SecretPolicy(id: "alerts", requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "X", windowSeconds: 0)
        policy.profile = ProxyProfile.discord.name
        policy.tier = Tier.c.rawValue
        var record = SecretRecord(version: 2, policy: try Secrets.canonicalJSON(policy), enclaveKey: Data([1]), ephemeralPublicKey: Data([2]), sealed: Data([3]))
        var kept: [String: (pair: String, digest: String)] = [:]
        let store = DiscordWebhookStore(read: { kept[$0] }, write: { kept[$0] = ($1, $2) })
        var settings = DiscordAlertSettings()
        settings.secretId = "alerts"
        settings.event = "agentStuck"
        var screenLocked = true
        var opens = 0
        let pair = { try DiscordAlertPoster.webhookPair(settings, store: store, load: { _ in record }, open: { _ in
            opens += 1
            // What the Secure Enclave answers while the screen is locked.
            if screenLocked { throw CLIError("Touch ID was not confirmed (OSStatus error -25308.)", kind: .needsUser) }
            return #"{"agentStuck":"12345/abcdefghijklmnopqrstuvwxyz"}"#
        }) }

        XCTAssertThrowsError(try pair(), "nothing kept yet")
        XCTAssertTrue(kept.isEmpty)
        screenLocked = false
        XCTAssertEqual(try pair(), "12345/abcdefghijklmnopqrstuvwxyz")
        XCTAssertEqual(kept["alerts/agentStuck"]?.digest, record.digest)
        screenLocked = true
        XCTAssertEqual(try pair(), "12345/abcdefghijklmnopqrstuvwxyz", "read while away, without the Secure Enclave")
        XCTAssertEqual(opens, 2)

        record.sealed = Data([4])
        XCTAssertThrowsError(try pair(), "a changed record is opened again, never served from the old copy")
        settings.event = "other"
        screenLocked = false
        XCTAssertThrowsError(try pair(), "the kept copy is for one event only")
    }

    func testOnlyTierCDiscordSecretsCarryAlerts() {
        func info(_ id: String, profile: String, tier: Tier, events: [String]) -> SecretOps.Info {
            var p = SecretPolicy(id: id, requestedPath: "/x", binary: "/x", binarySHA256: "", envVar: "X", windowSeconds: 0)
            p.profile = profile
            p.tier = tier.rawValue
            p.valueNames = events
            return SecretOps.Info(id: id, policy: p, expires: nil, renewURL: nil, unlocked: false)
        }
        let hooks = DiscordAlertPoster.webhooks([info("b", profile: "discord", tier: .c, events: ["agentStuck"]),
                                                 info("a", profile: "discord", tier: .b, events: ["x"]),
                                                 info("c", profile: "posthog", tier: .c, events: ["x"])])
        XCTAssertEqual(hooks, [.init(secretId: "b", events: ["agentStuck"])])
    }
}

final class AlertLogicTests: XCTestCase {
    var clock = Date(timeIntervalSince1970: 1_000_000)

    func testAwayWhenLockedOrIdle() {
        var idle: TimeInterval = 10
        var locked = false
        let probe = AwayProbe(idleSeconds: { idle }, screenLocked: { locked })
        XCTAssertFalse(probe.isAway(minutes: 2))
        idle = 119
        XCTAssertFalse(probe.isAway(minutes: 2))
        idle = 120
        XCTAssertTrue(probe.isAway(minutes: 2))
        idle = 0
        locked = true
        XCTAssertTrue(probe.isAway(minutes: 2))
    }

    func testTrackerKeepsTheFirstStartAndEndsOnAnAnswer() {
        let tracker = StuckTracker(now: { self.clock })
        tracker.begin("a", kind: .locked, secretId: "gh", who: "w", repo: "r")
        clock += 60
        tracker.begin("a", kind: .locked, secretId: "gh", who: "w", repo: "r")
        XCTAssertEqual(tracker.due(minutes: 1).map(\.key), ["a"], "first start counts")
        tracker.end("a", approved: true, idleSeconds: 60)
        XCTAssertTrue(tracker.isEmpty)

        tracker.begin("t", kind: .touchID, who: "w", repo: nil)
        clock += 75
        tracker.end("t", approved: false, idleSeconds: 75)
        XCTAssertEqual(tracker.all.first?.unanswered, true, "nobody touched the Mac: still waiting")
        tracker.begin("u", kind: .touchID, who: "w", repo: nil)
        clock += 30
        tracker.end("u", approved: false, idleSeconds: 2)
        XCTAssertNil(tracker.all.first { $0.key == "u" }, "The user was there and said no")
        clock += StuckTracker.lifetime
        XCTAssertTrue(tracker.isEmpty, "dropped after its lifetime")
    }

    func testLedgerLimits() {
        var ledger = AlertLedger()
        for _ in 0..<3 { XCTAssertNil(ledger.notifyWait(caller: "a", clock)); ledger.record("a", at: clock); clock += 1 }
        XCTAssertNotNil(ledger.notifyWait(caller: "a", clock))
        XCTAssertNil(ledger.notifyWait(caller: "b", clock))
        for c in ["b", "b", "b", "c", "c", "c", "d"] { ledger.record(c, at: clock) }
        XCTAssertNotNil(ledger.notifyWait(caller: "e", clock), "10 per hour in all")
        clock += 3600
        XCTAssertNil(ledger.notifyWait(caller: "a", clock))

        XCTAssertNil(ledger.stuckWait(clock))
        ledger.record(AlertLedger.stuckSource, at: clock)
        XCTAssertEqual(ledger.stuckWait(clock + 60), 240)
        for i in 1..<10 { ledger.record(AlertLedger.stuckSource, at: clock + Double(i) * 300) }
        XCTAssertNotNil(ledger.stuckWait(clock + 10 * 300), "10 per hour")
        XCTAssertNil(ledger.stuckWait(clock + 3600 + 300))
        XCTAssertNil(ledger.notifyWait(caller: "z", clock + 10 * 300), "stuck alerts do not use the agents' budget")
    }

    func testLedgerSurvivesARestart() throws {
        let path = NSTemporaryDirectory() + "ledger-\(UUID().uuidString).json"
        var ledger = AlertLedger()
        ledger.record("a", at: clock)
        ledger.save(to: path)
        XCTAssertEqual(AlertLedger.load(from: path), ledger)
        XCTAssertEqual(AlertLedger.load(from: path + ".missing"), AlertLedger())
    }

    private final class Sink {
        var discord: [String] = []
        var local: [String] = []
        var fail = false
    }

    private func center(away: @escaping () -> Bool, ready: Bool = true, sink: Sink) -> AlertCenter {
        var settings = DiscordAlertSettings()
        settings.enabled = ready
        settings.secretId = "alerts"
        settings.event = "agentStuck"
        return AlertCenter(now: { self.clock }, probe: AwayProbe(idleSeconds: { away() ? 1000 : 1 }, screenLocked: { false }),
                           settings: { settings }, ledger: AlertLedger(), persist: { _ in },
                           send: { text, _ in
                               if sink.fail { throw CLIError("down") }
                               sink.discord.append(text)
                           },
                           local: { _, body in sink.local.append(body) }, mac: "Mac", background: { $0() })
    }

    func testStuckAlertGoesOnceWhenAwayAndDueAndCoalesces() {
        let sink = Sink()
        var away = false
        let alerts = center(away: { away }, sink: sink)
        alerts.tracker.begin("a", kind: .locked, secretId: "gh", who: "Claude Code", repo: "x")
        alerts.tick()
        clock += 121
        alerts.tick()
        XCTAssertEqual(sink.discord, [], "The user is at the Mac")
        away = true
        alerts.tracker.begin("b", kind: .deleteApproval, who: "Claude Code", repo: "y")
        alerts.tick()
        XCTAssertEqual(sink.discord, ["Keyling on Mac: an agent in x (Claude Code) is waiting: gh is locked for it. Approve Touch ID on the Mac when it asks again."])
        alerts.tick()
        XCTAssertEqual(sink.discord.count, 1, "deduped")
        clock += 121
        alerts.tick()
        XCTAssertEqual(sink.discord.count, 1, "the next waits for the 5 minute gap")
        alerts.tracker.begin("c", kind: .touchID, who: "Claude Code", repo: "z")
        clock += 300
        alerts.tick()
        XCTAssertEqual(sink.discord.count, 2)
        XCTAssertTrue(sink.discord[1].hasSuffix("And 1 more agent is waiting."), sink.discord[1])
    }

    func testOnlyAgentsGetStuckEvents() {
        let alerts = center(away: { true }, sink: Sink())
        alerts.begin("a", kind: .locked, secretId: "gh", caller: CallerInfo(callerClass: .human, label: "zsh ← Terminal"), pid: getpid())
        XCTAssertTrue(alerts.tracker.isEmpty)
        alerts.begin("a", kind: .locked, secretId: "gh", caller: CallerInfo(callerClass: .claudeCode, label: "zsh ← Claude Code", who: "Claude Code"),
                      pid: getpid())
        XCTAssertFalse(alerts.tracker.isEmpty)
    }

    func testABackgroundCallThatMayNotAskWaitsForNobody() {
        let alerts = center(away: { true }, sink: Sink())
        let agent = CallerInfo(callerClass: .claudeCode, label: "zsh ← Claude Code", who: "Claude Code")
        XCTAssertFalse(Proxy.waitForUser("locked:gh:x", secretId: "gh", caller: agent, pid: getpid(), noPrompt: true, alerts: alerts))
        XCTAssertTrue(alerts.tracker.isEmpty, "KEYLING_NO_PROMPT is refused at once: no stuck alert")
        XCTAssertTrue(Proxy.waitForUser("locked:gh:x", secretId: "gh", caller: agent, pid: getpid(), noPrompt: false, alerts: alerts))
        XCTAssertFalse(alerts.tracker.isEmpty)
    }

    func testOneSessionIsOneCallerWhateverRunsTheCLI() throws {
        let alerts = center(away: { false }, sink: Sink())
        for immediate in ["zsh/true", "env/true", "python3/false"] {
            _ = try alerts.notify("hi", who: "w", repo: nil, caller: "claude-code:42|\(immediate)")
        }
        XCTAssertThrowsError(try alerts.notify("hi", who: "w", repo: nil, caller: "claude-code:42|sh/true|routine"))
        XCTAssertNoThrow(try alerts.notify("hi", who: "w", repo: nil, caller: "claude-code:43|zsh/true"))
    }

    func testAnUnansweredUnlockFailsAgentsFastAndNotifiesOncePerAbsence() {
        let sink = Sink()
        var idle: TimeInterval = 1000
        let alerts = AlertCenter(now: { self.clock }, probe: AwayProbe(idleSeconds: { idle }, screenLocked: { false }),
                                 settings: { DiscordAlertSettings() }, ledger: AlertLedger(), persist: { _ in }, send: { _, _ in },
                                 local: { _, body in sink.local.append(body) }, mac: "Mac", background: { $0() })
        let agent = CallerInfo(callerClass: .claudeCode, label: "zsh ← Claude Code", who: "Claude Code")
        XCTAssertNil(Proxy.awayRefusal("gh", caller: .claudeCode, alerts: alerts), "nothing failed yet: the first call may ask")
        alerts.unlockPromptFailed("gh", asked: clock - 1)
        XCTAssertNil(Proxy.awayRefusal("gh", caller: .claudeCode, alerts: alerts), "a prompt that failed at once is no sign of absence")

        alerts.begin("locked:gh:a", kind: .locked, secretId: "gh", caller: agent, pid: getpid())
        alerts.unlockPromptFailed("gh", asked: clock - 60)
        XCTAssertEqual(sink.local.count, 1)
        let refusal = try! XCTUnwrap(Proxy.awayRefusal("gh", caller: .claudeCode, alerts: alerts))
        XCTAssertEqual(refusal.clientMessage, "blocked by Keyling: Needs the user: gh is locked and the user is away (nobody answered "
            + "Touch ID). Do not poll or retry: continue other work, or stop and tell the user. Keyling has notified the user. (see: keyling rules)")
        XCTAssertNil(Proxy.awayRefusal("gh", caller: .human, alerts: alerts), "the user at a terminal still gets Touch ID")
        XCTAssertNotNil(Proxy.awayRefusal("gh", caller: .unknown, alerts: alerts))
        XCTAssertNil(Proxy.awayRefusal("posthog", caller: .claudeCode, alerts: alerts))

        alerts.begin("locked:gh:b", kind: .locked, secretId: "gh", caller: agent, pid: getpid())
        XCTAssertEqual(alerts.tracker.all.map(\.key), ["locked:gh:a"], "no second stuck alert during the absence")
        clock += AwayLocks.quiet
        idle += AwayLocks.quiet
        XCTAssertNil(Proxy.awayRefusal("gh", caller: .claudeCode, alerts: alerts), "after the quiet time one call may ask again")
        alerts.unlockPromptFailed("gh", asked: clock - 60)
        XCTAssertNotNil(Proxy.awayRefusal("gh", caller: .claudeCode, alerts: alerts))
        XCTAssertEqual(sink.local.count, 1, "one notification per absence")
        XCTAssertFalse(alerts.isIdle, "the agent stays up to remember it")

        idle = 5
        XCTAssertNil(Proxy.awayRefusal("gh", caller: .claudeCode, alerts: alerts), "the user is back")
        XCTAssertTrue(alerts.away.isEmpty)
        alerts.unlockPromptFailed("gh", asked: clock - 60)
        XCTAssertNil(Proxy.awayRefusal("gh", caller: .claudeCode, alerts: alerts), "they were there and said no")
        XCTAssertEqual(sink.local.count, 1)

        idle = 1000
        alerts.unlockPromptFailed("gh", asked: clock - 60)
        XCTAssertEqual(sink.local.count, 2, "a new absence")
        alerts.granted("gh", stuckKey: "locked:gh:a")
        XCTAssertNil(Proxy.awayRefusal("gh", caller: .claudeCode, alerts: alerts), "someone approved a grant: the user is back")
        alerts.unlockPromptFailed("gh", asked: clock - 60)
        let write = try! XCTUnwrap(Proxy.awayRefusal("gh", caller: .claudeCode, alerts: alerts, needs: "write to a/b until the grant ends"))
        XCTAssertTrue(write.clientMessage.contains("Needs the user: write to a/b until the grant ends needs Touch ID and the user is away"),
                      "a first write to a repo is told the same, without another prompt")
    }

    /// Grants are per caller: one session's approval doesn't end another session's wait.
    func testAGrantEndsOnlyItsOwnCallersWait() {
        let sink = Sink()
        let alerts = center(away: { true }, sink: sink)
        let agent = CallerInfo(callerClass: .claudeCode, label: "zsh ← Claude Code", who: "Claude Code")
        alerts.begin("locked:gh:claude-code:1@1", kind: .locked, secretId: "gh", caller: agent, pid: getpid())
        alerts.begin("locked:gh:claude-code:2@2", kind: .locked, secretId: "gh", caller: agent, pid: getpid())
        alerts.granted("gh", stuckKey: "locked:gh:claude-code:1@1")
        XCTAssertEqual(alerts.tracker.all.map(\.key), ["locked:gh:claude-code:2@2"])
        clock += 600
        alerts.tick()
        XCTAssertEqual(sink.discord.count, 1, "the other session still waits, so the user hears about it")
    }

    func testStuckAlertNeedsTheSetting() {
        let sink = Sink()
        let alerts = center(away: { true }, ready: false, sink: sink)
        alerts.tracker.begin("a", kind: .locked, secretId: "gh", who: "w", repo: nil)
        clock += 600
        alerts.tick()
        XCTAssertEqual(sink.discord, [])
    }

    func testNotifyGoesToDiscordOnlyWhenAway() throws {
        let sink = Sink()
        var away = false
        let alerts = center(away: { away }, sink: sink)
        XCTAssertEqual(try alerts.notify("need gh", who: "Claude Code", repo: "x", caller: "c1"), .local("The user is at the Mac"))
        XCTAssertEqual(sink.local, ["Keyling on Mac: an agent in x (Claude Code) says: need gh"])
        away = true
        XCTAssertEqual(try alerts.notify("need gh https://x.com", who: "Claude Code", repo: "x", caller: "c1"), .discord)
        XCTAssertEqual(sink.discord, ["Keyling on Mac: an agent in x (Claude Code) says: need gh [link removed]"])
        sink.fail = true
        guard case .local = try alerts.notify("third", who: "w", repo: nil, caller: "c1") else { return XCTFail("falls back") }
        XCTAssertThrowsError(try alerts.notify("fourth", who: "w", repo: nil, caller: "c1")) { error in
            guard case .retryLater(let seconds) = ExitKind.of(error) else { return XCTFail("\(error)") }
            XCTAssertGreaterThan(seconds ?? 0, 3000)
        }
        XCTAssertThrowsError(try alerts.notify(" \n ", who: "w", repo: nil, caller: "c2")) { error in
            XCTAssertEqual(ExitKind.of(error), .usage)
        }
    }
}
