import Darwin
import Foundation

/// The background agent that holds unlock windows and serves the gh proxy. This is its client
/// side, used by the CLI and the app. Both ends of agent.sock check that the other is this exact
/// Keyling build (PeerCheck), so no other program can read the cache or pose as the agent.
enum Agent {
    static let command = "__agent"
    static var socketPath: String { Support.path("agent.sock") }

    struct Request: Codable {
        var op: String
        var id: String?
        var value: String?
        var note: String?
        var digest: String?
        var capability: String?
        var noPrompt: Bool?
        var approved: Bool?
        /// For `web-fill`: email, password or probe, and the Firefox pid the caller asked for.
        var field: String?
        var pid: Int32?
        /// For `ios-fill`: the simulator UDID, or booted.
        var device: String?
    }

    struct Response: Codable {
        var ok: Bool
        var value: String?
        var error: String?
        var ids: [String]?
        /// For `list`: when each window closes (seconds since 1970).
        var until: [String: Double]?
        var windowOpen: Bool?
        /// For `prompt-begin`: go, wait or refuse.
        var admission: String?
        var waitSeconds: Double?
        /// For `session-open` of a TCP profile: the loopback port its listener has.
        var port: Int?
        /// With `error`: who has to act, so the CLI's exit code does not depend on the wording.
        var kind: ExitKind?
    }

    // MARK: Client

    /// The cached value of an env-mode secret, or nil when the window is closed or no agent runs.
    static func cached(_ id: String, digest: String, background: Bool = false) -> String? {
        (try? send(Request(op: "get", id: id, digest: digest, noPrompt: background ? true : nil), startIfNeeded: false))?.value
    }

    /// Opens the window after the CLI's own Touch ID, starting the agent when needed.
    static func remember(_ id: String, digest: String, value: String, note: String) throws {
        let response = try send(Request(op: "put", id: id, value: value, note: note, digest: digest), startIfNeeded: true)
        if !response.ok { throw CLIError(response.error ?? "agent refused", kind: response.kind) }
    }

    @discardableResult
    static func lock() -> [String] {
        (try? send(Request(op: "lock"), startIfNeeded: false))?.ids ?? []
    }

    /// Closes only `id`'s window.
    @discardableResult
    static func lock(id: String) -> [String] {
        (try? send(Request(op: "lock", id: id), startIfNeeded: false))?.ids ?? []
    }

    /// Unlocked ids with the time each window closes when unused.
    static func unlockedWindows() -> [String: Date?] {
        guard let response = try? send(Request(op: "list"), startIfNeeded: false) else { return [:] }
        var windows: [String: Date?] = [:]
        for id in response.ids ?? [] {
            windows.updateValue(response.until?[id].map(Date.init(timeIntervalSince1970:)), forKey: id)
        }
        return windows
    }

    /// Registers this process for a proxy session. Returns whether the window is open now, and the
    /// loopback port of a TCP profile's listener.
    static func openSession(id: String, digest: String, capability: String, noPrompt: Bool) throws -> (open: Bool, port: Int?) {
        let response = try send(Request(op: "session-open", id: id, digest: digest, capability: capability, noPrompt: noPrompt),
                                startIfNeeded: true)
        guard response.ok else { throw CLIError(response.error ?? "the agent refused the session", kind: response.kind) }
        return (response.windowOpen ?? false, response.port)
    }

    static func isOpen(_ id: String, digest: String) -> Bool {
        (try? send(Request(op: "status", id: id, digest: digest), startIfNeeded: false))?.windowOpen ?? false
    }

    /// Asks the broker whether this CLI may raise Touch ID now.
    static func promptBegin(_ id: String) throws -> PromptBroker.Admission {
        let r = try send(Request(op: "prompt-begin", id: id), startIfNeeded: true)
        switch r.admission {
        case "go": return .go
        case "wait": return .wait(until: Date().addingTimeInterval(r.waitSeconds ?? 0.25))
        case "refuse": return .refuse(r.error ?? "the agent refused to prompt", kind: r.kind ?? .needsUser)
        // A failed request, not the broker's cooldown: only the user can look into it.
        default: return .refuse(r.error ?? "the agent refused to prompt", kind: .needsUser)
        }
    }

    static func promptEnd(_ id: String, approved: Bool) {
        _ = try? send(Request(op: "prompt-end", id: id, approved: approved), startIfNeeded: false)
    }

