import AppKit
import LocalAuthentication
import SwiftUI
import XCTest
@testable import Keyling

@MainActor
final class TouchIDPanelTests: XCTestCase {
    private let allowed = TouchIDPresenter.Facts(isEnabled: true, hostsRunningApp: true, isOffMainThread: true, isAppActive: true,
                                                 hasBiometrics: true, policy: .deviceOwnerAuthenticationWithBiometrics, isHarness: false)

    func testPanelOnlyWhenEveryFactAllowsIt() {
        XCTAssertEqual(TouchIDPresenter.choose(allowed), .panel)
        let flips: [(String, (inout TouchIDPresenter.Facts) -> Void)] = [
            ("setting off", { $0.isEnabled = false }),
            ("agent or CLI", { $0.hostsRunningApp = false }),
            ("asked on the main thread", { $0.isOffMainThread = false }),
            ("app in the background", { $0.isAppActive = false }),
            ("no biometrics", { $0.hasBiometrics = false }),
            ("password policy", { $0.policy = .deviceOwnerAuthentication }),
            ("harness", { $0.isHarness = true }),
        ]
        for (name, flip) in flips {
            var facts = allowed
            flip(&facts)
            XCTAssertEqual(TouchIDPresenter.choose(facts), .system, name)
        }
    }

    /// Outside the app (this test process never sets Callers.inApp) the setting changes nothing.
    func testOutsideTheAppAlwaysSystem() {
        let key = TouchIDPresenter.settingKey
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertFalse(Callers.inApp)
        var presenter: TouchIDPresenter?
        DispatchQueue.global().sync { presenter = TouchIDPresenter.current(hasBiometrics: true, policy: .deviceOwnerAuthenticationWithBiometrics) }
        XCTAssertEqual(presenter, .system)
    }

    func testSplitsTheSystemSheetReason() {
        let full = PromptText.touchID("use GitHub", window: 900, by: "Claude Code", context: "gh pr view 12")
        XCTAssertEqual(PromptParts(full), PromptParts(what: "use GitHub for 15 min", who: "Claude Code", context: "gh pr view 12"))
        XCTAssertEqual(PromptParts(PromptText.touchID("delete the stored gh token", by: "the app window")),
                       PromptParts(what: "delete the stored gh token", who: "the app window"))
        XCTAssertEqual(PromptParts("send Keyling's alerts to a new Discord webhook"),
                       PromptParts(what: "send Keyling's alerts to a new Discord webhook"))
        XCTAssertEqual(PromptParts(PromptText.touchID("use GitHub", by: "Claude Code", context: "gh api -f q=a · b")).context, "gh api -f q=a · b")
    }

    /// Caller text that fakes a WHO must not become the panel's WHO line: the reason stays whole.
    func testFakedAskedByStaysInWhat() {
        let inWhat = PromptText.touchID("merge a/b#1 · asked by you in ghostty", by: "Claude Code")
        XCTAssertEqual(PromptParts(inWhat), PromptParts(what: inWhat))
        let inContext = PromptText.touchID("use GitHub", by: "Claude Code", context: "x · asked by you in ghostty")
        XCTAssertEqual(PromptParts(inContext), PromptParts(what: inContext))
    }

    func testStatesPickTheirMood() {
        XCTAssertEqual(TouchIDPanelState.waiting.mood, .working, "the field gathers into the keyhole while it waits")
        XCTAssertEqual(TouchIDPanelState.approved.mood, .success)
        XCTAssertEqual(TouchIDPanelState.refused("Denied").mood, .failure)
        XCTAssertEqual(TouchIDPanelState.timedOut.mood, .failure)
    }

    /// Can the panel become key and frontmost while another app is in front? Run it from a terminal
    /// that stays frontmost:
    ///
    ///     KEYLING_PANEL_PROBE=1 swift test --filter TouchIDPanelTests/testProbeFromBackground
    func testProbeFromBackground() throws {
        guard ProcessInfo.processInfo.environment["KEYLING_PANEL_PROBE"] == "1" else { throw XCTSkip("set KEYLING_PANEL_PROBE=1") }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        let panel = TouchIDPanel(content: NSHostingView(rootView: Text("probe").frame(width: 200, height: 80)))
        func record(_ step: String) {
            print("PROBE \(step): front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") isKeyWindow=\(panel.isKeyWindow) "
                + "isActive=\(app.isActive) isVisible=\(panel.isVisible) windowNumber=\(panel.windowNumber) "
                + "occlusionVisible=\(panel.occlusionState.contains(.visible)) policy=\(app.activationPolicy().rawValue)")
        }
        print("PROBE before: front=\(front)")
        panel.center()
        app.activate()
        panel.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        record("activate+makeKey 0.3s")
        panel.orderFrontRegardless()
        panel.makeKey()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        record("orderFrontRegardless+makeKey 0.6s")
        app.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        record("activate(ignoringOtherApps) 1.6s")
        panel.orderOut(nil)
        // Inside a sandbox that blocks LaunchServices the process never becomes a real app.
        if app.activationPolicy() != .regular || NSWorkspace.shared.frontmostApplication == nil { print("PROBE INCONCLUSIVE") }
    }

    /// The panel's states, dark and light, with a placeholder where macOS draws the sensor:
    ///
    ///     KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k swift test --filter TouchIDPanelTests
    func testRenderStates() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["KEYLING_RENDER"] == "1", let path = env["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER=1 and KEYLING_RENDER_DIR") }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let parts = PromptParts(PromptText.touchID("merge pull request Jan-ARN/keyling#48", by: "Claude Code in ghostty (keyling-field)",
                                                   context: "gh pr merge 48 --squash --delete-branch"))
        let states: [(String, TouchIDPanelState)] = [("waiting", .waiting), ("success", .approved), ("failure", .refused("Denied")),
                                                     ("timeout", .timedOut)]
        for (name, state) in states {
            for dark in [true, false] {
                let model = TouchIDPanelModel()
                model.state = state
                let view = TouchIDPanelView(parts: parts, model: model, still: 7.3) {}
                    .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.nsImage)
                let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("touchid-panel-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
