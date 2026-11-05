import Foundation

/// What `devlogin exec gh -- …` refuses before gh starts, and which calls need no session at all.
/// With the proxy gh only holds a capability, so this is not the security boundary; it keeps
/// the capability out of transcripts and blocks gh's own credential plumbing.
enum GhArgs {
    enum Verdict: Equatable {
        /// Needs no network: run without a session, so it never prompts.
        case noSession
        case session
        case refuse(String)
    }

    private static let helpFlags: Set = ["-h", "--help", "--version"]
    private static let offline: Set = ["version", "help", "completion", "__complete", "__completeNoDesc"]
    private static let authRefused: Set = ["token", "git-credential", "login", "refresh", "setup-git"]
    private static let jqEnv = try! NSRegularExpression(pattern: #"\$ENV|\benv\b|\$__prog_args|\binput_filename\b"#)

    static func check(_ args: [String], allowedHosts: Set<String>) -> Verdict {
        let words = args.filter { !$0.hasPrefix("-") }
        let command = words.first
        // Cobra skips flags (and their values) when it looks for the subcommand, so any later
        // word may be the one it runs: `gh auth --hostname x token` runs `auth token`.
        let later = Set(words.dropFirst())
        if command == "auth" {
            if let hit = later.intersection(authRefused).sorted().first { return .refuse("gh auth \(hit) is handled by DevLogin, not gh") }
            if later.contains("status"), args.contains(where: isShowToken) { return .refuse("refusing to print the token") }
        }
        if command == "alias", !later.isDisjoint(with: ["set", "import"]) {
            return .refuse("aliases are off under DevLogin (they can run any command)")
        }
        if ["extension", "extensions", "ext"].contains(command ?? ""), !later.isDisjoint(with: ["install", "upgrade"]) {
            return .refuse("installing gh extensions is off under DevLogin")
        }
        for filter in jqFilters(args) where jqEnv.firstMatch(in: filter, range: NSRange(filter.startIndex..., in: filter)) != nil {
            return .refuse("--jq may not read the environment")
        }
        if command == "api" {
            if args.contains(where: { $0 == "--hostname" || $0.hasPrefix("--hostname=") }) {
                return .refuse("gh api --hostname is off under DevLogin")
            }
            for arg in args where arg.lowercased().hasPrefix("http://") || arg.lowercased().hasPrefix("https://") {
                guard let host = URL(string: arg)?.host?.lowercased(), allowedHosts.contains(host) else {
                    return .refuse("gh api may only call GitHub")
                }
            }
        }
        // After the refusals, so a stray -h can't skip them.
        if args.isEmpty || args.contains(where: helpFlags.contains) || command.map(offline.contains) == true {
            return .noSession
        }
        return .session
    }

    private static func isShowToken(_ arg: String) -> Bool {
        if arg == "--show-token" || arg.hasPrefix("--show-token=") { return true }
        return arg.hasPrefix("-") && !arg.hasPrefix("--") && arg.dropFirst().contains("t")
    }

    /// Values of --jq / -q in every spelling: separate, `=`-joined, or attached to -q.
    static func jqFilters(_ args: [String]) -> [String] {
        var out: [String] = []
        var it = args.makeIterator()
        while let arg = it.next() {
            if arg == "--jq" || arg == "-q" {
                if let v = it.next() { out.append(v) }
            } else if arg.hasPrefix("--jq=") {
                out.append(String(arg.dropFirst(5)))
            } else if arg.hasPrefix("-q"), arg.count > 2 {
                out.append(String(arg.dropFirst(arg.hasPrefix("-q=") ? 3 : 2)))
            } else if arg.hasPrefix("-"), !arg.hasPrefix("--"), arg.dropFirst().contains("q") {
                // Short flags bundled with q (e.g. -iq): pflag takes the rest or the next word.
                let rest = arg.split(separator: "q", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
                if !rest.isEmpty { out.append(rest) } else if let v = it.next() { out.append(v) }
            }
        }
        return out
    }
}
