import Foundation

/// Test hooks for the proxy harness (Tests/integration). Compiled into DEBUG builds only: in a
/// release binary an upstream override would be a switch that sends the token anywhere.
enum DebugSeams {
    // The harness and scripts set these DEVLOGIN_* names.
    #if DEBUG
    private static let env = ProcessInfo.processInfo.environment
    /// Turns on the harness: records live as files, sealing uses a software key, nothing prompts.
    static let fakeToken: String? = env["DEVLOGIN_DEBUG_FAKE_TOKEN"]
    static let supportDir: String? = env["DEVLOGIN_DEBUG_SUPPORT_DIR"]
    /// What a would-be Touch ID prompt answers in the harness: approve (default) or deny.
    static let promptApproves = env["DEVLOGIN_DEBUG_PROMPT"] != "deny"
    /// Skips the CLI's static cdhash check, so the agent's own check can be tested.
    static let skipStaticPin = env["DEVLOGIN_DEBUG_SKIP_STATIC_PIN"] == "1"
    /// Stands in for /opt/homebrew/Cellar, so the harness can fake a gh upgrade.
    static let cellar: String? = env["DEVLOGIN_DEBUG_CELLAR"]
    static var harness: Bool { fakeToken != nil }
    /// The harness's stand-in for a Touch ID prompt: one line in prompts.log, so it can count them.
    static func notePrompt(_ reason: String) {
        AppendLog.write(PromptText.clean(reason) + "\n", to: Support.path("prompts.log"))
    }

    /// Plain HTTP upstream that every proxied host is sent to (DEVLOGIN_DEBUG_UPSTREAM, e.g.
    /// http://127.0.0.1:8123). Inside the harness a missing or unreadable
    /// override is an error, never a quiet fallback to the real GitHub.
    static func upstreamTarget(_ raw: String? = env["DEVLOGIN_DEBUG_UPSTREAM"], harness: Bool = harness) throws -> (host: String, port: UInt16)? {
        guard let raw else {
            if harness { throw CLIError("DEVLOGIN_DEBUG_UPSTREAM is required in the harness") }
            return nil
        }
        guard let url = URL(string: raw), url.scheme == "http", let host = url.host, !host.isEmpty,
              let port = url.port, let p = UInt16(exactly: port), p > 0
        else { throw CLIError("DEVLOGIN_DEBUG_UPSTREAM must look like http://127.0.0.1:<port>") }
        return (host, p)
    }
    static var forwardedEnvironment: [String] {
        env.filter { $0.key.hasPrefix("DEVLOGIN_DEBUG_") }.map { "\($0.key)=\($0.value)" }
    }

    /// A half-configured harness must never reach the real keychain or Touch ID.
    static func refuseHalfConfigured() {
        let any = env.keys.contains { $0.hasPrefix("DEVLOGIN_DEBUG_") }
        guard any, fakeToken == nil || supportDir == nil else { return }
        FileHandle.standardError.write(Data("keyling: DEVLOGIN_DEBUG_* needs both FAKE_TOKEN and SUPPORT_DIR\n".utf8))
        exit(2)
    }
    #else
    static let fakeToken: String? = nil
    static let supportDir: String? = nil
    static let promptApproves = false
    static let skipStaticPin = false
    static let harness = false
    static let forwardedEnvironment: [String] = []
    static func refuseHalfConfigured() {}
    static func notePrompt(_ reason: String) {}
    #endif
}

/// Where Keyling keeps its sockets, logs and gh config. DEBUG builds use their own folder, so
/// developing Keyling never closes or reuses the installed app's unlock window.
enum Support {
    /// Named DevLogin because the user's lazy-unlock flag, cooldown, logs, gh config and the
    /// sockets (agent.sock, gh.sock) already live there.
    static let folder: URL = {
        if let dir = DebugSeams.supportDir { return URL(fileURLWithPath: dir, isDirectory: true) }
        let home = Home.url
        #if DEBUG
        return home.appendingPathComponent("Library/Application Support/DevLogin-Debug", isDirectory: true)
        #else
        return home.appendingPathComponent("Library/Application Support/DevLogin", isDirectory: true)
        #endif
    }()

    static func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

    static func ensureFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        chmod(folder.path, 0o700)
    }
}
