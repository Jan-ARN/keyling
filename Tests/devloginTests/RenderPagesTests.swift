import AppKit
import SwiftUI
import XCTest
@testable import devlogin

/// Draws every page of the main window, rail and lists included, at the minimum and the usual window
/// size, for a look by eye. Skipped unless KEYLING_RENDER_DIR names a folder. Fixture data only;
/// run it with the harness variables so Recent requests and Activity read fixture logs, not yours:
///
///     KEYLING_RENDER_DIR=/tmp/k DEVLOGIN_DEBUG_FAKE_TOKEN=x DEVLOGIN_DEBUG_SUPPORT_DIR=/tmp/k/support \
///       swift test --filter RenderPages
///
/// KEYLING_RENDER_ONLY=<page> draws one window page. The action bar's glass doesn't draw offscreen.
@MainActor
final class RenderPagesTests: XCTestCase {
    /// Content sizes: the window's minimum (AppUI) and the size it usually opens at.
    static let sizes: [(String, CGSize)] = [("min", CGSize(width: 860, height: 580)), ("default", CGSize(width: 900, height: 580))]

    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER_DIR") }
        guard DebugSeams.harness, let support = DebugSeams.supportDir else {
            throw XCTSkip("set DEVLOGIN_DEBUG_FAKE_TOKEN and DEVLOGIN_DEBUG_SUPPORT_DIR too, so no real log is drawn")
        }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Self.writeLogs(to: URL(fileURLWithPath: support))
        return url
    }

    func testPages() throws {
        let dir = try folder()
        _ = NSApplication.shared
        let store = Store(preview: Self.accounts, secrets: Self.secrets)
        WatchCenter.shared.preview(Self.snapshot)
        HomeModels.override = ShellRenderTests.homeModels
        defer { HomeModels.override = nil }
        AndroidReleaseModel.shared.preview(checkouts: ReleaseFixtures.checkouts, history: ReleaseFixtures.history,
                                           present: ReleaseFixtures.present)
        let alert = Self.snapshot.events[0].id

        let pages: [(String, AnyView, Bool)] = [
            ("empty", AnyView(ContentView(selection: nil)), false),
            ("secret-a-unlocked", AnyView(ContentView(selection: "secret:gh")), true),
            ("secret-a-locked", AnyView(ContentView(selection: "secret:myapi")), true),
            ("secret-b", AnyView(ContentView(selection: "secret:posthog")), true),
            ("secret-c", AnyView(ContentView(selection: "secret:discord")), true),
            ("secret-env", AnyView(ContentView(selection: "secret:legacy-tool")), true),
            ("login", AnyView(ContentView(selection: "dev-owner")), true),
            ("new-secret", AnyView(ContentView(selection: nil, creatingSecret: true)), true),
            ("new-login", AnyView(ContentView(selection: nil, creating: true)), true),
            ("help", AnyView(ContentView(selection: nil, help: true)), true),
            ("tool-android-release", AnyView(ContentView(selection: Tool.androidRelease.tag)), true),
        ]
        let only = ProcessInfo.processInfo.environment["KEYLING_RENDER_ONLY"]
        for (name, view, tall) in pages where only == nil || name == only {
            try render(view, store: store, name: name, tall: tall, dir: dir)
        }
        guard only == nil else { return }
        for page in SecurityView.Page.allCases {
            try render(Self.security(page: page), store: store, name: "security-\(page.rawValue)", tall: true, dir: dir)
        }
        try render(Self.security(page: .log, expanded: alert), store: store, name: "security-alert-detail", tall: true, dir: dir)
        // A finished, signed and checked build (the shared model above shows the idle page).
        try render(Self.tool(ReleaseFixtures.finished()), store: store, name: "tool-android-release-signed", tall: true, dir: dir)
        // A narrow pane: the hero stacks its Lock button.
        let hero = VStack(spacing: 16) {
            SecretHero(secret: Self.secrets[0]) {}
            SecretHero(secret: Self.secrets[1]) {}
        }
        .padding(24)
        let heroPage = ScrollView { hero }.background(Theme.background)
        try render(AnyView(heroPage), store: store, name: "hero-narrow", tall: false, dir: dir, sizes: [("460", CGSize(width: 460, height: 400))])
    }

    /// The Security page in the window's shell, opened on a page (ContentView can only open the log).
    private static func security(page: SecurityView.Page, expanded: UUID? = nil) -> AnyView {
        shell(list: false) { SecurityView(toast: { _ in }, page: page, expanded: expanded) }
    }

    /// A tool page in the window's shell, on a model of its own.
    private static func tool(_ model: AndroidReleaseModel) -> AnyView {
        shell(list: false) { AndroidReleaseView(model: model, toast: { _ in }) }
    }

    /// Stand-ins for the rail, the vault strip and the list column, so a page gets the width it has in the app.
    static func shell(list: Bool, @ViewBuilder page: () -> some View) -> AnyView {
        AnyView(HStack(spacing: 0) {
            Theme.sidebar.frame(width: Rail.width)
            VStack(spacing: 0) {
                Theme.background.frame(height: VaultStrip.height)
                HStack(spacing: 0) {
                    if list { Theme.sidebar.frame(width: SpaceList<EmptyView>.width) }
                    page().frame(maxWidth: .infinity, maxHeight: .infinity).background { Backdrop(tint: nil) }
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top))
    }

    private func render(_ view: AnyView, store: Store, name: String, tall: Bool, dir: URL,
                        sizes fixed: [(String, CGSize)]? = nil) throws {
        var sizes = fixed ?? Self.sizes
        // "full" is as tall as the screen allows; "bottom" is the minimum size scrolled to the end.
        if tall { sizes += [("full", CGSize(width: 860, height: 2400)), ("bottom", Self.sizes[0].1)] }
        for (label, size) in sizes {
            try WindowRenderer.render(view, store: store, size: size, dark: true, scrolledToBottom: label == "bottom",
                                      to: dir.appendingPathComponent("\(name)-\(label).png"))
        }
    }

    // MARK: Fixtures (invented)

    static let accounts: [Account] = {
        var owner = AccountMeta()
        owner.email = "dev-owner@example.com"
        owner.role = "owner"
        owner.servers = ["dev-owner.example.com", "api.example.dev"]
        owner.agentAllowed = true
        var prod = AccountMeta()
        prod.email = "support-readonly@example.com"
        prod.environment = .prod
        prod.platform = .web
        return [Account(id: "dev-owner", name: "Dev owner", meta: owner),
                Account(id: "prod-support", name: "Prod support (read only)", meta: prod)]
    }()

    static let secrets: [SecretOps.Info] = {
        func policy(_ id: String, _ program: String, _ variable: String, proxy: Bool, tier: Tier? = nil, profile: String? = nil,
                    upstream: String? = nil, environment: String? = nil, port: Int? = nil) -> SecretPolicy {
            var p = SecretPolicy(id: id, requestedPath: program, binary: program, binarySHA256: String(repeating: "ab12", count: 16),
                                 envVar: variable, windowSeconds: 900)
            if proxy { p.mode = "proxy" }
            p.tier = tier?.rawValue
            p.profile = profile
            p.upstream = upstream
            p.environment = environment
            p.port = port
            return p
        }
        let now = Date()
        return [
            SecretOps.Info(id: "gh", policy: policy("gh", "/opt/homebrew/bin/gh", "GH_TOKEN", proxy: true, tier: .a, profile: "github",
                                                  upstream: "api.github.com"),
                           expires: Calendar.current.date(byAdding: .day, value: 5, to: now), renewURL: "https://github.com/settings/tokens",
                           unlocked: true, unlockedUntil: now.addingTimeInterval(13 * 60 + 20)),
            SecretOps.Info(id: "myapi", policy: policy("myapi", "/opt/homebrew/bin/myapi", "MYAPI_API_KEY", proxy: true, tier: .a,
                                                     profile: "myapi", upstream: "api.myapi.example.com", environment: "prod", port: 47_311),
                           expires: Calendar.current.date(byAdding: .day, value: 80, to: now), unlocked: false),
            SecretOps.Info(id: "posthog", policy: policy("posthog", "/Users/demo/.local/bin/posthog-cli", "POSTHOG_API_KEY", proxy: true,
                                                       tier: .b, profile: "posthog", upstream: "eu.posthog.example.com", port: 47_312),
                           unlocked: true, unlockedUntil: now.addingTimeInterval(7 * 3600 + 40 * 60)),
            SecretOps.Info(id: "discord", policy: policy("discord", "/opt/homebrew/bin/node", "DISCORD_WEBHOOKS", proxy: true, tier: .c,
                                                       profile: "discord", upstream: "discord.example.com", port: 47_313),
                           unlocked: false),
            SecretOps.Info(id: "legacy-tool", policy: policy("legacy-tool", "/usr/local/bin/legacy-deploy-helper-with-a-long-name",
                                                           "LEGACY_DEPLOY_HELPER_TOKEN", proxy: false),
                           unlocked: false),
        ]
    }()

    static let snapshot: Watcher.Snapshot = {
        let now = Date()
        let process = WatchProcess(pid: 48_211, started: 1, path: "/Users/demo/Library/Application Support/SomeHelper/bin/some-helper-agent",
                                   arguments: ["some-helper-agent", "--read", "login.keychain-db", "--service", "Chrome Safe Storage", "--quiet"],
                                   signer: "unsigned", chain: ["node", "zsh", "Ghostty", "launchd"])
        var s = Watcher.Snapshot()
        s.events = [
            WatchEvent(date: now.addingTimeInterval(-300), detector: .keychain, severity: .alert,
                       title: "some-helper-agent read a browser password key from the keychain",
                       detail: "security find-generic-password -s “Chrome Safe Storage” from an unsigned program", process: process,
                       suggestedRule: WatchRule(detector: .keychain, program: process.path)),
            WatchEvent(date: now.addingTimeInterval(-3600), lastDate: now.addingTimeInterval(-600), count: 4, detector: .autostart,
                       severity: .info, title: "New autostart entry: com.example.updater",
                       detail: "~/Library/LaunchAgents/com.example.updater.plist runs /Applications/Example.app/Contents/MacOS/updater",
                       file: "/Users/demo/Library/LaunchAgents/com.example.updater.plist", seen: true),
            WatchEvent(date: now.addingTimeInterval(-7200), detector: .unlockUse, severity: .info,
                       title: "A new app used the open gh window", detail: "Cursor Helper (Plugin) ← Cursor ← launchd", seen: true),
        ]
        s.unseenAlerts = 1
        s.switches = [.sip: .protected, .gatekeeper: .protected, .fileVault: .protected, .developerMode: .unprotected,
                      .firewall: .unprotected, .xprotect: .unknown]
        for d in WatchDetector.allCases { s.lastChecked[d] = now.addingTimeInterval(-90) }
        s.rules = [
            WatchRule(detector: .keychain, program: "/opt/homebrew/bin/some-cli", verbs: ["find-generic-password"],
                      services: ["some-cli-*"], note: "some-cli reads its own token"),
            WatchRule(detector: .autostart, program: "/Users/demo/Library/LaunchAgents/com.example.backup.plist", fileHash: "abc"),
        ]
        return s
    }()

    /// proxy.log and secrets.log lines in the formats ActivityLog and ProxyLogDigest read.
    static func writeLogs(to support: URL) throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let iso = ISO8601DateFormatter()
        let now = Date()
        func at(_ ago: TimeInterval) -> String { iso.string(from: now.addingTimeInterval(-ago)) }
        let proxy = [
            "\(at(30))  pid=16716  claude-code  GET  /repos/example/app/pulls/1234/comments?per_page=100  200  read  profile=x  id=gh",
            "\(at(25))  pid=16716  claude-code  POST  /graphql  200  graphql-read  profile=x  id=gh",
            "\(at(24))  pid=16716  claude-code  POST  /graphql  200  graphql-read  profile=x  id=gh",
            "\(at(20))  pid=16716  claude-code  PUT  /repos/example/app/pulls/1234/merge  403  merge-needs-touch-id  profile=x  id=gh",
            "\(at(9))  pid=16801  zsh  GET  /api/orders?status=open  200  read  profile=x  id=myapi",
            "\(at(5))  pid=16802  node  POST  /api/events  202  write  profile=x  id=posthog",
        ]
        try (proxy.joined(separator: "\n") + "\n").write(to: support.appendingPathComponent("proxy.log"), atomically: true, encoding: .utf8)
        let secrets = [
            "\(at(600))  gh  unlock  by: Claude Code ← zsh ← Ghostty",
            "\(at(500))  dev-owner  fill dev-owner password --target ios  by: Claude Code ← zsh",
            "\(at(400))  posthog  exec /Users/demo/.local/bin/posthog-cli query --sql 'select count() from events'  by: zsh",
        ]
        try (secrets.joined(separator: "\n") + "\n").write(to: support.appendingPathComponent("secrets.log"), atomically: true, encoding: .utf8)
    }
}
