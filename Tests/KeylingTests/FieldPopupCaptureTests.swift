import AppKit
import SwiftUI
import XCTest
@testable import Keyling

/// Plays each scene of the approved mockup (4c, popups in the living field) on a real on-screen
/// panel and captures the window with `screencapture -l` at the mockup's key times, so the Metal
/// field is in the picture (ImageRenderer and cacheDisplay leave it out). A visible panel appears for
/// a few seconds per scene; it needs Screen Recording for the terminal:
///
///     KEYLING_CAPTURE_DIR=/tmp/k swift test --filter FieldPopupCaptureTests
///
/// The Touch ID steps are scripted on the model: a test can't put a finger on the sensor.
@MainActor
final class FieldPopupCaptureTests: XCTestCase {
    private static let chained = "rm -rf ilert-reports-backend && git clone -q --template= git@github.com:iLert/ilert-reports-backend.git && cd ilert-reports-backend && git log --oneline -1 && head -3 go.mod && /bin/ls"

    private func item(_ heading: String, _ path: String, _ facts: [String], risks: [String] = [], warning: String? = nil) -> DeleteGuard.Item {
        DeleteGuard.Item(heading: heading, path: path, warning: warning, facts: facts, risks: risks)
    }

    private func ask(_ title: String, _ who: String, _ items: [DeleteGuard.Item], more: String? = nil, chained: String? = nil) -> DeleteGuard.Ask {
        var closing = [DeleteGuard.footer]
        if let chained { closing.insert("The command also runs other steps:\n" + chained, at: 0) }
        var ask = DeleteGuard.Ask(title: title, body: "", items: items, more: more, closing: closing)
        ask.asker = who
        return ask
    }

    private var asks: [String: DeleteGuard.Ask] {
        [
            "normal": ask("Claude wants to delete the folder “.build” in ~/workspace/keyling", "Claude Code in ~/workspace/keyling",
                          [item("The folder “.build”", "~/workspace/keyling/.build", ["846 MB", "12,407 files"])]),
            "risky": ask("Claude wants to delete the folder “keyling-field” in ~/workspace", "Claude Code in ~/workspace",
                         [item("The folder “keyling-field”", "~/workspace/keyling-field", ["212 MB", "3,418 files", "1 project"],
                               risks: ["1 with unsaved changes", "1 with commits that were never pushed"])]),
            "many": ask("Claude wants to delete 9 things", "Claude Code in ~/workspace/keyling-web", [
                item("The folder “scratch”", "~/scratch", ["1.2 GB", "8,214 files"], warning: "This is a whole folder at the top of your home folder."),
                item("The folder “.build”", "~/workspace/keyling/.build", ["846 MB", "12,407 files"]),
                item("The folder “node_modules”", "~/workspace/keyling-web/node_modules", ["312 MB", "41,880 files"]),
                item("The file “Keyling.dmg”", "~/workspace/keyling/dist/Keyling.dmg", ["18.2 MB"]),
                item("The folder “dist”", "~/workspace/keyling-web/dist", ["4.1 MB", "37 files"]),
                item("The folder “coverage”", "~/workspace/keyling-web/coverage", ["2.3 MB", "112 files"]),
            ], more: "And 3 more, 2.1 MB together."),
            "chained": ask("Claude wants to delete the folder “ilert-reports-backend” in ~/workspace", "Claude Code in ~/workspace",
                           [item("The folder “ilert-reports-backend”", "~/workspace/ilert-reports-backend",
                                 ["18.6 MB", "1,032 files", "1 project, all saved on GitHub"])], chained: Self.chained),
        ]
    }

    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["KEYLING_CAPTURE_DIR"] else { throw XCTSkip("set KEYLING_CAPTURE_DIR") }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["KEYLING_CAPTURE_NO_SMOOTHING"] == "1" {
            UserDefaults.standard.setVolatileDomain(["AppleFontSmoothing": 0], forName: UserDefaults.argumentDomain)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        return url
    }

