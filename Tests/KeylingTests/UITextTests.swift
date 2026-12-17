@testable import Keyling
import XCTest

final class UITextTests: XCTestCase {
    func testHomeLoginTileReadsNaturally() {
        func login(_ id: String, prod: Bool = false, agents: Bool = false) -> Account {
            var meta = AccountMeta()
            if prod { meta.environment = .prod }
            meta.agentAllowed = agents
            return Account(id: id, name: id, meta: meta)
        }
        XCTAssertEqual(HomeView.loginText([login("a", agents: true)]), "1 Dev · agents may fill it")
        XCTAssertEqual(HomeView.loginText([login("a", agents: true), login("b"), login("c", prod: true)]), "2 Dev, 1 Prod · agents may fill 1")
        XCTAssertEqual(HomeView.loginText([login("a", prod: true, agents: true), login("b", agents: true)]), "1 Dev, 1 Prod · agents may fill all")
        XCTAssertEqual(HomeView.loginText([login("a", prod: true), login("b", prod: true)]), "2 Prod · none for agents")
        XCTAssertEqual(HomeView.loginText([]), "Test accounts agents fill without seeing the password")
    }

    func testHomeWatchHeadlineMatchesTheDots() {
        func event(_ severity: WatchSeverity, seen: Bool) -> WatchEvent {
            WatchEvent(date: Date(), detector: .autostart, severity: severity, title: "t", detail: "", seen: seen)
        }
        let seenAlerts = [event(.alert, seen: true), event(.alert, seen: true), event(.info, seen: false)]
        XCTAssertEqual(HomeWatchCard.headline(seenAlerts).title, "All quiet")
        XCTAssertFalse(seenAlerts.contains(where: \.isNew))
        let fresh = seenAlerts + [event(.alert, seen: false), event(.alert, seen: false)]
        XCTAssertEqual(HomeWatchCard.headline(fresh).title, "2 to look at")
        XCTAssertTrue(HomeWatchCard.headline(fresh).alerting)
        XCTAssertEqual(fresh.filter(\.isNew).count, 2)
        XCTAssertEqual(HomeWatchCard.headline([]).line, "Keyling warns, it doesn't block.")
    }

    func testWindowText() {
        XCTAssertEqual(WindowText.short(0), "every time")
        XCTAssertEqual(WindowText.short(15), "15 min")
        XCTAssertEqual(WindowText.short(240), "4 h")
        XCTAssertEqual(WindowText.short(90), "1 h 30 min")
        // The presets stay inside what SecretOps.setWindow accepts and the 8 h hard cap.
        XCTAssertTrue(WindowPresetPicker.presets.allSatisfy { (1...WindowPresetPicker.maxMinutes).contains($0) })
        XCTAssertEqual(TimeInterval(WindowPresetPicker.maxMinutes * 60), GrantStore.hardCap)
    }

    func testAnOpenSecretWithoutKnownGrantsNamesNoCount() {
        let policy = SecretPolicy(id: "x", requestedPath: "/bin/x", binary: "/bin/x", binarySHA256: "", envVar: "X", windowSeconds: 900)
        var info = SecretOps.Info(id: "x", policy: policy, expires: nil, renewURL: nil, unlocked: true)
        XCTAssertNil(HomeView.callers(info))
        let grant = GrantInfo(id: "x", grantee: "g", label: "you in ghostty", since: Date(), until: Date())
        info.grants = [grant]
        XCTAssertEqual(HomeView.callers(info), "you in ghostty")
        info.grants = [grant, grant]
        XCTAssertEqual(HomeView.callers(info), "2 callers")
    }

    func testNoBuiltInProfileHasEnvironments() {
        var policy = SecretPolicy(id: "x", requestedPath: "/bin/x", binary: "/bin/x", binarySHA256: "", envVar: "X", windowSeconds: 900)
        var info = SecretOps.Info(id: "x", policy: policy, expires: nil, renewURL: nil, unlocked: false)
        XCTAssertNil(info.environment)
        for profile in ["github", "posthog", "discord"] {
            policy.profile = profile
            policy.environment = "dev"
            info.policy = policy
            XCTAssertNil(info.environment, profile)
        }
    }
}
