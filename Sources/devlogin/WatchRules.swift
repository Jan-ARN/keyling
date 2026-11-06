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

    static func isTerminal(_ p: WatchProc) -> Bool {
        terminals.contains(p.name) || p.name.hasPrefix("Code Helper") || p.name.hasPrefix("Cursor Helper")
    }

    /// Shells (and login/sudo) right under a terminal app, with no script runner in between:
    /// someone typed the command.
    static func isInteractive(_ chain: [WatchProc]) -> Bool {
        for p in chain {
            if shells.contains(p.name) || p.name == "login" || p.name == "sudo" { continue }
            return isTerminal(p)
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
    static let alwaysSensitive: Set = ["dump-keychain", "export", "unlock-keychain"]
    /// find-*-password options that take a value.
    static let valueOptions = Set("acCDGjlrstdpP")

    /// Parses `security [global options] verb [options]`. Nil for anything that doesn't read secrets
    /// (lock-keychain, find-certificate, list-keychains…) or that Keyling itself started.
    static func classifySecurity(_ argv: [String], chain: [WatchProc]) -> KeychainFinding? {
        var rest = Array(argv.dropFirst())
        while let first = rest.first, first.hasPrefix("-") {
            rest.removeFirst()
            if first == "-p", !rest.isEmpty { rest.removeFirst() } // interactive prompt text
        }
        guard let verb = rest.first else { return nil }
        let options = Array(rest.dropFirst())
        var service: String?
        if readVerbs.contains(verb) {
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
        } else if !alwaysSensitive.contains(verb) {
            return nil
        }
        if chain.contains(where: \.isKeyling) { return nil }
        if isClaudeCodeOwnLogin(verb: verb, service: service, chain: chain) { return nil }
        if let runner = chain.first(where: isScriptRunner) {
            return KeychainFinding(verb: verb, service: service, severity: .alert,
                                   runner: runner.isClaudeCode ? "Claude Code" : runner.name)
        }
        return KeychainFinding(verb: verb, service: service, severity: .info, runner: nil)
    }

    /// Claude Code reads its own sign-in from the keychain at start and on refresh. Only when the
    /// signature-checked Claude Code itself is the direct parent: a script it runs (node, sh) that
    /// reads the same item still alerts.
    static let claudeCodeLoginItems: Set = ["Claude Code-credentials", "Claude Code"]

    static func isClaudeCodeOwnLogin(verb: String, service: String?, chain: [WatchProc]) -> Bool {
        guard readVerbs.contains(verb), let service, claudeCodeLoginItems.contains(service) else { return false }
        return chain.first?.isClaudeCode == true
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

    /// Folders that downloaded tools run from.
    static func isTemporaryPlace(_ path: String, home: String) -> Bool {
        ["/tmp/", "/private/tmp/", "/private/var/folders/", "/var/folders/", home + "/.cache/"].contains { path.hasPrefix($0) }
    }

    static let tokenSearch = try! NSRegularExpression(pattern: #"ghp_|github_pat_|AKIA|npm_|xox"#)

    /// `grep -r 'ghp_|AKIA' ~` and friends. Alert when node or python started it, info otherwise.
    static func classifyTokenSearch(_ p: WatchProc, chain: [WatchProc]) -> WatchSeverity? {
        let tool = p.name
        guard ["find", "grep", "egrep", "rg", "ag", "ggrep"].contains(tool) else { return nil }
        let args = Array(p.arguments.dropFirst())
        let joined = args.joined(separator: " ")
        guard tokenSearch.firstMatch(in: joined, range: NSRange(joined.startIndex..., in: joined)) != nil else { return nil }
        if tool.hasSuffix("grep") {
            let recursive = args.contains { $0 == "--recursive" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && ($0.contains("r") || $0.contains("R"))) }
            guard recursive else { return nil }
        }
        if chain.contains(where: \.isKeyling) { return nil }
        let fromCode = chain.contains { $0.name == "node" || isPython($0.name) || $0.name == "bun" }
        return fromCode ? .alert : .info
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
}
