import Darwin
import Foundation

/// The background agent that holds grants and serves the gh proxy. This is its client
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
        /// For `lock`: one grant of `id` (GrantInfo.grantee).
        var grantee: String?
        /// For `lock`: forget one repo approval of `id` instead (RepoApproval.repo).
        var repo: String?
        /// For `queue-approve` and `queue-reject`: the entries the user saw.
        var ids: [Int]?
        /// For `browser`: Chrome without a window.
        var headless: Bool?
    }

    struct Response: Codable {
        var ok: Bool
        var value: String?
        var error: String?
        var ids: [String]?
        /// For `list`: every open grant.
        var grants: [GrantInfo]?
        var repos: [RepoApproval]?
        var windowOpen: Bool?
        /// For `prompt-begin`: go, wait or refuse.
        var admission: String?
        var waitSeconds: Double?
        /// For `session-open` of a TCP profile: the loopback port its listener has.
        var port: Int?
        /// With `error`: who has to act, so the CLI's exit code does not depend on the wording.
        var kind: ExitKind?
        /// For `queue-approve` and `queue-reject`: the entries with their outcomes.
        var queue: [QueueEntry]?
    }

    // MARK: Client

    /// The cached value of an env-mode secret, or nil when the caller has no grant or no agent runs.
    static func cached(_ id: String, digest: String) -> String? {
        (try? send(Request(op: "get", id: id, digest: digest), startIfNeeded: false))?.value
    }

    /// Opens this caller's grant after the CLI's own Touch ID, starting the agent when needed.
    static func remember(_ id: String, digest: String, value: String, note: String) throws {
        let response = try send(Request(op: "put", id: id, value: value, note: note, digest: digest), startIfNeeded: true)
        if !response.ok { throw CLIError(response.error ?? "agent refused", kind: response.kind) }
    }

    @discardableResult
    static func lock() -> [String] {
        (try? send(Request(op: "lock"), startIfNeeded: false))?.ids ?? []
    }

    /// Closes `id`'s grants, or with `grantee` only that one.
    @discardableResult
    static func lock(id: String, grantee: String? = nil) -> [String] {
        (try? send(Request(op: "lock", id: id, grantee: grantee), startIfNeeded: false))?.ids ?? []
    }

    /// Stops other Claude Code sessions writing to `repo` without asking.
    static func forget(id: String, repo: String) {
        _ = try? send(Request(op: "lock", id: id, repo: repo), startIfNeeded: false)
    }

    /// Runs the queued entries `ids` after one Touch ID; they come back with their outcomes.
    static func approveQueued(_ ids: [Int]) throws -> [QueueEntry] {
        let response = try send(Request(op: "queue-approve", ids: ids), startIfNeeded: true, timeout: 240)
        guard response.ok else { throw CLIError(response.error ?? "the agent did not run the queue", kind: response.kind) }
        return response.queue ?? []
    }

    static func rejectQueued(_ ids: [Int]) throws {
        let response = try send(Request(op: "queue-reject", ids: ids), startIfNeeded: true)
        guard response.ok else { throw CLIError(response.error ?? "the agent did not change the queue", kind: response.kind) }
    }

    /// Every open grant and repo approval; none when no agent runs.
    static func approvals() -> (grants: [GrantInfo], repos: [RepoApproval]) {
        let response = try? send(Request(op: "list"), startIfNeeded: false)
        return (response?.grants ?? [], response?.repos ?? [])
    }

    /// Registers this process for a proxy session. Returns whether its grant is open now, and the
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

    /// Shown by the app: the delete-guard hook has no bundle to post a banner from. False when the app didn't take it.
    static func deleteNotice(_ body: String) -> Bool {
        (try? send(Request(op: "delete-notice", note: body), startIfNeeded: false, timeout: 3))?.ok ?? false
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

    static var isRunning: Bool {
        let fd = UnixSocket.connect(socketPath)
        if fd >= 0 { close(fd) }
        return fd >= 0
    }

    /// The app starts the agent itself while it runs: one that an agent's gh call started is
    /// sandboxed like that call, and can't start Chrome.
    static func keepRunning() {
        if !isRunning { try? launch() }
    }

    static let openTheApp = "Keyling's agent is not running. Ask the user to open the Keyling app; do not retry until they did"

    /// `keyling browser chrome` from inside the sandbox. Never starts the agent: one started from
    /// the sandbox is sandboxed too, and Chrome would abort in it.
    static func browser(headless: Bool) throws -> String {
        guard isRunning else { throw CLIError(openTheApp, kind: .needsUser) }
        let r = try send(Request(op: "browser", headless: headless), startIfNeeded: false, timeout: Int(AgentBrowser.startWait) + 30)
        guard r.ok, let value = r.value else { throw CLIError(r.error ?? "the Keyling agent did not answer", kind: r.kind) }
        return value
    }

    static func browserStop() throws -> String {
        guard isRunning else { throw CLIError(openTheApp, kind: .needsUser) }
        let r = try send(Request(op: "browser-stop"), startIfNeeded: false)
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
        guard executable.contains(".app/Contents/MacOS/") else { throw CLIError("the Keyling agent needs the installed Keyling.app", kind: .needsUser) }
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
