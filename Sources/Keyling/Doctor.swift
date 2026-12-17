import ApplicationServices
import Foundation

/// `keyling doctor` and `keyling status`: one screen of plain checks. Never shows a dialog or Touch
/// ID and never reads keychain data: the login keychain's lock state, item names only (attributes),
/// and which secrets the agent holds grants for, asked without starting the agent.
enum Doctor {
    struct Check: Equatable {
        enum State: Equatable { case ok, fix, info }
        var state: State
        var name: String
        var detail: String

        init(_ state: State, _ name: String, _ detail: String) {
            self.state = state
            self.name = name
            self.detail = detail
        }
    }

    // MARK: Output

    /// "ok   name    detail", "FIX  name    what to do", "-    name    information".
    static func format(_ checks: [Check]) -> String {
        let width = checks.map(\.name.count).max() ?? 0
        return checks.map { c in
            let mark = switch c.state {
            case .ok: "ok   "
            case .fix: "FIX  "
            case .info: "-    "
            }
            return mark + c.name.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + c.detail
        }.joined(separator: "\n")
    }

    static func summary(_ checks: [Check]) -> String {
        let fixes = checks.filter { $0.state == .fix }.count
        return fixes == 0 ? "Nothing to fix." : "\(fixes) to fix (FIX lines). Items marked \"the user\" are not for agents."
    }

    // MARK: Checks (pure)

    enum AgentState: Equatable {
        case answers(unlocked: [String])
        case notRunning
        case notKeyling
        case noAnswer
    }

    static func agentCheck(_ state: AgentState) -> Check {
        switch state {
        case .answers: Check(.ok, "Agent", "running, answers on agent.sock")
        case .notRunning: Check(.info, "Agent", "not running; it starts with the next gh or keyling exec call")
        case .notKeyling: Check(.fix, "Agent", "agent.sock is not Keyling's agent; the user stops that process")
        case .noAnswer: Check(.info, "Agent", "running but did not answer within 2 s (busy?); run doctor again")
        }
    }

    static func keychainCheck(locked: Bool) -> Check {
        locked ? Check(.fix, "Login keychain", "locked; the user unlocks it once in Keychain Access (\"login\")")
               : Check(.ok, "Login keychain", "unlocked")
    }

    static func accessibilityCheck(trusted: Bool) -> Check {
        // The CLI runs as part of the terminal that started it, so this is the terminal's grant.
        // Web fill relaunches Keyling.app, which has a grant of its own.
        trusted ? Check(.ok, "Accessibility", "granted (to this terminal; web fill uses Keyling.app's own)")
                : Check(.info, "Accessibility", "not granted to this terminal; web fill needs it for Keyling.app "
                    + "(System Settings › Privacy & Security › Accessibility, by the user)")
    }

    /// The hand-written `~/.local/bin/gh` that runs `keyling exec gh -- "$@"`, and whether PATH
    /// finds it before the real gh.
    static func ghWrapperCheck(wrapper: String, wrapperText: String?, pathVariable: String, home: String,
                               isExecutable: (String) -> Bool) -> Check {
        let short = Home.tilde(wrapper, home: home)
        guard let text = wrapperText else {
            return Check(.fix, "gh wrapper", "\(short) is missing; the user writes it (see scripts/setup-proxy.sh)")
        }
        guard text.range(of: #"(keyling|devlogin) exec gh --"#, options: .regularExpression) != nil else {
            return Check(.fix, "gh wrapper", "\(short) does not run `keyling exec gh --`")
        }
        let dirs = pathVariable.split(separator: ":").map { String($0).replacingOccurrences(of: "~", with: home) }
        let first = dirs.map { ($0.hasSuffix("/") ? String($0.dropLast()) : $0) + "/gh" }.first(where: isExecutable)
        guard let first else { return Check(.fix, "gh wrapper", "no gh on PATH; put \(Home.tilde((wrapper as NSString).deletingLastPathComponent, home: home)) on it") }
        guard first == wrapper else {
            return Check(.fix, "gh wrapper", "PATH finds \(Home.tilde(first, home: home)) first; put "
                + "\(Home.tilde((wrapper as NSString).deletingLastPathComponent, home: home)) before its folder")
        }
        return Check(.ok, "gh wrapper", "\(short) runs gh through Keyling and comes first on PATH")
    }

