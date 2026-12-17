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
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        return (cpu() - start) / seconds * 100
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
        let pages: [(String, AnyView, CGSize)] = [
            ("home", AnyView(ContentView(selection: nil)), CGSize(width: 1100, height: 760)),
            ("secret-unlocked", AnyView(ContentView(selection: "secret:gh")), CGSize(width: 1100, height: 760)),
            ("watch", AnyView(WatchView(toast: { _ in }, page: .log)), CGSize(width: 900, height: 760)),
            ("update-building", AnyView(UpdateView(center: update)), CGSize(width: UpdateView.width, height: 420)),
        ]
        print(String(format: "idle cpu, empty run loop: %.1f%%", Self.share(over: 3)))
        for (name, view, size) in pages {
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
            let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: 40, y: 40), size: size),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            let opening = Self.share(over: 4)
            // Ambient motion settles 8 s after it starts.
            RunLoop.main.run(until: Date().addingTimeInterval(5))
            let settled = Self.share(over: 4)
            host.rootView = root(shown: false)
            window.orderOut(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            let closed = Self.share(over: 4)
            window.close()
            print(String(format: "idle cpu, %@: %.1f%% opening, %.1f%% settled, %.1f%% closed", name, opening, settled, closed))
        }
    }
}
