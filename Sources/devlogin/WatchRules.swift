import Foundation

/// Who signed a program, as far as Watch cares.
enum WatchSigner: String, Codable {
    case apple, developerID, appStore, development, adhoc, unsigned, invalid, unknown

    var label: String {
        switch self {
        case .apple: "Apple"
        case .developerID: "Developer ID (checked by Apple)"
        case .appStore: "App Store"
        case .development: "a developer certificate (not checked by Apple)"
        case .adhoc: "ad-hoc (no developer)"
        case .unsigned: "not signed"
        case .invalid: "broken signature"
        case .unknown: "unknown"
        }
    }

    /// Signed by Apple or by a developer Apple checked.
    var isTrusted: Bool { [.apple, .developerID, .appStore].contains(self) }
}

/// A process as the pure rules see it.
struct WatchProc: Equatable {
    var pid: Int32 = 0
    var name: String
    var path: String = ""
    var arguments: [String] = []
    /// The script an interpreter runs, resolved to an absolute real path when possible.
    var script: String? = nil
    var isKeyling = false
    var isClaudeCode = false
    /// Its standard input is a pipe (`curl … | bash`). Only read for shells.
    var stdinIsPipe = false

    var inAppBundle: Bool { path.contains(".app/Contents/") }
}

/// The pure decisions of Watch. Nothing here touches the system, so tests feed it fixtures.
enum WatchRules {
    static let shells: Set = ["sh", "bash", "zsh", "dash", "fish", "ksh", "tcsh", "csh"]
    /// Programs that run scripts. Any of these above `security` means code, not a person, asked.
    static let scriptRunners: Set = ["node", "ruby", "perl", "osascript", "curl", "bun", "deno", "php", "java", "Python"]
    static let terminals: Set = ["Terminal", "iTerm2", "ghostty", "Ghostty", "WezTerm", "wezterm-gui", "kitty", "alacritty",
                                 "Alacritty", "Warp", "stable", "Hyper", "tmux", "sshd", "Tabby", "rio"]

    static func isPython(_ name: String) -> Bool {
        let n = name.lowercased()
        return n == "python" || n.hasPrefix("python3") || n.hasPrefix("python2")
    }

    static func isPerl(_ name: String) -> Bool { name == "perl" || name.hasPrefix("perl5") }

    static func isScriptRunner(_ p: WatchProc) -> Bool {
        scriptRunners.contains(p.name) || isPython(p.name) || isPerl(p.name) || p.isClaudeCode
    }

    static func isInterpreter(_ name: String) -> Bool {
        shells.contains(name) || ["node", "ruby", "bun", "deno", "php", "Python"].contains(name) || isPython(name) || isPerl(name)
    }

    /// An editor's integrated terminal runs its shell under the plain helper (`Code Helper`,
    /// `VSCodium Helper`). The extension host is `… Helper (Plugin)`, and what an extension starts
    /// is not someone typing. Named one by one: every Electron app has an `X Helper`.
    static let editorHelpers: Set = ["Code Helper", "Code - Insiders Helper", "VSCodium Helper", "VSCodium - Insiders Helper",
                                     "Cursor Helper", "Windsurf Helper"]

    static func isTerminal(_ p: WatchProc) -> Bool {
        terminals.contains(p.name) || editorHelpers.contains(p.name)
    }

    /// Shells (and login/sudo) right under a terminal app, with no script runner in between:
    /// someone typed the command. A shell that was handed its commands is not typing: `sh -c …`
    /// (an editor task, `bash -c "$(curl …)"`), a shell reading a pipe (`curl … | bash`, the
    /// ClickFix paste), or one running a script from a temporary folder or Downloads.
    static func isInteractive(_ chain: [WatchProc], home: String = Home.path) -> Bool {
        for p in chain {
            if shells.contains(p.name) {
                if p.stdinIsPipe || runsCommandString(p.arguments) { return false }
                if let script = p.script, isTemporaryPlace(script, home: home) || script.hasPrefix(home + "/Downloads/") { return false }
                continue
            }
            if p.name == "login" || p.name == "sudo" { continue }
            return isTerminal(p)
        }
        return false
    }

