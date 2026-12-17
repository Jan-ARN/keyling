import AppKit
import SwiftUI
import XCTest
@testable import Keyling

enum MenuBarSamples {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func grant(_ id: String, _ label: String, left: TimeInterval) -> GrantInfo {
        GrantInfo(id: id, grantee: label, label: label, since: now.addingTimeInterval(-3600), until: now.addingTimeInterval(left))
    }

    static func entry(_ id: Int, _ intent: GitHubIntent, outcome: QueueEntry.Outcome? = nil) -> QueueEntry {
        QueueEntry(id: id, intent: intent, secretId: "gh", digest: "", caller: .claudeCode,
                   askedBy: "Claude Code session in ~/workspace/keyling", asked: now.addingTimeInterval(-600), outcome: outcome)
    }

    static let repo = RepoApproval(id: "gh", repo: "jan-arn/keyling", since: now.addingTimeInterval(-3600), until: now.addingTimeInterval(11 * 3600))

    /// Jan's menu on a normal day: one Claude Code session on gh, one repo, a few checks off.
    static var typical: MenuBarFacts {
        MenuBarFacts(grants: [grant("gh", "Claude Code session in ~/workspace/dev-login", left: 6 * 3600)], repos: [repo],
                     checksOff: 3, claudeMode: .sandbox, codeFolders: ["workspace"], startsAtLogin: true,
                     updates: [UpdateCenter.MenuEntry(title: "Check for Updates…", checks: true)], now: now)
    }

    /// Everything at once.
    static var busy: MenuBarFacts {
        var facts = typical
        facts.grants.append(grant("posthog", "you in Ghostty", left: 25 * 60))
        facts.queue = [
            entry(1, .comment(repo: "jan-arn/keyling", number: 46, body: "Looks good"),
                  outcome: .init(kind: .done, text: "commented on jan-arn/keyling#46", at: now.addingTimeInterval(-900))),
            entry(2, .merge(repo: "jan-arn/keyling", number: 46, method: "squash", headSha: "abc")),
            entry(3, .openPullRequest(repo: "jan-arn/keyling", head: "ui/menubar", base: "main", title: "A calmer menu bar", body: "", draft: false)),
        ]
        facts.unseenAlerts = 3
        facts.needsAttention = true
        facts.bannersPausedUntil = "09:30"
        facts.updates.insert(UpdateCenter.MenuEntry(title: "Update Keyling…", subtitle: "Keyling 1.4 is available", dot: true), at: 0)
        return facts
    }

    static var quiet: MenuBarFacts {
        MenuBarFacts(claudeMode: .off, updates: [UpdateCenter.MenuEntry(title: "Check for Updates…", checks: true)], now: now)
    }
}

final class MenuBarContentTests: XCTestCase {
    private func rows(_ lines: [MenuLine]) -> [MenuRow] {
        lines.flatMap { line -> [MenuRow] in
            guard case .row(let row) = line else { return [] }
            return [row] + rows(row.submenu)
        }
    }

    private func headers(_ lines: [MenuLine]) -> [String] {
        lines.compactMap { if case .header(let title) = $0 { title } else { nil } }
    }

    func testEveryActionStaysReachable() {
        let actions = rows(MenuBarSamples.busy.lines).compactMap(\.action)
        let expected: [MenuAction] = [
            .approve([3]), .reject([3]), .approve([2]), .reject([2]), .approve([2, 3]),
            .lock(id: "posthog", grantee: "you in Ghostty"), .lock(id: "gh", grantee: "Claude Code session in ~/workspace/dev-login"), .lockAll,
            .askAgain(id: "gh", repo: "jan-arn/keyling"), .openWatch, .markAllSeen, .openKeyling, .toggleLogin,
            .update(checks: false), .update(checks: true), .quit,
        ]
        for action in expected { XCTAssertTrue(actions.contains(action), "\(action) missing") }
    }

    func testRowsNameWhatIsUnlockedAndTheirSubmenusAct() {
        let lines = MenuBarSamples.typical.lines
        XCTAssertEqual(headers(lines), ["Unlocked", "Claude Code May Write To"])
        let all = rows(lines)
        let gh = try! XCTUnwrap(all.first { $0.title == "gh" })
        XCTAssertEqual(gh.subtitle, "Claude Code session in ~/workspace/dev-login · up to 6 h left")
        XCTAssertNil(gh.action)
        XCTAssertEqual(rows(gh.submenu).map(\.title), ["Lock"])
        let repo = try! XCTUnwrap(all.first { $0.title == "jan-arn/keyling" })
        XCTAssertEqual(rows(repo.submenu).map(\.title), ["Ask Again"])
        XCTAssertFalse(all.contains { $0.title == "Lock All" }, "one grant: its own Lock is enough")
        XCTAssertFalse(all.contains { $0.title.hasPrefix("Lock gh") || $0.title.hasPrefix("Ask Again for") })
    }