    /// Keyling's hook commands that Claude Code's settings may name.
    static let hookCommands: Set = [DeleteGuard.command, SandboxHint.command, PromptGuard.command, AgentRules.command]

    /// The hook a Claude Code command runs when its program is keyling (or devlogin, the old
    /// name) and its first argument one of `hookCommands`; else nil. Doctor, setup and uninstall
    /// all ask this, so they agree on which entries are Keyling's.
    static func keylingHook(_ command: String) -> String? {
        let words = hookWords(command)
        guard words.count >= 2, ["keyling", "devlogin"].contains((words[0] as NSString).lastPathComponent),
              hookCommands.contains(words[1]) else { return nil }
        return words[1]
    }

    /// The program (unquoted, so a path with spaces stays one word) and the words after it.
    static func hookWords(_ command: String) -> [String] {
        let text = command.trimmingCharacters(in: .whitespaces)
        if let quote = text.first, quote == "\"" || quote == "'",
           let close = text.dropFirst().firstIndex(of: quote) {
            let program = String(text[text.index(after: text.startIndex)..<close])
            return [program] + text[text.index(after: close)...].split(separator: " ").map(String.init)
        }
        return text.split(separator: " ").map(String.init)
    }

    /// The program a hook command runs, with a leading `~/` expanded as the shell does.
    static func hookProgram(_ command: String, home: String) -> String {
        let program = hookWords(command)[0]
        return program.hasPrefix("~/") ? home + program.dropFirst() : program
    }

    static func installedBinary(home: String) -> String { home + "/Applications/Keyling.app/Contents/MacOS/keyling" }

    /// Claude Code's hook entries for `event`: each group's matcher with each command in it.
    static func hookEntries(_ settings: [String: Any], event: String) -> [(matcher: String?, command: String)] {
        let groups = ((settings["hooks"] as? [String: Any])?[event] as? [[String: Any]]) ?? []
        return groups.flatMap { group in
            ((group["hooks"] as? [[String: Any]]) ?? []).compactMap { hook in
                (hook["command"] as? String).map { (group["matcher"] as? String, $0) }
            }
        }
    }

