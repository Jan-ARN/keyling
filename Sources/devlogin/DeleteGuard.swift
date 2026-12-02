import Foundation
import LocalAuthentication

/// Claude Code's PreToolUse hook for Bash: a command that can delete files runs only after Jan
/// confirms it with Touch ID or his password. Before asking, the command runs once in a sandbox
/// that forbids every write, all network and signals to other processes, with `rm` and friends
/// replaced by stubs that record their fully expanded targets. The prompt then names what would
/// really go, even when the path is built from variables.
///
/// Fails closed: once a command looks like a delete, an unreadable input, a preview error or a
/// timeout still ends in the prompt, never in a silent allow.
enum DeleteGuard {
    static let command = "delete-guard"
    static let previewTimeout: TimeInterval = 15
    static let factsBudget: TimeInterval = 4
    static let maxListedTargets = 50

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    static let deletePatterns: [NSRegularExpression] = [
        #"(^|[\s;&|(`$'"])(sudo\s+|command\s+|exec\s+|env\s+|xargs\s+(-\S+\s+)*|\\)?(/usr)?(/bin/)?(?<!git\s)(rm|rmdir|unlink|shred|srm)(\s|$|;|\))"#,
        #"\bfind\b[^\n;&|]*\s-delete\b"#,
        #"\bgit\b[^\n;&|]*\bclean\b"#,
        #"\bgit\b[^\n;&|]*\bworktree\s+(remove|prune)\b"#,
        #"\brsync\b[^\n;&|]*--delete"#,
        #"\bmv\b[^\n;&|]*\s/dev/null\b"#,
        #"\bdiskutil\s+(erase|zero|secureErase|reformat)"#,
        #"\bdd\b[^\n;&|]*\bof="#,
    ].map(regex)

    /// Deletes a script does itself: they still need Jan, but the preview can't list them.
    static let scriptPatterns: [NSRegularExpression] = [
        #"\bshutil\.rmtree\b|\bos\.(remove|unlink|rmdir|removedirs)\b|\.unlink\(|\.rmtree\("#,
        #"\bfs\.(rm|rmSync|rmdir|rmdirSync|unlink|unlinkSync)\b|\brimraf\b"#,
        #"\bFileUtils\.(rm|remove)|\bremove_dir_all\b|\bremove_file\b|\bremoveItem\(atPath"#,
    ].map(regex)