    /// `sh -c …`, `zsh -lc …`: the first operand is a command string, not something typed.
    static func runsCommandString(_ argv: [String]) -> Bool {
        for arg in argv.dropFirst() {
            guard arg.hasPrefix("-") else { return false }
            if !arg.hasPrefix("--"), arg.contains("c") { return true }
        }
        return false
    }

    // MARK: Keychain (`security`)

    struct KeychainFinding: Equatable {
        var verb: String
        var service: String?
        var severity: WatchSeverity
        /// The script runner that started it, e.g. "node"; nil for a person or an unknown parent.
        var runner: String?
    }

    static let readVerbs: Set = ["find-generic-password", "find-internet-password"]
    /// The partition-list verbs change which programs may read an item without a prompt.
    static let alwaysSensitive: Set = ["dump-keychain", "export", "unlock-keychain", "set-key-partition-list",
                                       "set-generic-password-partition-list", "set-internet-password-partition-list"]
    /// Replacing a browser's "… Safe Storage" key lets a stealer decrypt cookies it writes itself.
    static let writeVerbs: Set = ["add-generic-password", "delete-generic-password"]
    /// `security -i` reads its commands from stdin, so nothing shows in the arguments.
    static let commandMode = "-i"
    /// find-*-password options that take a value.
    static let valueOptions = Set("acCDGjlrstdpP")

    /// Parses `security [global options] verb [options]`. Nil for anything that doesn't read secrets
    /// (lock-keychain, find-certificate, list-keychains…) or that Keyling itself started.
    static func classifySecurity(_ argv: [String], chain: [WatchProc]) -> KeychainFinding? {
        var rest = Array(argv.dropFirst())
        var readsCommands = false
        while let first = rest.first, first.hasPrefix("-") {
            rest.removeFirst()
            if first == "-i" { readsCommands = true }
            if first == "-p", !rest.isEmpty { rest.removeFirst() } // interactive prompt text
        }
        guard let verb = rest.first ?? (readsCommands ? commandMode : nil) else { return nil }
        let options = Array(rest.dropFirst())
        var service: String?
        if verb == commandMode {
            // Typed at a prompt it is a person exploring; from anything else the commands are hidden.
            if isInteractive(chain) { return nil }
        } else if writeVerbs.contains(verb) {
            service = options.firstIndex(of: "-s").flatMap { $0 + 1 < options.count ? options[$0 + 1] : nil }
            guard service?.hasSuffix(" Safe Storage") == true else { return nil }
        } else if readVerbs.contains(verb) {
            var reveals = false
            var i = 0
            while i < options.count {
                let arg = options[i]
                i += 1
                guard arg.hasPrefix("-"), arg.count > 1 else { continue }
                var letters = Array(arg.dropFirst())
                while !letters.isEmpty {
                    let c = letters.removeFirst()
                    if c == "w" || c == "g" { reveals = true; continue }
                    if valueOptions.contains(c) {
                        let value = letters.isEmpty ? (i < options.count ? options[i] : nil) : String(letters)
                        if letters.isEmpty { i += 1 }
                        if c == "s" { service = value }
                        break
                    }
                }
            }
            guard reveals else { return nil }
            // A tool reading one item by name is how every CLI keeps its own login (wrangler, gh,
            // npm helpers): alerting on each taught the user to ignore Watch. What stealers read by
            // name is a browser's cookie key, and Keyling's own items; those still alert.
            if let service, !isGuardedService(service) { return nil }
        } else if !alwaysSensitive.contains(verb) {
            return nil
        }
        if chain.contains(where: \.isKeyling) { return nil }
        if isClaudeCodeOwnLogin(verb: verb, service: service, chain: chain) { return nil }
        if let runner = chain.first(where: isScriptRunner) {
            return KeychainFinding(verb: verb, service: service, severity: .alert,
                                   runner: runner.isClaudeCode ? "Claude Code" : runner.name)
        }
        if isInteractive(chain) { return KeychainFinding(verb: verb, service: service, severity: .info, runner: nil) }
        // No person typed it and no known script runner: a compiled stealer (Go, Rust, Zig), an
        // extension host or a background job. Unknown is not harmless.
        return KeychainFinding(verb: verb, service: service, severity: .alert, runner: chain.first?.name ?? "a background program")
    }