    static func settingsObject(_ settings: Data?) -> [String: Any]? {
        settings.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// Whether Claude Code's settings run `keyling prompt-check` on UserPromptSubmit. nil when the
    /// file is missing or not JSON. Looks at hook commands only.
    static func promptHookInstalled(_ settings: Data?) -> Bool? {
        guard let object = settingsObject(settings) else { return nil }
        return hookEntries(object, event: "UserPromptSubmit").contains { keylingHook($0.command) == PromptGuard.command }
    }

    static func promptHookCheck(_ installed: Bool?) -> Check {
        switch installed {
        case true?: Check(.ok, "Prompt hook", "Claude Code checks prompts for keys (keyling prompt-check)")
        default: Check(.fix, "Prompt hook", "not in ~/.claude/settings.json; the user runs `keyling setup claude`")
        }
    }

    static let shellPrefixKey = "CLAUDE_CODE_SHELL_PREFIX"

    /// `path` with every link resolved; nil when it, or a link on the way, leads nowhere.
    static func resolvedPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// `env.CLAUDE_CODE_SHELL_PREFIX`: unset is popup-only mode (setup.md), a choice, not a fault.
    /// Set, it must be the full path of a keyling-shell that leads to the installed, validly signed
    /// app binary. `resolve` follows links (nil: missing); `isSigned` checks the code signature.
    static func shellPrefixCheck(_ value: String?, home: String, installed: String,
                                 resolve: (String) -> String?, isSigned: (String) -> Bool) -> Check {
        let name = "Shell sandbox", link = home + "/.local/bin/" + ShellSandbox.executableName
        let setIt = "the user runs `keyling setup claude` (sets env.CLAUDE_CODE_SHELL_PREFIX to \(link))"
        guard let value else {
            return Check(.info, name, "off (popup only): CLAUDE_CODE_SHELL_PREFIX is not set; to turn it on, \(setIt)")
        }
        guard value.hasPrefix("/"), (value as NSString).lastPathComponent == ShellSandbox.executableName else {
            return Check(.fix, name, "CLAUDE_CODE_SHELL_PREFIX is \(value), not a full path to keyling-shell; \(setIt)")
        }
        guard let target = resolve(value) else {
            return Check(.fix, name, "\(Home.tilde(value, home: home)) is missing; the user runs ./build.sh install")
        }
        guard target == resolve(installed) else {
            return Check(.fix, name, "\(Home.tilde(value, home: home)) leads to \(Home.tilde(target, home: home)), not the installed "
                + "Keyling; the user runs ./build.sh install")
        }
        guard isSigned(target) else {
            return Check(.fix, name, "\(Home.tilde(target, home: home)) has no valid code signature; the user runs ./build.sh install")
        }
        return Check(.ok, name, "Claude Code runs Bash through \(Home.tilde(value, home: home))")
    }

    /// The PreToolUse `keyling delete-guard` hook: present, covering every tool setup installs it for, and running a full path
    /// that leads to the installed app (hooks run with a fixed PATH).
    static func deleteHookCheck(_ settings: [String: Any]?, home: String, installed: String,
                                resolve: (String) -> String?) -> Check {
        let name = "Delete hook", link = home + "/.local/bin/keyling"
        let addIt = "the user runs `keyling setup claude` (or `--mode popup`)"
        guard let settings else { return Check(.fix, name, "~/.claude/settings.json is missing or not JSON; " + addIt) }
        let hooks = hookEntries(settings, event: "PreToolUse").filter { keylingHook($0.command) == DeleteGuard.command }
        let tools = ClaudeSetup.deleteGuard.tools
        guard let hook = hooks.first(where: { hook in tools.allSatisfy { matches(hook.matcher, tool: $0) } }) else {
            guard let first = hooks.first else { return Check(.fix, name, "not registered; " + addIt) }
            let left = tools.filter { !matches(first.matcher, tool: $0) }
            return Check(.fix, name, "its matcher leaves out \(left.joined(separator: ", ")); " + addIt)
        }
        let path = hookProgram(hook.command, home: home)
        guard path.hasPrefix("/") else {
            return Check(.fix, name, "runs `\(path)` without a full path, which a hook's PATH may not find; use \(link)")
        }
        // Setup replaces a hook that names another path, but not a broken link at its own.
        let fixIt = path == link ? "the user runs ./build.sh install" : "the user runs `keyling setup claude`"
        guard let target = resolve(path) else {
            return Check(.fix, name, "\(Home.tilde(path, home: home)) is missing; " + fixIt)
        }
        guard target == resolve(installed) else {
            return Check(.fix, name, "\(Home.tilde(path, home: home)) leads to \(Home.tilde(target, home: home)), not the installed "
                + "Keyling; " + fixIt)
        }
        return Check(.ok, name, "Claude Code asks before deletes (\(Home.tilde(path, home: home)) \(DeleteGuard.command))")
    }

    /// Off is a documented mode: one line, not a fix for each hook it leaves out.
    static func claudeCodeChecks(_ settings: Data?, home: String, installed: String,
                                 resolve: (String) -> String?, isSigned: (String) -> Bool) -> [Check] {
        guard settings == nil || settingsObject(settings) != nil else {
            return [Check(.fix, "Claude Code", "~/.claude/settings.json is not JSON, so its hooks don't run; fix the file, then run `keyling setup claude`")]
        }
        guard ClaudeSetup.currentMode(settings) != .off else {
            return [Check(.info, "Claude Code", "off: Keyling doesn't guard it; to turn it on, the user runs `keyling setup claude`")]
        }
        let object = settingsObject(settings)
        let prefix = (object?["env"] as? [String: Any])?[shellPrefixKey] as? String
        var checks = [promptHookCheck(promptHookInstalled(settings)),
                      shellPrefixCheck(prefix, home: home, installed: installed, resolve: resolve, isSigned: isSigned),
                      deleteHookCheck(object, home: home, installed: installed, resolve: resolve)]
        if prefix != nil { checks += [sandboxHintCheck(object), sessionBriefCheck(object)] }
        return checks
    }

    /// With the sandbox on, the agent needs `sandbox-hint` after both a finished and a failed Bash
    /// call, or a refused delete reads as a broken disk.
    static func sandboxHintCheck(_ settings: [String: Any]?) -> Check {
        let name = "Sandbox hint"
        let missing = ["PostToolUse", "PostToolUseFailure"].filter { event in
            !hookEntries(settings ?? [:], event: event).contains { keylingHook($0.command) == SandboxHint.command && matches($0.matcher, tool: "Bash") }
        }
        guard missing.isEmpty else {
            return Check(.fix, name, "missing under " + missing.joined(separator: " and ")
                + ", so agents don't learn what to do when the sandbox refuses; the user runs `keyling setup claude`")
        }
        return Check(.ok, name, "agents are told what to do when the sandbox refuses something")
    }

    /// With the sandbox on, each session should hear the few rules agents trip on before the first refusal.
    static func sessionBriefCheck(_ settings: [String: Any]?) -> Check {
        let name = "Session brief"
        guard hookEntries(settings ?? [:], event: "SessionStart").contains(where: { keylingHook($0.command) == AgentRules.command }) else {
            return Check(.fix, name, "not in ~/.claude/settings.json, so agents learn the sandbox rules only from refusals; "
                + "the user runs `keyling setup claude`")
        }
        return Check(.ok, name, "each Claude Code session starts with the sandbox rules (keyling rules --brief)")
    }

    /// Claude Code's matcher: empty or "*" is every tool, else a regular expression over the tool name.
    static func matches(_ matcher: String?, tool: String) -> Bool {
        guard let matcher, !matcher.isEmpty, matcher != "*" else { return true }
        return tool.range(of: "^(?:\(matcher))$", options: .regularExpression) != nil
    }

    static func toolCheck(_ name: String, path: String?, missing: String) -> Check {
        path.map { Check(.ok, name, $0) } ?? Check(.info, name, missing)
    }

    /// pids of Firefox started by WebDriver (the Firefox MCP), from `ps -axo pid=,args=`. Same test as web fill.
    static func firefoxCheck(_ pids: [Int32]?) -> Check {
        guard let pids else { return Check(.info, "Firefox (MCP)", "could not list processes") }
        return pids.isEmpty ? Check(.info, "Firefox (MCP)", "not running; web fill needs the Firefox MCP's browser")
                            : Check(.ok, "Firefox (MCP)", "running (pid \(pids.map(String.init).joined(separator: ", ")))")
    }

    static func secretChecks(ids: [String]?, unlocked: Set<String>, keychainLocked: Bool) -> [Check] {
        if keychainLocked { return [Check(.info, "Secrets", "not listed while the login keychain is locked")] }
        guard let ids else { return [Check(.info, "Secrets", "could not list them")] }
        if ids.isEmpty { return [Check(.info, "Secrets", "none stored")] }
        return ids.map { Check(.info, "Secret \($0)", unlocked.contains($0) ? "unlocked" : "locked") }
            + [Check(.info, "Pins", "checked on each use; doctor reads no records (`keyling secret list` does)")]
    }

    static func watchChecks(_ settings: WatchSettings) -> [Check] {
        WatchDetector.allCases.map { Check(settings.isOn($0) ? .ok : .info, "Watch: \($0.title)", settings.isOn($0) ? "on" : "off") }
    }

    static func versionString(_ info: [String: Any]) -> String? {
        guard let short = info["CFBundleShortVersionString"] as? String else { return nil }
        return (info["CFBundleVersion"] as? String).map { "\(short) (\($0))" } ?? short
    }

    // MARK: Probes (read-only, no prompts)

    /// The installed app's version from its Info.plist, else "dev".
    static var version: String {
        let executable = URL(fileURLWithPath: ChildProcess.ownExecutable)
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents",
              let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) as? [String: Any]
        else { return "dev" }
        return versionString(info) ?? "dev"
    }

