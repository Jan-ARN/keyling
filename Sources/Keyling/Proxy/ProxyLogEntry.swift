import Foundation

/// One parsed proxy.log line, for the per-secret "Recent requests" card.
struct ProxyLogEntry: Equatable {
    var date: Date
    var caller: String
    var method: String
    var path: String
    var status: Int
    var rule: String
    /// nil on lines written before the log named the profile and secret.
    var profile: String?
    var id: String?

    var refused: Bool { status == 403 || status == 421 || status == 0 || status >= 500 }

    private static let iso = ISO8601DateFormatter()

    /// `2026-11-06T00:27:06Z  pid=68100  human  POST  /graphql  200  graphql-read  profile=gh  id=gh`.
    /// The tags are read only from the fields after the rule, so a path can't pose as one.
    static func parse(_ line: String) -> ProxyLogEntry? {
        let parts = line.components(separatedBy: "  ")
        guard parts.count >= 7, let date = iso.date(from: parts[0]) else { return nil }
        let tags = parts.dropFirst(7)
        func tag(_ name: String) -> String? {
            let value = tags.last(where: { $0.hasPrefix(name + "=") }).map { String($0.dropFirst(name.count + 1)) }
            return value == "-" || value?.isEmpty == true ? nil : value
        }
        return ProxyLogEntry(date: date, caller: parts[2], method: parts[3], path: parts[4],
                             status: Int(parts[5]) ?? 0, rule: parts[6], profile: tag("profile"), id: tag("id"))
    }
}

/// Consecutive identical requests folded into one row: "POST /graphql ×12".
struct ProxyLogRun: Identifiable, Equatable {
    var id: Int
    /// The newest request of the run; the others are older copies of it.
    var entry: ProxyLogEntry
    var count: Int
}

enum ProxyLogDigest {
    /// Entries for one secret, newest first, with runs of the same method, path, status and rule
    /// collapsed. A refusal never hides inside a run of successes: status and rule are part of the key.
    /// `untagged` counts older lines that can't be attributed to any secret.
    static func runs(lines: [String], secretID: String, limit: Int) -> (runs: [ProxyLogRun], untagged: Int) {
        var runs: [ProxyLogRun] = []
        var untagged = 0
        for entry in lines.reversed().compactMap(ProxyLogEntry.parse) {
            guard let id = entry.id else {
                if entry.profile == nil { untagged += 1 }
                continue
            }
            guard id == secretID else { continue }
            if var run = runs.last, sameRequest(run.entry, entry) {
                run.count += 1
                runs[runs.count - 1] = run
            } else {
                guard runs.count < limit else { break }
                runs.append(ProxyLogRun(id: runs.count, entry: entry, count: 1))
            }
        }
        return (runs, untagged)
    }

    private static func sameRequest(_ a: ProxyLogEntry, _ b: ProxyLogEntry) -> Bool {
        a.method == b.method && a.path == b.path && a.status == b.status && a.rule == b.rule && a.caller == b.caller
    }
}
