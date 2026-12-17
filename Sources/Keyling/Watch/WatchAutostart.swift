import CoreServices
import Foundation

/// What Watch remembers between runs: autostart files, the crontab and the safety switches.
/// Shell startup files and the crontab are kept as per-line hashes, never as text, because people
/// put tokens in their .zshrc.
struct WatchBaseline: Codable, Equatable {
    struct FileState: Codable, Equatable {
        var hash: String
        /// For launchd plists: what it starts.
        var program: [String]? = nil
        /// For text files: SHA-256 of each non-empty line.
        var lineHashes: [String]? = nil
    }

    var recorded = false
    /// Dev-tool hooks (WatchDevHooks) came later: their first look records silently too.
    var devHooksRecorded: Bool? = nil
    /// WatchDevHooks.baselineVersion the dev-hook entries were recorded with; below it, the
    /// kinds that came later record silently once.
    var devHooksVersion: Int? = nil
    /// Homebrew bin entries per prefix: name → what it is (WatchBrew.describeEntry). Paths only.
    var brewBin: [String: [String: String]]? = nil
    /// Homebrew hardening issues already reported (ids), so they are said once.
    var brewHardening: [String]? = nil
    /// `~/.npmrc` held a token at the last look, so the note is made once, not daily.
    var npmToken: Bool? = nil
    /// MCP servers already noted for running an unpinned package.
    var unpinnedMCP: [String]? = nil
    var files: [String: FileState] = [:]
    var switches: [String: WatchSwitchState] = [:]
}

/// A change Watch found in an autostart place.
struct WatchAutostartChange: Equatable {
    enum Kind: Equatable { case added, changed, removed }
    var kind: Kind
    var path: String
    var hash: String
    /// The program a plist starts, or the added lines of a text file (already redacted).
    var shows: [String]
    var isText: Bool
}

protocol WatchFileSource {
    func list(_ dir: String) -> [String]?
    func read(_ path: String) -> Data?
    /// The entry itself (lstat): a link is not followed.
    func entry(_ path: String) -> WatchFileEntry
}

extension WatchFileSource {
    func entry(_ path: String) -> WatchFileEntry { read(path) != nil ? .file : list(path) != nil ? .directory : .missing }
}

struct SystemFileSource: WatchFileSource {
    func entry(_ path: String) -> WatchFileEntry {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .missing }
        switch info.st_mode & S_IFMT {
        case S_IFLNK:
            var buffer = [CChar](repeating: 0, count: 4096)
            let n = readlink(path, &buffer, buffer.count - 1)
            guard n > 0 else { return .missing }
            return .link(String(decoding: buffer.prefix(n).map { UInt8(bitPattern: $0) }, as: UTF8.self))
        case S_IFREG: return .file
        case S_IFDIR: return .directory
        default: return .missing
        }
    }

    func list(_ dir: String) -> [String]? {
        (try? FileManager.default.contentsOfDirectory(atPath: dir))?.map { (dir as NSString).appendingPathComponent($0) }
    }

    func read(_ path: String) -> Data? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size < 4 << 20 else { return nil }
        return FileManager.default.contents(atPath: path)
    }
}

enum WatchAutostart {
    static func launchDirs(home: String) -> [String] {
        [home + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"]
    }

    /// The per-user login-items database, when it is readable.
    static func btmDir(home: String) -> String { home + "/Library/Application Support/com.apple.backgroundtaskmanagementagent" }

    static func rcFiles(home: String) -> [String] {
        [".zshrc", ".zprofile", ".zshenv", ".zlogin", ".bash_profile", ".bashrc", ".profile"].map { home + "/" + $0 }
    }

    static let crontabKey = "crontab"

    static func sha(_ data: Data) -> String { Hex.sha256(data) }

    /// `Program` or `ProgramArguments` of a launchd plist.
    static func programArguments(_ data: Data) -> [String]? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        if let args = plist["ProgramArguments"] as? [String], !args.isEmpty {
            if let program = plist["Program"] as? String, program != args.first { return [program] + args.dropFirst() }
            return args
        }
        if let program = plist["Program"] as? String { return [program] }
        return nil
    }

