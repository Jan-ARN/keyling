import AppKit
import SwiftUI
import XCTest
@testable import devlogin

/// Draws the window's shell (rail, list column, vault strip, Home) at the minimum and a usual size,
/// dark and light, with 0, 1 and 3 secrets unlocked and with a Watch alert. Fixture data only:
///
///     KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k DEVLOGIN_DEBUG_FAKE_TOKEN=x DEVLOGIN_DEBUG_SUPPORT_DIR=/tmp/k/support \
///       swift test --filter ShellRenderTests
@MainActor
final class ShellRenderTests: XCTestCase {
    static let sizes: [(String, CGSize)] = [("min", CGSize(width: 860, height: 580)), ("1200", CGSize(width: 1200, height: 800))]

    private func folder() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        guard env["KEYLING_RENDER"] == "1", let path = env["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER=1 and KEYLING_RENDER_DIR") }
        guard DebugSeams.harness, DebugSeams.supportDir != nil else {
            throw XCTSkip("set DEVLOGIN_DEBUG_FAKE_TOKEN and DEVLOGIN_DEBUG_SUPPORT_DIR too, so no real log is drawn")
        }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        _ = NSApplication.shared
        return url
    }

    override func tearDown() {
        WatchCenter.shared.preview(Watcher.Snapshot())
        HomeModels.override = nil
        super.tearDown()
    }

    static var homeModels: HomeModels {
        HomeModels(ios: ToolsRenderTests.ios("uploaded"), android: ToolsRenderTests.android("idle"), bump: ToolsRenderTests.bump("normal"),
                   disk: DiskSpaceRenderTests.sample)
    }

    /// The fixture secrets with exactly these ids unlocked.
    private static func secrets(open ids: [String]) -> [SecretOps.Info] {
        let now = Date()
        return RenderPagesTests.secrets.enumerated().map { index, secret in
            var s = secret
            s.unlocked = ids.contains(s.id)
            s.unlockedUntil = s.unlocked ? now.addingTimeInterval(Double(13 * 60 + 20 + index * 1500)) : nil
            return s
        }
    }

    private static var alertSnapshot: Watcher.Snapshot { RenderPagesTests.snapshot }

    private static var quietSnapshot: Watcher.Snapshot {
        var s = RenderPagesTests.snapshot
        s.events = s.events.map { var e = $0; e.seen = true; return e }
        s.unseenAlerts = 0
        return s
    }

    func testShell() throws {
        let dir = try folder()
        AndroidReleaseModel.shared.preview(checkouts: ReleaseFixtures.checkouts, history: ReleaseFixtures.history,
                                           present: ReleaseFixtures.present)
        HomeModels.override = Self.homeModels
        let states: [(String, [String], Bool)] = [
            ("open0", [], false),
            ("open1", ["gh"], false),
            ("open3", ["gh", "posthog", "myapi"], false),
            ("alert", ["gh"], true),
        ]
        let only = ProcessInfo.processInfo.environment["KEYLING_RENDER_ONLY"]
        for (state, ids, alert) in states {
            WatchCenter.shared.preview(alert ? Self.alertSnapshot : Self.quietSnapshot)
            let store = Store(preview: RenderPagesTests.accounts, secrets: Self.secrets(open: ids))
            var pages: [(String, ContentView)] = [("home", ContentView(selection: nil))]
            if alert { pages.append(("watch", ContentView(selection: ContentView.security))) }
            if state == "open1" || state == "open3" {
                pages += [
                    ("logins", ContentView(selection: "dev-owner")),
                    ("secrets", ContentView(selection: "secret:gh")),
                    ("tools", ContentView(selection: Tool.iosRelease.tag)),
                    ("watch", ContentView(selection: ContentView.security)),
                    ("palette", ContentView(selection: nil, palette: true)),
                ]
            }
            for (page, view) in pages where only == nil || only == page {
                for (label, size) in Self.sizes {
                    for dark in [true, false] {
                        let name = "\(page)-\(state)-\(label)-\(dark ? "dark" : "light").png"
                        try WindowRenderer.render(AnyView(view), store: store, size: size, dark: dark,
                                                  to: dir.appendingPathComponent(name))
                    }
                }
            }
        }
        // Waiting for Touch ID after an Unlock button.
        WatchCenter.shared.preview(Self.quietSnapshot)
        let waiting = Store(preview: RenderPagesTests.accounts, secrets: Self.secrets(open: []))
        waiting.previewUnlocking("gh")
        if only == nil || only == "home" {
            for (label, size) in Self.sizes {
                for dark in [true, false] {
                    try WindowRenderer.render(AnyView(ContentView(selection: nil)), store: waiting, size: size, dark: dark,
                                              to: dir.appendingPathComponent("home-unlocking-\(label)-\(dark ? "dark" : "light").png"))
                }
            }
        }
        // A login-less, secret-less first start.
        WatchCenter.shared.preview(Self.quietSnapshot)
        try WindowRenderer.render(AnyView(ContentView(selection: nil)), store: Store(preview: [], secrets: []),
                                  size: Self.sizes[0].1, dark: true, to: dir.appendingPathComponent("home-empty-min-dark.png"))
        if only == nil || only == "empty" {
            WatchCenter.shared.preview(Watcher.Snapshot())
            for dark in [true, false] {
                try WindowRenderer.render(AnyView(ContentView(selection: ContentView.security)), store: Store(preview: [], secrets: []),
                                          size: Self.sizes[0].1, dark: dark,
                                          to: dir.appendingPathComponent("empty-watch-min-\(dark ? "dark" : "light").png"))
            }
            for space in [Space.logins, .secrets] {
                for dark in [true, false] {
                    try WindowRenderer.render(AnyView(ContentView(selection: nil, space: space)), store: Store(preview: [], secrets: []),
                                              size: Self.sizes[0].1, dark: dark,
                                              to: dir.appendingPathComponent("empty-\(space)-min-\(dark ? "dark" : "light").png"))
                }
            }
        }
    }
}
