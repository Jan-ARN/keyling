import AppKit
import Foundation

let cliCommands: Set<String> = Set(["list", "fill", "clear", "add", "remove", "scan", "help", "--help", "-h",
                                    "doctor", "status", "version", "--version", AgentRules.command, "notify", "uninstall", "sandbox", "setup",
                                    AgentBrowser.command]).union(SecretCLI.commands)

private let usage = """
usage:
  keyling list [--json]
      Show stored logins. Never shows passwords.
  keyling fill <id> <email|password> --target ios|android|web [--device <udid|serial|pid>]
      android: types the value into the focused field.
      web:     types into the focused field of the Firefox started by the Firefox MCP. Refuses unless
               the login has a server, the page is on one of them, and the field is the right kind (checked
               again right before typing).
      ios:     puts the value on the simulator pasteboard (a password is cleared after 120 s). Run it right
               before you paste: tap the focused field again, tap Paste, then run `keyling clear`.
               A password only for a person at a terminal: agents are refused.
  keyling clear [--device <udid>]
      Wipe the simulator pasteboard (and the Mac clipboard if it still holds the value).
  keyling add <id> --email <email> [--name N] [--env dev|prod] [--role R]
               [--description D] [--server S[,S2…]] [--platform both|web|mobile] [--no-agent]
      Password is read from stdin.
  keyling remove <id>
  keyling doctor
      Checks the setup (agent, keychain, permissions, gh wrapper, Claude Code hooks and shell sandbox, tools, Watch). Never prompts.
  keyling doctor --target web [--device <firefox pid>]
      What web fill sees in the MCP's Firefox: front app, page, focused element. Never a value.
  keyling status
      The short form: agent, keychain, unlocked secrets.
  keyling version
      The release or commit this build came from, and where it was built. Updates run only from the app.
  keyling uninstall [--yes] [--purge]
      Removes the app, the CLI links, the gh wrapper, the login item and Keyling's entries in
      ~/.claude/settings.json; lists them and asks first. --purge also removes stored logins and secrets,
      settings and logs. Only from the user's own terminal.
  keyling help [<command>]
      Every command also answers --help / -h with its own usage.
  keyling rules [--json]
      What Keyling blocks for agents and the allowed way for each. Run it when Keyling refuses something.
  keyling notify "<message>"
      Tell the user you are blocked and why. On their Discord while they are away, else a Mac notification.
      At most 200 characters; links, mentions and keys are removed; a few per hour.
  keyling prompt-check | sandbox-hint | delete-guard
      Claude Code hooks; `keyling setup claude` adds them to ~/.claude/settings.json.
  keyling            (no arguments) opens the app

exit codes: 0 ok, 64 usage, 69 needs the user (do not retry), 75 try again later, 77 refused by policy, 1 other
"""

/// Every command's usage, for `keyling help` and `--help`.
var fullUsage: String { usage + "\n" + ClaudeSetup.usage + "\n" + KeyScan.usage + "\n" + SecretCLI.usage + "\n" + SandboxCLI.usage + "\n" + AgentBrowser.usage }

/// Setup and uninstall change the hooks that guard an agent, so an agent may not run them. A
/// caller not proven to be a person (tmux, ssh, an unlisted terminal) must answer y/N at a
/// terminal itself; `--yes` is only for a proven one.
enum UsersTerminal {
    static func allows(yes: Bool) -> Bool {
        guard ProcessInfo.processInfo.environment["KEYLING_SANDBOX"] != "1" else { return false }
        let caller = Callers.describe(pid: getpid()).callerClass
        return caller == .human || (caller != .claudeCode && isatty(0) == 1 && !yes)
    }

    /// Asks "`question` [y/N]". The answer comes only from a terminal: one read from a pipe could
    /// be anyone's. `--yes` skips the question.
    static func confirm(_ question: String, yes: Bool, isTerminal: Bool = isatty(0) == 1,
                        read: () -> String? = { readLine() }) throws -> Bool {
        if yes { return true }
        guard isTerminal else { throw CLIError("no terminal to answer y/N in; pass --yes to go ahead without asking", kind: .usage) }
        print(question + " [y/N] ", terminator: "")
        return read().map { ["y", "yes"].contains($0.lowercased()) } ?? false
    }
}

