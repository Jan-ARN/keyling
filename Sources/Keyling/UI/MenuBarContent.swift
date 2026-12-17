import Foundation

/// Everything the menu bar shows, gathered once per open so the menu is built from plain data:
/// tests and render checks need no agent, Watch or login service.
struct MenuBarFacts {
    var grants: [GrantInfo] = []
    var repos: [RepoApproval] = []
    var queue: [QueueEntry] = []
    var unseenAlerts = 0
    /// An alert the user has not looked at since they last opened Watch: the icon turns red.
    var needsAttention = false
    var checksOff = 0
    /// "09:30" while Watch's banners are paused.
    var bannersPausedUntil: String?
    var claudeMode: ClaudeSetup.Mode = .off
    var codeFolders: [String] = []
    var startsAtLogin = false
    var updates: [UpdateCenter.MenuEntry] = []
    var now = Date()

    var waiting: [QueueEntry] { queue.filter(\.isWaiting) }

    var glyph: MenuBarGlyph {
        MenuBarGlyph(unlocked: grants.count, isQueued: !waiting.isEmpty, hasAlert: needsAttention, isPaused: bannersPausedUntil != nil)
    }

    var status: String {
        MenuBarGlyph.describe(grants: grants, waiting: waiting.count, hasAlert: needsAttention, pausedUntil: bannersPausedUntil, now: now)
    }

    /// Top to bottom: what waits for the user, what is unlocked, where Claude Code may write,
    /// Watch and the Claude Code guard, then the app.
    var lines: [MenuLine] {
        var lines = queueLines + accessLines + repoLines
        lines.append(.separator)
        lines += watchLines
        lines.append(.row(ClaudeCodeModeItem.row(claudeMode, codeFolders: codeFolders)))
        lines.append(.separator)
        lines.append(.row(MenuRow(title: "Open Keyling", action: .openKeyling)))
        lines.append(.row(MenuRow(title: "Start at Login", action: .toggleLogin, isOn: startsAtLogin)))
        for entry in updates {
            lines.append(.row(MenuRow(title: entry.title, subtitle: entry.subtitle, symbol: entry.dot ? "arrow.down.circle.fill" : nil,
                                      action: .update(checks: entry.checks))))
        }
        lines.append(.separator)
        lines.append(.row(MenuRow(title: "Quit Keyling", action: .quit)))
        return lines
    }

    /// Each waiting action with Approve and Reject in its submenu, Approve All below them, and
    /// the last hour's results folded into one row.
    private var queueLines: [MenuLine] {
        let waiting = waiting
        let recent = queue.filter { ($0.outcome?.at.timeIntervalSince(now) ?? -.infinity) > -3600 }.suffix(5)
        var lines: [MenuLine] = []
        if !waiting.isEmpty {
            lines.append(.header("Waiting for You"))
            for entry in waiting.reversed() {
                let quote = entry.intent.text.map { "\u{201C}\($0)\u{201D}" }
                lines.append(.row(MenuRow(
                    title: Self.capitalized(entry.intent.summary),
                    subtitle: [quote, QueueText.asked(entry, now: now)].compactMap { $0 }.joined(separator: "\n"),
                    symbol: entry.intent.symbolName,
                    submenu: [
                        .row(MenuRow(title: "Approve…", symbol: "checkmark", action: .approve([entry.id]))),
                        .row(MenuRow(title: "Reject", symbol: "xmark", action: .reject([entry.id]))),
                    ])))
            }
            if waiting.count > 1 {
                lines.append(.row(MenuRow(title: "Approve All \(waiting.count)…", subtitle: "One Touch ID for all of them",
                                          symbol: "checkmark.circle", action: .approve(waiting.map(\.id)))))
            }
        }
        if !recent.isEmpty {
            let results = recent.reversed().map { entry in
                MenuLine.row(MenuRow(title: Self.capitalized(entry.intent.summary), subtitle: QueueText.state(entry), symbol: entry.intent.symbolName))
            }
            lines.append(.row(MenuRow(title: "GitHub Actions, Last Hour", symbol: "clock.arrow.circlepath", submenu: Array(results))))
        }
        if !lines.isEmpty { lines.append(.separator) }
        return lines
    }

    private var accessLines: [MenuLine] {
        guard !grants.isEmpty else {
            return [.row(MenuRow(title: "All Locked", subtitle: "Touch ID on each caller's first use", symbol: "lock.fill"))]
        }
        var lines: [MenuLine] = [.header("Unlocked")]
        for grant in grants.sorted(by: { $0.until < $1.until }) {
            let left = MenuBarLock.long(grant.until.timeIntervalSince(now))
            lines.append(.row(MenuRow(title: grant.id, subtitle: "\(grant.label) · up to \(left) left", symbol: "lock.open",
                                      submenu: [.row(MenuRow(title: "Lock", symbol: "lock", action: .lock(id: grant.id, grantee: grant.grantee)))])))
        }
        if grants.count > 1 { lines.append(.row(MenuRow(title: "Lock All", symbol: "lock", action: .lockAll))) }
        return lines
    }

    private var repoLines: [MenuLine] {
        guard !repos.isEmpty else { return [] }
        let time = DateFormatter()
        time.timeStyle = .short
        return [.header("Claude Code May Write To")] + repos.map { approval in
            .row(MenuRow(title: approval.repo, subtitle: "\(approval.id) · until \(time.string(from: approval.until))", symbol: "square.and.pencil",
                         submenu: [.row(MenuRow(title: "Ask Again", symbol: "arrow.uturn.backward",
                                                action: .askAgain(id: approval.id, repo: approval.repo)))]))
        }
    }

    /// One line for Watch: its alerts, switched-off checks and paused banners; the details are in
    /// the Watch screen it opens.
    private var watchLines: [MenuLine] {
        let alerts = unseenAlerts == 0 ? "All quiet" : Plural.count(unseenAlerts, "warning")
        let off = checksOff > 0 ? Plural.count(checksOff, "check") + " off" : nil
        let paused = bannersPausedUntil.map { "banners paused until \($0)" }
        var lines: [MenuLine] = [.row(MenuRow(title: "Watch", subtitle: [alerts, off, paused].compactMap { $0 }.joined(separator: " · "),
                                              symbol: unseenAlerts > 0 ? "exclamationmark.triangle" : "eye", action: .openWatch))]
        if unseenAlerts > 0 { lines.append(.row(MenuRow(title: "Mark All Seen", symbol: "envelope.open", action: .markAllSeen))) }
        return lines
    }

    static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
}

enum MenuLine: Equatable {
    case header(String)
    case row(MenuRow)
    case separator
}

/// A menu item: enabled when it has an action or a submenu, greyed otherwise.
struct MenuRow: Equatable {
    var title: String
    var subtitle: String?
    /// An SF Symbol.
    var symbol: String?
    var action: MenuAction?
    var isOn = false
    var submenu: [MenuLine] = []

    var isEnabled: Bool { action != nil || !submenu.isEmpty }
}

enum MenuAction: Equatable {
    case approve([Int])
    case reject([Int])
    case lock(id: String, grantee: String)
    case lockAll
    case askAgain(id: String, repo: String)
    case openWatch
    case markAllSeen
    case openKeyling
    case toggleLogin
    /// UpdateCenter's entries: check now, or show the update in progress or on offer.
    case update(checks: Bool)
    case quit
}
