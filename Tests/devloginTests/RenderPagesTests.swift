import AppKit
import SwiftUI
import XCTest
@testable import devlogin

/// Draws every page of the main window, sidebar included, at the minimum and the usual window
/// size, for a look by eye. Skipped unless KEYLING_RENDER_DIR names a folder. Fixture data only;
/// run it with the harness variables so Recent requests and Activity read fixture logs, not yours:
///
///     KEYLING_RENDER_DIR=/tmp/k DEVLOGIN_DEBUG_FAKE_TOKEN=x DEVLOGIN_DEBUG_SUPPORT_DIR=/tmp/k/support \
///       swift test --filter RenderPages
///
/// KEYLING_RENDER_ONLY=<page> draws one window page. The sidebar's glass and the action bar's glass
/// don't draw offscreen; the sidebar gets a flat stand-in and its text comes out darker than in the app.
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
        for tab in SecurityView.Tab.allCases {
            try render(Self.security(tab: tab), store: store, name: "security-\(Self.slug(tab.rawValue))", tall: true, dir: dir)
        }
        try render(Self.security(tab: .alerts, selected: alert), store: store, name: "security-alert-detail", tall: true, dir: dir)
        // A finished, signed and checked build (the shared model above shows the idle page).
        try render(Self.tool(ReleaseFixtures.finished()), store: store, name: "tool-android-release-signed", tall: true, dir: dir)
        // A sidebar dragged wide leaves less room than the minimum window: the hero stacks its Lock button.
        let hero = VStack(spacing: 16) {
            SecretHero(secret: Self.secrets[0]) {}
            SecretHero(secret: Self.secrets[1]) {}
        }
        .padding(24)
        let heroPage = ScrollView { hero }.background(Theme.background)
        try render(AnyView(heroPage), store: store, name: "hero-narrow", tall: false, dir: dir, sizes: [("460", CGSize(width: 460, height: 400))])
    }

    /// The Security page in the real window, opened on a tab (ContentView can only open its first).
    private static func security(tab: SecurityView.Tab, selected: UUID? = nil) -> AnyView {
        AnyView(NavigationSplitView {
            List { Text("Sidebar") }.navigationSplitViewColumnWidth(min: 240, ideal: 270)
        } detail: {
            SecurityView(toast: { _ in }, tab: tab, selected: selected).background { Backdrop(tint: nil) }
        }
        .toolbar(removing: .title))
    }

    /// A tool page in the real window, on a model of its own.
    private static func tool(_ model: AndroidReleaseModel) -> AnyView {
        AnyView(NavigationSplitView {
            List { Text("Sidebar") }.navigationSplitViewColumnWidth(min: 240, ideal: 270)
        } detail: {
            AndroidReleaseView(model: model, toast: { _ in }).background { Backdrop(tint: nil) }
        }
        .toolbar(removing: .title))
    }

    private static func slug(_ s: String) -> String { slugify(s) }

    private func render(_ view: AnyView, store: Store, name: String, tall: Bool, dir: URL,
                        sizes fixed: [(String, CGSize)]? = nil) throws {
        var sizes = fixed ?? Self.sizes
        // "full" is as tall as the screen allows; "bottom" is the minimum size scrolled to the end.
        if tall { sizes += [("full", CGSize(width: 860, height: 2400)), ("bottom", Self.sizes[0].1)] }
        for (label, size) in sizes {
            let root = view
                .environmentObject(store)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
                .frame(minWidth: min(860, size.width), minHeight: min(580, size.height)) // as KeylingApp
            let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.toolbarStyle = .unified
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: root)
            // As in the app: the window keeps its size; only a minimum the content can't go below grows it.
            host.sizingOptions = [.minSize]
            window.contentView = host
            window.setContentSize(size)
            // The sidebar's list only draws rows once the window is on screen: invisible and off to the side.
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
            window.setFrameOrigin(CGPoint(x: -20000, y: -20000))
            // Pixel tiles build up over 0.5 s and the split view settles after a few passes.
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            if label == "bottom", let content = window.contentView {
                var scrolls: [NSView] = []
                collect(in: content, into: &scrolls) { $0 is NSScrollView && "\(type(of: $0))" == "HostingScrollView" }
                for case let scroll as NSScrollView in scrolls {
                    guard let doc = scroll.documentView else { continue }
                    let y = doc.isFlipped ? max(doc.bounds.height - scroll.contentView.bounds.height, 0) : 0
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            }
            let frame = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            frame.layoutSubtreeIfNeeded()
            let bounds = frame.bounds
            let scale: CGFloat = 2
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale),
                                                     pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                     bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = bounds.size
            frame.cacheDisplay(in: bounds, to: rep)
            try drawSidebar(of: frame, into: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: dir.appendingPathComponent("\(name)-\(label).png"))
            window.orderOut(nil)
            window.close()
        }
    }

    /// The sidebar sits in a glass view, which cacheDisplay leaves black, and its list rows are not
    /// drawn with their table. Each piece is drawn on its own, over a dark stand-in for the glass;
    /// the selected row gets a stand-in highlight.
    private func drawSidebar(of frame: NSView, into rep: NSBitmapImageRep) throws {
        guard let glass = find(in: frame, where: { "\(type(of: $0))" == "NSGlassEffectView" }),
              let content = find(in: glass, where: { "\(type(of: $0))".contains("SidebarStyleContext") }) else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(white: 0.13, alpha: 1).setFill()
        flip(content.convert(content.bounds, to: frame), in: frame).fill()
        try draw(content, in: frame)
        var cells: [NSView] = []
        collect(in: content, into: &cells) { v in
            let name = "\(type(of: v))"
            return name.hasPrefix("CellHostingView") || name.contains("HeaderForSectionModifier")
        }
        for cell in cells {
            if let row = cell.superview?.superview as? NSTableRowView, row.isSelected {
                NSColor(white: 1, alpha: 0.1).setFill()
                NSBezierPath(roundedRect: flip(row.convert(row.bounds, to: frame).insetBy(dx: 10, dy: 0), in: frame), xRadius: 8, yRadius: 8).fill()
            }
            try draw(cell, in: frame)
        }
    }

    private func flip(_ rect: NSRect, in frame: NSView) -> NSRect {
        NSRect(x: rect.minX, y: frame.isFlipped ? frame.bounds.height - rect.maxY : rect.minY, width: rect.width, height: rect.height)
    }

    private func draw(_ view: NSView, in frame: NSView) throws {
        guard view.bounds.width >= 1, view.bounds.height >= 1 else { return }
        let sub = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: sub)
        sub.draw(in: flip(view.convert(view.bounds, to: frame), in: frame), from: .zero, operation: .sourceOver,
                 fraction: 1, respectFlipped: true, hints: nil)
    }

    private func collect(in view: NSView, into out: inout [NSView], where match: (NSView) -> Bool) {
        if match(view) { out.append(view); return }
        for sub in view.subviews { collect(in: sub, into: &out, where: match) }
    }

    private func find(in view: NSView, where match: (NSView) -> Bool) -> NSView? {
        if match(view) { return view }
        for sub in view.subviews { if let hit = find(in: sub, where: match) { return hit } }
        return nil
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
