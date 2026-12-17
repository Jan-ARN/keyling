import Foundation

/// Places where developer tools run commands on their own: Claude Code hooks, plugins and MCP
/// servers, editor tasks that run when a folder opens, editor extensions, git config and ssh
/// config. The 2026 npm worms (Mini Shai-Hulud, ChainDrop) persist here, not in LaunchAgents:
/// a SessionStart hook runs again in every Claude Code session, a `folderOpen` task on every
/// project open.
///
/// Only the lines that can start something are kept, so Claude Code rewriting `~/.claude.json`
/// many times a minute, or a theme change in settings.json, stays quiet. The lines are compared
/// like shell startup files: by hash, with added lines shown redacted.
enum WatchDevHooks {
    enum Kind: Equatable, CaseIterable { case claudeSettings, claudeSkill, mcp, editorTasks, extensions, gitConfig, repoGitConfig, sshConfig, authorizedKeys,
                                wormFile, brewEnv, brewTrust, brewTaps, workflow, claudePlugin, browserExtensions }

    /// What a kind watches, shown after the name of the check that filed its event.
    static func checkName(_ kind: Kind) -> String {
        switch kind {
        case .claudeSettings: "Claude Code hooks"
        case .claudeSkill: "Claude Code skills and commands"
        case .mcp: "MCP servers"
        case .editorTasks: "editor tasks"
        case .extensions: "editor extensions"
        case .gitConfig: "git config"
        case .repoGitConfig: "a repo's git config"
        case .sshConfig: "ssh config"
        case .authorizedKeys: "ssh authorized keys"
        case .wormFile: "worm loader files"
        case .brewEnv: "Homebrew settings"
        case .brewTrust: "Homebrew trusted taps"
        case .brewTaps: "Homebrew taps"
        case .workflow: "GitHub workflows"
        case .claudePlugin: "Claude Code plugins"
        case .browserExtensions: "browser extensions"
        }
    }

    static let brewKinds: Set<Kind> = [.brewEnv, .brewTrust, .brewTaps]
    /// Repo files a new worktree or clone brings from git (`WatchSkillOrigin`). Not Claude Code
    /// settings or worm loader files: worms commit those to spread, so a clone of one alerts.
    /// A repo's `.git/config` is never committed; a worktree's is compared with its repo's.
    static let knownFromGit: Set<Kind> = [.workflow, .claudeSkill, .mcp, .editorTasks]

    /// The kind of a path this check watches; nil for others (a LaunchAgent, a shell startup
    /// file), which `kind(of:)` would file as Claude Code settings.
    static func watchedKind(of path: String) -> Kind? {
        let kind = kind(of: path)
        guard kind == .claudeSettings else { return kind }
        return path.hasSuffix("/.claude/settings.json") || path.hasSuffix("/.claude/settings.local.json") ? kind : nil
    }

    /// Bump it when a kind is added or a kind's lines change format, and say in `isNew` what the
    /// new version records.
    static let baselineVersion = 8

    /// A change a baseline recorded with `version` could not have seen, because its kind or line
    /// format came later. It is learned silently once; everything else alerts as usual.
    static func isNew(_ change: WatchAutostartChange, since version: Int) -> Bool {
        let kind = kind(of: change.path)
        switch kind {
        case .extensions, .brewEnv, .brewTrust, .brewTaps: if version < 2 { return true }
        // Recorded since 3, read through git since 5.
        case .repoGitConfig: if version < 5 { return true }
        case .claudeSkill: if version < 4 { return true }
        case .workflow, .claudePlugin, .browserExtensions: if version < 7 { return true }
        default: break
        }
        if version < 8, kind == .browserExtensions,
           chromiumBrowsersSince8.contains(where: { change.path.contains("/Library/Application Support/\($0)/") }) { return true }
        // Programs that hooks and MCP servers start are pinned since 6, core.hooksPath scripts since 7.
        return onlyPinsChanged(change) && (version < 6 || version < 7 && [.gitConfig, .repoGitConfig].contains(kind))
    }

    static func claudeSettings(home: String) -> [String] {
        [home + "/.claude/settings.json", home + "/.claude/settings.local.json"]
    }

    static func editorUserDirs(home: String) -> [String] {
        ["VSCodium", "Code", "Cursor", "Windsurf"].map { home + "/Library/Application Support/\($0)/User" }
    }

    static func extensionDirs(home: String) -> [String] {
        [".vscode-oss", ".vscode", ".cursor", ".windsurf"].map { home + "/\($0)/extensions" }
    }

    /// Files in the home folder, checked by stat every 10 s.
    static func homePaths(home: String) -> [String] {
        claudeSettings(home: home) + [home + "/.claude.json", home + "/.gitconfig", home + "/.config/git/config", home + "/.ssh/config",
                                      home + "/.ssh/authorized_keys", home + "/.cursor/mcp.json", home + "/.gemini/settings.json"]
            + editorUserDirs(home: home).map { $0 + "/tasks.json" }
    }

