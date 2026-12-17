import Foundation

/// Homebrew as an install channel. Stealer campaigns in 2025-26 used cloned brew.sh pages,
/// malicious taps, and tools in /opt/homebrew/bin swapped for their own (the pyenv case).
/// Everything here is read from files; Watch never runs brew.
enum WatchBrew {
    /// Homebrew prefixes on this Mac: /opt/homebrew, and /usr/local when Homebrew lives there.
    static func prefixes(files: WatchFileSource) -> [String] {
        var out: [String] = []
        if files.list("/opt/homebrew/Cellar") != nil || files.list("/opt/homebrew/bin") != nil && files.list("/opt/homebrew/Library") != nil {
            out.append("/opt/homebrew")
        }
        if files.list("/usr/local/Cellar") != nil || files.list("/usr/local/Homebrew") != nil { out.append("/usr/local") }
        return out
    }

    /// Where taps live: next to brew in /opt/homebrew, in the separate repository under /usr/local.
    static func tapsDir(prefix: String) -> String {
        prefix == "/usr/local" ? "/usr/local/Homebrew/Library/Taps" : prefix + "/Library/Taps"
    }

    /// brew.env files (brew reads them on every run) and the `brew trust` store.
    static func configPaths(home: String) -> [String] {
        [home + "/.homebrew/brew.env", "/etc/homebrew/brew.env", "/opt/homebrew/etc/homebrew/brew.env", "/usr/local/etc/homebrew/brew.env",
         home + "/.homebrew/trust.json", home + "/.config/homebrew/trust.json"]
    }