    func testWatchIsOneLine() {
        let all = rows(MenuBarSamples.typical.lines)
        let watch = all.filter { $0.title.contains("Watch") }
        XCTAssertEqual(watch.map(\.title), ["Watch"])
        XCTAssertEqual(watch.first?.subtitle, "All quiet · 3 checks off")
        XCTAssertEqual(watch.first?.action, .openWatch)
        XCTAssertFalse(all.contains { $0.title == "Mark All Seen" })
        let busy = rows(MenuBarSamples.busy.lines).first { $0.title == "Watch" }
        XCTAssertEqual(busy?.subtitle, "3 warnings · 3 checks off · banners paused until 09:30")
    }

    func testTheQueueComesFirst() {
        let lines = MenuBarSamples.busy.lines
        XCTAssertEqual(lines.first, .header("Waiting for You"))
        let all = rows(lines)
        XCTAssertEqual(all.first?.title, "Open a pull request in jan-arn/keyling from ui/menubar into main", "newest first")
        XCTAssertEqual(all.first?.subtitle?.components(separatedBy: "\n").first, "\u{201C}A calmer menu bar\u{201D}")
        let recent = try! XCTUnwrap(all.first { $0.title == "GitHub Actions, Last Hour" })
        XCTAssertEqual(rows(recent.submenu).map(\.subtitle), ["commented on jan-arn/keyling#46"])
    }

    func testQuietMenuIsShort() {
        let lines = MenuBarSamples.quiet.lines
        XCTAssertEqual(headers(lines), [])
        guard case .row(let first) = lines.first else { return XCTFail("no first row") }
        XCTAssertEqual(first.title, "All Locked")
        XCTAssertFalse(first.isEnabled)
        XCTAssertEqual(rows(lines).map(\.title), ["All Locked", "Watch", "Claude Code: Not Guarded", "Open Keyling", "Start at Login",
                                                  "Check for Updates…", "Quit Keyling"])
    }

    func testStatusInWords() {
        let now = MenuBarSamples.now
        func grant(_ left: TimeInterval) -> GrantInfo { MenuBarSamples.grant("gh", "a", left: left) }
        XCTAssertEqual(MenuBarGlyph.describe(grants: [], waiting: 0, hasAlert: false, pausedUntil: nil, now: now), "Keyling: locked")
        XCTAssertEqual(MenuBarGlyph.describe(grants: [grant(30 * 60), grant(9 * 60)], waiting: 2, hasAlert: true, pausedUntil: "09:30", now: now),
                       "Keyling: 2 unlocked, next locks in 9 min at most, 2 GitHub actions waiting for you, Watch has warnings, Watch banners paused until 09:30")
        XCTAssertEqual(MenuBarLock.long(3 * 3600), "3 h")
        XCTAssertEqual(MenuBarLock.long(90 * 60), "1 h 30 min")
    }

    func testTheGlyphFollowsTheFacts() {
        XCTAssertEqual(MenuBarSamples.quiet.glyph, MenuBarGlyph())
        XCTAssertEqual(MenuBarSamples.typical.glyph, MenuBarGlyph(unlocked: 1))
        XCTAssertEqual(MenuBarSamples.busy.glyph, MenuBarGlyph(unlocked: 2, isQueued: true, hasAlert: true, isPaused: true))
    }

    /// Each state must look different, not only be named differently.
    @MainActor
    func testEveryGlyphStateLooksDifferent() throws {
        let states = MenuBarGlyphRender.states.map(\.1)
        let pixels = try states.map { try MenuBarGlyphRender.bitmap($0.image, scale: 2).tiffRepresentation }
        XCTAssertEqual(Set(pixels).count, states.count)
        XCTAssertTrue(MenuBarGlyph().image.isTemplate)
        XCTAssertFalse(MenuBarGlyph(hasAlert: true).image.isTemplate, "red until the user opens Watch")
    }
}

@MainActor
enum MenuBarGlyphRender {
    static let states: [(String, MenuBarGlyph)] = [
        ("locked", MenuBarGlyph()),
        ("one", MenuBarGlyph(unlocked: 1)),
        ("three", MenuBarGlyph(unlocked: 3)),
        ("queued", MenuBarGlyph(isQueued: true)),
        ("queued+one", MenuBarGlyph(unlocked: 1, isQueued: true)),
        ("alert", MenuBarGlyph(hasAlert: true)),
        ("alert+queued", MenuBarGlyph(unlocked: 2, isQueued: true, hasAlert: true)),
        ("paused", MenuBarGlyph(isPaused: true)),
        ("paused+two", MenuBarGlyph(unlocked: 2, isPaused: true)),
    ]