    static func claudeJSON(home: String) -> String { home + "/.claude.json" }

    /// Everything whose stat change means "look again": the home files, the extension and skill
    /// folders (a folder's mtime moves when an entry is added) and each skill's SKILL.md.
    /// Not `~/.claude.json`: Claude Code rewrites it every few seconds, so it has its own check
    /// that looks only at its MCP servers (`mcpSignature`).
    static func pollPaths(home: String) -> [String] {
        let skills = home + "/.claude/skills"
        let skillDirs = ((try? FileManager.default.contentsOfDirectory(atPath: skills)) ?? []).sorted().map { skills + "/" + $0 }
        let claudeJSON = claudeJSON(home: home)
        return homePaths(home: home).filter { $0 != claudeJSON } + extensionDirs(home: home) + WatchBrew.configPaths(home: home) + WatchBrew.pollPaths()
            + [skills, home + "/.claude/commands"] + skillDirs + skillDirs.map { $0 + "/SKILL.md" }
    }

    /// Skill folders and command files under `base` (the home folder or a checkout).
    static func skillPaths(_ base: String, files: WatchFileSource) -> [String] {
        (files.list(base + "/.claude/skills") ?? []).filter { !($0 as NSString).lastPathComponent.hasPrefix(".") }
            + (files.list(base + "/.claude/commands") ?? []).filter { $0.hasSuffix(".md") }
    }

    /// Per repo under the code folder: what Claude Code and the editor run from a checkout. A
    /// worm commits these into branches, so `git pull` can bring them.
    static let repoFiles = [".claude/settings.json", ".claude/settings.local.json", ".mcp.json", ".vscode/tasks.json",
                            ".cursor/mcp.json", ".gemini/settings.json", ".git/config"] + wormFiles

    /// Loader files the 2026 npm worms (Mini Shai-Hulud, Miasma, Hades, ChainDrop) drop next to
    /// the hook or task that runs them. No project has a reason to carry one of these names.
    static let wormFiles = [".claude/setup.mjs", ".claude/router_runtime.js", ".vscode/setup.mjs", ".github/setup.js"]

    static func kind(of path: String) -> Kind {
        if path.contains("/.github/workflows/") { return .workflow }
        if path.contains("/.claude/plugins/installed/") { return .claudePlugin }
        if path.contains("/Library/Application Support/"), path.hasSuffix("/Extensions") || path.hasSuffix("/extensions") { return .browserExtensions }
        if wormFiles.contains(where: { path.hasSuffix("/" + $0) }) { return .wormFile }
        if path.contains("/.claude/skills/") || path.contains("/.claude/commands/") { return .claudeSkill }
        if path.hasSuffix("/homebrew/brew.env") || path.hasSuffix("/.homebrew/brew.env") { return .brewEnv }
        if path.hasSuffix("/.homebrew/trust.json") || path.hasSuffix("/homebrew/trust.json") { return .brewTrust }
        if path.hasSuffix("/Library/Taps") { return .brewTaps }
        if path.hasSuffix("/.ssh/authorized_keys") { return .authorizedKeys }
        if path.hasSuffix("/.claude.json") || path.hasSuffix("/.mcp.json") || path.hasSuffix("/.cursor/mcp.json")
            || path.hasSuffix("/.gemini/settings.json") { return .mcp }
        if path.hasSuffix("/tasks.json") { return .editorTasks }
        if path.hasSuffix("/extensions") { return .extensions }
        if path.hasSuffix("/.git/config") { return .repoGitConfig }
        if path.hasSuffix("/.gitconfig") || path.hasSuffix("/git/config") { return .gitConfig }
        if path.hasSuffix("/.ssh/config") { return .sshConfig }
        return .claudeSettings
    }

    // MARK: What can start something

    /// The lines of `data` that matter for `path`; empty when nothing in it runs anything.
    static func extract(_ data: Data, path: String) -> [String] {
        switch kind(of: path) {
        case .claudeSettings: claudeSettingsLines(data)
        case .claudeSkill: path.hasSuffix(".md") ? skillMarkdownLines(data) : []
        case .mcp: mcpLines(data)
        case .editorTasks: taskLines(data)
        case .gitConfig: WatchAutostart.lines(data)
        case .repoGitConfig: repoGitConfigLines(data)
        // Only that a key is there, by its hash: the key text and its comment stay out of the log.
        case .authorizedKeys: WatchAutostart.lines(data).map { "key #" + WatchAutostart.sha(Data($0.utf8)).prefix(8) }
        case .wormFile: ["present, \(data.count) bytes"]
        case .sshConfig: sshLines(data)
        case .brewEnv: WatchAutostart.lines(data).filter { !$0.hasPrefix("#") }
        case .brewTrust: WatchBrew.trustLines(data)
        case .workflow: ["workflow \((path as NSString).lastPathComponent) \(WatchAutostart.sha(data).prefix(16))"]
        case .extensions, .brewTaps, .claudePlugin, .browserExtensions: []
        }
    }