    /// Asks a running agent which secrets have open grants. Never starts one (unlike Agent's client calls).
    static func probeAgent(path: String = Agent.socketPath) -> AgentState {
        let fd = UnixSocket.connect(path)
        guard fd >= 0 else { return .notRunning }
        defer { close(fd) }
        guard PeerCheck.isKeyling(socket: fd) else { return .notKeyling }
        guard let request = try? JSONEncoder().encode(Agent.Request(op: "list")),
              (try? UnixSocket.writeLine(fd, request)) != nil,
              let line = UnixSocket.readLine(fd, timeout: 2),
              let response = try? JSONDecoder().decode(Agent.Response.self, from: line), response.ok
        else { return .noAnswer }
        return .answers(unlocked: response.ids ?? [])
    }

    // MARK: Command

    static func main(short: Bool) -> Int32 {
        let home = Home.path
        let agent = probeAgent()
        let unlocked: [String] = if case .answers(let ids) = agent { ids } else { [] }
        let keychainLocked = LoginKeychain.isLocked
        var checks = [agentCheck(agent), keychainCheck(locked: keychainLocked)]
        if short {
            checks.append(Check(.info, "Unlocked", unlocked.isEmpty ? "nothing" : unlocked.joined(separator: ", ")))
            print(format(checks))
            return 0
        }
        checks.append(accessibilityCheck(trusted: AXIsProcessTrusted()))
        let wrapper = home + "/.local/bin/gh"
        checks.append(ghWrapperCheck(wrapper: wrapper, wrapperText: try? String(contentsOfFile: wrapper, encoding: .utf8),
                                     pathVariable: ProcessInfo.processInfo.environment["PATH"] ?? "", home: home,
                                     isExecutable: FileManager.default.isExecutableFile(atPath:)))
        let ids = keychainLocked ? nil : try? Secrets.ids()
        checks += secretChecks(ids: ids, unlocked: Set(unlocked), keychainLocked: keychainLocked)
        checks += claudeCodeChecks(FileManager.default.contents(atPath: home + "/.claude/settings.json"), home: home,
                                   installed: installedBinary(home: home),
                                   resolve: resolvedPath, isSigned: { CodeHash.ofFile($0) != nil })
        checks.append(toolCheck("trufflehog", path: KeyScan.trufflehog(), missing: "not installed; `keyling scan` needs it"))
        checks.append(toolCheck("adb", path: FillTools.adbCandidates.first(where: FileManager.default.isExecutableFile(atPath:)),
                                missing: "not found; Android fill needs it"))
        checks.append(toolCheck("xcrun", path: FileManager.default.isExecutableFile(atPath: FillTools.xcrun) ? FillTools.xcrun : nil,
                                missing: "not found; iOS fill needs it"))
        checks.append(firefoxCheck((try? WebFillChecks.runningProcesses()).map { WebFillChecks.parsePs($0).firefoxes.map(\.pid) }))
        checks += watchChecks(WatchFiles.load(WatchSettings.self, from: WatchPaths.support.settings) ?? WatchSettings())
        print("Keyling \(version)\n")
        print(format(checks))
        print("\n" + summary(checks))
        return 0
    }
}