    /// The glyph as the bar draws it: templates in the bar's text colour, on a light or dark bar.
    static func bitmap(_ icon: NSImage, scale: CGFloat, dark: Bool = false) throws -> NSBitmapImageRep {
        let size = icon.size
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(icon, in: NSRect(origin: .zero, size: size), dark: dark)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    static func draw(_ icon: NSImage, in rect: NSRect, dark: Bool) {
        let ink = dark ? NSColor.white : NSColor(white: 0.1, alpha: 1)
        let tinted = icon.isTemplate ? NSImage(size: icon.size, flipped: false) { r in
            icon.draw(in: r)
            ink.set()
            r.fill(using: .sourceAtop)
            return true
        } : icon
        tinted.draw(in: rect)
    }
}

/// PNGs of the status item and the menu for a look by eye. Skipped unless KEYLING_RENDER_DIR
/// names a folder: `KEYLING_RENDER_DIR=/tmp/k swift test --filter MenuBarRender`.
@MainActor
final class MenuBarRenderTests: XCTestCase {
    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["KEYLING_RENDER_DIR"] else { throw XCTSkip("set KEYLING_RENDER_DIR") }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Every state on a light and a dark bar, at 1x and 2x, in one sheet per scale.
    func testStatusItemSheet() throws {
        let dir = try folder()
        let cell = CGSize(width: 64, height: 40)
        for scale in [CGFloat(1), 2] {
            let size = CGSize(width: cell.width * CGFloat(MenuBarGlyphRender.states.count), height: cell.height * 2)
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            for (row, dark) in [false, true].enumerated() {
                let y = size.height - cell.height * CGFloat(row + 1)
                (dark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.92, alpha: 1)).setFill()
                NSRect(x: 0, y: y, width: size.width, height: cell.height).fill()
                for (column, (name, glyph)) in MenuBarGlyphRender.states.enumerated() {
                    let x = cell.width * CGFloat(column)
                    MenuBarGlyphRender.draw(glyph.image, in: NSRect(x: x + (cell.width - 18) / 2, y: y + 17, width: 18, height: 18), dark: dark)
                    let label = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 8),
                                                                              .foregroundColor: dark ? NSColor(white: 0.7, alpha: 1) : NSColor(white: 0.35, alpha: 1)])
                    label.draw(at: NSPoint(x: x + (cell.width - label.size().width) / 2, y: y + 3))
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("menubar-states@\(Int(scale))x.png"))
        }
    }

    /// A likeness of the NSMenu built from the same lines (AppKit cannot draw a menu off screen),
    /// with every submenu beside it.
    func testMenus() throws {
        let dir = try folder()
        for (name, facts) in [("typical", MenuBarSamples.typical), ("busy", MenuBarSamples.busy), ("quiet", MenuBarSamples.quiet)] {
            for dark in [false, true] {
                let view = MenuLikeness(lines: facts.lines)
                    .padding(16)
                    .background(dark ? Color(white: 0.1) : Color(white: 0.8))
                    .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.nsImage)
                let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("menu-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}

/// Approximates macOS 26's menu: 13 pt titles, 11 pt subtitles and headers, a symbol column.
private struct MenuLikeness: View {
    let lines: [MenuLine]

    private var submenus: [MenuRow] {
        lines.compactMap { if case .row(let row) = $0, !row.submenu.isEmpty { row } else { nil } }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Panel(lines: lines)
            if !submenus.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(submenus.enumerated()), id: \.offset) { _, row in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\u{25B8} " + row.title).font(.system(size: 10)).foregroundStyle(.secondary)
                            Panel(lines: row.submenu)
                        }
                    }
                }
            }
        }
    }

    private struct Panel: View {
        let lines: [MenuLine]
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    switch line {
                    case .separator:
                        Rectangle().fill(.primary.opacity(0.12)).frame(height: 1).padding(.horizontal, 12).padding(.vertical, 5)
                    case .header(let title):
                        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 2)
                    case .row(let row):
                        RowView(row: row)
                    }
                }
            }
            .padding(.vertical, 5)
            .frame(minWidth: 200, alignment: .leading)
            .fixedSize()
            .background(RoundedRectangle(cornerRadius: 10).fill(scheme == .dark ? Color(white: 0.2) : Color(white: 0.97)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
        }
    }

    private struct RowView: View {
        let row: MenuRow

        var body: some View {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).opacity(row.isOn ? 1 : 0).frame(width: 12).padding(.top, 2)
                if let symbol = row.symbol {
                    Image(systemName: symbol).font(.system(size: 13)).frame(width: 18).padding(.top, 1)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.system(size: 13))
                    if let subtitle = row.subtitle {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 16)
                if !row.submenu.isEmpty {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 3)
                }
            }
            .foregroundStyle(row.isEnabled ? .primary : .tertiary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
