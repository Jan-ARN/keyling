import AppKit
import SwiftUI
import XCTest
@testable import Keyling

/// What the window costs while nobody touches it: CPU time over a few seconds with a page shown in
/// a real window, right after it opens, once its motion has settled, and with the window closed.
/// Skipped unless KEYLING_PERF=1, because it shows windows on screen and takes about a minute:
///
///     KEYLING_PERF=1 KEYLING_DEBUG_FAKE_TOKEN=1 KEYLING_DEBUG_SUPPORT_DIR=/tmp/k/support \
///     swift test --filter IdleCPUTests
@MainActor
final class IdleCPUTests: XCTestCase {
    private static func cpu() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6 + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }

    /// The share of one core the process used while the run loop ran for `seconds`.
    private static func share(over seconds: Double) -> Double {
        let start = cpu()
        spin(seconds)
        return (cpu() - start) / seconds * 100
    }

    /// Runs NSApplication's own loop for `seconds`, as the app does. RunLoop.main.run(until:) and a
    /// nextEvent loop both spin a full core as soon as any view animates, so every moving page read
    /// about 100%. The stop repeats until the loop has seen it: one stop can land between events and be lost.
    static func spin(_ seconds: Double) {
        let stopper = Timer(fire: Date().addingTimeInterval(seconds), interval: 0.05, repeats: true) { _ in
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: false)
        }
        RunLoop.main.add(stopper, forMode: .common)
        NSApp.run()
        stopper.invalidate()
    }

    func testIdleCPU() throws {
        guard ProcessInfo.processInfo.environment["KEYLING_PERF"] == "1" else { throw XCTSkip("set KEYLING_PERF=1") }
        _ = NSApplication.shared
        if let support = ProcessInfo.processInfo.environment["KEYLING_DEBUG_SUPPORT_DIR"] {
            try FileManager.default.createDirectory(atPath: support, withIntermediateDirectories: true)
            try RenderPagesTests.writeLogs(to: URL(fileURLWithPath: support))
        }
        let store = Store(preview: RenderPagesTests.accounts, secrets: RenderPagesTests.secrets)
        WatchCenter.shared.preview(RenderPagesTests.snapshot)
        var building = UpdateProgress()
        building.stage = .building
        building.fraction = 0.52
        let update = UpdateCenter(preview: nil, installed: BuildStamp(version: "v1.2.0", baseVersion: "v1.2.0", commit: String(repeating: "a", count: 40)),
                                  activity: .running(building))
        // KEYLING_PERF_PAGES=home,watch measures only those pages.
        let only = ProcessInfo.processInfo.environment["KEYLING_PERF_PAGES"].map { $0.split(separator: ",").map(String.init) }
        // The main window's pages size as its WindowGroup does (see WindowRenderer); the update window keeps the default.
        let pages: [(String, AnyView, CGSize, NSHostingSizingOptions)] = [
            ("home", AnyView(ContentView(selection: nil)), CGSize(width: 1100, height: 760), [.minSize]),
            ("secret-unlocked", AnyView(ContentView(selection: "secret:gh")), CGSize(width: 1100, height: 760), [.minSize]),
            ("watch", AnyView(WatchView(toast: { _ in }, page: .log)), CGSize(width: 900, height: 760), [.minSize]),
            ("update-building", AnyView(UpdateView(center: update)), CGSize(width: UpdateView.width, height: 420), .standardBounds),
            ("field-working", AnyView(LivingField(mood: .working, lens: UnitPoint(x: 0.87, y: 0.15), lensHeight: 64, progress: 0.52, veiled: true)
                .background(Theme.background)), CGSize(width: UpdateView.width, height: 420), .standardBounds),
        ].filter { page in only.map { $0.contains(page.0) } ?? true }
        print(String(format: "idle cpu, empty run loop: %.1f%%", Self.share(over: 3)))
        for (name, view, size, sizing) in pages {
            // A locked screen or a test runner's windows count as covered, so the test says when the window is shown.
            func root(shown: Bool) -> some View {
                view
                    .environmentObject(store)
                    .environment(\.appearsActive, true)
                    .environment(\.assumesWindowVisible, shown)
                    .tint(Theme.accent)
                    .preferredColorScheme(.dark)
            }
            let host = NSHostingView(rootView: root(shown: true))
            host.sizingOptions = sizing
            let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: 40, y: 40), size: size),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            // A real build streams swift's output: a log line and a bit more progress about ten times a second.
            let output = Timer(timeInterval: 0.1, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard case .running(var p) = update.activity else { return }
                    p.log.append("[\(p.log.count)/2000] Compiling Keyling File\(p.log.count).swift")
                    p.fraction = min(0.84, p.fraction + 0.0005)
                    update.activity = .running(p)
                }
            }
            if name == "update-building" { RunLoop.main.add(output, forMode: .common) }
            Self.spin(1)
            let opening = Self.share(over: 4)
            // Ambient motion settles 8 s after it starts.
            Self.spin(5)
            let settled = Self.share(over: 4)
            output.invalidate()
            host.rootView = root(shown: false)
            window.orderOut(nil)
            Self.spin(1)
            let closed = Self.share(over: 4)
            window.close()
            print(String(format: "idle cpu, %@: %.1f%% opening, %.1f%% settled, %.1f%% closed", name, opening, settled, closed))
        }
    }
}
