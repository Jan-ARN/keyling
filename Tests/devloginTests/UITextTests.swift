@testable import devlogin
import XCTest

final class UITextTests: XCTestCase {
    func testSidebarSummaryReadsNaturally() {
        XCTAssertEqual(StatusStrip.summary(logins: 1, forAgents: 1, secrets: 1), "1 secret · 1 login, agents may fill it")
        XCTAssertEqual(StatusStrip.summary(logins: 3, forAgents: 1, secrets: 2), "2 secrets · 3 logins, agents may fill 1")
        XCTAssertEqual(StatusStrip.summary(logins: 2, forAgents: 2, secrets: 0), "No secrets · 2 logins, agents may fill all")
        XCTAssertEqual(StatusStrip.summary(logins: 2, forAgents: 0, secrets: 1), "1 secret · 2 logins, none for agents")
        XCTAssertEqual(StatusStrip.summary(logins: 0, forAgents: 0, secrets: 3), "3 secrets · no logins")
    }

    func testWindowText() {
        XCTAssertEqual(WindowText.short(0), "every time")
        XCTAssertEqual(WindowText.short(15), "15 min")
        XCTAssertEqual(WindowText.short(240), "4 h")
        XCTAssertEqual(WindowText.short(90), "1 h 30 min")
        // The presets stay inside what SecretOps.setWindow accepts and the 8 h hard cap.
        XCTAssertTrue(WindowPresetPicker.presets.allSatisfy { (1...WindowPresetPicker.maxMinutes).contains($0) })
        XCTAssertEqual(TimeInterval(WindowPresetPicker.maxMinutes * 60), WindowStore.hardCap)
    }

    func testEnvironmentOnlyForMyApiAndUnsetIsProd() {
        var policy = SecretPolicy(id: "x", requestedPath: "/bin/x", binary: "/bin/x", binarySHA256: "", envVar: "X", windowSeconds: 900)
        var info = SecretOps.Info(id: "x", policy: policy, expires: nil, renewURL: nil, unlocked: false)
        XCTAssertNil(info.environment)
        policy.profile = "myapi"
        info.policy = policy
        XCTAssertEqual(info.environment, .prod)
        policy.environment = "dev"
        info.policy = policy
        XCTAssertEqual(info.environment, .dev)
        policy.profile = "web-app"
        policy.environment = nil
        info.policy = policy
        XCTAssertEqual(info.environment, .prod)
    }
}