    /// Folders whose mtime moves when a tap or a bin entry is added: checked by stat every 10 s.
    static func pollPaths() -> [String] {
        var out: [String] = []
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let taps = tapsDir(prefix: prefix)
            out += [prefix + "/bin", taps]
            out += ((try? FileManager.default.contentsOfDirectory(atPath: taps)) ?? []).sorted().map { taps + "/" + $0 }
        }
        return out
    }

    // MARK: Taps and trust

    /// `user/repo` for each `Taps/user/homebrew-repo`, without the official homebrew/* taps.
    static func tapLines(prefix: String, files: WatchFileSource) -> [String] {
        let dir = tapsDir(prefix: prefix)
        var out: [String] = []
        for user in files.list(dir) ?? [] {
            let u = (user as NSString).lastPathComponent
            guard !u.hasPrefix("."), u.lowercased() != "homebrew" else { continue }
            for repo in files.list(user) ?? [] {
                var r = (repo as NSString).lastPathComponent
                guard !r.hasPrefix(".") else { continue }
                if r.hasPrefix("homebrew-") { r.removeFirst("homebrew-".count) }
                out.append("\(u)/\(r)".lowercased())
            }
        }
        return out.sorted()
    }

    /// `trusted formula mobile-dev-inc/tap/maestro`, one line per entry of trust.json.
    static func trustLines(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let kinds = ["trustedtaps": "tap", "trustedformulae": "formula", "trustedcasks": "cask", "trustedcommands": "command"]
        var out: [String] = []
        for (key, kind) in kinds.sorted(by: { $0.key < $1.key }) {
            for name in (json[key] as? [Any] ?? []).compactMap({ $0 as? String }) { out.append("trusted \(kind) \(name)") }
        }
        return out.sorted()
    }

    /// The names in trust lines, e.g. "mobile-dev-inc/tap/maestro".
    static func trustedName(_ line: String) -> String {
        line.split(separator: " ", maxSplits: 2).dropFirst(2).first.map(String.init) ?? line
    }

    // MARK: Hardening (brew.env)

    /// KEY → value of a brew.env file (`KEY=value`, optional `export` and quotes, # comments).
    static func envValues(_ data: Data) -> [String: String] {
        var out: [String: String] = [:]
        for line in WatchAutostart.lines(data) where !line.hasPrefix("#") {
            var l = line
            if l.hasPrefix("export ") { l.removeFirst(7) }
            guard let eq = l.firstIndex(of: "=") else { continue }
            let key = l[..<eq].trimmingCharacters(in: .whitespaces)
            var value = l[l.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let f = value.first, f == "\"" || f == "'", value.last == f { value = String(value.dropFirst().dropLast()) }
            out[key] = value
        }
        return out
    }

    struct HardeningIssue: Equatable {
        /// Stable, for the baseline.
        var id: String
        /// What to do, with the exact line.
        var fix: String
    }

    /// What is missing from Homebrew's hardening, given each brew.env file's contents (path →
    /// data; absent files left out). Tap trust must not be switched off anywhere; casks must
    /// need a checksum and `brew install` must not upgrade on its own.
    static func hardeningIssues(_ envFiles: [String: Data], home: String) -> [HardeningIssue] {
        var merged: [String: String] = [:]
        var trustOffIn: [String] = []
        for (path, data) in envFiles.sorted(by: { $0.key < $1.key }) {
            let values = envValues(data)
            merged.merge(values) { _, new in new }
            if values["HOMEBREW_NO_REQUIRE_TAP_TRUST"] != nil { trustOffIn.append(path) }
        }
        let userFile = home + "/.homebrew/brew.env"
        var out: [HardeningIssue] = []
        for path in trustOffIn {
            out.append(HardeningIssue(id: "tap-trust-off:" + path,
                                      fix: "Remove the line HOMEBREW_NO_REQUIRE_TAP_TRUST from \(path): it lets brew load formulae from any tap without `brew trust`."))
        }
        if !(merged["HOMEBREW_CASK_OPTS"] ?? "").contains("--require-sha") {
            out.append(HardeningIssue(id: "cask-require-sha", fix: "Add the line HOMEBREW_CASK_OPTS=--require-sha to \(userFile), so casks without a checksum are refused."))
        }
        if (merged["HOMEBREW_NO_INSTALL_UPGRADE"] ?? "").isEmpty {
            out.append(HardeningIssue(id: "no-install-upgrade", fix: "Add the line HOMEBREW_NO_INSTALL_UPGRADE=1 to \(userFile), so `brew install` never upgrades something on its own."))
        }
        return out
    }

    /// One info event when issues appear that weren't there at the last check; none for the
    /// same issues again (no daily nag) and none when they are fixed.
    static func hardeningEvent(issues: [HardeningIssue], previous: [String]?, now: Date = Date()) -> WatchEvent? {
        let known = Set(previous ?? [])
        let fresh = issues.filter { !known.contains($0.id) }
        guard !fresh.isEmpty else { return nil }
        return WatchEvent(date: now, detector: .installs, severity: .info,
                          title: fresh.count == 1 ? "Homebrew hardening is not set" : "Homebrew hardening is not set (\(fresh.count) things)",
                          detail: fresh.map(\.fix).joined(separator: " "))
    }

    // MARK: bin folder

    /// What a bin entry is, without its version: `cellar:node`, `cask:adb`, `prefix:/opt/homebrew/share/…`,
    /// `app:/Applications/…`, `outside:<target>` or `file`. A brew upgrade keeps the same text.
    static func describeEntry(_ entry: WatchFileEntry, in dir: String, prefix: String) -> String? {
        switch entry {
        case .file: return "file"
        case .link(let target):
            let absolute = target.hasPrefix("/") ? target : (dir as NSString).appendingPathComponent(target)
            let path = normalize(absolute)
            for (folder, label) in [("/Cellar/", "cellar"), ("/Caskroom/", "cask")] where path.hasPrefix(prefix + folder) {
                let name = path.dropFirst(prefix.count + folder.count).split(separator: "/").first.map(String.init) ?? ""
                return "\(label):\(name)"
            }
            if path.hasPrefix(prefix + "/") { return "prefix:" + WatchRules.versionWildcard(path) }
            if path.hasPrefix("/Applications/") { return "app:" + WatchRules.versionWildcard(path) }
            return "outside:" + path
        case .directory, .missing: return nil
        }
    }

    /// `.` and `..` removed by text only (no symlinks followed, nothing read from disk).
    static func normalize(_ path: String) -> String {
        var out: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == ".." { _ = out.popLast(); continue }
            out.append(part)
        }
        return "/" + out.joined(separator: "/")
    }

    static func binEntries(prefix: String, files: WatchFileSource) -> [String: String]? {
        let dir = prefix + "/bin"
        guard let entries = files.list(dir) else { return nil }
        var out: [String: String] = [:]
        for path in entries {
            if let d = describeEntry(files.entry(path), in: dir, prefix: prefix) { out[(path as NSString).lastPathComponent] = d }
        }
        return out
    }

    struct BinChange: Equatable {
        var name: String
        var before: String?
        var now: String
        var severity: WatchSeverity
        /// A Homebrew tool now runs something else: the pyenv-replacement pattern.
        var replaced: Bool
    }

    /// Changes worth a word. Installs, uninstalls and upgrades (same formula) say nothing.
    static func binChanges(old: [String: String], new: [String: String]) -> [BinChange] {
        var out: [BinChange] = []
        let managed = { (d: String?) in d.map { $0.hasPrefix("cellar:") || $0.hasPrefix("cask:") || $0.hasPrefix("prefix:") || $0.hasPrefix("app:") } ?? false }
        let kegged = { (d: String?) in d.map { $0.hasPrefix("cellar:") || $0.hasPrefix("cask:") } ?? false }
        for (name, now) in new.sorted(by: { $0.key < $1.key }) where old[name] != now {
            let before = old[name]
            // The prefix belongs to the user: a Cellar link turned into a link elsewhere in it
            // (or into /Applications) is the replacement pattern too.
            if kegged(before), !kegged(now) {
                out.append(BinChange(name: name, before: before, now: now, severity: .alert, replaced: true))
            } else if managed(now) {
                if before != nil { out.append(BinChange(name: name, before: before, now: now, severity: .info, replaced: false)) }
            } else if now == "file" {
                // A file where a link was, or a new file brew didn't put there.
                out.append(BinChange(name: name, before: before, now: now, severity: .alert, replaced: before != nil))
            } else {
                out.append(BinChange(name: name, before: before, now: now, severity: .alert, replaced: managed(before) || before == "file"))
            }
        }
        return out
    }

    static func event(for c: BinChange, prefix: String, now: Date = Date()) -> WatchEvent {
        let path = prefix + "/bin/" + c.name
        let target = c.now.hasPrefix("outside:") ? String(c.now.dropFirst(8)) : nil
        if c.severity == .info {
            return WatchEvent(date: now, detector: .installs, severity: .info, title: "\(c.name) in Homebrew now comes from \(c.now)",
                              detail: "\(path) was \(c.before ?? "not there"). Still inside Homebrew.", file: path)
        }
        let what = target.map { "now points to \($0), outside Homebrew" }
            ?? (c.now == "file" ? "is now a plain file, not a link into Homebrew" : "now points to \(c.now.drop { $0 != ":" }.dropFirst()), no longer into Homebrew's Cellar")
        return WatchEvent(date: now, detector: .installs, severity: .alert,
                          title: c.replaced ? "\(c.name) in Homebrew was replaced" : "New program in Homebrew's bin folder: \(c.name)",
                          detail: "\(path) \(what). Every terminal that runs \(c.name) runs this instead. If you didn't do it, run `brew reinstall` for it"
                              + (c.replaced ? "" : " or delete it") + " and don't type your password into anything it opens.",
                          file: path,
                          suggestedRule: WatchRule(detector: .installs, program: path, argumentsContain: [c.now], note: "change I made"),
                          critical: c.replaced)
    }
}

/// One directory entry as lstat sees it.
enum WatchFileEntry: Equatable {
    case file, directory, missing
    case link(String)
}
