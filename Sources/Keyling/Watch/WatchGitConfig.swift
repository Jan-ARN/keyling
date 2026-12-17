import Foundation

/// A checkout's git config as git itself reads it: with `[include]` and `[includeIf]` followed,
/// `config.worktree` applied, and git's own quoting and case rules. Only the repo's scopes count
/// (local and worktree, and what they include); the user's global and the system config are
/// watched as files of their own.
enum WatchGitConfig {
    static let timeoutSeconds = 5.0
    /// Longer than the full pass (`Watcher.fullPassSeconds` plus its leeway), so a pass reuses the
    /// last answer unless a config file's stat moved. Only a file an include names but that did
    /// not exist yet waits this long to be seen.
    static let cacheSeconds: TimeInterval = 900

    /// Lines like `core.fsmonitor = /tmp/x` for each entry that makes git run a program, or nil
    /// when git could not tell (timeout, a repo git refuses).
    static func lines(checkout: String) -> [String]? {
        let now = Date()
        cache.lock.lock()
        let cached = cache.entries[checkout]
        cache.lock.unlock()
        if let cached, now.timeIntervalSince(cached.date) < cacheSeconds, WatchStat.signature(cached.files) == cached.signature {
            return cached.lines
        }
        // A failure is remembered too: an include that names a FIFO would hold up every look by the timeout.
        guard let output = run(checkout) else {
            let files = [checkout + "/.git", checkout + "/.git/config", checkout + "/.git/config.worktree"]
            cache.lock.lock()
            cache.entries[checkout] = .init(date: now, files: files, signature: WatchStat.signature(files), lines: nil)
            cache.lock.unlock()
            return nil
        }
        let records = parse(output)
        // An included file can change without `.git/config` changing; the next run sees it by its stat.
        let files = Array(Set([checkout + "/.git", checkout + "/.git/config", checkout + "/.git/config.worktree"]
                              + records.map { origin($0.origin, checkout: checkout) })).sorted()
        let found = records.filter { runsProgram($0.key, value: $0.value) }.map { $0.key + " = " + $0.value }
        cache.lock.lock()
        cache.entries[checkout] = .init(date: now, files: files, signature: WatchStat.signature(files), lines: found)
        cache.lock.unlock()
        return found
    }

    private final class Cache: @unchecked Sendable {
        struct Entry { var date: Date; var files: [String]; var signature: [String]; var lines: [String]? }
        let lock = NSLock()
        var entries: [String: Entry] = [:]
    }

    private static let cache = Cache()

    /// `git config --list` only reads files: unlike status or checkout it starts no fsmonitor,
    /// hook or filter, so it runs without the sandbox. Nothing of ours reaches it: no global or
    /// system config, no GIT_CONFIG_* from our environment, no repo above the checkout.
    static func run(_ checkout: String) -> Data? {
        git(checkout, ["config", "--list", "--null", "--includes", "--show-scope", "--show-origin"])
    }

    /// git in `checkout` with none of the user's or our environment, killed after `timeoutSeconds`.
    /// Only for commands that read, and start nothing the repo's config names.
    static func git(_ checkout: String, _ args: [String]) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: SafeGit.tool)
        p.arguments = ["--no-pager", "-C", checkout] + args
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
                         "GIT_CEILING_DIRECTORIES": (checkout as NSString).deletingLastPathComponent, "GIT_NO_REPLACE_OBJECTS": "1"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return p.terminationReason == .exit && p.terminationStatus == 0 ? data : nil
    }

    struct Record: Equatable {
        var scope: String
        var origin: String
        var key: String
        var value: String
    }

    /// `--null --show-scope --show-origin` output: `scope NUL origin NUL key LF value NUL` per
    /// entry, without the LF for a key that has no value. Only the repo's own scopes are kept.
    static func parse(_ data: Data) -> [Record] {
        let fields = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        var out: [Record] = []
        var i = 0
        while i + 2 < fields.count {
            let pair = fields[i + 2].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let record = Record(scope: fields[i], origin: fields[i + 1], key: String(pair[0]), value: pair.count == 2 ? String(pair[1]) : "")
            if record.scope == "local" || record.scope == "worktree" { out.append(record) }
            i += 3
        }
        return out
    }

    /// The file an entry came from, as an absolute path. git prints the main checkout's own
    /// files relative to it (`file:.git/config`).
    static func origin(_ origin: String, checkout: String) -> String {
        let path = origin.hasPrefix("file:") ? String(origin.dropFirst(5)) : origin
        return ((path.hasPrefix("/") ? path : checkout + "/" + path) as NSString).standardizingPath
    }

    /// Keys that make git start a program, as `section.key`, or `section.*.key` under a subsection.
    static let programKeys: Set = [
        "core.fsmonitor", "core.pager", "core.editor", "core.sshcommand", "core.hookspath", "core.askpass", "core.gitproxy",
        "core.alternaterefscommand", "sequence.editor", "diff.external", "credential.helper", "gpg.program", "include.path",
        "uploadpack.packobjectshook", "filter.*.clean", "filter.*.smudge", "filter.*.process", "diff.*.textconv", "diff.*.command",
        "merge.*.driver", "mergetool.*.cmd", "difftool.*.cmd", "credential.*.helper", "gpg.*.program", "gpg.*.defaultkeycommand",
        "includeif.*.path", "remote.*.uploadpack", "remote.*.receivepack",
    ]

    static let booleans: Set = ["true", "false", "yes", "no", "on", "off", "1", "0", ""]

    /// `key` as git prints it: section and name lowercased, a subsection (which may hold dots)
    /// in between as written.
    static func runsProgram(_ key: String, value: String) -> Bool {
        guard let first = key.firstIndex(of: "."), let last = key.lastIndex(of: ".") else { return false }
        let section = key[..<first].lowercased(), name = key[key.index(after: last)...].lowercased()
        let hasSubsection = first != last
        switch section {
        case "alias": return value.hasPrefix("!")
        case "pager": return !booleans.contains(value.lowercased())
        case "submodule" where name == "update": return value.hasPrefix("!")
        // A boolean fsmonitor is git's own daemon; any other value is a program.
        case "core" where name == "fsmonitor": return !booleans.contains(value.lowercased())
        default: return programKeys.contains(hasSubsection ? "\(section).*.\(name)" : "\(section).\(name)")
        }
    }
}
