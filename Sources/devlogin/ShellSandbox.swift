import CryptoKit
import Foundation

/// `keyling-shell`: Claude Code's `CLAUDE_CODE_SHELL_PREFIX`. Claude Code hands it every shell
/// string it runs (Bash, hooks, MCP servers) and it runs that string under `sandbox-exec`, where
/// deleting or renaming anything in the home folder is refused by the kernel, whatever program or
/// trick does it. Exceptions: build and cache folders, temp files, git's own bookkeeping, and the
/// targets of a delete Jan approved in `keyling delete-guard` (a one-time pass for that exact
/// command). The sandbox also refuses the ways out of it: AppleScript, LaunchServices, launchd,
/// cron, tmux, ssh to this Mac, and writes to the files that configure Claude Code, Keyling, the
/// shells, launch agents and git hooks.
///
/// Fail closed: a missing or broken pass means the strict sandbox, never no sandbox.
enum ShellSandbox {
    static let executableName = "keyling-shell"
    static let passLifetime: TimeInterval = 120

    static var passFolder: URL { Support.folder.appendingPathComponent("delete-passes", isDirectory: true) }

    // MARK: Passes

    struct Pass: Codable, Equatable {
        /// The command exactly as Claude sent it, before the pass marker was added.
        var command: String
        /// Folders and files that may be deleted.
        var paths: [String]
        var expires: Date
    }

    static func marker(_ token: String) -> String { ": KEYLING_DELETE_PASS=\(token);" }

