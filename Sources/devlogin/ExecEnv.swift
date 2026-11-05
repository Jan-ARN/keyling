import Foundation

/// The environment `keyling exec` hands to a program. Starts from the caller's environment and
/// strips what would redirect the program, load code into it, or bypass the proxy.
enum ExecEnv {
    private static let dropped: Set = ["GH_HOST", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN", "GH_DEBUG", "GIT_EXEC_PATH",
                                       "XDG_CONFIG_HOME", "GH_TOKEN", "GITHUB_TOKEN", "GH_CONFIG_DIR", "GH_PATH"]
    private static let droppedPrefixes = ["DYLD_", "GIT_CONFIG_", "SSL_CERT_", "DEVLOGIN_DEBUG_"]

    static func isDropped(_ key: String) -> Bool {
        let upper = key.uppercased()
        return dropped.contains(upper) || droppedPrefixes.contains { upper.hasPrefix($0) } || upper.hasSuffix("_PROXY")
    }

    /// Stands in for the capability when no session is needed, so gh never falls back to a
    /// token of its own (an old keyring entry) for calls that need none.
    static let noSessionToken = "dlcap_none"

    /// For gh in proxy mode. `capability` is nil for calls that need no session (--version, help).
    static func gh(_ base: [String: String], capability: String?, stdinIsTTY: Bool) -> [String: String] {
        var env = base.filter { !isDropped($0.key) }
        env["GH_TOKEN"] = capability ?? noSessionToken
        env["GITHUB_TOKEN"] = capability ?? noSessionToken
        env["GH_CONFIG_DIR"] = GhSetup.configDir
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        env["GH_NO_EXTENSION_UPDATE_NOTIFIER"] = "1"
        if !stdinIsTTY { env["GH_PROMPT_DISABLED"] = "1" }
        return env
    }

    /// What one proxy session puts in the program's environment.
    struct Grant {
        var profile: ProxyProfile
        var policy: SecretPolicy
        var capability: String
        /// The loopback port of a TCP profile.
        var port: Int?
    }

    /// Node reads these to load code or change TLS trust (NODE_OPTIONS=--require, NODE_EXTRA_CA_CERTS,
    /// NODE_PATH). NODE_ENV only names a build mode, and webpack configs read it.
    static func isNodeVariable(_ key: String) -> Bool {
        let upper = key.uppercased()
        return upper.hasPrefix("NODE_") && upper != "NODE_ENV"
    }

    /// For programs with proxy sessions other than gh's: the caller's environment without what
    /// redirects or loads code, plus each session's capability (and port).
    static func proxied(_ base: [String: String], grants: [Grant]) -> [String: String] {
        var env = base.filter { !isDropped($0.key) && !isNodeVariable($0.key) }
        for grant in grants {
            if grant.profile.name == "myapi" {
                env = env.filter { !$0.key.uppercased().hasPrefix("MYAPI_") }
            }
        }
        for grant in grants {
            switch grant.profile.name {
            case "myapi":
                env["MYAPI_API_KEY"] = grant.capability
                if let port = grant.port { env["MYAPI_BASE_URL"] = "http://127.0.0.1:\(port)" }
            case "web-app":
                // The browser sends a placeholder; the dev server's /api proxy goes to Keyling,
                // which adds the stored token. Empty API domain: the app uses a same-origin /api.
                if let port = grant.port { env["API_PROXY_TARGET"] = "http://127.0.0.1:\(port)" }
                env["APP_API_DOMAIN"] = ""
                env["REACT_APP_API_TOKEN"] = "Bearer keyling"
                if let origin = grant.policy.originPort { env["PORT"] = String(origin) }
            default:
                env[grant.policy.envVar] = grant.capability
            }
        }
        return env
    }

    /// For env-mode secrets: the caller's environment without DYLD_*, plus the secret.
    static func plain(_ base: [String: String], envVar: String, value: String) -> [String: String] {
        var env = base.filter { !$0.key.uppercased().hasPrefix("DYLD_") }
        env[envVar] = value
        return env
    }
}

/// gh's own config folder under Keyling: ssh for git, the proxy socket for HTTP, no aliases.
enum GhSetup {
    static var configDir: String { Support.path("gh") }

    static func configYAML(socket: String) -> String {
        """
        # Written by `keyling secret setup-gh`. gh sends every API request to Keyling's proxy.
        version: "1"
        git_protocol: ssh
        prompt: enabled
        http_unix_socket: \(socket)
        aliases: {}

        """
    }

    static func hostsYAML(user: String) -> String {
        """
        github.com:
            user: \(user)
            git_protocol: ssh

        """
    }

    /// Writes both files into a 0700 folder. No token ever goes in here.
    static func write(user: String?, into folder: String = configDir) throws {
        if folder == configDir { try Support.ensureFolder() }
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir.path, 0o700)
        let socket = Support.path(ProxyProfile.github.socketName ?? "gh.sock")
        try write(configYAML(socket: socket), to: dir.appendingPathComponent("config.yml"))
        if let user {
            guard user.range(of: "^[A-Za-z0-9-]{1,39}$", options: .regularExpression) != nil else { throw CLIError("not a GitHub user name: \(user)") }
            try write(hostsYAML(user: user), to: dir.appendingPathComponent("hosts.yml"))
        }
    }

    private static func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }
}
