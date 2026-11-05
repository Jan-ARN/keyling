import Foundation

/// Test hooks for the proxy harness (Tests/integration). Compiled into DEBUG builds only: in a
/// release binary an upstream override would be a switch that sends the token anywhere.
enum DebugSeams {
    #if DEBUG
    private static let env = ProcessInfo.processInfo.environment
    /// Plain HTTP upstream that every proxied host is sent to, e.g. http://127.0.0.1:8123.
    static let upstream: URL? = env["DEVLOGIN_DEBUG_UPSTREAM"].flatMap(URL.init(string:))
    /// Turns on the harness: records live as files, sealing uses a software key, nothing prompts.
    static let fakeToken: String? = env["DEVLOGIN_DEBUG_FAKE_TOKEN"]
    static let supportDir: String? = env["DEVLOGIN_DEBUG_SUPPORT_DIR"]
    /// What a would-be Touch ID prompt answers in the harness: approve (default) or deny.
    static let promptApproves = env["DEVLOGIN_DEBUG_PROMPT"] != "deny"
    /// Skips the CLI's static cdhash check, so the agent's own check can be tested.
    static let skipStaticPin = env["DEVLOGIN_DEBUG_SKIP_STATIC_PIN"] == "1"
    static var harness: Bool { fakeToken != nil }
    static var forwardedEnvironment: [String] {
        env.filter { $0.key.hasPrefix("DEVLOGIN_DEBUG_") }.map { "\($0.key)=\($0.value)" }
    }

    /// A half-configured harness must never reach the real keychain or Touch ID.
    static func refuseHalfConfigured() {
        let any = env.keys.contains { $0.hasPrefix("DEVLOGIN_DEBUG_") }
        guard any, fakeToken == nil || supportDir == nil else { return }
        FileHandle.standardError.write(Data("devlogin: DEVLOGIN_DEBUG_* needs both FAKE_TOKEN and SUPPORT_DIR\n".utf8))
        exit(2)
    }
    #else
    static let upstream: URL? = nil
    static let fakeToken: String? = nil
    static let supportDir: String? = nil
    static let promptApproves = false
    static let skipStaticPin = false
    static let harness = false
    static let forwardedEnvironment: [String] = []
    static func refuseHalfConfigured() {}
    #endif
}

/// Where DevLogin keeps its sockets, logs and gh config. DEBUG builds use their own folder, so
/// developing DevLogin never closes or reuses the installed app's unlock window.
enum Support {
    static let folder: URL = {
        if let dir = DebugSeams.supportDir { return URL(fileURLWithPath: dir, isDirectory: true) }
        let home = FileManager.default.homeDirectoryForCurrentUser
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
