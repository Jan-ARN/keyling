import AppKit
import SwiftUI
import XCTest
@testable import Keyling

/// How smoothly the delete panel moves on the real path: `DeleteGuardSession.run`, the modal loop the
/// hook runs, for 5 s. A probe in the same window counts the ticks the field's own clock gets (the same
/// MotionGate and the same 30 fps TimelineView) and the display link's callbacks, which stall when the
/// main thread is busy. Shows a panel for 5 s:
///
///     KEYLING_FPS=1 swift test --filter FieldPopupFrameRateTests
///     KEYLING_FPS=1 swift test -c release -Xswiftc -enable-testing --filter FieldPopupFrameRateTests
@MainActor
final class FieldPopupFrameRateTests: XCTestCase {
    final class Counter: ObservableObject {
        var ticks = 0
        var moving = 0
        var still = 0
        var displayFrames = 0
        var worstGap: CFTimeInterval = 0
        var last: CFTimeInterval = 0

        @objc func display(_ link: CADisplayLink) {
            let now = link.timestamp
            if last > 0 { worstGap = max(worstGap, now - last) }
            last = now
            displayFrames += 1
        }
    }

    private struct Probe: View {
        let counter: Counter

        var body: some View {
            MotionGate(isAmbient: false) { moving in
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { _ in
                    let _ = count(moving)
                    Color.clear
                }
            }
        }

        private func count(_ moving: Bool) {
            counter.ticks += 1
            if moving { counter.moving += 1 } else { counter.still += 1 }
        }
    }

    /// The same panel with the field told it is in front (as it is when the panel is key), under the
    /// same kind of modal loop: what the field costs while it moves.
    func testFrameRateWithTheFieldMoving() throws {
        guard ProcessInfo.processInfo.environment["KEYLING_FPS"] == "1" else { throw XCTSkip("set KEYLING_FPS=1") }
        var ask = DeleteGuard.ask(facts: [DeleteGuard.Facts(path: "/Users/me/workspace/keyling/.build", exists: true, isDirectory: true,
                                                            bytes: 846_000_000, files: 12_407)], extra: 0, home: "/Users/me")
        ask.asker = "Claude Code in ~/workspace/keyling"
        let model = DeleteGuardPanelModel()
        let counter = Counter()
        let root = DeleteGuardPanelView(ask: ask, model: model, sensor: nil) { _ in }
            .overlay(alignment: .topLeading) {
                // In a hosting view of its own, as the field is, so its ticks lay nothing else out.
                SeparateHosting(environment: EnvironmentValues().with(\.appearsActive, true), content: Probe(counter: counter))
                    .frame(width: 1, height: 1)
            }
            .environment(\.appearsActive, true).environment(\.assumesWindowVisible, true)
        let host = NSHostingView(rootView: root)
        let panel = FieldPopupPanel(content: host)
        host.sizingOptions = []
        panel.center()
        panel.orderFrontRegardless()
        model.presence = .shown
        let mood = ProcessInfo.processInfo.environment["KEYLING_FPS_MOOD"] == "working"
        if mood { model.mood = .working; model.phase = .authenticating; model.progress = 0.5 }
        let m = measure(panel: panel, counter: counter) { NSApp.stopModal() }
        _ = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        print(String(format: "FPS moving(%@) fieldClock=%.1f/s displayLink=%.1f/s worstGap=%.0f ms cpu=%.0f%%",
                     mood ? "working" : "locked", m().clock, m().display, m().gap * 1000, m().cpu))
    }