    /// `keyling notify`: the agent cleans, limits and delivers it; the answer says where it went.
    static func notify(_ message: String) throws -> String {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CLIError("usage: keyling notify \"<message>\"", kind: .usage) }
        guard message.count <= AlertText.maxMessage else { throw CLIError("usage: keyling notify \"<message>\" (at most \(AlertText.maxMessage) characters)", kind: .usage) }
        let r = try send(Request(op: "notify", note: message), startIfNeeded: true, timeout: 60)
        guard r.ok else { throw CLIError(r.error ?? "the agent did not take the message", kind: r.kind) }
        return r.value ?? "ok"
    }

    /// The delete guard's popup is up (or over). Keyling tells the user on Discord when it waits too long.
    static func stuckBegin(_ key: String, kind: StuckKind) {
        _ = try? send(Request(op: "stuck-begin", id: key, note: kind.rawValue), startIfNeeded: true, timeout: 5)
    }

    static func stuckEnd(_ key: String, answered: Bool) {
        _ = try? send(Request(op: "stuck-end", id: key, approved: answered), startIfNeeded: false, timeout: 5)
    }

    /// `keyling fill … --target web` from inside the sandbox: the agent starts the typing helper and
    /// returns its answer. Waits as long as the helper may wait for a keychain dialog.
    static func webFill(id: String, field: String, pid: Int32?) throws -> String {
        let timeout = Int(WebFill.helperWait + WebFill.keychainWait) + 30
        let r = try send(Request(op: "web-fill", id: id, field: field, pid: pid), startIfNeeded: true, timeout: timeout)
        guard r.ok, let value = r.value else { throw CLIError(r.error ?? "the Keyling agent did not answer", kind: r.kind) }
        return value
    }

    /// `keyling fill … --target ios` from inside the sandbox, the same way.
    static func iosFill(id: String, field: String, device: String) throws -> String {
        let timeout = Int(WebFill.helperWait + WebFill.keychainWait) + 30
        let r = try send(Request(op: "ios-fill", id: id, field: field, device: device), startIfNeeded: true, timeout: timeout)
        guard r.ok, let value = r.value else { throw CLIError(r.error ?? "the Keyling agent did not answer", kind: r.kind) }
        return value
    }

    static func shutdown() {
        _ = try? send(Request(op: "shutdown"), startIfNeeded: false)
    }

    static func checkTouchID() throws {
        let r = try send(Request(op: "check-touch-id"), startIfNeeded: true, timeout: 120)
        if !r.ok { throw CLIError(r.error ?? "no prompt", kind: r.kind) }
    }

    #if DEBUG
    static func debugPrompt() throws {
        let r = try send(Request(op: "debug-prompt"), startIfNeeded: true, timeout: 90)
        if !r.ok { throw CLIError(r.error ?? "no prompt", kind: r.kind) }
    }
    #endif

    private static func send(_ request: Request, startIfNeeded: Bool, timeout: Int = 75) throws -> Response {
        var fd = UnixSocket.connect(socketPath)
        if fd < 0, startIfNeeded {
            try launch()
            for _ in 0..<60 where fd < 0 {
                usleep(50_000)
                fd = UnixSocket.connect(socketPath)
            }
        }
        guard fd >= 0 else { throw CLIError("the Keyling agent is not running") }
        defer { close(fd) }
        guard PeerCheck.isKeyling(socket: fd) else { throw CLIError("the agent socket is not Keyling; refusing to use it", kind: .refused) }
        try UnixSocket.writeLine(fd, JSONEncoder().encode(request))
        guard let line = UnixSocket.readLine(fd, timeout: timeout) else { throw CLIError("no answer from the Keyling agent") }
        return try JSONDecoder().decode(Response.self, from: line)
    }

    /// Starts the agent as a plain background process in its own session. Not through `open`:
    /// LaunchServices would then count it as the running app, and clicking Keyling in the Dock
    /// or Launchpad would bring the windowless agent forward instead of opening the app.
    private static func launch() throws {
        let executable = ChildProcess.ownExecutable
        #if !DEBUG
        guard executable.contains(".app/Contents/MacOS/") else { throw CLIError("the unlock window needs the installed Keyling.app", kind: .needsUser) }
        #endif
        let env = ["PATH=/usr/bin:/bin", "HOME=\(Home.path)"] + DebugSeams.forwardedEnvironment
        let status = ChildProcess.spawnDetached([executable, command], env: env)
        guard status == 0 else { throw CLIError("could not start the Keyling agent: \(String(cString: strerror(status)))") }
    }
}

extension Agent.Response {
    /// The answer for a request that threw. Both ends are the same build, so the kind decided
    /// here, where the error's type is known, is the one the CLI exits with.
    init(failure error: Error) {
        self.init(ok: false, error: "\(error)", kind: ExitKind.of(error))
    }
}