/// `--help` / `-h` (before any `--`) and `keyling help <command>`: the command's own lines, nothing run.
enum CLIHelp {
    /// Commands whose second word picks a subcommand.
    static let groups: Set = ["secret", "policy", "sandbox"]

    /// The words to look up, or nil when `args` doesn't ask for help.
    static func request(_ args: [String]) -> [String]? {
        guard let first = args.first else { return nil }
        let own = Array(args.prefix { $0 != "--" })
        if first == "help" || first == "--help" || first == "-h" {
            return Array(own.dropFirst().filter { !$0.hasPrefix("-") }.prefix(2))
        }
        guard own.contains("--help") || own.contains("-h") else { return nil }
        let words = own.filter { !$0.hasPrefix("-") }
        if first == "secret", words.dropFirst().first == "repin" { return ["repin"] } // an alias
        return groups.contains(first) && words.count > 1 ? Array(words.prefix(2)) : [first]
    }

    /// The help `args` asks for, or nil. A hook answers only at a terminal: Claude Code pipes it
    /// the payload, so a settings entry with a stray `--help` still runs the hook.
    static func answer(_ args: [String], isTerminal: Bool) -> String? {
        guard let first = args.first, let words = request(args) else { return nil }
        if Doctor.hookCommands.contains(first) { return isTerminal ? text(for: words) : nil }
        return cliCommands.contains(first) ? text(for: words) : nil
    }

    /// The usage entries for `words` (a command, or a group and its subcommand), else the whole text.
    static func text(for words: [String], in usage: String = fullUsage) -> String {
        guard !words.isEmpty else { return usage }
        var entries: [[String]] = []
        for line in usage.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("  keyling ") { entries.append([line]) } else if line.hasPrefix("    "), !entries.isEmpty {
                entries[entries.count - 1].append(line)
            } else if !line.hasPrefix("  keyling") { entries.append([]) }
        }
        entries = entries.filter { !$0.isEmpty }
        func matches(_ entry: [String], _ words: [String]) -> Bool {
            names(entry[0]).contains { name in Array(name.prefix(words.count)) == words }
        }
        for candidate in [words, Array(words.prefix(1))] {
            let hits = entries.filter { matches($0, candidate) }
            if !hits.isEmpty { return "usage:\n" + hits.map { $0.joined(separator: "\n") }.joined(separator: "\n") }
        }
        return usage
    }

    /// "keyling secret list | remove <id>" names [secret list] and [secret remove].
    static func names(_ line: String) -> [[String]] {
        let rest = line.drop { $0 == " " }.dropFirst("keyling ".count)
        let alternatives = rest.components(separatedBy: " | ")
        let first = alternatives[0].split(separator: " ").map(String.init)
        return alternatives.enumerated().map { i, alternative in
            let words = alternative.split(separator: " ").map(String.init).filter { !$0.hasPrefix("<") && !$0.hasPrefix("[") && !$0.hasPrefix("-") }
            return i > 0 && groups.contains(first.first ?? "") && words.first != first.first ? [first[0]] + words : words
        }
    }
}

struct CLIError: Error, CustomStringConvertible {
    let description: String
    /// Who has to act. nil: classified by message (ExitKind.of); Keyling's own errors set it.
    let kind: ExitKind?
    init(_ d: String, kind: ExitKind? = nil) {
        description = d
        self.kind = kind
    }
}

/// Exit codes for callers, mostly agents that retry blindly: the code and the first words of the
/// message say who has to act and whether trying again can help.
enum ExitKind: Equatable, Codable {
    /// 64: wrong command or arguments.
    case usage
    /// 69: only the user can fix it (locked, Touch ID declined or timed out, keychain locked, a permission).
    case needsUser
    /// 75: temporary (cooldown, another prompt or operation running); after `seconds` when known.
    case retryLater(seconds: Int?)
    /// 77: refused by policy; retrying gets the same answer.
    case refused
    /// 1: anything else.
    case other

    var code: Int32 {
        switch self {
        case .usage: 64
        case .needsUser: 69
        case .retryLater: 75
        case .refused: 77
        case .other: 1
        }
    }