    /// Shows `content` in a field panel, runs `steps` at their times and captures at `shots` (seconds).
    private func play(_ name: String, content: NSView, steps: [(TimeInterval, () -> Void)], shots: [TimeInterval], dir: URL,
                      show: @escaping () -> Void) {
        let panel = FieldPopupPanel(content: content)
        // Only here: the panel is kept out of screen captures in use.
        panel.sharingType = .readOnly
        panel.level = .floating
        panel.center()
        panel.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let start = Date()
        show()
        var pending = steps.sorted { $0.0 < $1.0 }
        var shotsLeft = shots.sorted()
        while !pending.isEmpty || !shotsLeft.isEmpty {
            let now = Date().timeIntervalSince(start)
            while let step = pending.first, step.0 <= now { pending.removeFirst(); step.1() }
            while let shot = shotsLeft.first, shot <= now {
                shotsLeft.removeFirst()
                let out = dir.appendingPathComponent("a-\(name)-\(Int(shot * 1000)).png")
                if let image = Self.captureWindow(CGWindowID(panel.windowNumber)) {
                    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: out)
                } else {
                    print("CAPTURE FAILED \(name) at \(shot)")
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        let card = content.fittingSize
        print("CAPTURE \(name) window=\(Int(panel.frame.width))x\(Int(panel.frame.height)) card=\(Int(card.width - 2 * FieldPopupStyle.margin))x\(Int(card.height - 2 * FieldPopupStyle.margin))")
        panel.orderOut(nil)
    }

    /// CGWindowListCreateImage is obsolete in the SDK but still answers for a process's own windows,
    /// which needs no Screen Recording permission; screencapture would.
    private static func captureWindow(_ id: CGWindowID) -> CGImage? {
        typealias Create = @convention(c) (CGRect, UInt32, CGWindowID, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: Create.self)
        // kCGWindowListOptionIncludingWindow, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution
        return create(.null, 1 << 3, id, (1 << 0) | (1 << 3))?.takeRetainedValue()
    }

    private func deleteScene(_ name: String, ask: DeleteGuard.Ask, dir: URL, speed: Double = 1,
                             steps: (DeleteGuardPanelModel) -> [(TimeInterval, () -> Void)], shots: [TimeInterval]) {
        let model = DeleteGuardPanelModel()
        model.countdownSpeed = speed
        let host = NSHostingView(rootView: DeleteGuardPanelView(ask: ask, model: model, sensor: nil) { _ in }.asIfKey())
        host.sizingOptions = []
        play(name, content: host, steps: steps(model), shots: shots, dir: dir) {
            model.countdownStart = Date()
            model.presence = .shown
        }
    }

    func testCaptureScenes() throws {
        let dir = try folder()
        let asks = asks
        let only = ProcessInfo.processInfo.environment["KEYLING_CAPTURE_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        func wants(_ scene: String) -> Bool { only?.contains(scene) ?? true }

        if wants("normal") { deleteScene("normal", ask: asks["normal"]!, dir: dir, steps: { _ in [] }, shots: [0.1, 0.3, 0.6, 1.5]) }
        if wants("risky") { deleteScene("risky", ask: asks["risky"]!, dir: dir, steps: { _ in [] }, shots: [0.3, 0.7, 1.5, 4.0]) }
        if wants("many") { deleteScene("many", ask: asks["many"]!, dir: dir, steps: { _ in [] }, shots: [1.5]) }
        if wants("chained") { deleteScene("chained", ask: asks["chained"]!, dir: dir, steps: { _ in [] }, shots: [1.5]) }
        if wants("approve") {
            deleteScene("approve", ask: asks["normal"]!, dir: dir, steps: { m in
                var steps: [(TimeInterval, () -> Void)] = [
                    (1.8, { m.pressed = .approve; m.phase = .authenticating; m.progress = 0; m.mood = .working }),
                    (2.02, { m.pressed = nil }),
                    (4.2, { m.phase = .approved; m.mood = .success }),
                    (5.1, { m.presence = .closingApproved }),
                ]
                for i in 1...6 { steps.append((1.8 + 0.3 * Double(i), { m.progress = Double(i) / 8 })) }
                return steps
            }, shots: [1.5, 2.1, 3.3, 4.3, 4.5, 5.3])
        }
        if wants("refuse") {
            deleteScene("refuse", ask: asks["risky"]!, dir: dir, steps: { m in [
                (2.6, { m.pressed = .refuse; m.mood = .locked; m.presence = .closingCalm }),
                (2.82, { m.pressed = nil }),
            ] }, shots: [2.7, 3.2, 3.7])
        }
        if wants("timeout") {
            deleteScene("timeout", ask: asks["normal"]!, dir: dir, speed: 10, steps: { m in [
                (11.0, { m.mood = .locked; m.presence = .closingCalm }),
            ] }, shots: [6.0, 11.5, 12.0])
        }
        for ok in [true, false] where wants(ok ? "tid" : "tidfail") {
            let model = TouchIDPanelModel()
            let parts = PromptParts(what: "merge pull request a/b#42", who: "Claude Code session in ~/workspace/keyling",
                                    context: "gh pr merge 42 --squash --delete-branch")
            let host = NSHostingView(rootView: TouchIDPanelView(parts: parts, model: model, sensor: nil) {}.asIfKey())
            host.sizingOptions = []
            var steps: [(TimeInterval, () -> Void)] = [(0.3, { model.showsPrint = true })]
            for i in 1...8 { steps.append((0.3 * Double(i), { model.progress = Double(i) / 10 })) }
            if ok {
                steps += [(3.2, { model.state = .approved }), (3.8, { model.presence = .closingApproved })]
            } else {
                steps += [(3.2, { model.state = .refused("Touch ID was not confirmed (Application retry limit exceeded.)") }),
                          (4.4, { model.presence = .closingCalm })]
            }
            play(ok ? "tid" : "tidfail", content: host, steps: steps, shots: ok ? [1.5, 3.4, 3.9] : [1.5, 3.4, 4.2, 5.0], dir: dir) {
                model.presence = .shown
            }
        }
    }
}

private extension View {
    /// In use the panel is key in an active app, and only then does the field move (MotionGate). A
    /// test process can't make its panel key, so the capture says so instead.
    func asIfKey() -> some View { environment(\.appearsActive, true).environment(\.assumesWindowVisible, true) }
}
