import AppKit
import SwiftUI
import XCTest
@testable import Keyling

/// The screens the living field sits on, dark and light, on the page fixtures:
///
///     KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k KEYLING_DEBUG_FAKE_TOKEN=1 KEYLING_DEBUG_SUPPORT_DIR=/tmp/k/support \
///     swift test --filter LivingFieldScreensRenderTests
@MainActor
final class LivingFieldScreensRenderTests: XCTestCase {
    func testScreens() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["KEYLING_RENDER"] == "1", let path = env["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER=1 and KEYLING_RENDER_DIR") }
        guard DebugSeams.harness, let support = DebugSeams.supportDir else { throw XCTSkip("set KEYLING_DEBUG_FAKE_TOKEN and KEYLING_DEBUG_SUPPORT_DIR") }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try RenderPagesTests.writeLogs(to: URL(fileURLWithPath: support))
        _ = NSApplication.shared
        let store = Store(preview: RenderPagesTests.accounts, secrets: RenderPagesTests.secrets)
        let size = CGSize(width: 1100, height: 760)
        var quiet = RenderPagesTests.snapshot
        quiet.events = quiet.events.map { var e = $0; e.seen = true; return e }
        let merge = GitHubIntent.merge(repo: "jan-arn/keyling", number: 46, method: "squash", headSha: "abc")
        let open = GitHubIntent.openPullRequest(repo: "jan-arn/keyling", head: "ui/living-field", base: "main", title: "Living field",
                                                body: "", draft: false)
        let done = QueueEntry.Outcome(kind: .done, text: "Merged", at: MenuBarSamples.now)
        let queue = VStack {
            QueueCard(entries: [MenuBarSamples.entry(1, open), MenuBarSamples.entry(2, merge)])
            QueueCard(entries: [MenuBarSamples.entry(1, open, outcome: done), MenuBarSamples.entry(2, merge, outcome: done)])
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.background)

        let screens: [(String, () -> AnyView, Watcher.Snapshot, CGSize)] = [
            ("home-alert", { AnyView(ContentView(selection: nil)) }, RenderPagesTests.snapshot, size),
            ("home-quiet", { AnyView(ContentView(selection: nil)) }, quiet, size),
            ("secret-unlocked", { AnyView(ContentView(selection: "secret:gh")) }, quiet, size),
            ("secret-locked", { AnyView(ContentView(selection: "secret:shopapi")) }, quiet, size),
            ("login", { AnyView(ContentView(selection: "dev-owner")) }, quiet, size),
            ("watch-alert", { RenderPagesTests.shell(list: false) { WatchView(toast: { _ in }, page: .log) } }, RenderPagesTests.snapshot, size),
            ("watch-quiet", { RenderPagesTests.shell(list: false) { WatchView(toast: { _ in }, page: .log) } }, quiet, size),
            ("queue", { AnyView(queue) }, quiet, CGSize(width: 760, height: 620)),
        ]
        let only = env["KEYLING_RENDER_ONLY"]
        for (name, view, snapshot, size) in screens where only == nil || name == only {
            WatchCenter.shared.preview(snapshot)
            for dark in [true, false] {
                try WindowRenderer.render(view(), store: store, size: size, dark: dark,
                                          to: dir.appendingPathComponent("screen-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
