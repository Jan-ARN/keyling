import Darwin
import Foundation

/// What a hook or MCP server command starts, pinned by path and content. The command text alone
/// (`node server.js`, `npx x`) stays the same when `server.js` or the `node` it finds is replaced,
/// so each command adds `pinned <path> sha256:<hex>` lines for its program and, for an
/// interpreter, its script. A changed file changes the line, which alerts like a new hook.
///
/// Toolchains are left out: a `brew upgrade` or `fnm install` swaps them without changing what
/// the user runs, and the fixed PATH finds Homebrew's node where the user's shell finds fnm's.
struct WatchProgramPins {
    static let prefix = "pinned "
    /// Not the caller's PATH: one an agent prepends a folder to would pin its own `node`.
    static let fixedPath = ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin"]

    /// Runtimes and package runners, named bare: which one runs depends on the caller's PATH.
    static let toolchainName = #/(node|npx|npm|python[0-9.]*|uv|uvx|bun|bunx|deno)/#

    var searchPath = fixedPath
    /// `sha256:<hex>` of the file a path leads to, `macOS` for a file the system protects, nil
    /// when no such file is there.
    var fingerprint: (String) -> String?

    static let system = WatchProgramPins(fingerprint: WatchFileFingerprints.shared.fingerprint)

    /// `folder` is where the command runs (the checkout), when known; paths inside it are written
    /// relative, so a worktree with the same files has the same lines as its repo.
    func lines(_ argv: [String], folder: String?, home: String) -> [String] {
        guard let first = argv.first else { return [] }
        var out: [String] = []
        let isToolchainName = !first.contains("/") && first.wholeMatch(of: Self.toolchainName) != nil
        if !isToolchainName, let program = resolveProgram(first, folder: folder, home: home), let print = fingerprint(program),
           print != WatchFileFingerprints.toolchain {
            out.append(line(program, print, folder: folder))
        }
        // By its name, not where it was found: a node from fnm or nvm is off the fixed PATH, its script still counts.
        if WatchRules.isInterpreter((first as NSString).lastPathComponent), !WatchRules.runsCommandString(argv),
           let operand = argv.dropFirst().first(where: { !$0.hasPrefix("-") }),
           let script = expand(operand, folder: folder, home: home), let scriptPrint = fingerprint(script),
           scriptPrint != WatchFileFingerprints.toolchain {
            out.append(line(script, scriptPrint, folder: folder))
        }
        return out
    }

    func resolveProgram(_ word: String, folder: String?, home: String) -> String? {
        if word.contains("/") { return expand(word, folder: folder, home: home) }
        return searchPath.map { $0 + "/" + word }.first { fingerprint($0) != nil }
    }

    /// `~/x`, `$CLAUDE_PROJECT_DIR/x` and paths relative to `folder` as absolute paths; nil when
    /// the folder they need is unknown (a hook in the home settings runs in any project).
    func expand(_ word: String, folder: String?, home: String) -> String? {
        var path = word
        if path.hasPrefix("~/") { path = home + path.dropFirst() }
        for name in ["${CLAUDE_PROJECT_DIR}", "$CLAUDE_PROJECT_DIR"] where path.hasPrefix(name) {
            guard let folder else { return nil }
            path = folder + path.dropFirst(name.count)
        }
        if !path.hasPrefix("/") {
            guard let folder else { return nil }
            path = folder + "/" + path
        }
        return (path as NSString).standardizingPath
    }

    func line(_ path: String, _ print: String, folder: String?) -> String {
        let shown = folder.flatMap { path.hasPrefix($0 + "/") ? "./" + path.dropFirst($0.count + 1) : nil } ?? path
        return Self.prefix + shown + " " + print
    }

    /// The words of a shell command up to its first operator, without leading `NAME=value`
    /// assignments. Enough to find the program and its script; the rest is not followed.
    static func words(_ command: String) -> [String] {
        var out: [String] = [], word = "", inWord = false
        var quote: Character?
        for c in command {
            if let q = quote {
                if c == q { quote = nil } else { word.append(c) }
                continue
            }
            if c == "'" || c == "\"" {
                quote = c
                inWord = true
            } else if c == " " || c == "\t" {
                if inWord { out.append(word) }
                word = ""
                inWord = false
            } else if ";|&<>()`\n".contains(c) {
                break
            } else {
                word.append(c)
                inWord = true
            }
        }
        if inWord { out.append(word) }
        return Array(out.drop { $0.range(of: #"^[A-Za-z_][A-Za-z0-9_]*="#, options: .regularExpression) != nil })
    }
}

/// SHA-256 of files, cached by inode, size, mtime and ctime: node is 100 MB, and Watch looks
/// again each time Claude Code rewrites `~/.claude.json`.
final class WatchFileFingerprints: @unchecked Sendable {
    static let shared = WatchFileFingerprints()
    /// System Integrity Protection keeps these read-only; their content changes only with macOS.
    static let systemFolders = ["/usr/bin/", "/bin/", "/usr/sbin/", "/sbin/", "/usr/libexec/", "/System/"]
    /// The mark for a file in a toolchain folder, which `WatchProgramPins` doesn't pin.
    static let toolchain = "toolchain"
    static let toolchainFolders = ["/opt/homebrew/Cellar/", "/usr/local/Cellar/"]
    static let toolchainHomeFolders = [".local/share/fnm/", "Library/Application Support/fnm/", ".nvm/", ".cache/", ".bun/"]

    static func isInToolchain(_ real: String, home: String) -> Bool {
        toolchainFolders.contains(where: real.hasPrefix) || toolchainHomeFolders.contains { real.hasPrefix(home + "/" + $0) }
    }

    private let lock = NSLock()
    private var cache: [String: (stamp: String, print: String)] = [:]

    func fingerprint(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        let real = String(cString: resolved)
        free(resolved)
        var info = stat()
        guard stat(real, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        if Self.systemFolders.contains(where: real.hasPrefix) { return "macOS" }
        if Self.isInToolchain(real, home: Home.path) { return Self.toolchain }
        // Keyling's own hooks: it changes with every update, which the updater already checks by signature.
        if real.hasPrefix(Bundle.main.bundlePath + "/") { return "Keyling" }
        let stamp = "\(info.st_ino)/\(info.st_size)/\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)/\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
        lock.lock()
        let cached = cache[real]
        lock.unlock()
        if let cached, cached.stamp == stamp { return cached.print }
        guard let hash = try? Hex.sha256(ofFile: URL(fileURLWithPath: real)) else { return nil }
        lock.lock()
        cache[real] = (stamp, "sha256:" + hash)
        lock.unlock()
        return "sha256:" + hash
    }
}