    static func issue(command: String, paths: [String], now: Date = Date(), folder: URL = passFolder) throws -> String {
        try Support.ensureFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw CLIError("no randomness") }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        let pass = Pass(command: command, paths: paths, expires: now.addingTimeInterval(passLifetime))
        let data = try JSONEncoder().encode(pass)
        let path = folder.appendingPathComponent(token).path
        guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CLIError("could not store the delete pass")
        }
        return token
    }

    /// The command Claude Code wraps around a Bash call ends in `eval '<command>' < /dev/null`.
    static func evalPayload(_ shellString: String) -> String? {
        guard let start = shellString.range(of: "eval '", options: .backwards) else { return nil }
        let rest = shellString[start.upperBound...]
        guard let end = rest.range(of: "' < /dev/null", options: .backwards) else { return nil }
        return String(rest[..<end.lowerBound])
            .replacingOccurrences(of: #"'\''"#, with: "'")
            .replacingOccurrences(of: #"'"'"'"#, with: "'")
    }

    /// Takes the pass out of the folder (one use) and returns it if it belongs to this exact command.
    static func redeem(_ shellString: String, now: Date = Date(), folder: URL = passFolder) -> Pass? {
        let re = try! NSRegularExpression(pattern: #"KEYLING_DELETE_PASS=([0-9a-f]{32});"#)
        let range = NSRange(shellString.startIndex..., in: shellString)
        guard let m = re.firstMatch(in: shellString, range: range), let r = Range(m.range(at: 1), in: shellString) else { return nil }
        let token = String(shellString[r])
        let path = folder.appendingPathComponent(token).path
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        try? FileManager.default.removeItem(atPath: path)
        guard let pass = try? JSONDecoder().decode(Pass.self, from: data), pass.expires > now else { return nil }
        guard evalPayload(shellString) == marker(token) + " " + pass.command else { return nil }
        return pass
    }

    // MARK: Profile

    private static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func re(_ s: String) -> String { "#\"" + s + "\"" }

    private static func escapeRegex(_ s: String) -> String {
        NSRegularExpression.escapedPattern(for: s)
    }

    /// Folders under home whose contents tools delete all the time and that can be rebuilt.
    static let rebuildableNames = ["node_modules", "target", "dist", "build", ".build", "DerivedData", ".next", ".nuxt",
                                   ".turbo", ".cache", ".parcel-cache", ".vite", ".svelte-kit", "coverage", "__pycache__",
                                   ".pytest_cache", ".mypy_cache", ".ruff_cache", ".gradle", ".cxx", ".expo", "Pods", ".tox"]

    static let rebuildableHomePaths = [".npm", ".cargo/registry", ".cargo/git", ".rustup/tmp", ".rustup/downloads", ".gradle",
                                       ".cache", ".node-gyp", ".bun/install/cache", ".pub-cache", ".m2", ".cocoapods",
                                       ".swiftpm", ".expo", ".android/cache", ".local/state", "Library/Caches", "Library/Logs",
                                       "Library/Developer/Xcode/DerivedData", "Library/Developer/CoreSimulator/Caches",
                                       "Library/org.swift.swiftpm", ".claude/shell-snapshots", ".claude/todos",
                                       ".claude/statsig", ".claude/debug"]

    /// Files tools replace by renaming a new copy over them. Their history is in git.
    static let replacedByToolsNames = ["package.json", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml",
                                       "Cargo.lock", "Podfile.lock", "Package.resolved", "project.pbxproj", ".DS_Store",
                                       "tsconfig.tsbuildinfo", "gradle.properties"]

    /// Files that switch the protection off or run code later outside the sandbox (in Jan's own
    /// terminal, at login, on the next git commit). Paths relative to home, then patterns anywhere.
    static let protectedFiles = [".claude/settings.json", ".claude/settings.local.json", ".claude.json", ".local/bin/keyling",
                                 ".local/bin/" + executableName, ".gitconfig", ".zshrc", ".zshenv", ".zprofile", ".zlogin",
                                 ".zlogout", ".bashrc", ".bash_profile", ".profile"]
    static let protectedFolders = [".claude/hooks", ".claude/plugins", "Applications/Keyling.app", "Library/LaunchAgents",
                                   ".ssh", ".config/fish", ".config/git"]
    static let protectedPatterns = [#"/\.claude/settings(\.local)?\.json$"#, #"/\.git/hooks/[^/.]*$"#, #"/\.git/modules/.*/hooks/[^/.]*$"#, #"/\.husky/"#]
    static let protectedSupportFiles = ["delete-passes", "delete-guard.log"]

    static func protectedWrites(home: String, support: String) -> [String] {
        protectedFiles.map { "(literal \(q(home + "/" + $0)))" }
            + protectedFolders.map { "(subpath \(q(home + "/" + $0)))" }
            + protectedPatterns.map { "(regex \(re($0)))" }
            + protectedSupportFiles.map { "(subpath \(q(support + "/" + $0)))" }
    }

    static func isProtected(_ path: String, home: String, support: String) -> Bool {
        let under = { (folder: String) in path == folder || path.hasPrefix(folder + "/") }
        if protectedFiles.contains(where: { path == home + "/" + $0 }) { return true }
        if protectedFolders.contains(where: { under(home + "/" + $0) }) { return true }
        if protectedSupportFiles.contains(where: { under(support + "/" + $0) }) { return true }
        return protectedPatterns.contains { path.range(of: $0, options: .regularExpression) != nil }
    }

    /// Deletes here go without asking: outside home, or in a folder tools rebuild.
    static func isFreeToDelete(_ path: String, home: String) -> Bool {
        let roots = [home, "/Applications", "/Volumes"]
        if path == "/" || roots.contains(where: { $0.hasPrefix(path + "/") }) { return false }
        guard roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return true }
        guard path.hasPrefix(home + "/") else { return false }
        let relative = String(path.dropFirst(home.count + 1))
        if rebuildableHomePaths.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") }) { return true }
        return relative.split(separator: "/").dropFirst().contains { rebuildableNames.contains(String($0)) }
    }

    static let refusedPrograms = ["/usr/bin/osascript", "/usr/bin/open", "/bin/launchctl", "/usr/bin/crontab", "/usr/bin/at",
                                  "/usr/bin/batch", "/usr/bin/shortcuts", "/usr/bin/automator", "/usr/bin/sudo", "/usr/bin/su",
                                  "/usr/bin/login", "/usr/bin/screen", "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux",
                                  "/usr/bin/sfltool"]

    static func profile(home: String, support: String, allowed: [String] = [],
                        repo: String? = nil) -> String {
        let h = home
        var lines = [
            "(version 1)",
            "(allow default)",
            "(deny file-write-unlink (subpath \(q(h))) (subpath \"/Applications\") (subpath \"/Volumes\"))",
        ]
        var allow: [String] = []
        let names = rebuildableNames.map(escapeRegex).joined(separator: "|")
        allow.append("(regex \(re("^" + escapeRegex(h) + "/.*/(" + names + ")(/|$)")))")
        allow += rebuildableHomePaths.map { "(subpath \(q(h + "/" + $0)))" }
        allow.append("(regex \(re(#"/[^/]*(\.tmp|\.temp|\.swp|\.swx|\.orig|\.rej|\.bak|~)$"#)))")
        allow.append("(regex \(re(#"/\.[^/]*\.sw[a-p]$|/\.#[^/]*$|/sed[A-Za-z0-9]+$|/\.![0-9]+![^/]*$|/\.tmp[^/]*$|/tmp[-A-Za-z0-9_.]*$"#)))")
        allow.append("(regex \(re("/(" + replacedByToolsNames.map(escapeRegex).joined(separator: "|") + ")$")))")
        allow.append("(regex \(re(#"/\.git/"#)))")
        allow.append("(subpath \(q(support)))")
        if let repo { allow.append("(subpath \(q(repo)))") }
        lines.append("(allow file-write-unlink " + allow.joined(separator: " ") + ")")
        // git history and hooks stay put even inside the exceptions above.
        lines.append("(deny file-write-unlink (regex \(re(#"/\.git/objects/[0-9a-f][0-9a-f]/[0-9a-f]+$"#))) (regex \(re(#"/\.git/objects/pack/pack-[0-9a-f]+\.(pack|idx|rev)$"#))))")
        if !allowed.isEmpty {
            lines.append("(allow file-write-unlink " + allowed.map { "(subpath \(q($0)))" }.joined(separator: " ") + ")")
        }
        lines.append("(deny file-write* " + protectedWrites(home: h, support: support).joined(separator: " ") + ")")
        lines.append("(deny file-read* (subpath \(q(support + "/delete-passes"))))")
        lines.append("(deny process-exec " + refusedPrograms.map { "(literal \(q($0)))" }.joined(separator: " ") + ")")
        lines.append("(deny appleevent-send)")
        lines.append(#"(deny mach-lookup (global-name-regex #"^com\.apple\.(coreservices\.launchservicesd|lsd\.)"))"#)
        lines.append(#"(deny network-outbound (remote ip "localhost:22"))"#)
        return lines.joined(separator: "\n")
    }

    // MARK: Plain git commands

    static let gitWorkingTreeCommands: Set<String> = ["checkout", "switch", "merge", "pull", "rebase", "cherry-pick", "revert",
                                                      "am", "stash", "mv", "rm", "submodule", "worktree"]

    /// A Bash call that is only `[cd DIR &&] git <sub> …` with a sub that rewrites the working tree
    /// as part of normal work. Returns the repo it may delete in. Forcing variants still need Jan.
    static func plainGitRepo(_ command: String, cwd: String) -> String? {
        var text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        var dir = cwd
        if let m = text.range(of: #"^cd\s+("[^"]+"|'[^']+'|[^\s;&|]+)\s*&&\s*"#, options: .regularExpression) {
            let target = text[m].replacingOccurrences(of: #"^cd\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*&&\s*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            dir = target.hasPrefix("/") ? target : (target == "~" || target.hasPrefix("~/") ? Home.url.path + target.dropFirst() : cwd + "/" + target)
            text = String(text[m.upperBound...])
        }
        guard text.range(of: #"[;&|`$<>(){}\\\n]"#, options: .regularExpression) == nil else { return nil }
        let words = text.split(separator: " ").map(String.init)
        guard words.first == "git", words.count >= 2 else { return nil }
        let sub = words[1]
        guard gitWorkingTreeCommands.contains(sub) else { return nil }
        let rest = Array(words.dropFirst(2))
        let forcing: Set<String> = ["-f", "--force", "-D", "--hard", "drop", "clear", "--discard-changes", "-B", "--ours",
                                    "--theirs", "remove", "prune", "--", "-c", "--exec", "-x", "deinit", "update"]
        guard rest.allSatisfy({ !forcing.contains($0) && !$0.hasPrefix("-f") && !$0.hasPrefix("--exec") }) else { return nil }
        if sub == "worktree" && rest.first != "add" { return nil }
        if sub == "stash" && !(rest.isEmpty || ["push", "pop", "apply", "save"].contains(rest[0])) { return nil }
        if sub == "rm" && !rest.contains("--cached") { return nil }
        return repoRoot(DeleteGuard.canonical(dir))
    }

    /// Found by looking for `.git`, not by asking git: git would run programs named in the repo's config.
    static func repoRoot(_ dir: String) -> String? {
        var url = URL(fileURLWithPath: dir)
        while url.path != "/" {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.path }
            url.deleteLastPathComponent()
        }
        return nil
    }

    // MARK: Entry

    /// Keyling's own hook must run outside the sandbox: it previews in a sandbox itself and asks Jan.
    /// Jan's own hooks run as before: their commands come from `~/.claude/settings.json` and their
    /// scripts from `~/.claude/hooks`, which the sandbox keeps Claude from changing. Bash calls
    /// always arrive wrapped in Claude Code's `eval`, so they never match a hook command.
    static func isTrustedHook(_ shellString: String, home: String, ownPath: String) -> Bool {
        let trimmed = shellString.trimmingCharacters(in: .whitespaces)
        let binaries = ["~/.local/bin/keyling", home + "/.local/bin/keyling", ownPath]
        if binaries.contains(where: { trimmed == $0 + " " + DeleteGuard.command }) { return true }
        return hookCommands(settings: home + "/.claude/settings.json").contains(trimmed)
    }

    static func hookCommands(settings: String) -> Set<String> {
        guard let data = FileManager.default.contents(atPath: settings),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = object["hooks"] as? [String: Any] else { return [] }
        var commands = Set<String>()
        for case let matchers as [[String: Any]] in events.values {
            for matcher in matchers {
                for case let hook as [String: Any] in matcher["hooks"] as? [Any] ?? [] {
                    if let command = hook["command"] as? String { commands.insert(command.trimmingCharacters(in: .whitespaces)) }
                }
            }
        }
        return commands
    }

    static func main(_ args: [String]) -> Int32 {
        guard args.count == 1 else {
            FileHandle.standardError.write(Data("keyling-shell: expected one shell string, got \(args.count) arguments\n".utf8))
            return 64
        }
        let shellString = args[0]
        let home = Home.url.path
        let ownPath = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            .deletingLastPathComponent().appendingPathComponent("keyling").path
        let shell = "/bin/zsh"
        if isTrustedHook(shellString, home: home, ownPath: ownPath) {
            return execute([shell, "-c", shellString])
        }
        let support = Support.folder.path
        var allowed: [String] = []
        if let pass = redeem(shellString) {
            allowed = pass.paths
        }
        let payload = evalPayload(shellString) ?? ""
        let repo = plainGitRepo(payload, cwd: FileManager.default.currentDirectoryPath)
        let profile = profile(home: home, support: support, allowed: allowed, repo: repo)
        return execute(["/usr/bin/sandbox-exec", "-p", profile, shell, "-c", shellString])
    }

    private static func execute(_ argv: [String]) -> Int32 {
        let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        execv(argv[0], cArgs)
        FileHandle.standardError.write(Data("keyling-shell: could not start \(argv[0]): \(String(cString: strerror(errno)))\n".utf8))
        return 126
    }
}