    /// The kind behind an exit code, for answers that carry only the code (the web-fill helper's).
    init(code: Int32) {
        switch code {
        case 64: self = .usage
        case 69: self = .needsUser
        case 75: self = .retryLater(seconds: nil)
        case 77: self = .refused
        default: self = .other
        }
    }

    /// The explicit kind, else a known message from code that throws plain errors.
    static func of(_ error: Error) -> ExitKind {
        if let kind = (error as? CLIError)?.kind { return kind }
        if let keychain = error as? KeychainError, keychain.description == LoginKeychain.lockedMessage { return .needsUser }
        return classify(message: String(describing: error))
    }

    /// Fallback for text Keyling did not word itself: system errors (LocalAuthentication, the
    /// keychain), tool output, and anything thrown without a kind. Keyling's own errors set `kind`
    /// at the throw. Order matters: the broker's cooldown message also starts with "Touch ID was denied".
    static func classify(message: String) -> ExitKind {
        let m = message.lowercased()
        let has = { (needles: [String]) in needles.contains { m.contains($0) } }
        if m.hasPrefix("usage:") || m.hasPrefix("missing value for ") || m.hasPrefix("unknown option ") { return .usage }
        if has(["not asking again for", "not during a touch id cooldown", "waiting for another touch id prompt",
                "another fill is still running", "did not finish; try again", "record changed; try again", "too many messages"]) {
            return .retryLater(seconds: seconds(in: message))
        }
        if has(["touch id was denied", "nobody confirmed touch id", "touch id was not confirmed", "touch id is not available",
                "login keychain is locked", "needs the accessibility permission", "asking the user for the keychain password",
                "needs the installed keyling.app", "is not enabled for agents", " expired on ", "trufflehog is not installed"]) {
            return .needsUser
        }
        if has(["is not signed by its vendor", "keyling never allows", "is not keyling; refusing", "is not firefox signed by mozilla",
                "is off under keyling", "may not read the environment", "refusing to print the token", "may only call github"]) {
            return .refused
        }
        return .other
    }

    /// "for 30 s" / "in 30 s" in a message, for "Try again in 30 s".
    static func seconds(in message: String) -> Int? {
        guard let r = message.range(of: #"(for|in) [0-9]+ s\b"#, options: .regularExpression) else { return nil }
        return Int(message[r].split(separator: " ")[1])
    }

    static let leads = ["Needs the user", "Refused by policy", "Try again"]

    /// The first words say who acts: "Needs the user: …; do not retry", "Refused by policy: …",
    /// "Try again in 30 s: …". A message that already starts with one is left alone.
    func render(_ message: String) -> String {
        if Self.leads.contains(where: message.hasPrefix) { return message }
        var body = message.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .needsUser:
            // One clause gets "; do not retry", several sentences get their own.
            if body.dropLast().contains(". ") {
                if !body.hasSuffix(".") { body += "." }
                return "Needs the user: \(body) Do not retry."
            }
            if body.hasSuffix(".") { body.removeLast() }
            return "Needs the user: \(body); do not retry."
        case .refused: return "Refused by policy: \(body)"
        case .retryLater(let seconds): return "Try again \(seconds.map { "in \($0) s" } ?? "later"): \(body)"
        case .usage, .other: return body
        }
    }

    /// What the CLI prints on stderr (after "keyling: ") for `error`.
    static func message(for error: Error) -> String {
        // Also when the agent hit it: then it arrives as a plain message.
        let text = String(describing: error)
        if (error is KeychainError || error is CLIError), text == LoginKeychain.lockedMessage {
            return "Needs the user: the login keychain is locked; do not retry. The user unlocks it once in Keychain Access (\"login\")."
        }
        let kind = of(error)
        switch kind {
        case .needsUser, .refused: return AgentRules.withHint(kind.render(text))
        default: return kind.render(text)
        }
    }
}

/// `--key value` options, bare `--flag`s and positional words. A misspelled option fails:
/// `fill … --devcie X` would otherwise type into whichever device adb picks, and
/// `repin gh --exce /path` would repin the default path.
struct CommandArgs {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []

