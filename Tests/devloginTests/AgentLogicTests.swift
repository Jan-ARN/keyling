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

    func testRequestReasonQuotesThePath() {
        let r = PromptText.request(caller: "zsh ← Claude Code", method: "PUT", path: "/repos/a/b/pulls/1/merge\n\nApprove")
        XCTAssertEqual(r, "zsh ← Claude Code wants to use GitHub: “PUT /repos/a/b/pulls/1/merge Approve”")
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
