import Foundation

/// One line of the Security screen's activity log, merged from secrets.log, proxy.log and Watch.
/// The logs never hold token values; lines are redacted again anyway before they are shown.
struct ActivityEntry: Identifiable, Equatable {
    enum Source: String, CaseIterable, Identifiable {
        case requests, secrets, fills, watch
        var id: String { rawValue }
        var label: String {
            switch self {
            case .requests: "Requests"
            case .secrets: "Secret uses"
            case .fills: "Fills"
            case .watch: "Watch"
            }
        }
    }

    var id: String
    var date: Date
    var source: Source
    /// The short name in front of the row: the secret for requests and uses, else the kind.
    var tag: String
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
        let source: ActivityEntry.Source = action.hasPrefix("fill ") ? .fills : .secrets
        let title = source == .fills ? "\(id): \(action)" : action.isEmpty ? id : action
        return ActivityEntry(id: "s\(index)", date: date, source: source, tag: source == .fills ? "Fill" : id,
                             title: WatchRedact.text(title),
                             detail: by.isEmpty ? id : "\(id) · by \(by)")
    }

    /// `2026-11-05T20:36:08Z  pid=16716  claude-code  GET  /repos/a/b  200  read  profile=gh  id=gh`.
    /// Lines from before the log named the secret show "proxy".
    static func parseProxyLine(_ line: String, index: Int) -> ActivityEntry? {
        guard let e = ProxyLogEntry.parse(line) else { return nil }
        let pid = line.components(separatedBy: "  ")[1]
        let caller = e.caller == "claude-code" ? "Claude Code" : e.caller
        let profile = e.profile.flatMap { $0 == e.id ? nil : $0 }
        let detail = [String(e.status), "rule \(e.rule)", profile, caller, pid].compactMap { $0 }.joined(separator: " · ")
        return ActivityEntry(id: "p\(index)", date: e.date, source: .requests, tag: e.id ?? e.profile ?? "proxy",
                             title: WatchRedact.text("\(e.method) \(e.path)"), detail: detail, warning: e.refused)
    }

    static func watchEntry(_ e: WatchEvent) -> ActivityEntry {
        ActivityEntry(id: "w\(e.id)", date: e.lastDate ?? e.date, source: .watch, tag: "Watch", title: e.title,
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