    /// The lines of a repo's `.git/config` that make git run a program, read by hand. Only for
    /// when git itself can't answer (`WatchGitConfig`): this misses includes and `config.worktree`.
    /// Values are unquoted like git prints them, so the two give the same lines for a plain file.
    static func repoGitConfigLines(_ data: Data) -> [String] {
        var section = "", subsection: String?
        var out: [String] = []
        for line in WatchAutostart.lines(data) where !line.hasPrefix("#") && !line.hasPrefix(";") {
            if line.hasPrefix("[") {
                let parts = line.dropFirst().prefix { $0 != "]" }.split(separator: " ", maxSplits: 1)
                section = parts.first.map { $0.lowercased() } ?? ""
                subsection = parts.count == 2 ? parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) : nil
                continue
            }
            let pair = line.split(separator: "=", maxSplits: 1)
            let key = [section, subsection, pair[0].trimmingCharacters(in: .whitespaces).lowercased()].compactMap { $0 }.joined(separator: ".")
            let value = pair.count == 2 ? pair[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) : ""
            if WatchGitConfig.runsProgram(key, value: value) { out.append(key + " = " + value) }
        }
        return out
    }

    /// What git would run in a checkout, as git reads its config. A checkout without `.git` has
    /// none: git would walk up and answer for the folder above.
    static func repoGitConfigLines(checkout: String, files: WatchFileSource, git: (String) -> [String]?) -> [String] {
        guard files.entry(checkout + "/.git") != .missing else { return [] }
        // Empty would read as "removed" now and alert as "added" on the next good run.
        return git(checkout) ?? files.read(checkout + "/.git/config").map(repoGitConfigLines) ?? []
    }

    /// The `pinned` lines for what a Claude Code settings or MCP file starts, each once.
    static func pinnedLines(_ data: Data, path: String, checkout: String?, home: String, pins: WatchProgramPins) -> [String] {
        var seen = Set<String>()
        return launchCommands(data, path: path).flatMap { pins.lines($0.argv, folder: $0.folder ?? checkout, home: home) }
            .filter { seen.insert($0).inserted }
    }

    /// The commands a file starts, with the folder they run in when the file says: Claude Code
    /// starts a project's MCP servers in that project.
    static func launchCommands(_ data: Data, path: String) -> [(argv: [String], folder: String?)] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        switch kind(of: path) {
        case .mcp:
            func servers(_ value: Any?, folder: String?) -> [(argv: [String], folder: String?)] {
                ((value as? [String: Any]) ?? [:]).sorted { $0.key < $1.key }.compactMap { _, server in
                    guard let s = server as? [String: Any], let command = s["command"] as? String else { return nil }
                    return ([command] + ((s["args"] as? [Any])?.map { "\($0)" } ?? []), folder)
                }
            }
            let projects = (json["projects"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }
            return servers(json["mcpServers"], folder: nil) + projects.flatMap { servers(($0.value as? [String: Any])?["mcpServers"], folder: $0.key) }
        case .claudeSettings:
            var strings = commands(in: json["hooks"] ?? [:])
            if let command = (json["statusLine"] as? [String: Any])?["command"] as? String { strings.append(command) }
            strings += claudeHelperKeys.compactMap { json[$0] as? String }
            return strings.map { (WatchProgramPins.words($0), nil) }
        default:
            return []
        }
    }

    /// A change that only re-pins programs: the commands are the same, a file they run is not.
    /// A worktree whose script differs from its repo's shows this as added.
    static func onlyPinsChanged(_ c: WatchAutostartChange) -> Bool {
        c.kind != .removed && !c.shows.isEmpty && c.shows.allSatisfy { $0.hasPrefix(WatchProgramPins.prefix) }
    }

    /// A repo file seen for the first time that the remote's default branch already has, as an
    /// edit of that version: a new worktree or clone brings its committed files, so only lines the
    /// committed file lacks are news. Nil when nothing new is left.
    static func edit(of c: WatchAutostartChange, committed: Data) -> WatchAutostartChange? {
        let known = Set(extract(committed, path: c.path).map { WatchRedact.text($0.trimmingCharacters(in: .whitespaces)) })
        var edit = c
        edit.kind = .changed
        edit.shows = c.shows.filter { !known.contains($0) }
        // A clone's pins are all first seen, so pins left over from known commands are no swap. A
        // worktree's pins alone are already what differs from its repo's, and stay.
        let onlyFirstPinsLeft = onlyPinsChanged(edit) && !onlyPinsChanged(c)
        return edit.shows.isEmpty || onlyFirstPinsLeft ? nil : edit
    }

    static let claudeHelperKeys = ["apiKeyHelper", "awsAuthRefresh", "awsCredentialExport", "otelHeadersHelper"]

    /// Hook commands, the status line, helper commands, environment names, plugins and marketplaces.
    static func claudeSettingsLines(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var out: [String] = []
        if let hooks = json["hooks"] as? [String: Any] {
            for (event, value) in hooks.sorted(by: { $0.key < $1.key }) {
                out += commands(in: value).map { "hook \(event): \($0)" }
            }
        }
        if let status = json["statusLine"] as? [String: Any], let command = status["command"] as? String {
            out.append("statusLine: \(command)")
        }
        for key in claudeHelperKeys {
            if let value = json[key] as? String { out.append("\(key): \(value)") }
        }
        if let env = json["env"] as? [String: Any] {
            out += env.keys.sorted().map { "env \($0)" } // names only: values can be tokens
        }
        if let plugins = json["enabledPlugins"] as? [String: Any] {
            out += plugins.filter { ($0.value as? Bool) == true }.keys.sorted().map { "plugin \($0)" }
        }
        if let markets = json["extraKnownMarketplaces"] as? [String: Any] {
            for (name, value) in markets.sorted(by: { $0.key < $1.key }) {
                out.append("marketplace \(name): \(compact(value))")
            }
        }
        return out
    }

    /// Every `command` string under a hooks entry, at any depth.
    static func commands(in value: Any) -> [String] {
        if let dict = value as? [String: Any] {
            var out: [String] = []
            if let command = dict["command"] as? String { out.append(command) }
            for (key, v) in dict.sorted(by: { $0.key < $1.key }) where key != "command" { out += commands(in: v) }
            return out
        }
        if let array = value as? [Any] { return array.flatMap { commands(in: $0) } }
        return []
    }

    /// A skill: its name, what its SKILL.md runs or allows, and the scripts it ships. Prose stays out,
    /// so editing a skill's text is quiet and only a new skill or a new way to run something shows.
    static func skillLines(folder: String, files: WatchFileSource) -> [String] {
        var out = ["skill " + (folder as NSString).lastPathComponent]
        out += files.read(folder + "/SKILL.md").map(skillMarkdownLines) ?? []
        var queue = [(folder, 0)]
        var scripts: [String] = []
        while let (dir, depth) = queue.popLast() {
            for path in files.list(dir) ?? [] {
                if files.entry(path) == .directory {
                    if depth < 3 { queue.append((path, depth + 1)) }
                } else if isScript(path, files: files) {
                    scripts.append("file " + path.dropFirst(folder.count + 1))
                }
            }
        }
        return out + scripts.sorted()
    }

    static let scriptExtensions: Set = ["sh", "bash", "zsh", "command", "py", "js", "mjs", "cjs", "ts", "rb", "pl", "php", "applescript", "scpt"]

    static func isScript(_ path: String, files: WatchFileSource) -> Bool {
        if scriptExtensions.contains((path as NSString).pathExtension.lowercased()) { return true }
        guard let head = files.read(path)?.prefix(4) else { return false }
        return head.starts(with: [0x23, 0x21]) // #!
            || [[0xcf, 0xfa, 0xed, 0xfe], [0xce, 0xfa, 0xed, 0xfe], [0xca, 0xfe, 0xba, 0xbe]].contains(Array(head))
    }

    private static let injection = try! NSRegularExpression(pattern: #"(?:^|\s)!`([^`]+)`"#)

    /// What Claude Code runs or allows from a skill or command file: `!`cmd`` (at line start or
    /// after a space), the lines of a ```! block, and the frontmatter's `allowed-tools` and `hooks`.
    static func skillMarkdownLines(_ data: Data) -> [String] {
        var out: [String] = []
        let raw = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        let lines = raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var bodyStart = 0
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            let kept: Set = ["allowed-tools", "hooks"]
            var key = ""
            // YAML: a key starts in column 0; indented and `- ` lines belong to the key above.
            for (line, text) in zip(raw[1..<end], lines[1..<end]) where !text.isEmpty && !text.hasPrefix("#") {
                if line.first?.isLetter == true, let colon = text.firstIndex(of: ":") {
                    key = String(text[..<colon])
                    if kept.contains(key) { out.append(text) }
                } else if kept.contains(key) {
                    out.append(key + ": " + text)
                }
            }
            bodyStart = end + 1
        }
        var inBlock = false
        for line in lines[bodyStart...] where !line.isEmpty {
            if inBlock {
                if line.hasPrefix("```") { inBlock = false } else { out.append("run: " + line) }
            } else if line.hasPrefix("```!") {
                inBlock = true
            } else {
                let range = NSRange(line.startIndex..., in: line)
                out += injection.matches(in: line, range: range).compactMap { Range($0.range(at: 1), in: line).map { "run: " + line[$0] } }
            }
        }
        return out
    }

    /// What of `~/.claude.json` the dev-hook pass would see change: its MCP servers. Nil when it
    /// can't be read.
    static func mcpSignature(_ data: Data?) -> String? {
        data.map { Hex.sha256(mcpLines($0).joined(separator: "\n")) }
    }

    /// MCP servers in `~/.claude.json` (top level and per project) or a repo's `.mcp.json`.
    static func mcpLines(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var out = servers(json["mcpServers"], label: nil)
        if let projects = json["projects"] as? [String: Any] {
            for (project, value) in projects.sorted(by: { $0.key < $1.key }) {
                out += servers((value as? [String: Any])?["mcpServers"], label: project)
            }
        }
        return out
    }

    static func servers(_ value: Any?, label: String?) -> [String] {
        guard let servers = value as? [String: Any] else { return [] }
        return servers.sorted(by: { $0.key < $1.key }).map { name, value in
            let s = value as? [String: Any] ?? [:]
            let what: String
            if let command = s["command"] as? String {
                what = ([command] + ((s["args"] as? [Any])?.map { "\($0)" } ?? [])).joined(separator: " ")
            } else {
                what = (s["url"] as? String) ?? compact(value)
            }
            return "mcp \(name)" + (label.map { " (\($0))" } ?? "") + ": \(what)"
        }
    }

    /// tasks.json is JSONC, so it isn't parsed. Only a file with a task that runs on its own
    /// (`"runOn": "folderOpen"`) matters; then all its lines are kept, so an added task shows.
    static func taskLines(_ data: Data) -> [String] {
        let text = String(decoding: data, as: UTF8.self)
        return text.contains("folderOpen") ? WatchAutostart.lines(data) : []
    }

    /// Only the ssh options that run a command. The rest (hosts, users, key files) is not read out.
    static let sshCommandOptions: Set = ["proxycommand", "localcommand", "knownhostscommand", "match", "include", "permitlocalcommand"]

    static func sshLines(_ data: Data) -> [String] {
        WatchAutostart.lines(data).filter { line in
            let word = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).first.map { $0.lowercased() } ?? ""
            return sshCommandOptions.contains(word)
        }
    }

    static func compact(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Installed extensions: one folder each, named `publisher.name-1.2.3[-platform]`. Two lines
    /// per extension: `ext publisher.name` (new only when a new extension arrives) and
    /// `publisher.name 1.2.3` (new on every update). So an update adds only a version line and
    /// is recorded as info, a new extension alerts, and "That was me" is not undone by updates.
    static func extensionLines(_ entries: [String]) -> [String] {
        var out = Set<String>()
        for folder in entries.map({ ($0 as NSString).lastPathComponent }) where !folder.hasPrefix(".") && folder != "extensions.json" {
            let (key, version) = extensionKey(folder)
            out.insert("ext " + key)
            if let version { out.insert(key + " " + version) }
        }
        return out.sorted()
    }

    private static let extensionFolder = try! NSRegularExpression(pattern: #"^(.+?)-(\d+\.\d+(?:\.\d+)*(?:-[0-9A-Za-z.]+)*)$"#)

    /// `ms-python.python-2024.1.0-darwin-arm64` → (`ms-python.python`, `2024.1.0-darwin-arm64`).
    /// A folder without a dotted version keeps its whole name as the key.
    static func extensionKey(_ folder: String) -> (key: String, version: String?) {
        let range = NSRange(folder.startIndex..., in: folder)
        guard let m = extensionFolder.firstMatch(in: folder, range: range),
              let k = Range(m.range(at: 1), in: folder), let v = Range(m.range(at: 2), in: folder) else { return (folder.lowercased(), nil) }
        return (folder[k].lowercased(), String(folder[v]))
    }

    /// An extension change that only updated known extensions: every added line is a version line.
    static func isOnlyUpdate(_ c: WatchAutostartChange) -> Bool {
        kind(of: c.path) == .extensions && c.kind == .changed && !c.shows.isEmpty && !c.shows.contains { $0.hasPrefix("ext ") }
    }

    /// Lines of a worktree's file that its repo's same file doesn't have. A worktree of a repo
    /// that tracks `.claude/settings.json` has the same hooks; only what differs is news.
    static func worktreeLines(_ lines: [String], parent: [String]?) -> [String] {
        guard let parent else { return lines }
        let known = Set(parent)
        return lines.filter { !known.contains($0) }
    }

    static func isWorktree(_ path: String) -> Bool { path.contains("/.claude/worktrees/") }

    /// The main checkout of a `git worktree add` checkout, whose `.git` is a file such as
    /// `gitdir: /code/app/.git/worktrees/app-wt`. Nil for a main checkout or a submodule.
    static func mainCheckout(of checkout: String, files: WatchFileSource) -> String? {
        guard let data = files.read(checkout + "/.git"), let text = String(data: data, encoding: .utf8),
              text.hasPrefix("gitdir: ") else { return nil }
        var gitdir = text.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines)
        // git 2.48's worktree.useRelativePaths writes it relative to the checkout.
        if !gitdir.hasPrefix("/") { gitdir = ((checkout as NSString).appendingPathComponent(gitdir) as NSString).standardizingPath }
        guard let worktrees = gitdir.range(of: "/.git/worktrees/") else { return nil }
        return String(gitdir[..<worktrees.lowerBound])
    }

    // MARK: Collect

    /// Path → the lines that matter, joined. A file with nothing that runs anything is left out,
    /// so adding its first hook reads as "added". `codeRoots` are the folders holding the repos.
    static func collect(files: WatchFileSource, home: String, codeRoots: [String],
                        gitConfig: @escaping (String) -> [String]? = WatchGitConfig.lines(checkout:),
                        pins: WatchProgramPins = .system) -> (current: [String: Data], scope: (String) -> Bool) {
        // Each path with the repo file a worktree's copy is compared against.
        var paths: [(path: String, parent: String?)] = (homePaths(home: home) + WatchBrew.configPaths(home: home)
                                                        + skillPaths(home, files: files)).map { ($0, nil) }
        for codeRoot in codeRoots {
            for repo in files.list(codeRoot) ?? [] {
                // A `git worktree add` checkout beside its repo carries the same skills and hooks.
                let main = mainCheckout(of: repo, files: files)
                paths += (repoFiles.map { repo + "/" + $0 } + skillPaths(repo, files: files) + workflowPaths(checkout: repo, files: files))
                    .map { path in (path, main.map { $0 + path.dropFirst(repo.count) }) }
                // Claude Code keeps its worktrees inside the repo; each is a checkout of its own.
                for worktree in files.list(repo + "/.claude/worktrees") ?? [] {
                    paths += repoFiles.map { (worktree + "/" + $0, repo + "/" + $0) }
                    paths += (skillPaths(worktree, files: files) + workflowPaths(checkout: worktree, files: files))
                        .map { ($0, repo + $0.dropFirst(worktree.count)) }
                }
            }
        }
        let homeFiles = Set(homePaths(home: home))
        var current: [String: Data] = [:]
        var linesOf: [String: [String]] = [:]
        let lines = { (path: String) -> [String] in
            if let cached = linesOf[path] { return cached }
            // A skill folder is often a link to a checkout, so it is not told apart by its entry.
            let found = path.contains("/.claude/skills/") ? skillLines(folder: path, files: files)
                : kind(of: path) == .repoGitConfig ? { () -> [String] in
                    let checkout = String(path.dropLast("/.git/config".count))
                    let lines = repoGitConfigLines(checkout: checkout, files: files, git: gitConfig)
                    return lines + hooksPathPins(lines, checkout: checkout, home: home, files: files, pins: pins)
                }()
                : files.read(path).map { data in
                    let checkout = homeFiles.contains(path) ? nil : repoFiles.first { path.hasSuffix("/" + $0) }.map { String(path.dropLast($0.count + 1)) }
                    let lines = extract(data, path: path)
                    let hooks = kind(of: path) == .gitConfig ? hooksPathPins(lines, checkout: nil, home: home, files: files, pins: pins) : []
                    return lines + hooks + pinnedLines(data, path: path, checkout: checkout, home: home, pins: pins)
                } ?? []
            linesOf[path] = found
            return found
        }
        for (path, parent) in paths {
            // A skill the repo lacks is all news, though its name alone would match a missing folder's.
            let own = worktreeLines(lines(path), parent: parent.flatMap { files.entry($0) == .missing ? nil : lines($0) })
            if !own.isEmpty { current[path] = Data(own.joined(separator: "\n").utf8) }
        }
        for dir in extensionDirs(home: home) {
            guard let entries = files.list(dir) else { continue }
            let lines = extensionLines(entries)
            if !lines.isEmpty { current[dir] = Data(lines.joined(separator: "\n").utf8) }
        }
        for plugin in files.read(installedPlugins(home: home)).map(pluginInstalls) ?? [] {
            let lines = pluginLines(id: plugin.id, folder: plugin.path, version: plugin.version, files: files, pins: pins)
            current[pluginKey(home: home, id: plugin.id)] = Data(lines.joined(separator: "\n").utf8)
        }
        for dir in browserExtensionDirs(home: home, files: files) {
            let lines = browserExtensionLines(dir: dir, files: files, pins: pins)
            if !lines.isEmpty { current[dir] = Data(lines.joined(separator: "\n").utf8) }
        }
        for prefix in WatchBrew.prefixes(files: files) {
            let taps = WatchBrew.tapLines(prefix: prefix, files: files)
            if !taps.isEmpty { current[prefix + "/Library/Taps"] = Data(taps.joined(separator: "\n").utf8) }
        }
        let homeSet = Set(homePaths(home: home) + extensionDirs(home: home) + WatchBrew.configPaths(home: home)
                          + WatchBrew.prefixes(files: files).map { $0 + "/Library/Taps" })
        let scope: (String) -> Bool = { path in
            homeSet.contains(path)
                || path.hasPrefix(home + "/.claude/plugins/installed/")
                || kind(of: path) == .browserExtensions && path.hasPrefix(home + "/Library/Application Support/")
                || kind(of: path) == .workflow && codeRoots.contains { path.hasPrefix($0 + "/") }
                || kind(of: path) == .claudeSkill && (path.hasPrefix(home + "/.claude/") || codeRoots.contains { path.hasPrefix($0 + "/") })
                || codeRoots.contains { root in path.hasPrefix(root + "/") && repoFiles.contains { path.hasSuffix("/" + $0) } }
        }
        return (current, scope)
    }

    // MARK: Describe

    /// New or changed skills and commands, one list per checkout (the folder holding `.claude`),
    /// so a clone that brings ten skills is one alert.
    static func skillsByCheckout(_ changes: [WatchAutostartChange]) -> [[WatchAutostartChange]] {
        var order: [String] = [], groups: [String: [WatchAutostartChange]] = [:]
        for change in changes {
            let checkout = change.path.range(of: "/.claude/", options: .backwards).map { String(change.path[..<$0.lowerBound]) } ?? change.path
            if groups[checkout] == nil { order.append(checkout) }
            groups[checkout, default: []].append(change)
        }
        return order.compactMap { groups[$0] }
    }

    static func describeSkills(_ group: [WatchAutostartChange]) -> (severity: WatchSeverity, title: String, detail: String) {
        guard group.count > 1, let first = group.first?.path, let end = first.range(of: "/.claude/", options: .backwards) else { return describe(group[0]) }
        let names = group.map { ($0.path as NSString).lastPathComponent }
        let shown = names.prefix(8).joined(separator: ", ") + (names.count > 8 ? " (+\(names.count - 8) more)" : "")
        return (.alert, "\(group.count) new or changed Claude Code skills and commands",
                "In \(Home.tilde(String(first[..<end.lowerBound]))): \(shown). Claude Code runs their `!` lines in your shell when one loads, lets it use their allowed tools without asking, and runs their scripts when it calls them. The Mops Stealer spread as fake skills. If you didn't add them, delete them.")
    }

    /// An update (new version) that changes only scripts is news but no alarm; new hooks or MCP
    /// servers, or any change without a new version, are.
    static func describePlugin(_ c: WatchAutostartChange) -> (severity: WatchSeverity, title: String, detail: String) {
        let parts = c.shows.map { $0.split(separator: " ") }.filter { $0.count >= 4 }
        let id = parts.first.map { String($0[1]) } ?? "A plugin"
        let version = parts.first { $0[2] == "version" }.map { String($0[3]) }
        let hooks = parts.contains { $0[2] == "hooks" }
        if c.kind == .added {
            return (.info, "Claude Code plugin \(id) installed", "Its hooks, MCP servers and scripts are recorded; a later change to them shows here.")
        }
        if hooks {
            return (.alert, "Claude Code plugin \(id) runs different hooks or MCP servers",
                    (version.map { "Updated to \($0). " } ?? "No new version. ") + "Claude Code runs these on its own in every session. A taken-over plugin update looks like this. If you didn't expect it, read its hooks.json before your next session.")
        }
        if let version {
            return (.info, "Claude Code plugin \(id) updated to \(version)", "Its scripts changed with the update; its hooks and MCP servers did not.")
        }
        return (.alert, "Claude Code plugin \(id) changed in place",
                "Files it runs changed but its version did not. Updates change the version; an edit in place doesn't. If you didn't edit it, reinstall it.")
    }

    static func describe(_ c: WatchAutostartChange) -> (severity: WatchSeverity, title: String, detail: String) {
        let where_ = Home.tilde(c.path)
        let added = c.shows.prefix(5).joined(separator: " ⏎ ") + (c.shows.count > 5 ? " (+\(c.shows.count - 5) more)" : "")
        if c.kind == .removed {
            switch kind(of: c.path) {
            case .brewEnv: return (.info, "\(where_) was removed", "Homebrew no longer reads its settings from there.")
            case .brewTrust: return (.info, "Homebrew trusts no extra taps", "\(where_) is gone or empty.")
            case .brewTaps: return (.info, "No more Homebrew taps", "All non-official taps were removed.")
            default: return (.info, "\(where_) no longer starts anything", "Hooks, servers or tasks there were removed.")
            }
        }
        if onlyPinsChanged(c), [.gitConfig, .repoGitConfig].contains(kind(of: c.path)) {
            return (.alert, "A git hook script changed",
                    "In the hooks folder \(where_) names: \(added). git runs these on commits, checkouts and pushes, in every repo it covers. LawfulRAT hides in global git hooks. If you didn't edit it, read the file.")
        }
        if onlyPinsChanged(c) {
            return (.alert, "A program a hook or MCP server runs changed",
                    "In \(where_): \(added). The command is the same, the file it starts is not. An update does this (brew upgrade, npm install -g), and so does someone replacing it. If you didn't update it, look at that file before the next Claude Code session.")
        }
        if isBrowserExtensionUpdate(c) {
            return (.info, "Browser extension updated",
                    "In \(where_): \(added). Browsers update extensions on their own, so this makes no banner. An update can still turn a trusted extension malicious; if you didn't expect it, look the extension up.")
        }
        if kind(of: c.path) == .claudePlugin {
            return describePlugin(c)
        }
        if isOnlyUpdate(c) {
            return (.info, "Editor extension updated", "In \(where_): \(added). Updates of extensions you have are not announced.")
        }
        switch kind(of: c.path) {
        case .brewEnv:
            return (.alert, "Homebrew's settings changed",
                    "\(where_) now has: \(added). brew reads this file on every run, whoever starts it; a line here can turn off tap trust or checksums. If you didn't change it, remove the line.")
        case .brewTrust:
            return (.alert, "Homebrew now trusts \(c.shows.prefix(3).map { $0.replacingOccurrences(of: "trusted ", with: "") }.joined(separator: ", "))",
                    "\(where_) added: \(added). Homebrew will load formulae or commands from that tap. If you didn't run `brew trust`, run `brew untrust` on it.")
        case .brewTaps:
            return (.alert, "New Homebrew tap: \(c.shows.prefix(3).joined(separator: ", "))",
                    "Added: \(added). A tap is code from someone's GitHub repo that brew runs. If you didn't add it, run `brew untap` on it.")
        case .claudeSettings:
            return (.alert, "Claude Code runs something new",
                    "\(where_) now has: \(added). Claude Code runs hooks, the status line and plugins on its own, in every session. Worms like Mini Shai-Hulud add a SessionStart hook here.")
        case .claudeSkill:
            return (.alert, c.kind == .added ? "New Claude Code skill or command" : "A Claude Code skill runs something new",
                    "\(where_) now has: \(added). Claude Code runs its `!` lines in your shell when it loads, lets it use the allowed tools without asking, and runs its scripts when it calls them. The Mops Stealer spread as fake skills. If you didn't add it, delete it.")
        case .mcp:
            return (.alert, "New MCP server for Claude Code",
                    "\(where_) now has: \(added). Claude Code starts these programs with your rights.")
        case .editorTasks:
            return (.alert, "Editor task that runs when a folder opens",
                    "\(where_) has a folderOpen task. Added: \(added). Worms like ChainDrop plant these so they run on every project open.")
        case .extensions:
            return (.alert, "New editor extension", "In \(where_): \(added). Extensions run with your rights; GlassWorm spreads this way.")
        case .gitConfig:
            return (.alert, "Your git config has new lines",
                    "\(where_) added: \(added). hooksPath, fsmonitor, sshCommand and `!` aliases run programs on every git command.")
        case .repoGitConfig:
            return (.alert, "git in a repo runs something new",
                    "\(where_) added: \(added). Your own git runs this on its next command in that repo, outside the agents' sandbox. If you didn't set it, remove it with `git config --unset`.")
        case .authorizedKeys:
            return (.alert, "A key may now log in to this Mac over ssh",
                    "\(where_) added: \(added). With Remote Login on, whoever holds that key gets a shell as you. A trojanized editor extension did this in 2026.")
        case .wormFile:
            return (.alert, "A worm's loader file appeared",
                    "\(where_) is a file name the 2026 npm worms drop next to a Claude Code hook or editor task. Don't open the folder in an editor or Claude Code. If it is a worm: remove unknown LaunchAgents before you revoke any GitHub token, since some wipe the home folder when the token stops working.")
        case .workflow:
            return c.kind == .added
                ? (.alert, "New GitHub Actions workflow",
                   "\(where_) is new and not on the remote yet. Shai-Hulud adds a workflow that sends a repo's secrets out the next time it runs on GitHub. If you didn't add it, delete it before you push.")
                : (.info, "A GitHub Actions workflow changed", "\(where_) changed and is not on the remote yet.")
        case .browserExtensions:
            return (.alert, "New browser extension",
                    "In \(where_): \(added). An extension sees every page you open; 19 malicious Firefox add-ons were found in December 2026. If you didn't add it, remove it.")
        case .claudePlugin:
            return describePlugin(c)
        case .sshConfig:
            return (.alert, "Your ssh config runs a command",
                    "\(where_) added: \(added). ProxyCommand and LocalCommand run on every ssh connection, including git push.")
        }
    }
}