    static func matches(_ patterns: [NSRegularExpression], _ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    static func looksLikeDelete(_ command: String) -> Bool {
        matches(deletePatterns, command) || matches(scriptPatterns, command)
    }

    // MARK: Preview

    struct Target: Equatable {
        var tool: String
        /// Absolute, or "" when the command passed an empty argument.
        var path: String
    }

    struct Preview {
        var targets: [Target] = []
        var notes: [String] = []
    }

    /// `rm` and the other deleters record each operand (after `--`, or not starting with a dash).
    private static let recorder = #"""
    #!/bin/bash
    tool=${0##*/}
    end=0
    for a in "$@"; do
      if (( ! end )) && [[ $a == -- ]]; then end=1; continue; fi
      if (( ! end )) && [[ $a == -?* ]]; then continue; fi
      printf '%s\t%s\t%s\0' "$tool" "$(pwd -P)" "$a" >> "$KEYLING_DELETE_LOG"
    done
    exit 0
    """#

    private static let findStub = #"""
    #!/bin/bash
    args=(); del=0
    for a in "$@"; do if [[ $a == -delete ]]; then args+=(-print); del=1; else args+=("$a"); fi; done
    if (( del )); then
      /usr/bin/find "${args[@]}" 2>/dev/null | while IFS= read -r p; do
        printf 'find -delete\t%s\t%s\0' "$(pwd -P)" "$p" >> "$KEYLING_DELETE_LOG"
      done
      exit 0
    fi
    exec /usr/bin/find "$@"
    """#

    private static let gitStub = #"""
    #!/bin/bash
    real=$(PATH="$KEYLING_REAL_PATH" command -v git)
    dir=$(pwd -P); i=1; sub=; rest=()
    args=("$@")
    while (( i <= $# )); do
      a=${!i}
      if [[ -z $sub && $a == -C ]]; then i=$((i+1)); dir=$(cd "$dir" && cd "${!i}" && pwd -P); i=$((i+1)); continue; fi
      if [[ -z $sub && $a == -c ]]; then i=$((i+2)); continue; fi
      if [[ -z $sub && $a != -* ]]; then sub=$a; i=$((i+1)); continue; fi
      [[ -n $sub ]] && rest+=("$a")
      i=$((i+1))
    done
    if [[ $sub == clean ]]; then
      keep=()
      for a in "${rest[@]}"; do
        case $a in --force|-f|-ff) ;; -*f*) keep+=("${a//f/}");; *) keep+=("$a");; esac
      done
      (cd "$dir" && GIT_OPTIONAL_LOCKS=0 "$real" clean -n "${keep[@]}") 2>/dev/null | sed -n 's/^Would remove //p' | while IFS= read -r p; do
        printf 'git clean\t%s\t%s\0' "$dir" "$p" >> "$KEYLING_DELETE_LOG"
      done
      exit 0
    fi
    if [[ $sub == worktree && ${rest[0]} == remove ]]; then
      for a in "${rest[@]:1}"; do
        [[ $a == -* ]] && continue
        printf 'git worktree remove\t%s\t%s\0' "$dir" "$a" >> "$KEYLING_DELETE_LOG"
      done
      exit 0
    fi
    if [[ $sub == worktree && ${rest[0]} == prune ]]; then
      (cd "$dir" && "$real" worktree prune -n -v) 2>&1 | sed -n 's/^Removing worktrees\/\([^:]*\):.*/\1/p' | while IFS= read -r p; do
        printf 'git worktree prune\t%s\t%s\0' "$dir" ".git/worktrees/$p" >> "$KEYLING_DELETE_LOG"
      done
      exit 0
    fi
    GIT_OPTIONAL_LOCKS=0 exec "$real" "$@"
    """#

    private static let rsyncStub = #"""
    #!/bin/bash
    real=$(PATH="$KEYLING_REAL_PATH" command -v rsync)
    case " $* " in
      *" --delete"*)
        "$real" -n "$@" 2>/dev/null | sed -n 's/^deleting //p' | while IFS= read -r p; do
          printf 'rsync --delete\t%s\t%s\0' "$(pwd -P)" "${@: -1}/$p" >> "$KEYLING_DELETE_LOG"
        done
        exit 0;;
    esac
    exec "$real" "$@"
    """#

    private static let quietStub = "#!/bin/sh\nexit 0\n"
    private static let refuseStub = "#!/bin/sh\nexit 1\n"

    private static let stubs: [String: String] = {
        var s: [String: String] = ["find": findStub, "git": gitStub, "rsync": rsyncStub]
        for tool in ["rm", "rmdir", "unlink", "shred", "srm"] { s[tool] = recorder }
        for tool in ["open", "osascript", "say", "afplay", "pbcopy", "launchctl", "killall", "pkill", "kill",
                     "curl", "wget", "ssh", "scp", "gh", "keyling", "claude", "npm", "npx", "pnpm", "yarn", "bun",
                     "diskutil", "dd", "mv", "trash"] { s[tool] = quietStub }
        for tool in ["sudo", "shutdown", "reboot", "halt"] { s[tool] = refuseStub }
        return s
    }()

    /// Absolute paths would skip the stubs on PATH.
    static func rewriteAbsoluteTools(_ command: String) -> String {
        let re = try! NSRegularExpression(pattern: #"(?<![\w.-])(?:/usr/local|/opt/homebrew|/usr)?/s?bin/(rm|rmdir|unlink|shred|srm|find|git|rsync|mv|dd|diskutil|kill|killall|pkill|open|osascript|sudo)\b"#)
        return re.stringByReplacingMatches(in: command, range: NSRange(command.startIndex..., in: command), withTemplate: "$1")
    }

    static func sandboxProfile(writable: String) -> String {
        """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* (subpath "\(writable)") (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty")
            (regex #"^/dev/fd/") (regex #"^/dev/ttys"))
        (deny signal (target others))
        (deny process-exec (literal "/usr/bin/osascript") (literal "/usr/bin/open") (literal "/bin/launchctl")
            (literal "/usr/bin/sudo") (literal "/sbin/shutdown") (literal "/sbin/reboot") (literal "/usr/sbin/diskutil"))
        """
    }

    static func shellArguments(shell: String, command: String) -> [String] {
        shell.hasSuffix("zsh") ? ["/bin/zsh", "-f", "-c", command] : ["/bin/bash", "--noprofile", "--norc", "-c", command]
    }

    static func preview(command: String, cwd: String, shell: String, environment: [String: String]) -> Preview {
        var out = Preview()
        if matches(scriptPatterns, command) {
            out.notes.append("A script in this command deletes files itself; the preview can't list what.")
        }
        let fm = FileManager.default
        let dir = Support.folder.appendingPathComponent("delete-preview-\(UUID().uuidString)")
        let bin = dir.appendingPathComponent("bin")
        do {
            try Support.ensureFolder()
            try fm.createDirectory(at: bin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for (name, body) in stubs {
                let path = bin.appendingPathComponent(name).path
                try body.write(toFile: path, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
            }
        } catch {
            out.notes.append("The preview could not start (\(error)).")
            return out
        }
        defer { try? fm.removeItem(at: dir) }
        let writable = realpath(dir.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? dir.path
        let log = dir.appendingPathComponent("targets").path
        fm.createFile(atPath: log, contents: nil)

        var env = environment
        let realPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = bin.path + ":" + realPath
        env["KEYLING_REAL_PATH"] = realPath
        env["KEYLING_DELETE_LOG"] = log
        env["TMPDIR"] = writable + "/"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", sandboxProfile(writable: writable)]
            + shellArguments(shell: shell, command: rewriteAbsoluteTools(command))
        process.currentDirectoryURL = URL(fileURLWithPath: fm.fileExists(atPath: cwd) ? cwd : "/")
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            out.notes.append("The preview could not run (\(error)).")
            return out
        }
        let deadline = Date().addingTimeInterval(previewTimeout)
        while process.isRunning && Date() < deadline { usleep(50_000) }
        if process.isRunning {
            process.terminate()
            out.notes.append("The preview stopped after \(Int(previewTimeout)) s; the list may be incomplete.")
        }
        out.targets = parseLog((try? Data(contentsOf: URL(fileURLWithPath: log))) ?? Data())
        if out.targets.isEmpty && !matches(scriptPatterns, command) {
            out.notes.append("The preview found nothing to delete. The real run can still differ, e.g. if an earlier step that writes files fails in the preview.")
        }
        return out
    }

    static func parseLog(_ data: Data) -> [Target] {
        var seen = Set<String>()
        var targets: [Target] = []
        for entry in data.split(separator: 0) {
            let fields = String(decoding: entry, as: UTF8.self).components(separatedBy: "\t")
            guard fields.count >= 3 else { continue }
            let tool = fields[0], cwd = fields[1]
            let raw = fields[2...].joined(separator: "\t")
            let path: String
            if raw.isEmpty {
                path = ""
            } else {
                let joined = raw.hasPrefix("/") ? raw : (cwd as NSString).appendingPathComponent(raw)
                path = URL(fileURLWithPath: joined).standardized.path
            }
            if seen.insert(tool + "\t" + path).inserted { targets.append(Target(tool: tool, path: path)) }
        }
        return targets
    }

    // MARK: Facts

    struct Facts: Equatable {
        var path: String
        var exists = false
        var isDirectory = false
        var bytes: Int64 = 0
        var files = 0
        var countIsPartial = false
        var repos = 0
        var dirtyRepos = 0
        var unpushedRepos = 0
        var warning: String?
    }

    static func warning(for path: String, home: String, cwd: String) -> String? {
        if path.isEmpty { return "empty path: a variable in the command came out empty" }
        if path == "/" { return "the whole disk" }
        let h = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == h { return "your whole home folder" }
        if h.hasPrefix(path + "/") { return "a folder that contains your home folder" }
        if cwd == path || cwd.hasPrefix(path + "/") { return "the folder Claude is working in, or one above it" }
        if path.hasPrefix(h + "/") {
            let depth = path.dropFirst(h.count + 1).split(separator: "/").count
            if depth == 1 { return "a whole top-level folder in your home" }
        }
        return nil
    }

    static func facts(for path: String, home: String, cwd: String, gitPath: String?, deadline: Date) -> Facts {
        var f = Facts(path: path, warning: warning(for: path, home: home, cwd: cwd))
        guard !path.isEmpty else { return f }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return f }
        f.exists = true
        f.isDirectory = isDir.boolValue
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        if !f.isDirectory {
            f.files = 1
            f.bytes = Int64((try? URL(fileURLWithPath: path).resourceValues(forKeys: Set(keys)).totalFileAllocatedSize) ?? 0)
            return f
        }
        var repoRoots: [String] = []
        if fm.fileExists(atPath: path + "/.git") { repoRoots.append(path) }
        if let walker = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys, options: []) {
            for case let url as URL in walker {
                if Date() > deadline {
                    f.countIsPartial = true
                    break
                }
                let values = try? url.resourceValues(forKeys: Set(keys))
                if url.lastPathComponent == ".git" {
                    let root = url.deletingLastPathComponent().path
                    if !repoRoots.contains(root) { repoRoots.append(root) }
                    walker.skipDescendants()
                    continue
                }
                if values?.isDirectory == true { continue }
                f.files += 1
                f.bytes += Int64(values?.totalFileAllocatedSize ?? 0)
            }
        }
        f.repos = repoRoots.count
        if let gitPath {
            for root in repoRoots.prefix(40) where Date() < deadline.addingTimeInterval(factsBudget) {
                if !(run(gitPath, ["-C", root, "--no-optional-locks", "status", "--porcelain"]) ?? "").isEmpty {
                    f.dirtyRepos += 1
                }
                if !(run(gitPath, ["-C", root, "log", "--branches", "--not", "--remotes", "--oneline", "-n", "1"]) ?? "").isEmpty {
                    f.unpushedRepos += 1
                }
            }
        }
        return f
    }

    private static func run(_ tool: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    // MARK: Report

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func display(_ path: String, home: String) -> String {
        if path.isEmpty { return "\"\" (empty)" }
        let h = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == h { return "~" }
        return path.hasPrefix(h + "/") ? "~" + path.dropFirst(h.count) : path
    }

    static func describe(_ f: Facts, home: String) -> String {
        var parts: [String] = []
        if !f.exists && !f.path.isEmpty { parts.append("does not exist now") }
        if f.exists {
            let more = f.countIsPartial ? "≥ " : ""
            parts.append(f.isDirectory ? "\(more)\(size(f.bytes)), \(more)\(f.files) files" : size(f.bytes))
        }
        if f.repos > 0 {
            var repo = "\(f.repos) git repo\(f.repos == 1 ? "" : "s")"
            if f.dirtyRepos > 0 { repo += ", \(f.dirtyRepos) with uncommitted changes" }
            if f.unpushedRepos > 0 { repo += ", \(f.unpushedRepos) with unpushed commits" }
            parts.append(repo)
        }
        var line = display(f.path, home: home)
        if !parts.isEmpty { line += " (" + parts.joined(separator: ", ") + ")" }
        if let w = f.warning { line = "⚠ " + line + ": " + w }
        return line
    }

    /// The Touch ID line (short) and the full report (for the log and a refusal message).
    static func report(command: String, preview: Preview, facts: [Facts], extra: Int, home: String) -> (reason: String, details: String) {
        let warned = facts.filter { $0.warning != nil }
        let lead = (warned.first ?? facts.first).map { describe($0, home: home) }
        var reason: String
        if let lead {
            let others = facts.count + extra - 1
            reason = "let Claude delete " + lead + (others > 0 ? " and \(others) more" : "")
            let total = facts.reduce(Int64(0)) { $0 + $1.bytes }
            if others > 0 && total > 0 { reason += ", \(size(total)) in total" }
        } else {
            reason = "let Claude run a command that can delete files (no preview)"
        }
        if reason.count > 220 { reason = String(reason.prefix(217)) + "…" }

        var lines = ["Command:", "  " + command.replacingOccurrences(of: "\n", with: "\n  "), "", "Would delete:"]
        if facts.isEmpty { lines.append("  (nothing found by the preview)") }
        lines += facts.map { "  " + describe($0, home: home) }
        if extra > 0 { lines.append("  … and \(extra) more") }
        if !preview.notes.isEmpty { lines += [""] + preview.notes.map { "Note: " + $0 } }
        return (reason, lines.joined(separator: "\n"))
    }

    // MARK: Decision

    /// Symlinks resolved (/var → /private/var), so paths from the preview compare with home and cwd.
    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    struct Input {
        var command: String
        var cwd: String
    }

    static func parse(_ data: Data) -> Input? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard (object["tool_name"] as? String) == "Bash" else { return Input(command: "", cwd: "/") }
        let tool = object["tool_input"] as? [String: Any]
        return Input(command: tool?["command"] as? String ?? "", cwd: object["cwd"] as? String ?? "/")
    }

    /// Exit code and stderr text for Claude Code. 0 lets the command run, 2 blocks it.
    static func decide(_ data: Data, environment: [String: String], home: String,
                      confirm: (String) throws -> Void) -> (code: Int32, message: String, details: String?) {
        let given: Input
        if let parsed = parse(data) {
            given = parsed
        } else {
            let raw = String(decoding: data, as: UTF8.self)
            guard looksLikeDelete(raw) else { return (0, "", nil) }
            given = Input(command: raw, cwd: "/")
        }
        guard looksLikeDelete(given.command) else { return (0, "", nil) }

        let home = canonical(home)
        let input = Input(command: given.command, cwd: canonical(given.cwd))
        let shell = environment["SHELL"] ?? "/bin/zsh"
        let preview = preview(command: input.command, cwd: input.cwd, shell: shell, environment: environment)
        let gitPath = ["/usr/bin/git", "/opt/homebrew/bin/git"].first { FileManager.default.isExecutableFile(atPath: $0) }
        let deadline = Date().addingTimeInterval(factsBudget)
        let listed = Array(preview.targets.prefix(maxListedTargets))
        var facts = listed.map { facts(for: $0.path, home: home, cwd: input.cwd, gitPath: gitPath, deadline: deadline) }
        facts.sort { ($0.warning != nil ? 1 : 0, $0.bytes) > ($1.warning != nil ? 1 : 0, $1.bytes) }
        let (reason, details) = report(command: input.command, preview: preview, facts: facts,
                                       extra: preview.targets.count - listed.count, home: home)
        do {
            try confirm(reason)
            return (0, "", "approved\n" + details)
        } catch {
            let message = """
            Keyling blocked this command: it deletes files and Jan did not approve it (\(error)).
            Do not retry it or work around it with another command. Tell Jan what you wanted to delete and why, and wait.

            \(details)
            """
            return (2, message, "refused\n" + details)
        }
    }

    static func confirmWithJan(_ reason: String) throws {
        if DebugSeams.harness {
            guard DebugSeams.promptApproves else { throw CLIError("Touch ID was denied") }
            return
        }
        let context = LAContext()
        context.localizedCancelTitle = "Don't delete"
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            throw CLIError("Touch ID and password are not available (\(authError?.localizedDescription ?? "unknown"))")
        }
        let done = DispatchSemaphore(value: 0)
        var result: Error? = CLIError("not approved")
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, error in
            result = ok ? nil : CLIError(error.map { "not approved: \($0.localizedDescription)" } ?? "not approved")
            done.signal()
        }
        if done.wait(timeout: .now() + 90) == .timedOut {
            context.invalidate()
            throw CLIError("nobody approved within 90 s")
        }
        if let result { throw result }
    }

    private static func audit(_ details: String) {
        try? Support.ensureFolder()
        let line = "=== \(ISO8601DateFormatter().string(from: Date())) " + details + "\n\n"
        let path = Support.path("delete-guard.log")
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: Data(line.utf8), attributes: [.posixPermissions: 0o600])
        }
    }

    static func main() -> Int32 {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let result = decide(data, environment: ProcessInfo.processInfo.environment, home: Home.url.path, confirm: confirmWithJan)
        if let details = result.details { audit(details) }
        if !result.message.isEmpty { FileHandle.standardError.write(Data((result.message + "\n").utf8)) }
        return result.code
    }
}