    private func measure(panel: NSPanel, counter: Counter, then end: @escaping () -> Void)
        -> () -> (clock: Double, display: Double, gap: Double, cpu: Double) {
        let seconds = 5.0
        let link = panel.contentView?.displayLink(target: counter, selector: #selector(Counter.display(_:)))
        link?.add(to: .main, forMode: .common)
        let usage = { () -> Double in
            var r = rusage()
            getrusage(RUSAGE_SELF, &r)
            return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
        }
        var cpuStart = 0.0
        var result = (clock: 0.0, display: 0.0, gap: 0.0, cpu: 0.0)
        let settle = Timer(timeInterval: 1, repeats: false) { _ in
            counter.ticks = 0; counter.displayFrames = 0; counter.worstGap = 0; counter.last = 0
            cpuStart = usage()
        }
        let stop = Timer(timeInterval: 1 + seconds, repeats: false) { _ in
            result = (Double(counter.ticks) / seconds, Double(counter.displayFrames) / seconds, counter.worstGap,
                      (usage() - cpuStart) / seconds * 100)
            link?.invalidate()
            end()
        }
        for t in [settle, stop] { RunLoop.main.add(t, forMode: .modalPanel) }
        return { result }
    }

    func testFrameRateOnTheRealModalPath() throws {
        guard ProcessInfo.processInfo.environment["KEYLING_FPS"] == "1" else { throw XCTSkip("set KEYLING_FPS=1") }
        let seconds = 5.0
        var ask = DeleteGuard.ask(facts: [DeleteGuard.Facts(path: "/Users/me/workspace/keyling/.build", exists: true, isDirectory: true,
                                                            bytes: 846_000_000, files: 12_407)], extra: 0, home: "/Users/me")
        ask.asker = "Claude Code in ~/workspace/keyling"
        let session = DeleteGuard.popup(ask)
        let counter = Counter()
        let probe = NSHostingView(rootView: Probe(counter: counter))
        probe.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        session.panel.contentView?.addSubview(probe)
        let link = session.panel.contentView?.displayLink(target: counter, selector: #selector(Counter.display(_:)))
        link?.add(to: .main, forMode: .common)
        var key = false, active = false
        let usage = { () -> Double in
            var r = rusage()
            getrusage(RUSAGE_SELF, &r)
            return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
        }
        var cpuStart = 0.0
        let settle = Timer(timeInterval: 1, repeats: false) { _ in
            MainActor.assumeIsolated {
                key = session.panel.isKeyWindow
                active = NSApp.isActive
                counter.ticks = 0; counter.moving = 0; counter.still = 0; counter.displayFrames = 0; counter.worstGap = 0; counter.last = 0
                cpuStart = usage()
            }
        }
        let end = Timer(timeInterval: 1 + seconds, repeats: false) { _ in MainActor.assumeIsolated { session.press(.refuse) } }
        RunLoop.main.add(settle, forMode: .modalPanel)
        RunLoop.main.add(end, forMode: .modalPanel)
        var measured: (ticks: Int, moving: Int, still: Int, display: Int, gap: CFTimeInterval, cpu: Double)?
        let snapshot = Timer(timeInterval: 1 + seconds - 0.01, repeats: false) { _ in
            MainActor.assumeIsolated {
                measured = (counter.ticks, counter.moving, counter.still, counter.displayFrames, counter.worstGap, usage() - cpuStart)
            }
        }
        RunLoop.main.add(snapshot, forMode: .modalPanel)
        _ = session.run()
        link?.invalidate()
        let m = try XCTUnwrap(measured)
        print(String(format: "FPS panelKey=%@ appActive=%@ fieldClock=%.1f/s (moving %d, paused %d) displayLink=%.1f/s worstGap=%.0f ms cpu=%.0f%%",
                     key.description, active.description, Double(m.ticks) / seconds, m.moving, m.still,
                     Double(m.display) / seconds, m.gap * 1000, m.cpu / seconds * 100))
    }
}

private extension EnvironmentValues {
    func with<V>(_ key: WritableKeyPath<EnvironmentValues, V>, _ value: V) -> EnvironmentValues {
        var copy = self
        copy[keyPath: key] = value
        copy.assumesWindowVisible = true
        return copy
    }
}

/// Which part keeps the panel's view graph busy: each piece alone in a panel, its CPU over 3 s.
@MainActor
final class FieldPopupCPUBisectTests: XCTestCase {
    func testEachPartAlone() throws {
        guard ProcessInfo.processInfo.environment["KEYLING_FPS"] == "1" else { throw XCTSkip("set KEYLING_FPS=1") }
        func popup(_ content: some View, print: KeyholePrint = .hidden) -> AnyView {
            AnyView(FieldPopup(width: 420, bandHeight: 146, lens: CGPoint(x: 210, y: 82), s: 64, mood: .locked, presence: .shown, print: print) { content })
        }
        let start = Date()
        let parts: [(String, AnyView)] = [
            ("popup, separate hosting text", popup(SeparateHosting(environment: EnvironmentValues(), content: Text("x")).frame(height: 18))),
            ("field moving", AnyView(LivingField(mood: .locked, lens: UnitPoint(x: 0.5, y: 0.2), lensHeight: 80).frame(width: 420, height: 450)
                .environment(\.appearsActive, true).environment(\.assumesWindowVisible, true))),
            ("animation timeline alone", AnyView(TimelineView(.animation(minimumInterval: 1 / 30)) { c in Text(c.date.description) }.frame(width: 420, height: 300))),
            ("timer alone", AnyView(TimerText().frame(width: 420, height: 300))),
            ("periodic alone", AnyView(TimelineView(.periodic(from: start, by: 0.25)) { c in Text(c.date.description) }.frame(width: 420, height: 300))),
            ("periodic beside field", AnyView(ZStack { LivingField(mood: .locked, lens: UnitPoint(x: 0.5, y: 0.2), lensHeight: 80); TimelineView(.periodic(from: start, by: 0.25)) { c in Text(c.date.description) } }.frame(width: 420, height: 300))),
            ("periodic beside field in its own host", AnyView(ZStack { LivingField(mood: .locked, lens: UnitPoint(x: 0.5, y: 0.2), lensHeight: 80); SeparateHosting(environment: EnvironmentValues(), content: TimelineView(.periodic(from: start, by: 0.25)) { c in Text(c.date.description) }).frame(height: 20) }.frame(width: 420, height: 300))),
            ("popup, periodic fixed start", popup(TimelineView(.periodic(from: start, by: 0.25)) { c in Text(c.date.description) })),
            ("popup, flow chips", popup(FlowLayout(spacing: 5, lineSpacing: 5) { Text("a"); Text("b") })),
            ("popup, css text", popup(Text("Claude wants to delete").cssLineHeight(17, weight: .semibold, 1.3).fixedSize(horizontal: false, vertical: true))),
            ("popup, no print", AnyView(FieldPopup(width: 420, bandHeight: 146, lens: CGPoint(x: 210, y: 82), s: 64, mood: .locked,
                                                   presence: .shown, print: .hidden) { Text("x") })),
            ("popup, asked by", popup(AskedBy(icon: .terminal, who: "Claude Code"))),
            ("popup, button", popup(FieldPopupButton(title: "Don't Delete", key: "⏎", kind: .primary) {})),
            ("popup, eyebrow", popup(FieldPopupEyebrow(text: "x"))),
            ("whole panel", AnyView(DeleteGuardPanelView(ask: DeleteGuard.protectedAsk("/Users/me/.claude/settings.json", home: "/Users/me"),
                                                         model: { let m = DeleteGuardPanelModel(); m.presence = .shown; return m }(), sensor: nil) { _ in })),
        ]
        let only = ProcessInfo.processInfo.environment["KEYLING_FPS_CASE"]
        for (name, view) in parts where only == nil || name == only {
            let host = NSHostingView(rootView: view.padding(120))
            let panel = FieldPopupPanel(content: host)
            host.sizingOptions = []
            panel.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            var r = rusage(); getrusage(RUSAGE_SELF, &r)
            let a = Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
            if ProcessInfo.processInfo.environment["KEYLING_FPS_MODAL"] == "1" {
                let stop = Timer(timeInterval: 3, repeats: false) { _ in NSApp.stopModal() }
                RunLoop.main.add(stop, forMode: .modalPanel)
                NSApp.runModal(for: panel)
            } else {
                RunLoop.main.run(until: Date().addingTimeInterval(3))
            }
            getrusage(RUSAGE_SELF, &r)
            let b = Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
            print(String(format: "CPU %@: %.0f%%", name, (b - a) / 3 * 100))
            panel.orderOut(nil)
        }
    }
}

private struct TimerText: View {
    @State private var now = Date()
    var body: some View {
        Text(now.description).onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { now = $0 }
    }
}