    /// Items worth a stealer's while by name: browser cookie keys, the GitHub and Claude Code
    /// logins every npm worm goes for, Keyling's own, and those an add-on names.
    static func isGuardedService(_ service: String) -> Bool {
        let s = service.lowercased()
        return service.hasSuffix(" Safe Storage") || claudeCodeLoginItems.contains(service) || s.hasPrefix("gh:")
            || s == "github.com" || s.hasPrefix("dev-login") || s.hasPrefix("keyling")
            || AddOns.guardedKeychainPrefixes.contains { s.hasPrefix($0) }
    }

    /// Claude Code reads its own sign-in from the keychain at start and on refresh. Only when the
    /// signature-checked Claude Code itself is the direct parent: a script it runs (node, sh) that
    /// reads the same item still alerts.
    static let claudeCodeLoginItems: Set = ["Claude Code-credentials", "Claude Code"]

    static func isClaudeCodeOwnLogin(verb: String, service: String?, chain: [WatchProc]) -> Bool {
        guard readVerbs.contains(verb), let service, claudeCodeLoginItems.contains(service) else { return false }
        return chain.first?.isClaudeCode == true
    }

    // MARK: Other things stealers and worms run

    /// `dscl . -authonly <user> <password>`: how AMOS, Odyssey and MacSync test the password typed
    /// into their fake dialog. Nobody runs it by hand.
    static func isPasswordCheck(_ p: WatchProc) -> Bool {
        p.name == "dscl" && p.arguments.contains { $0 == "-authonly" || $0 == "authonly" }
    }

    static let copyTools: Set = ["cp", "ditto", "zip", "tar", "rsync", "curl", "scp", "cat", "base64", "openssl", "mv", "dd",
                                 "sqlite3", "gzip", "xxd", "nc"]

