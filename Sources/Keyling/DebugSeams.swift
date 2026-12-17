import Foundation

/// Keyling's own environment variables. The KEYLING_ name wins; the DEVLOGIN_ name from before
/// the rename is still read.
enum KeylingEnv {
    static let prefixes = ["KEYLING_", "DEVLOGIN_"]

    static func value(_ name: String, in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        prefixes.lazy.compactMap { env[$0 + name] }.first
    }

    static func isOwn(_ key: String, startingWith name: String) -> Bool {
        prefixes.contains { key.hasPrefix($0 + name) }
    }
}

/// Test hooks for the proxy harness (Tests/integration). Compiled into DEBUG builds only: in a
/// release binary an upstream override would be a switch that sends the token anywhere.
enum DebugSeams {
    #if DEBUG
    private static let env = ProcessInfo.processInfo.environment
    /// Turns on the harness: records live as files, sealing uses a software key, nothing prompts.
    static let fakeToken: String? = KeylingEnv.value("DEBUG_FAKE_TOKEN", in: env)
    static let supportDir: String? = KeylingEnv.value("DEBUG_SUPPORT_DIR", in: env)
    /// What a would-be Touch ID prompt answers in the harness: approve (default) or deny, which
    /// `<support>/debug-deny` also turns on for an agent already running.
    static var promptApproves: Bool {
        KeylingEnv.value("DEBUG_PROMPT", in: env) != "deny" && !(harness && FileManager.default.fileExists(atPath: Support.path("debug-deny")))
    }
    /// Skips the CLI's static cdhash check, so the agent's own check can be tested.
    static let skipStaticPin = KeylingEnv.value("DEBUG_SKIP_STATIC_PIN", in: env) == "1"
    /// Stands in for /opt/homebrew/Cellar, so the harness can fake a gh upgrade.
    static let cellar: String? = KeylingEnv.value("DEBUG_CELLAR", in: env)
    static var harness: Bool { fakeToken != nil }
    /// The harness's stand-in for nobody at the Mac: while `<support>/debug-away` exists the screen
    /// counts as locked and no prompt is answered.
    static var isAway: Bool { harness && FileManager.default.fileExists(atPath: Support.path("debug-away")) }
    /// The process the harness treats as Claude Code, so its callers are the same class wherever
    /// the test runs (under Claude Code, in a terminal, on a CI runner).
    static let claudeCodePid: pid_t? = harness ? KeylingEnv.value("DEBUG_CLAUDE_PID", in: env).flatMap { pid_t($0) } : nil
    /// The harness's stand-in for a Touch ID prompt: one line in prompts.log, so it can count them.
    static func notePrompt(_ reason: String) {
        AppendLog.write(PromptText.clean(reason) + "\n", to: Support.path("prompts.log"))
    }

    /// Plain HTTP upstream that every proxied host is sent to (KEYLING_DEBUG_UPSTREAM, e.g.
    /// http://127.0.0.1:8123). Inside the harness a missing or unreadable
    /// override is an error, never a quiet fallback to the real GitHub.
    static func upstreamTarget(_ raw: String? = KeylingEnv.value("DEBUG_UPSTREAM", in: env), harness: Bool = harness) throws -> (host: String, port: UInt16)? {
        guard let raw else {
            if harness { throw CLIError("KEYLING_DEBUG_UPSTREAM is required in the harness") }
            return nil
        }
        guard let url = URL(string: raw), url.scheme == "http", let host = url.host, !host.isEmpty,
              let port = url.port, let p = UInt16(exactly: port), p > 0
        else { throw CLIError("KEYLING_DEBUG_UPSTREAM must look like http://127.0.0.1:<port>") }
        return (host, p)
    }
    static var forwardedEnvironment: [String] {
        env.filter { KeylingEnv.isOwn($0.key, startingWith: "DEBUG_") }.map { "\($0.key)=\($0.value)" }
    }

