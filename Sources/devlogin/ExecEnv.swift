import Foundation

/// The environment `devlogin exec` hands to a program. Starts from the caller's environment and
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

    /// For env-mode secrets: the caller's environment without DYLD_*, plus the secret.
    static func plain(_ base: [String: String], envVar: String, value: String) -> [String: String] {
        var env = base.filter { !$0.key.uppercased().hasPrefix("DYLD_") }
        env[envVar] = value
        return env
    }
}

/// gh's own config folder under DevLogin: ssh for git, the proxy socket for HTTP, no aliases.
enum GhSetup {
    static var configDir: String { Support.path("gh") }

    static func configYAML(socket: String) -> String {
        """
        # Written by `devlogin secret setup-gh`. gh sends every API request to DevLogin's proxy.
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
        let socket = Support.path(ProxyProfile.github.socketName)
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