    /// Which options (taking a value) and flags (taking none) each login command knows.
    static let login: [String: (options: Set<String>, flags: Set<String>)] = [
        "list": ([], ["json"]),
        "fill": (["target", "device"], []),
        "clear": (["device"], []),
        "add": (["email", "name", "env", "role", "description", "server", "platform"], ["no-agent"]),
        "remove": ([], []),
        AgentRules.command: ([], ["json", "brief"]),
        "notify": ([], []),
        "uninstall": ([], ["yes", "purge"]),
        "setup": (["mode"], ["yes"]),
        AgentBrowser.command: ([], ["headless"]),
    ]

    init() {}

    init(login command: String, _ raw: [String]) throws {
        let (options, flags) = Self.login[command] ?? ([], [])
        try self.init(raw, options: options, flags: flags, command: command)
    }

    /// `command`, when given, is named in the unknown-option error.
    init(_ raw: [String], options allowed: Set<String>, flags known: Set<String> = [], command: String? = nil) throws {
        var it = raw.makeIterator()
        while let arg = it.next() {
            if arg.hasPrefix("--") {
                let key = String(arg.dropFirst(2))
                if known.contains(key) {
                    flags.insert(key)
                } else {
                    guard allowed.contains(key) else {
                        let all = allowed.union(known).sorted().map { "--" + $0 }
                        throw CLIError("unknown option \(arg)" + (command.map { " for \($0)" } ?? "")
                                       + (all.isEmpty ? "" : " (known: " + all.joined(separator: ", ") + ")"), kind: .usage)
                    }
                    guard let value = it.next() else { throw CLIError("missing value for \(arg)", kind: .usage) }
                    options[key] = value
                }
            } else {
                positional.append(arg)
            }
        }
    }
}

func runCLI(_ raw: [String]) -> Int32 {
    do {
        let command = raw[0]
        if command == "scan" {
            if raw.dropFirst().allSatisfy({ !$0.hasPrefix("-") || $0 == "--redact" }), let note = WatchNpmrc.scanNote() { print(note + "\n") }
            try KeyScan.main(Array(raw.dropFirst()))
            return 0
        }
        if SecretCLI.commands.contains(command) {
            try SecretCLI.run(raw)
            return 0
        }
        // `sandbox` parses its own words.
        let args = CommandArgs.login[command] == nil ? CommandArgs() : try CommandArgs(login: command, Array(raw.dropFirst()))
        switch command {
        case "list": try list(json: args.flags.contains("json"))
        case "fill": try fill(args)
        case "clear": try clear(device: args.options["device"])
        case "add": try add(args)
        case "remove":
            guard let id = args.positional.first else { throw CLIError("usage: keyling remove <id>", kind: .usage) }
            _ = try Keychain.get(id)
            try Keychain.delete(id)
            print("removed \(id)")
        case AgentRules.command:
            print(args.flags.contains("json") ? try AgentRules.json() : args.flags.contains("brief") ? AgentRules.brief : AgentRules.text(),
                  terminator: "")
        case "notify": print(try Agent.notify(args.positional.joined(separator: " ")))
        case "uninstall": try Uninstall.main(args)
        case "sandbox": print(try SandboxCLI.run(Array(raw.dropFirst())), terminator: "")
        case "setup": try ClaudeSetup.main(args)
        case AgentBrowser.command: try AgentBrowser.main(args)
        default: print(fullUsage)
        }
        return 0
    } catch {
        FileHandle.standardError.write(Data("keyling: \(ExitKind.message(for: error))\n".utf8))
        return ExitKind.of(error).code
    }
}

private func list(json: Bool) throws {
    print(try listOutput(Keychain.list(), json: json), terminator: "")
}

