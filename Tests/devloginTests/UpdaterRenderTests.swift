import AppKit
import SwiftUI
import XCTest
@testable import devlogin

/// Draws the update window in each state on invented data, dark and light, and a stand-in for the
/// menu bar menu (AppKit draws real menus only on screen). Nothing is checked, fetched or built:
///
///     KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k swift test --filter UpdaterRenderTests
@MainActor
final class UpdaterRenderTests: XCTestCase {
    private let a = String(repeating: "a", count: 40)
    private let c = "4f9e2a1" + String(repeating: "c", count: 33)

    private func folder() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        guard env["KEYLING_RENDER"] == "1", let path = env["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER=1 and KEYLING_RENDER_DIR") }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        _ = NSApplication.shared
        return url
    }

    private var installed: BuildStamp { BuildStamp(version: "v1.2.0", baseVersion: "v1.2.0", commit: a) }

    private var release: UpdateOffer {
        var o = UpdateOffer(kind: .release(RemoteRelease(name: "v1.3.0", object: c, commit: c)), target: c)
        o.notes = ["Update Keyling from the menu bar: one click, Touch ID, and it restarts itself.",
                   "keyling --version shows the release and commit.",
                   "Watch: fewer alerts for Homebrew upgrades."]
        return o
    }

    private var main: UpdateOffer {
        var o = UpdateOffer(kind: .latestMain, target: "9b1d77e" + String(repeating: "d", count: 33), place: .checkout)
        o.commits = [IncomingCommit(id: c, subject: "Try a calmer Watch banner"), IncomingCommit(id: a, subject: "WIP: tools tabs")]
        o.blockers = ["The checkout has 2 uncommitted changes. Commit or stash them first."]
        return o
    }

    private func progress(_ stage: UpdateStage, _ fraction: Double) -> UpdateProgress {
        var p = UpdateProgress()
        p.stage = stage
        p.fraction = fraction
        p.log = ["[212/340] Compiling devlogin Updater.swift"]
        return p
    }

    private func prebuilt(_ stage: UpdateStage, _ fraction: Double) -> UpdateProgress {
        var p = UpdateProgress()
        p.prebuilt = true
        p.stage = stage
        p.fraction = fraction
        return p
    }

    private var cases: [(String, UpdateCenter, Bool)] {
        var failed = progress(.signing, 0.85)
        failed.logPath = "/Users/me/Library/Logs/Keyling/update.log"
        failed.log = ["  Signing…", "  ✗ Signing failed (wrong password, or the prompt was cancelled)", "  Full log: /Users/me/Library/Logs/Keyling/update.log"]
        let failure = UpdateCenter.Activity.failed(summary: "Signing failed (wrong password, or the prompt was cancelled)", progress: failed)
        return [
            ("available", UpdateCenter(preview: release, installed: installed), false),
            ("up-to-date", UpdateCenter(preview: nil, installed: installed, latestMain: main), false),
            ("building", UpdateCenter(preview: release, installed: installed, activity: .running(progress(.building, 0.52))), false),
            ("signing", UpdateCenter(preview: release, installed: installed, activity: .running(progress(.signing, 0.85))), false),
            ("failed", UpdateCenter(preview: release, installed: installed, activity: failure), false),
            ("failed-details", UpdateCenter(preview: release, installed: installed, activity: failure), true),
            ("downloading", UpdateCenter(preview: release, installed: installed, activity: .running(prebuilt(.downloading, 0.31))), false),
            ("verifying", UpdateCenter(preview: release, installed: installed, activity: .running(prebuilt(.verifying, 0.58))), false),
            ("prebuilt-signing", UpdateCenter(preview: release, installed: installed, activity: .running(prebuilt(.signing, 0.7))), false),
            ("fallback", UpdateCenter(preview: release, installed: installed,
                                      activity: .fallback(reason: "The ready-made build is not signed by you yet.", offer: release)), false),
            ("not-signed", UpdateCenter(preview: nil, installed: installed,
                                        refusal: "Release v1.3.0 is not signed by you, so Keyling does not install it."), false),
        ]
    }

    func testRenderUpdateWindow() throws {
        let dir = try folder()
        for (name, center, details) in cases {
            for dark in [true, false] {
                let view = UpdateView(center: center, detailsOpen: details)
                // The window takes the content's own height, as in the app.
                let height = NSHostingView(rootView: view).fittingSize.height
                try WindowRenderer.render(AnyView(view), store: Store(), size: CGSize(width: UpdateView.width, height: height), dark: dark,
                                          to: dir.appendingPathComponent("update-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }

    /// The menu's last section as the real one lists it, drawn from UpdateCenter's entries.
    func testRenderMenuStandIn() throws {
        let dir = try folder()
        let center = UpdateCenter(preview: release, installed: installed)
        for dark in [true, false] {
            let view = AnyView(MenuStandIn(entries: center.menuEntries).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
            try WindowRenderer.render(view, store: Store(), size: CGSize(width: 300, height: 220), dark: dark,
                                      to: dir.appendingPathComponent("update-menu-\(dark ? "dark" : "light").png"))
        }
    }
}

private struct MenuStandIn: View {
    let entries: [UpdateCenter.MenuEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row("Open Keyling", nil, dot: false)
            row("Start at Login", nil, dot: false)
            ForEach(entries, id: \.title) { row($0.title, $0.subtitle, dot: $0.dot) }
            Divider()
            row("Quit Keyling", nil, dot: false)
        }
        .padding(10)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .padding(12)
    }

    private func row(_ title: String, _ subtitle: String?, dot: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(nsImage: UpdateCenter.dot).opacity(dot ? 1 : 0)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .font(.system(size: 13))
    }
}
