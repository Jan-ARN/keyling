import ApplicationServices
import Foundation

/// `keyling doctor` and `keyling status`: one screen of plain checks. Never shows a dialog or Touch
/// ID and never reads keychain data: the login keychain's lock state, item names only (attributes),
/// and the agent's list of open windows, asked without starting the agent.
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
        let short = shortPath(wrapper, home: home)
        guard let text = wrapperText else {
            return Check(.fix, "gh wrapper", "\(short) is missing; the user writes it (see scripts/setup-proxy.sh)")
        }
        guard text.range(of: #"(keyling|devlogin) exec gh --"#, options: .regularExpression) != nil else {
            return Check(.fix, "gh wrapper", "\(short) does not run `keyling exec gh --`")
        }
        let dirs = pathVariable.split(separator: ":").map { String($0).replacingOccurrences(of: "~", with: home) }
        let first = dirs.map { ($0.hasSuffix("/") ? String($0.dropLast()) : $0) + "/gh" }.first(where: isExecutable)
        guard let first else { return Check(.fix, "gh wrapper", "no gh on PATH; put \(shortPath((wrapper as NSString).deletingLastPathComponent, home: home)) on it") }
        guard first == wrapper else {
            return Check(.fix, "gh wrapper", "PATH finds \(shortPath(first, home: home)) first; put "
                + "\(shortPath((wrapper as NSString).deletingLastPathComponent, home: home)) before its folder")
        }
        return Check(.ok, "gh wrapper", "\(short) runs gh through Keyling and comes first on PATH")
    }

    /// Whether Claude Code's settings run `keyling prompt-check` on UserPromptSubmit. nil when the
    /// file is missing or not JSON. Looks at hook commands only.
    static func promptHookInstalled(_ settings: Data?) -> Bool? {
        guard let settings, let object = try? JSONSerialization.jsonObject(with: settings) as? [String: Any] else { return nil }
        let groups = ((object["hooks"] as? [String: Any])?["UserPromptSubmit"] as? [[String: Any]]) ?? []
        return groups.contains { group in
            ((group["hooks"] as? [[String: Any]]) ?? []).contains { hook in
                guard let command = hook["command"] as? String else { return false }
                return command.contains(PromptGuard.command) && (command.contains("keyling") || command.contains("devlogin"))
            }
        }
    }

    static func promptHookCheck(_ installed: Bool?) -> Check {
        switch installed {
        case true?: Check(.ok, "Prompt hook", "Claude Code checks prompts for keys (keyling prompt-check)")
        default: Check(.fix, "Prompt hook", "not in ~/.claude/settings.json; the user adds `keyling prompt-check` "
            + "as a UserPromptSubmit hook command")
        }
    }

    static func toolCheck(_ name: String, path: String?, missing: String) -> Check {
        path.map { Check(.ok, name, $0) } ?? Check(.info, name, missing)
    }

    /// pids of Firefox started by WebDriver (the Firefox MCP), from `ps -axo pid=,args=`. Same test as web fill.
    static func automatedFirefoxPIDs(psOutput: String) -> [Int32] {
        psOutput.split(separator: "\n").compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[1].contains(".app/Contents/MacOS/firefox"),
                  parts[1].contains("-marionette") || parts[1].contains("-remote-debugging-port") else { return nil }
            return Int32(parts[0])
        }
    }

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

    static func lazyUnlockCheck(_ on: Bool) -> Check {
        Check(.info, "Lazy unlock", on ? "on (Touch ID at the first request that needs a token)"
                                       : "off (Touch ID before the program starts; keyling config lazy-unlock on)")
    }

    static func versionString(_ info: [String: Any]) -> String? {
        guard let short = info["CFBundleShortVersionString"] as? String else { return nil }
        return (info["CFBundleVersion"] as? String).map { "\(short) (\($0))" } ?? short
    }

    static func shortPath(_ path: String, home: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: Probes (read-only, no prompts)

    /// The installed app's version from its Info.plist, else "dev".
    static var version: String {
        let executable = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath()
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents",
              let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) as? [String: Any]
        else { return "dev" }
        return versionString(info) ?? "dev"
    }

    /// Asks a running agent for its open windows. Never starts one (unlike Agent's client calls).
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

    private static func psOutput() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,args="]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return text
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
            checks.append(lazyUnlockCheck(SecretCLI.lazyUnlock))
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
        checks.append(lazyUnlockCheck(SecretCLI.lazyUnlock))
        checks.append(promptHookCheck(promptHookInstalled(FileManager.default.contents(atPath: home + "/.claude/settings.json"))))
        checks.append(toolCheck("trufflehog", path: KeyScan.trufflehog(), missing: "not installed; `keyling scan` and Watch's daily scan need it"))
        checks.append(toolCheck("adb", path: FillTools.adbCandidates.first(where: FileManager.default.isExecutableFile(atPath:)),
                                missing: "not found; Android fill needs it"))
        checks.append(toolCheck("xcrun", path: FileManager.default.isExecutableFile(atPath: FillTools.xcrun) ? FillTools.xcrun : nil,
                                missing: "not found; iOS fill needs it"))
        checks.append(firefoxCheck(psOutput().map { automatedFirefoxPIDs(psOutput: $0) }))
        checks += watchChecks(WatchFiles.load(WatchSettings.self, from: WatchPaths.support.settings) ?? WatchSettings())
        print("Keyling \(version)\n")
        print(format(checks))
        print("\n" + summary(checks))
        return 0
    }
}