    private static let copiesKeychain = try! NSRegularExpression(
        pattern: #"(^|[\s;&|(/])("# + copyTools.sorted().joined(separator: "|") + #")\s[^|;&\n]*Library/Keychains/[^\s'"|;&]*\.keychain"#)

    /// A copy tool that names one of the user's keychain files, also inside a shell's command
    /// string: stealers take `login.keychain-db` whole and open it elsewhere with the phished
    /// password. Not the System keychain (certificates only), and not a command that merely
    /// passes a keychain path to `security` (find-certificate, show-keychain-info).
    static func copiesKeychainFile(_ p: WatchProc) -> Bool {
        func userKeychain(_ a: String) -> Bool {
            a.contains("Library/Keychains/") && a.contains(".keychain") && !a.contains("/Library/Keychains/System.keychain")
        }
        if copyTools.contains(p.name) { return p.arguments.dropFirst().contains(where: userKeychain) }
        guard shells.contains(p.name) else { return false }
        return p.arguments.dropFirst().contains { a in
            userKeychain(a) && copiesKeychain.firstMatch(in: a, range: NSRange(a.startIndex..., in: a)) != nil
        }
    }

    /// `gh auth token` or `gh auth status --show-token`: the first thing every npm worm runs.
    static func asksForGitHubToken(_ p: WatchProc) -> Bool {
        guard p.name == "gh" else { return false }
        let args = Array(p.arguments.dropFirst())
        guard let auth = args.firstIndex(of: "auth"), auth + 1 < args.count else { return false }
        return args[auth + 1] == "token" || (args[auth + 1] == "status" && (args.contains("--show-token") || args.contains("-t")))
    }

    // MARK: Password dialogs from scripts

    /// The standard stealer dialog: `osascript -e 'display dialog "…password…" default answer "" with hidden answer'`.
    static func isPasswordDialogScript(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("hidden answer") || (t.contains("display dialog") && t.contains("password"))
    }

    // MARK: Secret scanners

    #if DEBUG
    /// A made-up scanner only test builds know, so running the tests never trips the installed Watch.
    static let selfTestScanner = "keylingselftestscan"
    static let scannerNames = ["trufflehog", "gitleaks", "detect-secrets", "ggshield", "noseyparker", "nosey-parker", "kingfisher", selfTestScanner]
    #else
    static let scannerNames = ["trufflehog", "gitleaks", "detect-secrets", "ggshield", "noseyparker", "nosey-parker", "kingfisher"]
    #endif

    /// The scanner a process is, by its name, path, argv[0] or (for interpreters) the script it runs.
    static func scannerName(_ p: WatchProc) -> String? {
        var candidates = [p.name, base(p.path)]
        if let a0 = p.arguments.first { candidates.append(base(a0)) }
        if isInterpreter(p.name), p.arguments.count > 1 {
            let script = p.arguments.dropFirst().first { !$0.hasPrefix("-") }
            if let script { candidates.append(base(script)) }
        }
        for c in candidates.map({ $0.lowercased() }) {
            if let hit = scannerNames.first(where: { c == $0 || c.hasPrefix($0 + "-") || c.hasPrefix($0 + "_") || c.hasPrefix($0 + ".") }) {
                return hit
            }
        }
        return nil
    }

    /// `trufflehog --help` or `--version` searches nothing.
    static func asksOnlyForHelp(_ p: WatchProc) -> Bool {
        let rest = p.arguments.dropFirst()
        return !rest.isEmpty && rest.allSatisfy { ["--help", "-h", "help", "--version", "version"].contains($0) }
    }

    /// Folders that downloaded tools run from.
    static func isTemporaryPlace(_ path: String, home: String) -> Bool {
        ["/tmp/", "/private/tmp/", "/private/var/folders/", "/var/folders/", home + "/.cache/"].contains { path.hasPrefix($0) }
    }

    static let tokenSearch = try! NSRegularExpression(pattern: #"ghp_|gho_|ghu_|ghs_|github_pat_|AKIA|npm_|xox|phx_|sk-ant-|glsa_"#)

    static let searchTools: Set = ["find", "grep", "egrep", "rg", "ag", "ggrep", "ugrep", "ug"]

    /// The search tool a process is, by its binary or by argv[0]. Claude Code's shell runs its own
    /// binary (named after a version, e.g. `2.1.319`) as `ugrep` or `rg` for every grep and rg.
    static func searchTool(_ p: WatchProc) -> String? {
        if searchTools.contains(p.name) { return p.name }
        if let a0 = p.arguments.first.map(base), searchTools.contains(a0) { return a0 }
        return nil
    }

    /// Places in the home folder where keys live: a token search aimed at one of these is a hunt,
    /// one inside a repo is usually work on code that handles tokens.
    static let keyPlaces: Set = [".claude", ".claude.json", ".ssh", ".config", ".aws", ".npmrc", ".netrc", ".local", ".gnupg",
                                 ".zsh_history", ".bash_history", "Library", "Downloads", "Desktop", "Documents"]

    /// The search names the home folder itself, the whole disk, or one of `keyPlaces`.
    static func targetsKeyPlaces(_ args: [String], home: String) -> Bool {
        for arg in args where !arg.hasPrefix("-") {
            var rest = arg
            if rest == "~" || rest == home || rest == home + "/" || rest == "/" || rest == "/Users" { return true }
            if rest.hasPrefix("~/") { rest.removeFirst(2) } else if rest.hasPrefix(home + "/") { rest.removeFirst(home.count + 1) }
            else if rest.hasPrefix("/") { continue }
            if rest.hasPrefix("./") { rest.removeFirst(2) }
            if let first = rest.split(separator: "/").first, keyPlaces.contains(String(first)) { return true }
        }
        return false
    }

    /// `grep -r 'ghp_|AKIA' ~` and friends. Alert when node, python or bun started it, when an AI
    /// agent (Claude Code) aims it at the home folder's key places (worms like s1ngularity ask the
    /// local AI CLI to hunt for keys), or when neither a person nor Claude Code started it. Info
    /// when typed in a terminal, or Claude Code searching inside a repo.
    static func classifyTokenSearch(_ p: WatchProc, chain: [WatchProc], home: String = Home.path) -> WatchSeverity? {
        guard let tool = searchTool(p) else { return nil }
        let args = Array(p.arguments.dropFirst())
        let joined = args.joined(separator: " ")
        guard tokenSearch.firstMatch(in: joined, range: NSRange(joined.startIndex..., in: joined)) != nil else { return nil }
        if tool.hasSuffix("grep") {
            let recursive = args.contains { $0 == "--recursive" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && ($0.contains("r") || $0.contains("R"))) }
            guard recursive else { return nil }
        }
        if chain.contains(where: \.isKeyling) { return nil }
        let fromCode = chain.contains { $0.name == "node" || isPython($0.name) || $0.name == "bun" }
        if fromCode { return .alert }
        if chain.contains(where: \.isClaudeCode) { return targetsKeyPlaces(args, home: home) ? .alert : .info }
        return isInteractive(chain) ? .info : .alert
    }

    // MARK: Windows with a password field

    static let scriptHosts: Set = ["osascript", "Script Editor", "System Events", "osascript-helper"]
    static let scriptHostBundles: Set = ["com.apple.ScriptEditor2", "com.apple.systemevents", "com.apple.ScriptEditor.id"]
    /// Developer-signed apps that ask for passwords as their job.
    static let passwordApps: Set = [
        "org.mozilla.firefox", "com.google.Chrome", "com.apple.Safari", "com.brave.Browser", "com.microsoft.edgemac",
        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
    ]

    /// Why a window owner should not ask for a password, or nil when it may.
    /// Order matters: osascript, interpreters and shells are all signed by Apple.
    static func suspiciousOwner(_ owner: WatchProc, bundleID: String?, signer: WatchSigner, chain: [WatchProc]) -> String? {
        if owner.isKeyling { return nil }
        if scriptHosts.contains(owner.name) || bundleID.map(scriptHostBundles.contains) == true {
            return "\(owner.name) runs scripts and has no reason to ask for your password"
        }
        if isInterpreter(owner.name) { return "\(owner.name) is a script interpreter, not an app" }
        if let bundleID, passwordApps.contains(bundleID), signer.isTrusted { return nil }
        if !owner.inAppBundle, chain.contains(where: { shells.contains($0.name) }) {
            return "\(owner.name) was started from a terminal, not from an app"
        }
        if !signer.isTrusted { return "\(owner.name) is signed by \(signer.label)" }
        return nil
    }

    static func base(_ path: String) -> String { (path as NSString).lastPathComponent }

    // MARK: Rules that survive updates

    /// A folder or file name that is only a version: `2.1.318`, `13.13.1`, `v1.2`, `3.99.7_1`.
    static func isVersion(_ component: Substring) -> Bool {
        component.range(of: #"^v?\d+(\.\d+)+([._+-][0-9A-Za-z.]+)?$"#, options: .regularExpression) != nil
    }

    /// The same path with each version folder (or a version-named binary) as `*`, so a "That
    /// was me" rule keeps matching after the tool updates. Only those components change: the
    /// rule still names every other folder.
    static func versionWildcard(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        return path.split(separator: "/", omittingEmptySubsequences: false).map { isVersion($0) ? "*" : String($0) }.joined(separator: "/")
    }

    /// The name a rule and a subject use for an ancestor: the verified Claude Code by that name
    /// (its binary is named after its version); a program merely called "Claude Code" is not it.
    static func ruleName(_ p: WatchProc) -> String {
        if p.isClaudeCode { return "Claude Code" }
        return p.name == "Claude Code" ? "“Claude Code” (unverified)" : p.name
    }

    // MARK: Installers piped from the internet

    /// Hosts whose installer is expected: Homebrew's own script on GitHub, and brew.sh.
    struct InstallerSource: Equatable {
        var host: String
        var url: String
    }

    static func isAllowedInstaller(_ s: InstallerSource) -> Bool {
        let host = s.host.lowercased()
        if host == "brew.sh" || host == "www.brew.sh" { return true }
        if host == "raw.githubusercontent.com" {
            let path = s.url.lowercased().components(separatedBy: "raw.githubusercontent.com").dropFirst().first ?? ""
            return path.hasPrefix("/homebrew/install/")
        }
        return false
    }

    private static let urlPattern = try! NSRegularExpression(pattern: #"(?i)\b(https?://[^\s'"|;&)<>`]+)"#)
    private static let runners = #"((ba|z|da|k|fi)?sh|python[\d.]*|perl|ruby|node|osascript)"#
    /// A fetch only counts when its output is run: handed to a shell or interpreter as its
    /// command (`bash -c "$(curl …)"`), to eval/source, as a script file (`bash <(curl …)`), or
    /// piped into one that reads its script from stdin. `code=$(curl …)` and `curl … | grep`
    /// only read the answer.
    private static let fetchThenRun = try! NSRegularExpression(pattern: "(?i)"
        + #"\b(\S*/)?"# + runners + #"\b[^|;&\n]*?\s-\w+\s+["']?\s*(\$\(|`)\s*(curl|wget)\b"#
        + #"|(^|[\s;&|(])(eval|source|\.)\s+["']?\s*(\$\(|`|<\()\s*(curl|wget)\b"#
        + #"|\b(\S*/)?"# + runners + #"\b(\s+-\w+)*\s+<\(\s*(curl|wget)\b"#
        + #"|\b(curl|wget)\b[^|;&]*\|\s*(sudo\s+(-\w+\s+)*)?(\S*/)?(ba|z|da|k|fi)?sh\b"#
        + #"|\b(curl|wget)\b[^|;&]*\|\s*(sudo\s+(-\w+\s+)*)?(\S*/)?(python[\d.]*|perl|ruby|node|osascript)\s*(-\s*)?($|[|;&)\n])"#)

    /// The URLs of a command string that fetches a script and hands it to a shell:
    /// `bash -c "$(curl …)"` written out by a script, `curl … | sh`, `wget -O- … | bash`.
    /// Empty when the string only downloads.
    static func installerSources(in command: String) -> [InstallerSource] {
        let range = NSRange(command.startIndex..., in: command)
        guard fetchThenRun.firstMatch(in: command, range: range) != nil else { return [] }
        return urlPattern.matches(in: command, range: range).compactMap { m in
            guard let r = Range(m.range(at: 1), in: command) else { return nil }
            let url = String(command[r])
            guard let host = URLComponents(string: url)?.host, !host.isEmpty else { return nil }
            return InstallerSource(host: host.lowercased(), url: url)
        }
    }

    /// The URLs a `curl`/`wget` process fetches (its arguments).
    static func fetchedSources(_ p: WatchProc) -> [InstallerSource] {
        guard p.name == "curl" || p.name == "wget" else { return [] }
        return p.arguments.dropFirst().compactMap { arg in
            guard arg.lowercased().hasPrefix("http://") || arg.lowercased().hasPrefix("https://"),
                  let host = URLComponents(string: arg)?.host, !host.isEmpty else { return nil }
            return InstallerSource(host: host.lowercased(), url: arg)
        }
    }

    /// The command string a shell was handed (`sh -c <string>`), or nil.
    static func commandString(_ argv: [String]) -> String? {
        var i = 1
        var takesString = false
        while i < argv.count, argv[i].hasPrefix("-") {
            if !argv[i].hasPrefix("--"), argv[i].contains("c") { takesString = true }
            i += 1
        }
        return takesString && i < argv.count ? argv[i] : nil
    }

    /// A shell handed a whole script as its command string: what `bash -c "$(curl …)"` becomes
    /// once the outer shell has run curl. Several lines, or one very long one.
    static func looksLikeScript(_ command: String) -> Bool {
        command.filter { $0 == "\n" }.count >= 5 || command.count > 2000
    }

    /// Hosts made to look like brew.sh or Homebrew: `brewe.sh`, `brew-sh.com`, `homebrew.sh`,
    /// `brew.sh.example.com`. Compared without the top-level domain, by one edit or a hyphen.
    static func brewLookalike(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "brew.sh" || h == "www.brew.sh" || h.hasSuffix(".brew.sh") { return false }
        if h == "raw.githubusercontent.com" || h == "github.com" || h.hasSuffix(".github.com") || h.hasSuffix(".githubusercontent.com") { return false }
        let labels = h.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return false }
        let squashed = labels.joined().replacingOccurrences(of: "-", with: "")
        if squashed.contains("brewsh") || squashed.contains("homebrew") { return true }
        // The name without its top-level domain: `brew.io`, `hombrew.com`; with it when that is
        // `.sh`: `brewe.sh`, `breww.sh` are one edit from "brewsh".
        let name = labels.dropLast().joined().replacingOccurrences(of: "-", with: "")
        if name == "brew" || editDistance(name, "homebrew") <= 1 { return true }
        if labels.last == "sh", editDistance(name + "sh", "brewsh") <= 1 { return true }
        return false
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var prev = row[0]
            row[0] = i
            for j in 1...b.count {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return row[b.count]
    }

    // MARK: Homebrew commands

    struct BrewCommand: Equatable {
        var verb: String
        var operands: [String]
    }

    /// `brew tap x/y`, also as Homebrew's own processes run it (`bash …/bin/brew tap x/y`,
    /// `ruby …/Homebrew/brew.rb tap x/y`).
    static func brewCommand(_ argv: [String]) -> BrewCommand? {
        guard let i = argv.firstIndex(where: { a in
            let b = base(a)
            return b == "brew" || (b == "brew.rb" && a.contains("/Homebrew/")) || (b == "brew.sh" && a.contains("/Homebrew/"))
        }) else { return nil }
        let rest = argv[(i + 1)...].filter { !$0.hasPrefix("-") }
        guard let verb = rest.first else { return nil }
        return BrewCommand(verb: verb, operands: Array(rest.dropFirst()))
    }

    /// What Watch says about a brew command, or nil for the everyday ones. `typed` comes from
    /// `isInteractive`; `claudeCode` means the signature-checked Claude Code is the nearest
    /// non-shell ancestor.
    static func classifyBrew(_ c: BrewCommand, typed: Bool, claudeCode: Bool) -> WatchSeverity? {
        switch c.verb {
        case "trust": return c.operands.isEmpty ? nil : (typed ? .info : .alert)
        case "install", "upgrade", "reinstall": return typed || claudeCode ? nil : .info
        default: return nil
        }
    }

    /// The signature-checked Claude Code, with only shells between it and the process.
    static func startedByClaudeCode(_ chain: [WatchProc]) -> Bool {
        for p in chain {
            if p.isClaudeCode { return true }
            if !shells.contains(p.name) { return false }
        }
        return false
    }
}
