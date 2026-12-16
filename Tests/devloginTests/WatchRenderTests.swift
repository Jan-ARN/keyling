import AppKit
import SwiftUI
import XCTest
@testable import devlogin

/// Draws the Watch space (log, checks strip, the pages it opens) at the minimum and a usual window
/// size, dark and light, on invented snapshots. Watch never starts; nothing of yours is read:
///
///     KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k KEYLING_DEBUG_FAKE_TOKEN=x KEYLING_DEBUG_SUPPORT_DIR=/tmp/k/support \
///       swift test --filter WatchRenderTests
///
/// KEYLING_RENDER_ONLY=<prefix> draws only the states whose name starts with it.
@MainActor
final class WatchRenderTests: XCTestCase {
    private func folder() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        guard env["KEYLING_RENDER"] == "1", let path = env["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER=1 and KEYLING_RENDER_DIR") }
        guard DebugSeams.harness, DebugSeams.supportDir != nil else {
            throw XCTSkip("set KEYLING_DEBUG_FAKE_TOKEN and KEYLING_DEBUG_SUPPORT_DIR too, so no real log is drawn")
        }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        _ = NSApplication.shared
        return url
    }

    override func tearDown() {
        WatchCenter.shared.preview(Watcher.Snapshot())
        super.tearDown()
    }

    func testWatch() throws {
        let dir = try folder()
        let store = Store(preview: RenderPagesTests.accounts, secrets: RenderPagesTests.secrets)
        let alerts = Self.snapshot(Self.alertEvents + Self.infoEvents)
        let expanded = Self.alertEvents[1].id
        func page(_ page: WatchView.Page = .log, focus: WatchDetector? = nil, filter: WatchLogFilter = .all,
                  search: String = "", open: UUID? = nil) -> AnyView {
            RenderPagesTests.shell(list: false) {
                WatchView(toast: { _ in }, page: page, focus: focus, filter: filter, search: search, expanded: open)
            }
        }
        // The real window for the plain states, so the rail dot and the vault strip show too.
        let window = AnyView(ContentView(selection: ContentView.watchTag))
        let states: [(String, Watcher.Snapshot, AnyView)] = [
            ("empty", Self.snapshot([], paused: true, off: [.installs]), window),
            ("info", Self.snapshot(Self.infoEvents), window),
            ("alerts", alerts, window),
            ("expanded", alerts, page(open: expanded)),
            ("allowed", Self.allowed(alerts, Self.alertEvents[1]), page(open: expanded)),
            ("filter-alerts", alerts, page(filter: .alerts)),
            ("filter-info-search", alerts, page(filter: .info, search: "brew")),
            ("search-none", alerts, page(search: "nothing like this")),
            ("checks", alerts, page(.checks, focus: .cookies)),
            ("allowlist", alerts, page(.allowlist)),
        ]
        let only = ProcessInfo.processInfo.environment["KEYLING_RENDER_ONLY"]
        for (name, snapshot, view) in states where only.map(name.hasPrefix) ?? true {
            WatchCenter.shared.preview(snapshot)
            for (label, size) in ShellRenderTests.sizes {
                for dark in [true, false] {
                    try WindowRenderer.render(view, store: store, size: size, dark: dark,
                                              to: dir.appendingPathComponent("watch-\(name)-\(label)-\(dark ? "dark" : "light").png"))
                }
            }
            if ["alerts", "expanded", "checks"].contains(name) {
                try WindowRenderer.render(view, store: store, size: ShellRenderTests.sizes[0].1, dark: true, scrolledToBottom: true,
                                          to: dir.appendingPathComponent("watch-\(name)-bottom-dark.png"))
            }
        }
    }

    /// Ask Claude in its states, above the log and inside one finding, and the bell's content.
    func testClaudeAndBell() throws {
        let dir = try folder()
        let store = Store(preview: RenderPagesTests.accounts, secrets: RenderPagesTests.secrets)
        let alerts = Self.snapshot(Self.alertEvents + Self.infoEvents)
        WatchCenter.shared.preview(alerts)
        let answer = ClaudeReview.Answer(verdict: .act, text: "A script showing a password box over your work is the classic move of a password stealer. "
            + "Don't type your password. Stop osascript, then check what started it under node and Claude Code.")
        let scanner = Self.alertEvents[1]
        let fine = ClaudeReview.Answer(verdict: .look, text: "trufflehog is a real secret scanner, but this copy lives in an npm cache folder and is unsigned. "
            + "If you didn't run it, stop it and look at which package installed it.")
        let states: [(String, ClaudeReviewModel, UUID?)] = [
            ("claude-thinking", ClaudeReviewModel(preview: .log, state: .thinking), nil),
            ("claude-answered", ClaudeReviewModel(preview: .log, state: .answered(answer)), nil),
            ("claude-failed", ClaudeReviewModel(preview: .log, state: .failed(ClaudeReview.Failure.notLoggedIn.text)), nil),
            ("claude-entry", ClaudeReviewModel(preview: .event(scanner.id), state: .answered(fine)), scanner.id),
        ]
        let only = ProcessInfo.processInfo.environment["KEYLING_RENDER_ONLY"]
        for (name, model, open) in states where only.map(name.hasPrefix) ?? true {
            let view = RenderPagesTests.shell(list: false) {
                WatchView(toast: { _ in }, expanded: open, claude: model)
            }
            for (label, size) in ShellRenderTests.sizes {
                for dark in [true, false] {
                    try WindowRenderer.render(view, store: store, size: size, dark: dark,
                                              to: dir.appendingPathComponent("watch-\(name)-\(label)-\(dark ? "dark" : "light").png"))
                }
            }
        }
        var muted = alerts.settings
        muted.snoozedUntil = Date().addingTimeInterval(3600)
        muted.mutedKinds = [.release]
        let bells: [(String, WatchSettings, WatchCenter.Permission)] = [
            ("bell-on", alerts.settings, .allowed),
            ("bell-muted", muted, .allowed),
            ("bell-denied", alerts.settings, .denied),
        ]
        for (name, settings, permission) in bells where only.map(name.hasPrefix) ?? true {
            for dark in [true, false] {
                let bell = NotificationBell(settings: settings, permission: permission, setOn: { _ in }, setMuted: { _, _ in }, snooze: { _ in })
                    .background(Theme.surfaceRaised)
                try WindowRenderer.render(AnyView(bell), store: store, size: CGSize(width: 320, height: 420), dark: dark,
                                          to: dir.appendingPathComponent("watch-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }

    // MARK: Fixtures (invented, in the wording Watch records)

    static func snapshot(_ events: [WatchEvent], paused: Bool = false, off: Set<WatchDetector> = []) -> Watcher.Snapshot {
        var s = RenderPagesTests.snapshot
        s.events = events
        s.settings.off = off
        s.settings.snoozedUntil = paused ? Date().addingTimeInterval(3600) : nil
        return s
    }

    /// "That was me" was clicked: the allowlist holds the event's rule.
    static func allowed(_ s: Watcher.Snapshot, _ event: WatchEvent) -> Watcher.Snapshot {
        var s = s
        s.rules += [event.suggestedRule].compactMap { $0 }
        return s
    }

    private static let now = Date()

    static let alertEvents: [WatchEvent] = {
        let osascript = WatchProcess(pid: 51_220, started: 1, path: "/usr/bin/osascript",
                                     arguments: ["osascript", "-e", "display dialog \"macOS needs your password\" default answer \"\" with hidden answer"],
                                     signer: "Apple", chain: ["sh", "node", "claude", "zsh", "Ghostty"])
        let scanner = WatchProcess(pid: 50_871, started: 1,
                                   path: "/Users/demo/.cache/some-postinstall-worm/node_modules/.bin/vendor/trufflehog-3.88.0-darwin-arm64/trufflehog",
                                   arguments: ["trufflehog", "filesystem", "/Users/demo", "--json", "--no-update", "--only-verified"],
                                   signer: "unsigned", chain: ["sh", "node", "npm", "zsh", "Terminal"])
        let python = WatchProcess(pid: 49_002, started: 1, path: "/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12",
                                  arguments: ["python3", "copy.py", "/Users/demo/Library/Application Support/Google/Chrome/Default/Cookies"],
                                  signer: "Developer ID Application: Python Software Foundation (BMM5U3QVKW)", chain: ["zsh", "iTerm2"])
        return [
            WatchEvent(date: now.addingTimeInterval(-40), detector: .passwordPrompts, severity: .alert,
                       title: "A script is asking for your password",
                       detail: "osascript is showing a password box. That is how password stealers work. Don't type your password.",
                       process: osascript),
            // First seen yesterday, again 4 minutes ago: sorts by the repeat.
            WatchEvent(date: now.addingTimeInterval(-26 * 3600), lastDate: now.addingTimeInterval(-240), count: 3, detector: .scanners,
                       severity: .alert, title: "trufflehog is searching for tokens",
                       detail: "It looks for GitHub, AWS, npm, Slack, PostHog or Anthropic tokens", process: scanner,
                       suggestedRule: WatchRule(detector: .scanners, program: scanner.path)),
            WatchEvent(date: now.addingTimeInterval(-3 * 3600), detector: .cookies, severity: .alert,
                       title: "python3.12 is reaching for Chrome's Cookies",
                       detail: "Its arguments name Chrome's Cookies file. Stealers copy these to log in as you elsewhere.",
                       process: python, seen: true, suggestedRule: WatchRule(detector: .cookies, program: python.path)),
            WatchEvent(date: now.addingTimeInterval(-2 * 86_400), detector: .plaintextKeys, severity: .alert,
                       title: "2 new keys saved in plain text",
                       detail: "GitHub, PostHog, in ~/.zsh_history and 1 other file", file: "/Users/demo/.zsh_history", seen: true),
        ]
    }()

    static let infoEvents: [WatchEvent] = [
        WatchEvent(date: now.addingTimeInterval(-1800), detector: .unlockUse, severity: .info,
                   title: "gh is being used by Cursor Helper (Plugin) while unlocked",
                   detail: "It did not open this unlock. If you don't know it, lock gh from the menu bar.", seen: true),
        WatchEvent(date: now.addingTimeInterval(-5 * 3600), detector: .installs, severity: .info,
                   title: "brew install started by claude",
                   detail: "Homebrew installed jq for a program, not for you in a terminal.",
                   process: WatchProcess(pid: 47_310, started: 1, path: "/opt/homebrew/Library/Homebrew/brew.sh", arguments: ["brew", "install", "jq"],
                                         signer: "unsigned", chain: ["bash", "zsh", "claude", "zsh", "Ghostty"]),
                   seen: true),
        WatchEvent(date: now.addingTimeInterval(-3 * 86_400), detector: .installs, severity: .info,
                   title: "node in Homebrew now comes from node@22",
                   detail: "/opt/homebrew/bin/node was node@20. Still inside Homebrew.", file: "/opt/homebrew/bin/node", seen: true),
    ]
}
