import AppKit
import SwiftUI
import XCTest
@testable import devlogin

/// Draws Logins and Secrets (list and page) at the minimum and a usual window size, dark and light,
/// with and without icons, long names, emails and paths, a locked and an unlocked secret, unsaved
/// edits, and the icon picker. Fixture data only:
///
///     KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k DEVLOGIN_DEBUG_FAKE_TOKEN=x DEVLOGIN_DEBUG_SUPPORT_DIR=/tmp/k/support \
///       swift test --filter ItemPagesRenderTests
@MainActor
final class ItemPagesRenderTests: XCTestCase {
    private func folder() throws -> URL {
        let env = ProcessInfo.processInfo.environment
        guard env["KEYLING_RENDER"] == "1", let path = env["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER=1 and KEYLING_RENDER_DIR") }
        guard DebugSeams.harness, let support = DebugSeams.supportDir else {
            throw XCTSkip("set DEVLOGIN_DEBUG_FAKE_TOKEN and DEVLOGIN_DEBUG_SUPPORT_DIR too, so no real log is drawn")
        }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try RenderPagesTests.writeLogs(to: URL(fileURLWithPath: support))
        _ = NSApplication.shared
        return url
    }

    static let accounts: [Account] = {
        var owner = AccountMeta()
        owner.email = "dev-owner@example.com"
        owner.role = "owner"
        owner.servers = ["team.example.dev", "api.example.dev"]
        owner.icon = "github"
        var long = AccountMeta()
        long.email = "a-very-long-mailbox-name+checkout-flow-tests@subdomain.example-company.com"
        long.role = "editor"
        long.servers = ["a-very-long-workspace-name.example-company.com", "api.a-very-long-workspace-name.example-company.com"]
        long.description = "Used for checkout flow tests with two steps and a long note that wraps onto a second line."
        var prod = AccountMeta()
        prod.email = "support-readonly@example.com"
        prod.environment = .prod
        prod.platform = .web
        prod.agentAllowed = false
        prod.icon = "github"
        return [Account(id: "dev-owner", name: "Dev owner", meta: owner),
                Account(id: "checkout-flow", name: "Editor for checkout flow tests (no agents on Fridays)", meta: long),
                Account(id: "prod-support", name: "Prod support", meta: prod)]
    }()

    static let secrets: [SecretOps.Info] = {
        var list = RenderPagesTests.secrets
        list[0].icon = "github"
        list[2].icon = "posthog"
        list[3].icon = "discord"
        return list
    }()

    func testPages() throws {
        let dir = try folder()
        let store = Store(preview: Self.accounts, secrets: Self.secrets)
        WatchCenter.shared.preview(Watcher.Snapshot())
        HomeModels.override = ShellRenderTests.homeModels
        defer {
            WatchCenter.shared.preview(Watcher.Snapshot())
            HomeModels.override = nil
        }
        var edited = Self.accounts[0]
        edited.meta.role = "admin"
        edited.meta.icon = "docker"
        var invalid = edited
        invalid.meta.email = ""
        let pages: [(String, AnyView)] = [
            ("login-icon", AnyView(ContentView(selection: "dev-owner"))),
            ("login-long", AnyView(ContentView(selection: "checkout-flow"))),
            ("login-prod", AnyView(ContentView(selection: "prod-support"))),
            ("login-dirty", Self.shell { AccountDetail(original: Self.accounts[0], editedTo: edited) }),
            ("login-invalid", Self.shell { AccountDetail(original: Self.accounts[0], editedTo: invalid) }),
            ("login-new", AnyView(ContentView(selection: nil, creating: true))),
            ("secret-unlocked", AnyView(ContentView(selection: "secret:gh"))),
            ("secret-locked", AnyView(ContentView(selection: "secret:shopapi"))),
            ("secret-tier-b", AnyView(ContentView(selection: "secret:posthog"))),
            ("secret-long", AnyView(ContentView(selection: "secret:legacy-tool"))),
            ("palette", AnyView(ContentView(selection: nil, palette: true))),
            ("home", AnyView(ContentView(selection: nil))),
        ]
        let only = ProcessInfo.processInfo.environment["KEYLING_RENDER_ONLY"]
        for (name, view) in pages where only == nil || name.hasPrefix(only!) {
            for (label, size) in ShellRenderTests.sizes {
                for dark in [true, false] {
                    try WindowRenderer.render(view, store: store, size: size, dark: dark,
                                              to: dir.appendingPathComponent("\(name)-\(label)-\(dark ? "dark" : "light").png"))
                }
            }
            if name.hasPrefix("secret") || name.hasPrefix("login-long") {
                try WindowRenderer.render(view, store: store, size: ShellRenderTests.sizes[0].1, dark: true, scrolledToBottom: true,
                                          to: dir.appendingPathComponent("\(name)-min-bottom.png"))
            }
        }
        var items = Self.accounts.map { account in
            CommandPalette.Item(id: account.id, symbol: "person", title: account.name, detail: account.meta.email, kind: "Login",
                                tile: ItemTile(icon: account.meta.icon, name: account.name, size: 20)) {}
        }
        items += Self.secrets.map { secret in
            CommandPalette.Item(id: secret.id, symbol: "key", title: secret.id, detail: secret.programName, kind: "Secret",
                                tile: ItemTile(icon: secret.icon, name: secret.id, size: 20, unlocked: secret.unlocked)) {}
        }
        for dark in [true, false] {
            try WindowRenderer.render(AnyView(CommandPalette(items: items, onClose: {}).background(Theme.background)), store: store,
                                      size: ShellRenderTests.sizes[0].1, dark: dark,
                                      to: dir.appendingPathComponent("palette-items-\(dark ? "dark" : "light").png"))
            for (label, selected, query) in [("picker", "github", ""), ("picker-none", nil, ""), ("picker-search", nil, "git"),
                                              ("picker-nomatch", nil, "zzz")] as [(String, String?, String)] {
                let picker = IconPicker(selected: selected, name: "Dev owner", query: query) { _ in }
                    .background(Theme.surfaceRaised)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Theme.background)
                try WindowRenderer.render(AnyView(picker), store: store, size: CGSize(width: 320, height: 330), dark: dark,
                                          to: dir.appendingPathComponent("\(label)-\(dark ? "dark" : "light").png"))
            }
        }
    }

    /// The window's shell around one page, with the list column's width.
    private static func shell(@ViewBuilder page: () -> some View) -> AnyView {
        AnyView(HStack(spacing: 0) {
            Theme.sidebar.frame(width: Rail.width)
            VStack(spacing: 0) {
                Theme.background.frame(height: VaultStrip.height)
                HStack(spacing: 0) {
                    Theme.sidebar.frame(width: SpaceList<EmptyView>.width)
                    page().frame(maxWidth: .infinity, maxHeight: .infinity).background { Backdrop(tint: nil) }
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top))
    }
}