    /// A half-configured harness must never reach the real keychain or Touch ID.
    static func refuseHalfConfigured() {
        let any = env.keys.contains { KeylingEnv.isOwn($0, startingWith: "DEBUG_") }
        guard any, fakeToken == nil || supportDir == nil else { return }
        FileHandle.standardError.write(Data("keyling: KEYLING_DEBUG_* needs both FAKE_TOKEN and SUPPORT_DIR\n".utf8))
        exit(2)
    }
    #else
    static let fakeToken: String? = nil
    static let supportDir: String? = nil
    static let promptApproves = false
    static let skipStaticPin = false
    static let harness = false
    static let isAway = false
    static let claudeCodePid: pid_t? = nil
    static let forwardedEnvironment: [String] = []
    static func refuseHalfConfigured() {}
    static func notePrompt(_ reason: String) {}
    #endif
}

/// Where Keyling keeps its sockets, logs and gh config. DEBUG builds use their own folder, so
/// developing Keyling never talks to the installed app's agent or reuses its grants.
enum Support {
    /// New name to old: the folder was DevLogin before the rename.
    static let renamed = ["Keyling": "DevLogin", "Keyling-Debug": "DevLogin-Debug"]

    static let folder: URL = {
        if let dir = DebugSeams.supportDir { return URL(fileURLWithPath: dir, isDirectory: true) }
        let base = Home.url.appendingPathComponent("Library/Application Support", isDirectory: true)
        #if DEBUG
        let name = "Keyling-Debug"
        #else
        let name = "Keyling"
        #endif
        return moveOldFolder(from: base.appendingPathComponent(renamed[name]!, isDirectory: true),
                             to: base.appendingPathComponent(name, isDirectory: true))
    }()

    /// Moves the old folder in one rename, so nothing is ever half copied. Runs before anything
    /// inside is read or created. Returns the folder to use: the old one only if it could not move.
    /// A link under the new name is not taken over: the sandbox's rules see where it leads.
    static func moveOldFolder(from old: URL, to new: URL) -> URL {
        let isReal = LogFolder.isRealFolder
        guard !isReal(new.path), isReal(old.path) else { return new }
        // RENAME_EXCL: a plain rename would replace an empty folder another process just made.
        if renamex_np(old.path, new.path, UInt32(RENAME_EXCL)) == 0 {
            GhSetup.followMove(from: old.path, to: new.path)
            return new
        }
        // The app, agent and a hook can start together after an update: one of them may have won.
        return isReal(new.path) || !isReal(old.path) ? new : old
    }

    /// The folder's name before or after the rename, next to it. The sandbox protects it too, so
    /// nothing can plant files there for a later Keyling to pick up.
    static func otherName(of folder: String) -> String? {
        let url = URL(fileURLWithPath: folder), name = url.lastPathComponent
        guard let other = renamed[name] ?? renamed.first(where: { $0.value == name })?.key else { return nil }
        return url.deletingLastPathComponent().appendingPathComponent(other).path
    }

    static func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

    static func ensureFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        chmod(folder.path, 0o700)
    }
}

/// Where secrets.log lives: ~/Library/Logs/Keyling, next to the update logs. Before the rename it
/// was ~/Library/Logs/DevLogin; the first use in a process moves what is still there.
enum LogFolder {
    static let url: URL = {
        if DebugSeams.harness {
            try? Support.ensureFolder()
            return Support.folder
        }
        let logs = Home.url.appendingPathComponent("Library/Logs", isDirectory: true)
        let folder = logs.appendingPathComponent("Keyling", isDirectory: true)
        makePrivateFolder(folder)
        moveOldLogs(from: logs.appendingPathComponent("DevLogin", isDirectory: true), to: folder)
        return folder
    }()

    static func path(_ name: String) -> String { url.appendingPathComponent(name).path }

    /// Moves each plain file the new folder doesn't have yet, keeping its mode. Links, folders and
    /// files already in the new folder stay where they are; the old folder goes once it is empty.
    static func moveOldLogs(from old: URL, to new: URL) {
        guard isRealFolder(old.path), makePrivateFolder(new) else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: old.path)) ?? [] {
            let from = old.appendingPathComponent(name).path
            var info = stat()
            guard lstat(from, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            _ = renamex_np(from, new.appendingPathComponent(name).path, UInt32(RENAME_EXCL))
        }
        rmdir(old.path)
    }

    /// Creates the folder if needed and makes it 0700. False if it is a link or not a folder.
    @discardableResult
    static func makePrivateFolder(_ folder: URL) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard isRealFolder(folder.path) else { return false }
        chmod(folder.path, 0o700)
        return true
    }

    static func isRealFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}
