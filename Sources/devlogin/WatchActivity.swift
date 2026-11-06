import Foundation

/// One line of the Security screen's activity log, merged from secrets.log, proxy.log and Watch.
/// The logs never hold token values; lines are redacted again anyway before they are shown.
struct ActivityEntry: Identifiable, Equatable {
    enum Source: String, CaseIterable, Identifiable {
        case gh, fills, secrets, watch
        var id: String { rawValue }
        var label: String {
            switch self {
            case .gh: "gh"
            case .fills: "Fills"
            case .secrets: "Other secrets"
            case .watch: "Watch"
            }
        }
        /// The one-word tag in front of each row.
        var tag: String {
            switch self {
            case .gh: "gh"
            case .fills: "Fill"
            case .secrets: "Secret"
            case .watch: "Watch"
            }
        }
    }

    var id: String
    var date: Date
    var source: Source
    var title: String
    var detail: String
    var warning = false

    func matches(_ search: String) -> Bool {
        search.isEmpty || title.localizedCaseInsensitiveContains(search) || detail.localizedCaseInsensitiveContains(search)
    }
}

enum ActivityLog {
    static var secretsLogPath: String {
        let folder = DebugSeams.harness ? Support.folder : Home.url.appendingPathComponent("Library/Logs/DevLogin")
        return folder.appendingPathComponent("secrets.log").path
    }

    private static let iso = ISO8601DateFormatter()

    /// `2026-11-05T20:36:00Z  gh  gh pr view  by: Claude Code ← zsh`
    static func parseSecretsLine(_ line: String, index: Int) -> ActivityEntry? {
        let parts = line.components(separatedBy: "  ")
        guard parts.count >= 3, let date = iso.date(from: parts[0]) else { return nil }
        let id = parts[1]
        let rest = parts.dropFirst(2)
        let by = rest.last(where: { $0.hasPrefix("by: ") }).map { String($0.dropFirst(4)) } ?? ""
        let action = rest.filter { !$0.hasPrefix("by: ") }.joined(separator: "  ")
        let source: ActivityEntry.Source = action.hasPrefix("fill ") ? .fills : id == "gh" ? .gh : .secrets
        let title = source == .fills ? "\(id): \(action)" : action.isEmpty ? id : action
        return ActivityEntry(id: "s\(index)", date: date, source: source, title: WatchRedact.text(title),
                             detail: by.isEmpty ? id : "\(id) · by \(by)")
    }

    /// `2026-11-05T20:36:08Z  pid=16716  claude-code  GET  /repos/a/b  200  read`
    static func parseProxyLine(_ line: String, index: Int) -> ActivityEntry? {
        let parts = line.components(separatedBy: "  ")
        guard parts.count >= 7, let date = iso.date(from: parts[0]) else { return nil }
        let status = Int(parts[5]) ?? 0
        let caller = parts[2] == "claude-code" ? "Claude Code" : parts[2]
        return ActivityEntry(id: "p\(index)", date: date, source: .gh, title: WatchRedact.text("\(parts[3]) \(parts[4])"),
                             detail: "\(status) · rule \(parts[6]) · \(caller) · \(parts[1])",
                             warning: status == 403 || status == 421 || status == 0)
    }

    static func watchEntry(_ e: WatchEvent) -> ActivityEntry {
        ActivityEntry(id: "w\(e.id)", date: e.lastDate ?? e.date, source: .watch, title: e.title,
                      detail: e.detail + (e.count > 1 ? " (\(e.count)×)" : ""), warning: e.severity == .alert)
    }

    /// The newest entries of every source, newest first. Each file is read from its last 64 KB.
    static func load(events: [WatchEvent], limit: Int = 400) -> [ActivityEntry] {
        var out: [ActivityEntry] = []
        for (i, line) in ProxyLog.tail(limit).enumerated() {
            if let e = parseProxyLine(line, index: i) { out.append(e) }
        }
        for (i, line) in ProxyLog.tail(limit, path: secretsLogPath).enumerated() {
            if let e = parseSecretsLine(line, index: i) { out.append(e) }
        }
        out += events.map(watchEntry)
        return Array(out.sorted { $0.date > $1.date }.prefix(limit))
    }
}