    static func lines(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func lineHash(_ line: String) -> String { sha(Data(line.utf8)) }

    static func state(_ data: Data, isText: Bool) -> WatchBaseline.FileState {
        isText ? .init(hash: sha(data), lineHashes: lines(data).map(lineHash))
            : .init(hash: sha(data), program: programArguments(data).map(WatchRedact.arguments))
    }

    /// Compares what is there now with the baseline. `current` maps path → contents; `textPaths` are
    /// files compared by line. Returns the changes and the new baseline entries for `scope`.
    static func diff(old: [String: WatchBaseline.FileState], current: [String: Data], textPaths: Set<String>,
                     scope: (String) -> Bool) -> (changes: [WatchAutostartChange], files: [String: WatchBaseline.FileState]) {
        var changes: [WatchAutostartChange] = []
        var files = old.filter { !scope($0.key) }
        for (path, data) in current.sorted(by: { $0.key < $1.key }) {
            let isText = textPaths.contains(path)
            let now = state(data, isText: isText)
            files[path] = now
            guard let before = old[path] else {
                let shows = isText ? lines(data).map(WatchRedact.text) : (now.program ?? [])
                changes.append(.init(kind: .added, path: path, hash: now.hash, shows: shows, isText: isText))
                continue
            }
            guard before.hash != now.hash else { continue }
            if isText {
                let known = Set(before.lineHashes ?? [])
                let added = lines(data).filter { !known.contains(lineHash($0)) }.map(WatchRedact.text)
                // Removed lines only (or reordering) can't start anything new; remember quietly.
                if !added.isEmpty { changes.append(.init(kind: .changed, path: path, hash: now.hash, shows: added, isText: true)) }
            } else {
                changes.append(.init(kind: .changed, path: path, hash: now.hash, shows: now.program ?? [], isText: false))
            }
        }
        for path in old.keys where scope(path) && current[path] == nil {
            files[path] = nil
            changes.append(.init(kind: .removed, path: path, hash: "", shows: [], isText: textPaths.contains(path)))
        }
        return (changes, files)
    }

    /// Reads every autostart place. The crontab text comes from `crontab`.
    static func collect(files: WatchFileSource, home: String, crontab: Data?) -> (current: [String: Data], text: Set<String>, scope: (String) -> Bool) {
        var current: [String: Data] = [:]
        let dirs = launchDirs(home: home) + [btmDir(home: home)]
        for dir in dirs {
            for path in files.list(dir) ?? [] {
                if dir == btmDir(home: home) || path.hasSuffix(".plist"), let data = files.read(path) { current[path] = data }
            }
        }
        var text = Set<String>()
        for path in rcFiles(home: home) {
            text.insert(path)
            if let data = files.read(path) { current[path] = data }
        }
        text.insert(crontabKey)
        if let crontab, !crontab.isEmpty { current[crontabKey] = crontab }
        let scope: (String) -> Bool = { path in
            path == crontabKey || text.contains(path) || dirs.contains { path.hasPrefix($0 + "/") }
        }
        return (current, text, scope)
    }

    static func describe(_ c: WatchAutostartChange) -> (severity: WatchSeverity, title: String, detail: String) {
        let name = c.path == crontabKey ? "Your crontab" : (c.path as NSString).lastPathComponent
        if c.path.contains("/com.apple.backgroundtaskmanagementagent/") {
            return (.info, "The list of login items changed", "macOS updated its list of programs that start at login. Turning Start at Login on or off in Keyling does this too.")
        }
        switch c.kind {
        case .removed:
            return (.info, "\(name) was removed", "An autostart entry or startup file is gone.")
        case .added where !c.isText:
            return (.alert, "New autostart entry: \(name)",
                    "It runs \(command(c.shows)) at every login. Installers add these, and so does malware." + deadMan(c))
        case .changed where !c.isText:
            return (.alert, "Autostart entry changed: \(name)",
                    "It now runs \(command(c.shows)) at every login." + deadMan(c))
        default:
            let first = c.kind == .added && c.path != crontabKey
            return (.alert, first ? "New shell startup file: \(name)" : "\(name) has new lines",
                    "Lines here run in every new terminal\(c.path == crontabKey ? " on a schedule" : ""). Added: "
                        + c.shows.prefix(5).joined(separator: " ⏎ ") + (c.shows.count > 5 ? " (+\(c.shows.count - 5) more)" : ""))
        }
    }

    /// Mini Shai-Hulud and Hades install a job that polls GitHub with the stolen token and wipes
    /// the home folder once the token is revoked.
    static func deadMan(_ c: WatchAutostartChange) -> String {
        let text = (c.path + " " + c.shows.joined(separator: " ")).lowercased()
        guard text.contains("gh-token-monitor") || text.contains("com.user.update-monitor") else { return "" }
        return " This looks like a worm's dead-man switch: remove it BEFORE you revoke any GitHub token. It wipes the home folder when the token stops working."
    }

    static func command(_ args: [String]) -> String {
        args.isEmpty ? "an unknown program" : String(args.joined(separator: " ").prefix(200))
    }

    /// `crontab -l`: exit 1 with "no crontab" is an empty crontab, not an error.
    static func readCrontab(_ run: WatchCommandRunner) -> Data? {
        guard let result = run.run("/usr/bin/crontab", ["-l"]) else { return nil }
        if result.status != 0 { return result.output.lowercased().contains("no crontab") || result.output.isEmpty ? Data() : nil }
        return Data(result.output.utf8)
    }
}

/// FSEvents on the launchd folders: one stream, latency 2 s, file-level events. Startup files
/// sit directly in the home folder, where FSEvents would wake Watch for every cache write, so
/// they are compared by stat (inode, size, mtime) every 10 s instead.
final class WatchFolderStream {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void

    init?(paths: [String], queue: DispatchQueue, onChange: @escaping () -> Void) {
        self.onChange = onChange
        let existing = paths.filter { FileManager.default.fileExists(atPath: $0) }
        guard !existing.isEmpty else { return nil }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<WatchFolderStream>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, existing as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

/// inode, size and mtime of each path; a different value means "look again".
enum WatchStat {
    static func signature(_ paths: [String]) -> [String] {
        paths.map { path in
            var s = stat()
            guard lstat(path, &s) == 0 else { return "-" }
            return "\(s.st_ino)/\(s.st_size)/\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)"
        }
    }
}
