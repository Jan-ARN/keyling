import Foundation

/// Secret files the agent's Bash calls may not read, and the files the user lets them read anyway.
/// The user adds an exception only in the app, behind Touch ID; the file lives in Keyling's support
/// folder, which the sandbox keeps the agent from writing.
enum SecretReads {
    struct Guarded {
        let title: String
        let place: String
        /// Regexes for the path below the home folder. No `\d`-style escapes and no letters inside
        /// `[...]`: `caseless` turns every other letter into `[xX]`.
        let patterns: [String]
        /// Hooks may still read it: claude-mem's hooks and worker run on its files.
        var hooksRead = false
    }

    static func guarded(codeFolders: [String] = CodeFolders.defaultFolders) -> [Guarded] {
        fixedGuarded + [Guarded(title: ".env files", place: codeFolders.map { "~/" + $0 }.joined(separator: ", ")
                                    + ", but not .env.example, .sample, .template",
                                patterns: codeFolders.map { escaped($0) + #"/(.*/)?\.env(\.[^/]*)?"# })]
    }

    /// One pattern per folder: sandbox-exec's regex dialect has no `(?:…)` groups.
    static func escaped(_ folder: String) -> String { NSRegularExpression.escapedPattern(for: folder) }

    static let fixedGuarded: [Guarded] = [
        Guarded(title: "SSH private keys", place: "~/.ssh, but not config, known_hosts, .pub",
                patterns: [#"\.ssh/[^/]+"#, #"\.ssh/.+/(id_[^/]*|[^/]*\.(pem|key|p12|pfx|ppk))"#]),
        Guarded(title: "AWS credentials", place: "~/.aws", patterns: [#"\.aws(/.*)?"#]),
        Guarded(title: "GitHub CLI login", place: "~/.config/gh", patterns: [#"\.config/gh(/.*)?"#]),
        Guarded(title: "netrc and git credentials", place: "~/.netrc, ~/.git-credentials",
                patterns: [#"\.netrc"#, #"\.git-credentials"#, #"\.config/git/credentials"#]),
        Guarded(title: "Docker login", place: "~/.docker/config.json", patterns: [#"\.docker/config\.json"#]),
        Guarded(title: "Kubernetes login", place: "~/.kube/config", patterns: [#"\.kube/config"#]),
        Guarded(title: "GnuPG private keys", place: "~/.gnupg", patterns: [#"\.gnupg/(private-keys-v1\.d(/.*)?|secring\.gpg)"#]),
        Guarded(title: "1Password CLI", place: "~/.config/op/config", patterns: [#"\.config/op/config"#]),
        Guarded(title: "atuin sync key", place: "~/.local/share/atuin/key", patterns: [#"\.local/share/atuin/key"#]),
        Guarded(title: "claude-mem memory", place: "~/.claude-mem", patterns: [#"\.claude-mem(/.*)?"#], hooksRead: true),
    ]

    /// Inside the guarded places, what git, ssh and SSH-agent commit signing need.
    static func readableAnyway(codeFolders: [String] = CodeFolders.defaultFolders) -> [String] {
        [#"\.ssh/(.+/)?[^/]*\.pub"#, #"\.ssh/(config|known_hosts|allowed_signers|authorized_keys)[^/]*"#,
         #"\.ssh/agent"#] + codeFolders.map { escaped($0) + #"/(.*/)?\.env\.(example|sample|template)"# }
    }

    /// Hard links and clones would give the same file a path outside the rules.
    static let operations = "file-read-data file-link file-clone"

    static func caseless(_ pattern: String) -> String {
        var out = "", inClass = false, escaped = false
        for c in pattern {
            if escaped { out.append(c); escaped = false; continue }
            if c == "\\" { out.append(c); escaped = true; continue }
            if c == "[" { inClass = true } else if c == "]" { inClass = false }
            if !inClass, c.isLetter, c.lowercased() != c.uppercased() {
                out += "[" + c.lowercased() + c.uppercased() + "]"
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// APFS ignores case, so `~/.SSH/id_x` must match too.
    static func regex(home: String, _ pattern: String) -> String {
        "^" + caseless(NSRegularExpression.escapedPattern(for: home)) + "/" + caseless(pattern) + "$"
    }

    static func deniedRegexes(home: String, codeFolders: [String] = CodeFolders.defaultFolders, hook: Bool = false) -> [String] {
        guarded(codeFolders: codeFolders).filter { !(hook && $0.hooksRead) }.flatMap(\.patterns).map { regex(home: home, $0) }
    }
    static func readableRegexes(home: String, codeFolders: [String] = CodeFolders.defaultFolders) -> [String] {
        readableAnyway(codeFolders: codeFolders).map { regex(home: home, $0) }
    }

    /// Last match wins in a sandbox profile, so the exceptions come after the denial.
    static func profileLines(home: String, exceptions: [String], codeFolders: [String] = CodeFolders.defaultFolders,
                             hook: Bool = false) -> [String] {
        let quote = { (s: String) in "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        var lines = ["(deny \(operations) " + deniedRegexes(home: home, codeFolders: codeFolders, hook: hook).map { "(regex #\"\($0)\")" }.joined(separator: " ") + ")",
                     "(allow \(operations) " + readableRegexes(home: home, codeFolders: codeFolders).map { "(regex #\"\($0)\")" }.joined(separator: " ") + ")"]
        if !exceptions.isEmpty {
            lines.append("(allow \(operations) " + exceptions.map { "(subpath \(quote($0)))" }.joined(separator: " ") + ")")
        }
        return lines
    }

    /// The same decision as the profile, for tests and the app.
    static func isDenied(_ path: String, home: String, exceptions: [String] = [],
                         codeFolders: [String] = CodeFolders.defaultFolders) -> Bool {
        let matches = { (res: [String]) in res.contains { path.range(of: $0, options: .regularExpression) != nil } }
        guard matches(deniedRegexes(home: home, codeFolders: codeFolders)) else { return false }
        if matches(readableRegexes(home: home, codeFolders: codeFolders)) { return false }
        return !exceptions.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    // MARK: Exceptions

    struct Exception: Codable, Equatable, Identifiable {
        var path: String
        var added: Date
        /// Nil: until the user removes it.
        var expires: Date?
        var id: String { path }
    }

    enum Lifetime: String, CaseIterable, Identifiable {
        case forever, day, hour
        var id: String { rawValue }
        var label: String {
            switch self {
            case .forever: return "Until removed"
            case .day: return "1 day"
            case .hour: return "1 hour"
            }
        }
        var seconds: TimeInterval? {
            switch self {
            case .forever: return nil
            case .day: return 86_400
            case .hour: return 3_600
            }
        }
    }

    static let exceptionsName = "secret-read-exceptions.json"
    static var exceptionsURL: URL { Support.folder.appendingPathComponent(exceptionsName) }

    /// Unreadable or broken: no exceptions.
    static func load(from url: URL = exceptionsURL, now: Date = Date()) -> [Exception] {
        guard let data = FileManager.default.contents(atPath: url.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let all = try? decoder.decode([Exception].self, from: data) else { return [] }
        return all.filter { ($0.expires ?? .distantFuture) > now }
    }

    static func save(_ exceptions: [Exception], to url: URL = exceptionsURL) throws {
        if url == exceptionsURL { try Support.ensureFolder() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(exceptions).write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }

    /// The real path: the sandbox sees where a symlink leads (a worktree's `.env` is a link to the
    /// main checkout's).
    static func exceptionPath(_ path: String, home: String = Home.path, support: String = Support.folder.path) throws -> String {
        let real = DeleteGuard.canonical(path)
        guard FileManager.default.fileExists(atPath: real) else { throw CLIError("\(path) does not exist") }
        let home = DeleteGuard.canonical(home), support = DeleteGuard.canonical(support)
        let wide = real == "/" || home == real || home.hasPrefix(real + "/") || support == real || support.hasPrefix(real + "/")
        guard !wide else { throw CLIError("\(real) holds too much: pick the file or project folder") }
        return real
    }

    static func adding(_ path: String, lifetime: Lifetime, to list: [Exception], now: Date = Date()) -> [Exception] {
        list.filter { $0.path != path } + [Exception(path: path, added: now, expires: lifetime.seconds.map { now.addingTimeInterval($0) })]
    }
}
