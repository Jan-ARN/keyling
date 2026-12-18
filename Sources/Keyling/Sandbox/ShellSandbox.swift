import Foundation

/// `keyling-shell`: Claude Code's `CLAUDE_CODE_SHELL_PREFIX`. Claude Code hands it the shell string
/// of every Bash call, hook and MCP server, and it runs that string under `sandbox-exec`, where
/// deleting or renaming anything in the home folder is refused by the kernel, whatever program or
/// trick does it. Exceptions: build and cache folders, temp files, git's own bookkeeping, and the
/// targets of a delete the user approved in `keyling delete-guard` (a one-time pass for that exact
/// command, which may also let a plain git call change safety files the user approved). The sandbox
/// also refuses the ways out of it: AppleScript, LaunchServices, launchd, cron, tmux, Docker, ssh
/// to this Mac, and writes to the files that configure Claude Code, Keyling, the shells, launch
/// agents and git hooks. Bash calls also may not read secret files (`SecretReads`).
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
        /// Safety files a plain git call may change (`GitSafetyChanges`). Optional: older passes lack it.
        var writes: [String]? = nil
        var expires: Date
    }

    static func marker(_ token: String) -> String { ": KEYLING_DELETE_PASS=\(token);" }

    static func issue(command: String, paths: [String], writes: [String] = [], now: Date = Date(),
                      folder: URL = passFolder) throws -> String {
        try Support.ensureFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let token = Hex.random(byteCount: 16) else { throw CLIError("no randomness") }
        let pass = Pass(command: command, paths: paths, writes: writes, expires: now.addingTimeInterval(passLifetime))
        let data = try JSONEncoder().encode(pass)
        let path = folder.appendingPathComponent(token).path
        guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CLIError("could not store the delete pass")
        }
        return token
    }

    /// The command Claude Code wraps around a Bash call ends in `eval '<command>' < /dev/null`.
    /// Claude Code leaves out `< /dev/null` when the command reads its own input (`xargs rm < list`),
    /// so the quoted word is read as the shell would, not found by what follows it.
    static func evalPayload(_ shellString: String) -> String? {
        guard let start = shellString.range(of: "eval '") else { return nil }
        var payload = "", i = shellString.index(before: start.upperBound)
        while i < shellString.endIndex, !" \t\n;&|".contains(shellString[i]) {
            let c = shellString[i]
            i = shellString.index(after: i)
            switch c {
            case "'":
                guard let close = shellString[i...].firstIndex(of: "'") else { return nil }
                payload += shellString[i..<close]
                i = shellString.index(after: close)
            case "\"":
                while i < shellString.endIndex, shellString[i] != "\"" {
                    if shellString[i] == "\\", shellString.index(after: i) < shellString.endIndex {
                        i = shellString.index(after: i)
                    } else if "$`".contains(shellString[i]) {
                        return nil
                    }
                    payload.append(shellString[i])
                    i = shellString.index(after: i)
                }
                guard i < shellString.endIndex else { return nil }
                i = shellString.index(after: i)
            case "\\":
                guard i < shellString.endIndex else { return nil }
                payload.append(shellString[i])
                i = shellString.index(after: i)
            default:
                payload.append(c)
            }
        }
        let after = shellString[i...]
        guard after.isEmpty || after.hasPrefix(" < /dev/null") || after.hasPrefix(" && ") else { return nil }
        return payload
    }

    /// The pass, or why there is none: an approved delete that still fails must say which check refused it.
    static func redeemExplained(_ shellString: String, now: Date = Date(), folder: URL = passFolder) -> (pass: Pass?, why: String?) {
        let re = try! NSRegularExpression(pattern: #"KEYLING_DELETE_PASS=([0-9a-f]{32});"#)
        let range = NSRange(shellString.startIndex..., in: shellString)
        guard let m = re.firstMatch(in: shellString, range: range), let r = Range(m.range(at: 1), in: shellString) else {
            return (nil, shellString.contains("KEYLING_DELETE_PASS") ? "marker unreadable" : nil)
        }
        let token = String(shellString[r])
        let path = folder.appendingPathComponent(token).path
        guard let data = FileManager.default.contents(atPath: path) else { return (nil, "pass \(token.prefix(8)) not found (used already?)") }
        try? FileManager.default.removeItem(atPath: path)
        guard let pass = try? JSONDecoder().decode(Pass.self, from: data) else { return (nil, "pass \(token.prefix(8)) unreadable") }
        guard pass.expires > now else { return (nil, "pass \(token.prefix(8)) expired \(Int(now.timeIntervalSince(pass.expires))) s ago") }
        let expected = marker(token) + " " + pass.command
        guard let payload = evalPayload(shellString) else { return (nil, "pass \(token.prefix(8)): no eval '…' in the shell string") }
        guard payload == expected else {
            let same = zip(payload, expected).prefix { $0 == $1 }.count
            return (nil, "pass \(token.prefix(8)): command differs at character \(same) of \(expected.count): ran "
                + String(payload.dropFirst(same).prefix(60)).debugDescription + ", approved "
                + String(expected.dropFirst(same).prefix(60)).debugDescription)
        }
        return (pass, "pass \(token.prefix(8)) redeemed for \(pass.paths.count) paths")
    }

    // MARK: Profile

    private static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func re(_ s: String) -> String { "#\"" + s + "\"" }

    static func escapeRegex(_ s: String) -> String {
        NSRegularExpression.escapedPattern(for: s)
    }

    /// Folders under home whose contents tools delete all the time and that can be rebuilt.
    static let rebuildableNames = ["node_modules", "target", "dist", "build", ".build", "DerivedData", ".next", ".nuxt",
                                   ".turbo", ".cache", ".parcel-cache", ".vite", ".svelte-kit", "coverage", "__pycache__",
                                   ".pytest_cache", ".mypy_cache", ".ruff_cache", ".gradle", ".cxx", ".expo", "Pods", ".tox",
                                   "storybook-static"]
    /// Files and folders tools regenerate in place: Capacitor's sync output, cargo's half-built
    /// target folder, SQLite's journals.
    static let regeneratedPatterns = [#"/ios/App/App/public(/|$)"#, #"/android/app/src/main/assets/public(/|$)"#,
                                      #"/capacitor-cordova-(ios|android)-plugins(/|$)"#,
                                      #"/(ios/App/App|android/app/src/main/res/xml)/config\.xml$"#,
                                      #"/capacitor\.(config|plugins)\.json$"#,
                                      #"/target[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9](/|$)"#,
                                      #"/[^/]+-(journal|wal|shm)$"#]

    static let rebuildableHomePaths = [".npm", ".cargo/registry", ".cargo/git", ".rustup/tmp", ".rustup/downloads", ".gradle",
                                       ".cache", ".node-gyp", ".bun/install/cache", ".pub-cache", ".m2", ".cocoapods",
                                       ".swiftpm", ".expo", ".android/cache", ".local/state", "Library/Caches", "Library/Logs",
                                       "Library/Developer/Xcode/DerivedData", "Library/Developer/CoreSimulator/Caches",
                                       "Library/Developer/CoreSimulator/Devices",
                                       "Library/org.swift.swiftpm", ".claude/shell-snapshots", ".claude/todos",
                                       ".claude/statsig", ".claude/debug"]

    /// Files tools replace by renaming a new copy over them. Their history is in git.
    static let replacedByToolsNames = ["package.json", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml",
                                       "Cargo.lock", "Podfile.lock", "Package.resolved", "project.pbxproj", ".DS_Store",
                                       "tsconfig.tsbuildinfo", "gradle.properties"]

    /// Files that switch the protection off or run code later outside the sandbox (in the user's own
    /// terminal, at login, on the next git commit). Paths relative to home, then patterns anywhere.
    static let protectedFiles = [".claude/settings.json", ".claude/settings.local.json", ".claude.json", ".local/bin/keyling",
                                 ".local/bin/" + executableName, ".gitconfig", ".zshrc", ".zshenv", ".zprofile", ".zlogin",
                                 ".zlogout", ".bashrc", ".bash_profile", ".profile", ".claude/CLAUDE.md", ".config/starship.toml"]
    /// Hooks, plugins, launch agents, shell and git config, and the bin folders on PATH: whatever is
    /// dropped there runs later in the user's terminal, at login or in a hook.
    static let protectedFolders = [".claude/hooks", ".claude/plugins", "Applications/Keyling.app", "Library/LaunchAgents",
                                   ".ssh", ".config/fish", ".config/git", ".config/atuin", ".local/share/claude",
                                   ".local/bin", ".bun/bin", ".cargo/bin", ".local/share/fnm"]
    /// Outside home: programs the user's own shell runs.
    static let protectedSystemFolders = ["/opt/homebrew", "/usr/local"]
    /// Claude Code settings, git and husky hooks, and MCP configs (Claude Code, Cursor and Gemini CLI start
    /// those servers outside the sandbox), in any repo. Only under home (`underHome`): a test's fake
    /// home in the temp folder is no one's real config.
    static let protectedPatterns = [#"/\.claude/settings(\.local)?\.json$"#, #"/\.git/hooks/[^/.]*$"#, #"/\.git/modules/.*/hooks/[^/.]*$"#, #"/\.husky/"#,
                                    #"/\.mcp\.json$"#, #"/\.cursor/mcp\.json$"#, #"/\.gemini/settings\.json$"#]
    /// The folders holding those: moved away, edited and moved back, they change the files without a write to their paths.
    static let protectedPatternFolders = [#"/\.git/hooks$"#, #"/\.git/modules/.*/hooks$"#, #"/\.(claude|husky|cursor|gemini)$"#]
    /// `update-build`: the updater builds that checkout outside the sandbox.
    static let protectedSupportFiles = [AgentBrowser.profilesName, "delete-passes", "delete-guard.log", "watch-settings.json", "watch-allowlist.json", "update-build",
                                        SecretReads.exceptionsName, DiscordAlertSettings.fileName, CodeFolders.fileName, SandboxCLI.allowedFileName,
                                        WatchDecoys.fileName, QueueFile.fileName]

    static func underHome(_ pattern: String, home: String) -> String {
        "^" + escapeRegex(home) + "(/.*)?" + pattern
    }

    /// Regexes, not `literal` and `subpath`, so they can ignore case like APFS does: `.MCP.json` is
    /// `.mcp.json` to Claude Code.
    static func protectedWrites(home: String, support: String) -> [String] {
        let file = { (path: String) in caselessRegex("^" + escapeRegex(path) + "$") }
        let folder = { (path: String) in caselessRegex("^" + escapeRegex(path) + "(/|$)") }
        let linked = linkTargets(home: home)
        return protectedFiles.map { file(home + "/" + $0) } + linked.files.map(file)
            + protectedFolders.map { folder(home + "/" + $0) } + linked.folders.map(folder)
            + protectedPatterns.map { caselessRegex(underHome($0, home: home)) }
            + protectedSupportFiles.map { folder(support + "/" + $0) }
            + (Support.otherName(of: support).map { [folder($0)] } ?? [])
            + protectedSystemFolders.map(folder)
    }

    private static func caselessRegex(_ pattern: String) -> String { "(regex \(re(SecretReads.caseless(pattern))))" }

    /// Case-insensitive, like APFS: `.claude/Settings.local.json` is the same file to Claude Code.
    /// Where safety files and folders that are links (dotfiles) lead. The kernel checks the path a
    /// write lands on, so a rule for the link alone would leave its target open. Read when the
    /// profile is built, for each call.
    static func linkTargets(home: String) -> (files: [String], folders: [String]) {
        // A file that isn't there yet would be created through the nearest folder that is.
        let resolved = { (path: String) -> String? in
            var existing = path, rest: [String] = []
            while Doctor.resolvedPath(existing) == nil, existing.count > home.count {
                rest.insert((existing as NSString).lastPathComponent, at: 0)
                existing = (existing as NSString).deletingLastPathComponent
            }
            return Doctor.resolvedPath(existing).map { ([$0] + rest).joined(separator: "/") }
        }
        let target = { (relative: String) -> String? in
            let path = home + "/" + relative
            return resolved(path).flatMap { $0 == path || $0 == DeleteGuard.canonical(home) + "/" + relative ? nil : $0 }
        }
        // The settings files' rule is a pattern that a dotfiles path (`dotfiles/claude/settings.json`) misses.
        let settings = [".claude/settings.json", ".claude/settings.local.json"]
        return ((protectedFiles + settings).compactMap(target), protectedFolders.compactMap(target))
    }

    static func isProtected(_ path: String, home: String, support: String) -> Bool {
        let linked = linkTargets(home: home)
        if linked.files.contains(where: { $0.lowercased() == path.lowercased() })
            || linked.folders.contains(where: { path.lowercased() == $0.lowercased() || path.lowercased().hasPrefix($0.lowercased() + "/") }) {
            return true
        }
        let other = Support.otherName(of: support)?.lowercased()
        let path = path.lowercased(), home = home.lowercased(), support = support.lowercased()
        let under = { (folder: String) in path == folder || path.hasPrefix(folder + "/") }
        if let other, under(other) { return true }
        if protectedFiles.contains(where: { path == home + "/" + $0.lowercased() }) { return true }
        if protectedFolders.contains(where: { under(home + "/" + $0.lowercased()) }) { return true }
        if protectedSupportFiles.contains(where: { under(support + "/" + $0.lowercased()) }) { return true }
        if protectedSystemFolders.contains(where: { under($0) }) { return true }
        return protectedPatterns.contains { path.range(of: underHome($0, home: home), options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// Where the kernel refuses deletes and renames: the code folders (nil: all of home, for the
    /// popup-only hook), `/Applications` and `/Volumes`.
    static func guardedRoots(home: String, codeFolders: [String]?) -> [String] {
        (codeFolders?.map { DeleteGuard.canonical(home + "/" + $0) } ?? [home]) + ["/Applications", "/Volumes"]
    }

    /// Build output inside a root: a rebuildable or allowed folder name below the root's direct
    /// children, which are whole projects whatever their name (a repo called `build`).
    static func rebuildableRegex(roots: [String], names: [String]) -> String {
        "^(" + roots.map(escapeRegex).joined(separator: "|") + ")/[^/]+/(.*/)?("
            + (rebuildableNames + names).map(escapeRegex).joined(separator: "|") + ")(/|$)"
    }

    /// Deletes here go without asking: outside the guarded roots, or in a folder tools rebuild.
    /// With code folders, the home folder itself and its top-level folders still ask: the kernel
    /// doesn't guard them, so the popup is all there is.
    static func isFreeToDelete(_ path: String, home: String, codeFolders: [String]? = nil, allowedNames: [String] = []) -> Bool {
        let roots = guardedRoots(home: home, codeFolders: codeFolders)
        if path == "/" || path == home || (roots + [home]).contains(where: { $0.hasPrefix(path + "/") }) { return false }
        if path.hasPrefix(home + "/") {
            let relative = String(path.dropFirst(home.count + 1))
            if rebuildableHomePaths.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") }) { return true }
        }
        guard roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else {
            return !(path.hasPrefix(home + "/") && !path.dropFirst(home.count + 1).contains("/"))
        }
        return path.range(of: rebuildableRegex(roots: roots, names: allowedNames), options: .regularExpression) != nil
    }

    /// Renaming a folder above a protected one or a code folder moves it without touching its path.
    static func protectedAncestors(home: String, support: String, codeFolders: [String]) -> [String] {
        let below = protectedFiles + protectedFolders + codeFolders
            + [support, Support.otherName(of: support)].compactMap { path in
                path.flatMap { $0.hasPrefix(home + "/") ? String($0.dropFirst(home.count + 1)) : nil }
            }
        var folders: Set = [home]
        for path in below {
            var parts = path.split(separator: "/").dropLast()
            while !parts.isEmpty {
                folders.insert(home + "/" + parts.joined(separator: "/"))
                parts = parts.dropLast()
            }
        }
        return folders.sorted()
    }

    /// Browsers with a window, also with --headless: `keyling browser chrome` starts Chrome for agents.
    /// chrome-headless-shell needs no LaunchServices and runs here with --no-sandbox.
    static let guiBrowserPattern = #"\.app/Contents/MacOS/(Google Chrome( for Testing| Canary| Beta| Dev)?|Chromium|firefox|Firefox Nightly|Microsoft Edge|Brave Browser)$"#

    static let refusedPrograms = ["/usr/bin/osascript", "/usr/bin/open", "/bin/launchctl", "/usr/bin/crontab", "/usr/bin/at",
                                  "/usr/bin/batch", "/usr/bin/shortcuts", "/usr/bin/automator", "/usr/bin/sudo", "/usr/bin/su",
                                  "/usr/bin/login", "/usr/bin/screen", "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux",
                                  "/usr/bin/sfltool"]

    /// `secretReadExceptions` nil: no secret-file rules. `hook`: a hook, not a Bash call.
    static func profile(home: String, support: String, allowed: [String] = [], writes: [String] = [], git: GitAllowance? = nil,
                        secretReadExceptions: [String]? = nil, codeFolders: [String] = CodeFolders.defaultFolders,
                        allowedNames: [String] = [], hook: Bool = false) -> String {
        let h = home
        let roots = guardedRoots(home: h, codeFolders: codeFolders)
        var lines = [
            "(version 1)",
            "(allow default)",
            "(deny file-write-unlink " + roots.map { "(subpath \(q($0)))" }.joined(separator: " ") + ")",
        ]
        var allow: [String] = []
        let rebuildable = "(regex \(re(rebuildableRegex(roots: roots, names: allowedNames))))"
        allow.append(rebuildable)
        allow.append("(regex \(re(#"/[^/]*(\.tmp|\.temp|\.swp|\.swx|\.orig|\.rej|~|~[0-9]+)$"#)))")
        allow.append("(regex \(re(#"/\.[^/]*\.sw[a-p]$|/\.#[^/]*$|/sed[A-Za-z0-9]+$|/\.![0-9]+![^/]*$|/\.tmp[^/]*$|/tmp$|/tmp[-_.][^/]*$"#)))")
        allow += regeneratedPatterns.map { "(regex \(re($0)))" }
        allow.append("(regex \(re("/(" + replacedByToolsNames.map(escapeRegex).joined(separator: "|") + ")$")))")
        allow.append("(regex \(re(#"/\.git/"#)))")
        allow.append("(subpath \(q(support)))")
        if let git { allow.append("(subpath \(q(git.repo)))") }
        lines.append("(allow file-write-unlink " + allow.joined(separator: " ") + ")")
        // A code folder's direct children are projects, whatever the temp-file rules above say of their names.
        let projects = codeFolders.map { "(regex \(re("^" + escapeRegex(DeleteGuard.canonical(h + "/" + $0)) + "/[^/]+$")))" }
        lines.append("(deny file-write-unlink " + projects.joined(separator: " ") + ")")
        // git history and hooks stay put even inside the exceptions above.
        lines.append("(deny file-write-unlink " + gitHistory.map(caselessRegex).joined(separator: " ") + ")")
        if let git {
            let keep = git.keep.map { $0.hasSuffix("/") ? "(subpath \(q(String($0.dropLast()))))" : "(literal \(q($0)))" }
            lines.append("(deny file-write-unlink " + keep.joined(separator: " ") + ")")
        }
        // Without this the unlink allows above would let safety files be deleted, though not written.
        let folders = protectedPatternFolders.map { caselessRegex(underHome($0, home: h)) }
        let patterns = (protectedPatterns.map { caselessRegex(underHome($0, home: h)) } + folders).joined(separator: " ")
        let ancestors = protectedAncestors(home: h, support: support, codeFolders: codeFolders).map { "(literal \(q($0)))" }
        lines.append("(deny file-write-unlink " + (protectedWrites(home: h, support: support) + folders + ancestors).joined(separator: " ") + ")")
        // Repo config only counts at a project root; packages in node_modules ship `.husky/` and `.mcp.json`.
        lines.append("(allow file-write-unlink (require-all \(rebuildable) (require-any \(patterns))))")
        if !allowed.isEmpty {
            lines.append("(allow file-write-unlink " + allowed.map { "(subpath \(q($0)))" }.joined(separator: " ") + ")")
        }
        lines.append("(deny file-write* " + protectedWrites(home: h, support: support).joined(separator: " ") + ")")
        if !writes.isEmpty {
            let literals = writes.map { "(literal \(q($0)))" }.joined(separator: " ")
            // A rule for one operation beats a file-write* rule whatever their order, so the unlink
            // git does before writing the new version needs its own allow over the denies above.
            lines.append("(allow file-write* " + literals + ")")
            lines.append("(allow file-write-unlink " + literals + ")")
        }
        // Renaming the folder away, editing a copy and renaming it back would forge its files.
        lines.append("(deny file-write-unlink (literal \(q(support))))")
        if let secretReadExceptions { lines += SecretReads.profileLines(home: h, exceptions: secretReadExceptions, codeFolders: codeFolders, hook: hook) }
        lines.append("(deny file-read* (subpath \(q(support + "/delete-passes"))))")
        lines += escapeDenials
        return lines.joined(separator: "\n")
    }

    /// Ways to have a process outside the sandbox do the work. Also used by the delete preview.
    static var escapeDenials: [String] {
        ["(deny process-exec " + refusedPrograms.map { "(literal \(q($0)))" }.joined(separator: " ") + ")",
         // Not an escape: they abort without LaunchServices, and each abort is a crash dialog for the user.
         "(deny process-exec (regex \(re(guiBrowserPattern))))",
         "(deny appleevent-send)",
         #"(deny mach-lookup (global-name-regex #"^com\.apple\.(coreservices\.launchservicesd|lsd\.)"))"#,
         #"(deny network-outbound (remote ip "localhost:22"))"#,
         // Docker's API is root on its VM and mounts the home folder. A tmux server the user started
         // runs whatever a client sends it, outside the sandbox; copying the tmux binary changes nothing.
         "(deny network-outbound (remote unix-socket (path-regex \(re(SecretReads.caseless(#"/[^/]*(docker|podman)[^/]*\.sock$"#))))))",
         #"(deny network-outbound (remote unix-socket (path-regex #"/tmux-[0-9]+/")))"#]
    }

    /// git's objects and the folders that hold them and the refs: moving or deleting these loses
    /// history. Also inside submodules (`.git/modules/<name>/`).
    static let gitHistory: [String] = {
        let inside = [#"objects/[0-9a-fA-F][0-9a-fA-F]/[0-9a-fA-F]+$"#, #"objects/pack/pack-[0-9a-fA-F]+\.(pack|idx|rev|bitmap|promisor|mtimes)$"#,
                      #"objects$"#, #"objects/[0-9a-fA-F][0-9a-fA-F]$"#, #"objects/pack$"#, #"objects/info$"#, #"refs$"#, #"logs$"#]
        return inside.flatMap { [#"/\.git/"# + $0, #"/\.git/modules/.+/"# + $0] }
    }()

    // MARK: Plain git commands

    static let gitWorkingTreeCommands: Set<String> = ["checkout", "switch", "merge", "pull", "rebase", "cherry-pick", "revert",
                                                      "am", "stash", "mv", "rm", "submodule", "worktree"]

    struct PlainGit: Equatable {
        var repo: String
        /// `git stash` takes away what it saved first: changed files, and with -u or -a more.
        var stashes: Stash? = nil
        /// A `git commit` chained with && before the first rewrite: what it commits is in git by then.
        var commitsFirst: Commit? = nil
        /// Programs after the git commands (`git pull && npm install`) run with the same allowance.
        var runsOtherPrograms = false
    }

    enum Stash: Equatable {
        case changes, untrackedToo, ignoredToo
    }

    /// `all`: `commit -a` or after `add -u`; `allWithNewFiles`: after `add -A`.
    enum Commit: Int, Comparable {
        case staged, all, allWithNewFiles
        static func < (a: Commit, b: Commit) -> Bool { a.rawValue < b.rawValue }
    }

    /// A git command with the global options that only change where it looks or how it prints taken off.
    struct GitCall: Equatable {
        var dirs: [String] = []
        var sub: String
        var rest: [String]
        /// `-c key=value`, which can make git run programs.
        var setsConfig = false
    }

    /// Nil when the words aren't git or carry another global option (`--git-dir`, `--work-tree`, ...).
    static func gitCall(_ words: [String]) -> GitCall? {
        guard words.first == "git" else { return nil }
        var call = GitCall(sub: "", rest: [])
        var i = 1
        while i < words.count {
            switch words[i] {
            case "-C", "-c":
                guard i + 1 < words.count else { return nil }
                if words[i] == "-C" { call.dirs.append(words[i + 1]) } else { call.setsConfig = true }
                i += 2
            case "--no-pager", "-P", "--no-optional-locks", "--literal-pathspecs":
                i += 1
            case let word where word.hasPrefix("-"):
                return nil
            default:
                call.sub = words[i]
                call.rest = Array(words[(i + 1)...])
                return call
            }
        }
        return nil
    }

    static let treeRewriteCommands = ["checkout", "switch", "merge", "pull", "rebase", "cherry-pick", "revert", "am", "stash"]

    /// Listing stashes, or a new branch where HEAD is (`checkout -b x`, `switch -c x`), leaves the files alone.
    static func rewritesTree(_ call: GitCall) -> Bool {
        guard treeRewriteCommands.contains(call.sub) else { return false }
        if call.sub == "stash", let action = call.rest.first, ["list", "show"].contains(action) { return false }
        if ["checkout", "switch"].contains(call.sub), call.rest.count == 2, ["-b", "-c", "--create"].contains(call.rest[0]) { return false }
        return true
    }

    struct GitSegment: Equatable {
        var words: [String]
        /// Runs only when the segment before succeeded.
        var afterAnd: Bool
        /// Runs only when the segment before failed.
        var afterOr = false
        /// Its output goes into filters, whose exit status (no pipefail) and subshell (a piped `cd`) hide its own.
        var piped = false

        /// A `cd` that surely moves the commands after it.
        var movesTheRest: Bool { words.first == "cd" && words.count == 2 && !piped && !afterOr }
    }

    /// Programs that only read and print. They may share a plain git call, as a command of their own
    /// or after a `|`, because nothing they do can delete a file. (Not `rg` or `sort`: `--pre` and `--compress-program` run programs.)
    static let readOnlyPrograms: Set<String> = ["ls", "echo", "printf", "pwd", "true", "cat", "head", "tail", "grep", "egrep",
                                                "fgrep", "wc", "uniq", "cut", "tr", "date", "basename", "dirname", "column"]

    /// Output thrown away or merged; anything else that redirects is refused.
    private static let harmlessRedirects = ["2>&1", "2>/dev/null", ">/dev/null", "1>/dev/null", "&>/dev/null"]

    /// The call split into commands on unquoted `&&`, `||` and `;`, quotes removed, each command's
    /// pipe into read-only filters dropped. Also allowed: `2>&1` and output sent to /dev/null. Nil
    /// for anything else the shell would expand, redirect or run.
    static func gitSegments(_ command: String) -> [GitSegment]? {
        let text = Substring(command.trimmingCharacters(in: .whitespacesAndNewlines))
        var segments: [GitSegment] = [], words: [String] = [], word = "", inWord = false, afterAnd = false, afterOr = false
        var piped = false
        var head: [String]?
        var quote: Character?
        func endWord() { if inWord { words.append(word) }; word = ""; inWord = false }
        func endStage() -> Bool {
            endWord()
            guard let first = words.first else { return false }
            if head == nil { head = words } else if readOnlyPrograms.contains(first) { piped = true } else { return false }
            words = []
            return true
        }
        func endSegment(_ joint: String) -> Bool {
            guard endStage(), let command = head else { return false }
            segments.append(GitSegment(words: command, afterAnd: afterAnd, afterOr: afterOr, piped: piped))
            head = nil; piped = false; afterAnd = joint == "&&"; afterOr = joint == "||"
            return true
        }
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if let open = quote {
                if c == open { quote = nil } else if open == "\"" && "$`\\".contains(c) { return nil } else { word.append(c) }
            } else if c == "'" || c == "\"" {
                quote = c; inWord = true
            } else if c == " " || c == "\t" {
                endWord()
            } else if !inWord, let redirect = harmlessRedirects.first(where: { text[i...].hasPrefix($0) }),
                      text[i...].dropFirst(redirect.count).first.map({ " \t;&|".contains($0) }) ?? true {
                i = text.index(i, offsetBy: redirect.count - 1)
            } else if c == ";" {
                guard endSegment(";") else { return nil }
            } else if c == "&" || c == "|" {
                let next = text.index(after: i)
                if next < text.endIndex, text[next] == c {
                    guard endSegment(String([c, c])) else { return nil }
                    i = next
                } else {
                    guard c == "|", endStage() else { return nil }
                }
            } else if "`$<>(){}\\\n*?[]".contains(c) {
                return nil
            } else {
                word.append(c); inWord = true
            }
            i = text.index(after: i)
        }
        guard quote == nil, endSegment(";") else { return nil }
        return segments
    }

    private static func unquotedPipe(_ text: Substring) -> Substring.Index? {
        var quote: Character?
        for i in text.indices {
            let c = text[i]
            if let open = quote { if c == open { quote = nil } } else if c == "'" || c == "\"" { quote = c } else if c == "|" { return i }
        }
        return nil
    }

    /// The call holds a git command that rewrites the working tree but is not shaped as a plain git
    /// call, so the sandbox would stop that command half-way.
    static func needsPlainGit(_ command: String) -> Bool {
        let unquoted = command.replacingOccurrences(of: #"'[^']*'|"[^"]*""#, with: "''", options: .regularExpression)
        let options = #"((-C|-c)\s+\S+\s+|-\S+\s+)*"#
        guard unquoted.range(of: #"(^|[\s;&|(])git\s+"# + options + "(" + treeRewriteCommands.joined(separator: "|") + #")(\s|$|;)"#,
                             options: .regularExpression) != nil else { return false }
        guard let segments = gitSegments(command) else { return true }
        let calls = segments.map { gitCall($0.words) }
        if zip(segments, calls).contains(where: { $0.words.first == "git" && $1 == nil }) { return true }
        guard calls.contains(where: { $0.map(rewritesTree) ?? false }) else { return false }
        if calls.contains(where: { $0?.setsConfig == true }) { return true }
        let firstGit = segments.firstIndex { $0.words.first == "git" } ?? segments.count
        let othersFrom = otherProgramsStart(segments)
        return segments.enumerated().contains { index, segment in
            let first = segment.words.first ?? ""
            return !(first == "git" || readOnlyPrograms.contains(first) || (index < firstGit && segment.movesTheRest) || index >= othersFrom)
        }
    }

    /// Other programs may follow the last git command that changes the working tree, chained with
    /// &&: they run only once git is done, and the allowance gives them nothing git couldn't
    /// restore. Before it they could delete what git was about to save, or make git fail half-way.
    private static func otherProgramsStart(_ segments: [GitSegment]) -> Int {
        let last = segments.lastIndex { gitCall($0.words).map { gitWorkingTreeCommands.contains($0.sub) } ?? false } ?? segments.count
        guard last < segments.count else { return segments.count }
        return segments[(last + 1)...].allSatisfy(\.afterAnd) ? last + 1 : segments.count
    }

    /// A Bash call of git commands and read-only programs (chained with `&&`, `||` or `;`, after an
    /// optional `cd`), where at least one changes the working tree as part of normal work and the rest
    /// leave it alone, optionally followed by other programs (`otherProgramsStart`). Returns the repo
    /// it works in. Forcing variants need the user; discards go through the delete guard.
    static func plainGit(_ command: String, cwd: String) -> PlainGit? {
        guard let segments = gitSegments(command) else { return nil }
        var dir = cwd
        var plain: PlainGit?
        var commits: Commit?
        var adds: Commit?
        var others = false
        let othersFrom = otherProgramsStart(segments)
        for (index, segment) in segments.enumerated() {
            let words = segment.words
            if index >= othersFrom, words.first != "git" {
                others = true
                continue
            }
            if words.first == "cd" {
                guard !segments[..<index].contains(where: { $0.words.first == "git" }), segment.movesTheRest else { return nil }
                dir = resolve(words[1], from: dir)
                continue
            }
            // Before the first rewrite, a link that runs whatever happened before cuts the chain of add and commit.
            let chained = index == 0 || segment.afterAnd
            if plain == nil, !chained { commits = nil; adds = nil }
            if let first = words.first, readOnlyPrograms.contains(first) { continue }
            guard let call = gitCall(words), !call.setsConfig else { return nil }
            let here = call.dirs.reduce(dir) { resolve($1, from: $0) }
            let sub = call.sub, rest = call.rest
            if gitWorkingTreeCommands.contains(sub) {
                guard rewritesPlainly(sub, rest, dir: here), let repo = repoRoot(DeleteGuard.canonical(here)),
                      plain == nil || plain?.repo == repo else { return nil }
                let stash = sub == "stash" ? stashes(rest) : nil
                plain = PlainGit(repo: repo, stashes: [plain?.stashes, stash].compactMap { $0 }.first,
                                 commitsFirst: plain == nil ? (segment.afterAnd ? commits : nil) : plain?.commitsFirst)
            } else if !leavesTheTree(sub, rest) {
                return nil
            } else if plain == nil, chained, !segment.piped, sub == "add" {
                adds = max(adds ?? .staged, addsAll(rest, here: here) ?? .staged)
            } else if plain == nil, chained, !segment.piped, sub == "commit" {
                commits = max(commits ?? .staged, adds ?? .staged, commitsAll(rest) ? .all : .staged)
            }
        }
        plain?.runsOtherPrograms = others
        return plain
    }

    /// What `git stash` saves before it takes it away; nil for `pop` and `apply`, which save nothing.
    private static func stashes(_ rest: [String]) -> Stash? {
        let action = rest.first { !$0.hasPrefix("-") }
        guard action == nil || action == "push" || action == "save" else { return nil }
        if rest.contains(where: { $0 == "-a" || $0 == "--all" }) { return .ignoredToo }
        if rest.contains(where: { $0 == "-u" || $0 == "--include-untracked" }) { return .untrackedToo }
        return .changes
    }

    /// `add -A` (or `.` at the repo's top) stages new files too, `add -u` every change to tracked ones.
    private static func addsAll(_ rest: [String], here: String) -> Commit? {
        if rest.contains(where: { $0 == "-A" || $0 == "--all" }) { return .allWithNewFiles }
        if rest == ["."], repoRoot(DeleteGuard.canonical(here)) == DeleteGuard.canonical(here) { return .allWithNewFiles }
        if rest.contains(where: { $0 == "-u" || $0 == "--update" }) { return .all }
        return nil
    }

    /// `-a`, `--all`, or `a` in a cluster of short flags before the one taking the message.
    private static func commitsAll(_ rest: [String]) -> Bool {
        rest.contains { word in
            if word == "--all" { return true }
            guard word.hasPrefix("-"), !word.hasPrefix("--") else { return false }
            for c in word.dropFirst() {
                if c == "a" { return true }
                if "mFCc".contains(c) { return false }
            }
            return false
        }
    }

    static func resolve(_ word: String, from dir: String, home: String = Home.url.path) -> String {
        let target = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if target.hasPrefix("/") { return target }
        if target == "~" || target.hasPrefix("~/") { return home + target.dropFirst() }
        return dir + "/" + target
    }

    /// Words that make a working-tree git command force, discard or run code; also anything starting
    /// with `-f` or `--exec`. (`rebase -x` runs commands too: `runsCommands`.)
    static let forcingGitWords: Set<String> = ["-f", "--force", "-D", "--hard", "drop", "clear", "--discard-changes", "-B", "--ours",
                                               "--theirs", "remove", "prune", "--", "--exec", "deinit"]
    /// A checkout or switch that discards changes: the delete guard lists the changed files and its
    /// approved pass lets git replace them; the other files are git's to replace anyway.
    static let discardingSwitchWords: Set<String> = ["-f", "--force", "--discard-changes"]

    private static func rewritesPlainly(_ sub: String, _ rest: [String], dir: String) -> Bool {
        let forcing = { (word: String) in
            if ["checkout", "switch"].contains(sub), discardingSwitchWords.contains(word) { return false }
            return forcingGitWords.contains(word) || word.hasPrefix("-f") || word.hasPrefix("--exec")
        }
        guard !rest.contains(where: forcing) else { return false }
        if sub == "rebase" && rest.contains(where: runsCommands) { return false }
        if sub == "worktree" && rest.first != "add" { return false }
        // `git stash -q` and `git stash -q pop`: the action is the first word that isn't a flag.
        if sub == "stash", let action = rest.first(where: { !$0.hasPrefix("-") }), !["push", "pop", "apply", "save"].contains(action) { return false }
        // `git checkout HEAD .` restores files: a path among the arguments means discarding changes.
        if ["checkout", "switch"].contains(sub),
           rest.contains(where: { $0 == "." || (!$0.hasPrefix("-") && FileManager.default.fileExists(atPath: dir + "/" + $0)) }) { return false }
        if sub == "rm" && !rest.contains("--cached") { return false }
        return true
    }

    /// `rebase -x <cmd>` in all its spellings: glued (`-xmake`), in a cluster (`-ix make`), or as an
    /// abbreviated long option (`--exe=make`), which git accepts.
    private static func runsCommands(_ word: String) -> Bool {
        if word.hasPrefix("--") { return word.count >= 4 && "--exec".hasPrefix(word.prefix { $0 != "=" }) }
        return word.hasPrefix("-") && word.dropFirst().contains("x")
    }

    /// git commands that may share a Bash call with a working-tree command.
    static let gitTreeNeutralCommands: [String] = ["status", "log", "diff", "show", "fetch", "add", "commit", "branch", "tag",
                                                   "rev-parse", "push"]

    private static func leavesTheTree(_ sub: String, _ rest: [String]) -> Bool {
        switch sub {
        case _ where gitTreeNeutralCommands.contains(sub):
            return true
        case "reset":
            return !rest.contains { ["--hard", "--merge", "--keep"].contains($0) }
        case "restore":
            return rest.contains { $0 == "--staged" || $0 == "-S" } && !rest.contains { $0 == "--worktree" || $0 == "-W" }
        default:
            return false
        }
    }

    /// What a plain git command may delete: its repo, minus everything git could not restore.
    /// `keep` lists untracked and ignored entries (except build folders), uncommitted changes
    /// (except for `git stash`, which saves them first), submodules, and every folder above those,
    /// so none of it can be deleted or moved away. Folders end in "/". A short list, unlike the
    /// tracked files: a profile with thousands of rules crashes sandbox-exec.
    struct GitAllowance: Equatable {
        var repo: String
        var keep: [String]
    }

    /// sandbox-exec aborts somewhere below 5,000 path rules and takes seconds well before that.
    static let maximumKept = 200

    /// No allowance for a repo at home or directly in a top-level folder: there `git init` would
    /// turn everything into "the repo".
    static func plainGitAllowance(_ command: String, cwd: String, home: String) -> GitAllowance? {
        guard let plain = plainGit(command, cwd: cwd) else { return nil }
        let repo = plain.repo
        guard repo.hasPrefix(home + "/"), repo.dropFirst(home.count + 1).split(separator: "/").count >= 2 else { return nil }
        guard let status = SafeGit.run(repo, ["--no-optional-locks", "status", "--porcelain=v1", "-z", "--ignored",
                                                            "--untracked-files=normal", "--no-renames"]), status.status == 0,
              let stage = SafeGit.run(repo, ["ls-files", "-z", "--stage"]), stage.status == 0 else { return nil }
        var keep = Set<String>()
        for record in status.output.split(separator: "\0") where record.count > 3 {
            let code = record.prefix(2), path = repo + "/" + record.dropFirst(3)
            switch code {
            case "!!" where isFreeToDelete(path.hasSuffix("/") ? String(path.dropLast()) : path, home: home): continue
            case "!!":
                if plain.stashes != .ignoredToo { keep.insert(path) }
            case "??":
                if plain.stashes != .untrackedToo && plain.stashes != .ignoredToo && plain.commitsFirst != .allWithNewFiles { keep.insert(path) }
            default:
                let committed = plain.commitsFirst.map { $0 >= .all || code.last == " " } ?? false
                if plain.stashes == nil && !committed { keep.insert(path) }
            }
        }
        // Submodules are repos of their own, with their own uncommitted work.
        for record in stage.output.split(separator: "\0") where record.hasPrefix("160000 ") {
            if let tab = record.firstIndex(of: "\t") { keep.insert(repo + "/" + record[record.index(after: tab)...] + "/") }
        }
        guard let kept = fold(keep, repo: repo) else { return nil }
        return GitAllowance(repo: repo, keep: kept)
    }

    /// Adds the folders above each entry, and while that is too many rules, keeps the deepest
    /// entries' parent folders whole instead: more protection, fewer rules. Nil when only the
    /// whole repo would fit.
    static func fold(_ entries: Set<String>, repo: String) -> [String]? {
        var keep = entries
        let depth = { (entry: String) in entry.split(separator: "/").count }
        while true {
            var folders: Set<String> = [repo]
            for entry in keep {
                var folder = ((entry.hasSuffix("/") ? String(entry.dropLast()) : entry) as NSString).deletingLastPathComponent
                while folder.count > repo.count, folders.insert(folder).inserted {
                    folder = (folder as NSString).deletingLastPathComponent
                }
            }
            let all = keep.union(folders)
            if all.count <= maximumKept { return all.sorted() }
            guard let deepest = keep.map(depth).max(), deepest > depth(repo) + 1 else { return nil }
            keep = Set(keep.map { entry in
                guard depth(entry) == deepest else { return entry }
                return ((entry.hasSuffix("/") ? String(entry.dropLast()) : entry) as NSString).deletingLastPathComponent + "/"
            })
        }
    }

    /// With a pass the payload starts with its marker, which is not git: judge the approved command.
    static func gitAllowance(_ payload: String, pass: Pass?, cwd: String, home: String) -> GitAllowance? {
        plainGitAllowance(pass?.command ?? payload, cwd: cwd, home: home)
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

    /// Keyling's own hook must run outside the sandbox: it previews in a sandbox itself and asks the user.
    /// The user's own hooks run as before: their commands come from `~/.claude/settings.json` and their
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

    /// Claude Code starts MCP servers through this prefix too, as `command args…`. Firefox and the
    /// simulators can't start inside a sandbox, so a server the user configured runs outside: one from
    /// `~/.claude.json` or an installed plugin, which the sandbox keeps Claude from changing. A
    /// repo's `.mcp.json` is the agent's to write, so its servers stay inside. Returns the argv to run.
    static func trustedServer(_ shellString: String, home: String) -> [String]? {
        guard unquotedPipe(Substring(shellString)) == nil, let segments = gitSegments(shellString),
              segments.count == 1 else { return nil }
        let words = segments[0].words
        return serverCommands(home: home).contains(words) ? words : nil
    }

    static func serverCommands(home: String) -> Set<[String]> {
        var commands = Set<[String]>()
        func add(_ servers: Any?, root: String?) {
            guard let servers = servers as? [String: Any] else { return }
            for case let server as [String: Any] in servers.values {
                guard let command = server["command"] as? String else { continue }
                let argv = [command] + (server["args"] as? [Any] ?? []).compactMap { $0 as? String }
                commands.insert(argv.map { word in root.map { word.replacingOccurrences(of: "${CLAUDE_PLUGIN_ROOT}", with: $0) } ?? word })
            }
        }
        func json(_ path: String) -> [String: Any]? {
            FileManager.default.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        if let config = json(home + "/.claude.json") {
            add(config["mcpServers"], root: nil)
            for case let project as [String: Any] in (config["projects"] as? [String: Any] ?? [:]).values {
                add(project["mcpServers"], root: nil)
            }
        }
        // ~/.claude/plugins/cache/<marketplace>/<plugin>/<version>
        let cache = home + "/.claude/plugins/cache"
        func list(_ path: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] }
        for marketplace in list(cache) {
            for plugin in list("\(cache)/\(marketplace)") {
                for version in list("\(cache)/\(marketplace)/\(plugin)") {
                    let root = "\(cache)/\(marketplace)/\(plugin)/\(version)"
                    if let file = json(root + "/.mcp.json") { add(file["mcpServers"] ?? file, root: root) }
                    add(json(root + "/.claude-plugin/plugin.json")?["mcpServers"], root: root)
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
        // Outside the sandbox no variable may make the program load other code.
        func unsetCodeLoadingVariables(_ extra: [String]) {
            let names = ["NODE_OPTIONS", "PYTHONSTARTUP", "PYTHONPATH", "PERL5OPT", "RUBYOPT"] + extra
            for name in ProcessInfo.processInfo.environment.keys where name.hasPrefix("DYLD_") || names.contains(name) {
                unsetenv(name)
            }
        }
        if let server = trustedServer(shellString, home: home) {
            unsetCodeLoadingVariables([])
            return executeSearchingPath(server)
        }
        if isTrustedHook(shellString, home: home, ownPath: ownPath) {
            // The hook runs through the shell, so its startup files and git's config count too.
            unsetCodeLoadingVariables(["ZDOTDIR", "BASH_ENV", "ENV", "GIT_CONFIG_PARAMETERS"])
            setenv("PATH", "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin", 1)
            return execute([shell, "-f", "-c", shellString])
        }
        let support = Support.folder.path
        var allowed: [String] = []
        let redeemed = redeemExplained(shellString)
        if let pass = redeemed.pass {
            allowed = pass.paths
        }
        if let why = redeemed.why {
            DeleteGuard.audit("shell\n" + why)
            if redeemed.pass == nil {
                FileHandle.standardError.write(Data("keyling: The user's approval could not be used (\(why)). What it approved will fail in this call; tell the user, do not retry another way.\n".utf8))
            }
        }
        // Only Bash calls arrive wrapped in `eval`.
        let payload = evalPayload(shellString)
        let git = gitAllowance(payload ?? "", pass: redeemed.pass, cwd: FileManager.default.currentDirectoryPath,
                               home: DeleteGuard.canonical(home))
        let profile = profile(home: home, support: support, allowed: allowed, writes: redeemed.pass?.writes ?? [], git: git,
                              secretReadExceptions: SecretReads.load().map(\.path), codeFolders: CodeFolders.load(),
                              allowedNames: SandboxCLI.loadAllowed(),
                              hook: payload == nil)
        // Build tools that would start their own sandbox check this (it would fail nested).
        setenv("KEYLING_SANDBOX", "1", 1)
        // gc can't delete loose objects in here, so it would only add packs. The user's terminal runs it.
        if ProcessInfo.processInfo.environment["GIT_CONFIG_COUNT"] == nil {
            setenv("GIT_CONFIG_COUNT", "2", 1)
            setenv("GIT_CONFIG_KEY_0", "gc.auto", 1); setenv("GIT_CONFIG_VALUE_0", "0", 1)
            setenv("GIT_CONFIG_KEY_1", "maintenance.auto", 1); setenv("GIT_CONFIG_VALUE_1", "false", 1)
        }
        return execute(["/usr/bin/sandbox-exec", "-p", profile, shell, "-c", shellString])
    }

    private static func execute(_ argv: [String]) -> Int32 {
        let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        execv(argv[0], cArgs)
        FileHandle.standardError.write(Data("keyling-shell: could not start \(argv[0]): \(String(cString: strerror(errno)))\n".utf8))
        return 126
    }

    private static func executeSearchingPath(_ argv: [String]) -> Int32 {
        let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        execvp(argv[0], cArgs)
        FileHandle.standardError.write(Data("keyling-shell: could not start \(argv[0]): \(String(cString: strerror(errno)))\n".utf8))
        return 127
    }
}