/// What `keyling list` prints, newlines included. Agents read it, so it names each field it shows;
/// anything not named here (the app's tile icon) never reaches them.
func listOutput(_ accounts: [Account], json: Bool) throws -> String {
    if json {
        let rows = accounts.map { a -> [String: Any] in
            [
                "id": a.id, "name": a.name, "email": a.meta.email,
                "environment": a.meta.environment.rawValue, "role": a.meta.role,
                "description": a.meta.description, "servers": a.meta.servers, "platform": a.meta.platform.rawValue,
                "agentAllowed": a.meta.agentAllowed,
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self) + "\n"
    }
    if accounts.isEmpty { return "No logins stored. Add one in the Keyling app.\n" }
    var out = ""
    for a in accounts {
        let lock = a.meta.agentAllowed ? "" : "  [not for agents]"
        out += "\(a.id)  (\(a.meta.environment.rawValue))  \(a.meta.email)\(lock)\n"
        let details = [a.meta.platform == .both ? nil : a.meta.platform.label.lowercased(),
                       a.meta.role.isEmpty ? nil : "role: \(a.meta.role)",
                       a.meta.servers.isEmpty ? nil : "server: \(a.meta.servers.joined(separator: ", "))"].compactMap { $0 }
        if !details.isEmpty { out += "    " + details.joined(separator: ", ") + "\n" }
        if !a.meta.description.isEmpty { out += "    " + a.meta.description + "\n" }
    }
    return out
}

private func fill(_ args: CommandArgs) throws {
    guard args.positional.count == 2, let target = args.options["target"],
          ["email", "password"].contains(args.positional[1]), ["ios", "android", "web"].contains(target)
    else { throw CLIError("usage: keyling fill <id> <email|password> --target ios|android|web [--device <id>]", kind: .usage) }
    let (id, field) = (args.positional[0], args.positional[1])

    let account = try Keychain.get(id)
    guard account.meta.agentAllowed else {
        throw CLIError("'\(id)' is not enabled for agents. Ask the user to fill it in or to allow it in the Keyling app.", kind: .needsUser)
    }
    guard account.meta.platform.allows(target: target) else {
        throw CLIError("'\(id)' is a \(account.meta.platform.label.lowercased()) login, so it can't be used with --target \(target). Pick another login.")
    }
    // One line per fill in secrets.log (id, field, target and how it ended; never the value), for
    // the Watch screen. Written afterwards, so a failed fill doesn't show as done.
    let action = "fill \(field) → \(target)"
    do {
        try performFill(account: account, id: id, field: field, target: target, device: args.options["device"])
        UsageLog.write(id: id, action: action + ": ok")
    } catch {
        UsageLog.write(id: id, action: action + ": failed: " + shortError(error))
        throw error
    }
}

/// The first sentence of an error, at most 60 characters, for the activity log.
func shortError(_ error: Error) -> String {
    let text = String(describing: error).split(separator: "\n").first.map(String.init) ?? ""
    let sentence = text.components(separatedBy: ". ").first ?? text
    return sentence.count > 60 ? String(sentence.prefix(59)) + "…" : sentence
}

private func performFill(account: Account, id: String, field: String, target: String, device: String?) throws {
    if target == "web" {
        // The app bundle reads the secret itself; it never passes through this process.
        return try WebFill.run(id: id, field: field, pid: device)
    }
    if let device, !(target == "android" ? FillTools.isAndroidDevice(device) : FillTools.isSimulator(device)) {
        throw CLIError(target == "android" ? "--device must be emulator-N, a USB serial, or 127.0.0.1:<port>"
                                           : "--device must be a simulator UDID or booted")
    }

    switch target {
    case "android":
        let adb = try FillTools.adb()
        // Pick the device before the keychain is read, and always name it, so a device that
        // connects meanwhile can't get the text. When adb can't list devices, go on as before.
        var serial = device
        if let listing = try? FillTools.run(adb, ["devices"], stdin: "", secret: nil, requirement: FillTools.adbRequirement) {
            serial = try FillTools.pickAndroidDevice(FillTools.parseAdbDevices(listing), requested: device)
        }
        let pick = serial.map { ["-s", $0] } ?? []
        // Soft check: refuse only when the device clearly shows no app (lock screen, shade, no focus).
        if let focus = try? FillTools.run(adb, pick + ["shell", "dumpsys window windows | grep mCurrentFocus"], stdin: "", secret: nil,
                                          requirement: FillTools.adbRequirement),
           let problem = FillTools.androidFocusProblem(focus) {
            throw CLIError(problem)
        }
        let value = field == "email" ? account.meta.email : try Keychain.password(id)
        guard value.allSatisfy(\.isASCII) else { throw CLIError("adb can only type ASCII; this \(field) has other characters") }
        // The value goes over stdin to the device shell, never into this machine's argv.
        try FillTools.run(adb, pick + ["shell"], stdin: FillTools.androidInputScript(value), secret: value, expectSilence: true,
                          requirement: FillTools.adbRequirement,
                          afterInput: "\nThe field may already hold all or part of the \(field). Take a screenshot before anything else; "
                              + "if the field has text, clear it before filling again. Do not retry in a loop.")
        print("ok: typed \(field) of \(id) into the focused field" + (serial.map { " of \($0)" } ?? ""))
    default:
        if let refusal = FillTools.iosPasteboardRefusal(id: id, field: field, caller: Callers.describe(pid: getpid()).callerClass) {
            throw CLIError(refusal, kind: .needsUser)
        }
        let value = field == "email" ? account.meta.email : try Keychain.password(id)
        let simulator = device ?? "booted"
        guard field == "password" else {
            try FillTools.run(FillTools.xcrun, ["simctl", "pbcopy", simulator], stdin: value, secret: value)
            print("ok: email of \(id) is on the simulator pasteboard. Tap the focused field again, tap Paste, then run `keyling clear`.")
            return
        }
        do {
            try FillTools.run(FillTools.xcrun, ["simctl", "pbcopy", simulator], stdin: value, secret: value)
            try FillTools.rememberPasteboard(id: id)
            guard FillTools.clearLater(device: simulator, id: id) else {
                throw CLIError("could not start the timer that clears the pasteboard")
            }
        } catch {
            // Never leave a password on a pasteboard without its clean-up.
            clearPasteboards(device: simulator, value: value)
            throw CLIError("\(error). The password was taken off the pasteboard again; nothing to paste.", kind: ExitKind.of(error))
        }
        print("ok: password of \(id) is on the simulator pasteboard for \(FillTools.clearDelay) s. Tap the focused field again, tap Paste now, then run `keyling clear`.")
    }
}

private func add(_ args: CommandArgs) throws {
    guard let id = args.positional.first, let email = args.options["email"] else {
        throw CLIError("usage: keyling add <id> --email <email> [...]  (password on stdin)", kind: .usage)
    }
    guard id == slugify(id) else { throw CLIError("id may only contain lowercase letters, digits and dashes") }
    guard (try? Keychain.get(id)) == nil else { throw CLIError("'\(id)' already exists") }
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    let password = input.hasSuffix("\n") ? String(input.dropLast()) : input
    guard !password.isEmpty else { throw CLIError("no password on stdin") }

    var meta = AccountMeta()
    meta.email = email
    if let env = args.options["env"] {
        guard let e = AccountEnvironment(rawValue: env) else { throw CLIError("unknown env '\(env)' (use dev or prod)") }
        meta.environment = e
    }
    meta.role = args.options["role"] ?? ""
    meta.description = args.options["description"] ?? ""
    meta.servers = AccountMeta.splitServers(args.options["server"] ?? "")
    if let platform = args.options["platform"] {
        guard let p = LoginPlatform(rawValue: platform) else { throw CLIError("unknown platform '\(platform)'") }
        meta.platform = p
    }
    meta.agentAllowed = !args.flags.contains("no-agent") && meta.environment != .prod
    try Keychain.add(Account(id: id, name: args.options["name"] ?? id, meta: meta), password: password)
    print("added \(id)")
}

// MARK: - iOS pasteboard cleanup

/// Right away, after a failed fill: the simulator's pasteboard, and the Mac's if it holds the value.
private func clearPasteboards(device: String, value: String) {
    _ = try? FillTools.run(FillTools.xcrun, ["simctl", "pbcopy", device], stdin: "", secret: nil)
    if let current = NSPasteboard.general.string(forType: .string), current == value { NSPasteboard.general.clearContents() }
    FillTools.forgetPasteboard()
}

private func clear(device: String?) throws {
    if let device, !FillTools.isSimulator(device) { throw CLIError("--device must be a simulator UDID or booted") }
    try FillTools.run(FillTools.xcrun, ["simctl", "pbcopy", device ?? "booted"], stdin: "", secret: nil)
    if let id = FillTools.pasteboardOwner(), let value = try? Keychain.password(id),
       NSPasteboard.general.string(forType: .string) == value {
        NSPasteboard.general.clearContents()
    }
    FillTools.forgetPasteboard()
    print("ok: pasteboard cleared")
}
