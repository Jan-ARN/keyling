import AppKit
import Foundation
import UserNotifications

/// The agent process: grants, proxy sessions, the prompt broker, and the proxy listener. It
/// stays alive while any session, grant, prompt or cooldown exists.
enum AgentServer {
    static let grants = GrantStore()
    static let sessions = SessionTable()
    static let broker = PromptBroker()
    static let alerts = AlertCenter()
    static let requestsRunning = InFlight()
    static let queue = GitHubQueue()
    private static let started = Date()

    static func main() -> Never {
        // No NSApplication here: touching it registers this process with LaunchServices as the
        // Keyling app, and Launchpad or the Dock would then try to activate the windowless agent.
        do { try Support.ensureFolder() } catch { exit(1) }
        let existing = UnixSocket.connect(Agent.socketPath)
        if existing >= 0 { close(existing); exit(0) }
        guard let server = try? UnixSocket.listen(Agent.socketPath) else { exit(1) }
        restoreCooldown()
        broker.onCooldownChange = { writeCooldown($0) }
        serve(server, label: "agent", handler: handle)
        for profile in ProxyProfile.all {
            do {
                try Proxy.start(profile: profile)
            } catch {
                AgentNotify.log("\(profile.name) proxy did not start: \(error)")
            }
        }

        let sweep = DispatchSource.makeTimerSource(queue: .global())
        sweep.schedule(deadline: .now() + 5, repeating: 5)
        sweep.setEventHandler {
            grants.sweep()
            sessions.drain()
            alerts.tick()
            // ppid 1: whoever started it is gone; the app keeps its own agent for as long as it runs.
            if Date().timeIntervalSince(started) > 30, getppid() == 1, AgentBrowser.running().isEmpty, grants.isIdle, sessions.isEmpty, !broker.isBusy, alerts.isIdle, requestsRunning.isEmpty,
               !queue.hasWaiting { stop() }
        }
        sweep.resume()

        grants.closeOnLockAndEnd(center: NSWorkspace.shared.notificationCenter)
        grants.closeOnLockAndEnd(center: DistributedNotificationCenter.default())
        SleepWatch.start { grants.closeAll() }
        AgentNotify.requestPermission()
        RunLoop.main.run()
        exit(0)
    }

    static func stop() -> Never {
        writeCooldown(broker.cooldownUntil)
        unlink(Agent.socketPath)
        for socket in ProxyProfile.all.compactMap(\.socketName) { unlink(Support.path(socket)) }
        exit(0)
    }

    /// Accepts on `server` and handles each connection on its own queue, so a slow request
    /// (a Touch ID prompt, an upstream call) never blocks the others.
    static func serve(_ server: Int32, label: String, handler: @escaping (Int32) -> Void) {
        let source = DispatchSource.makeReadSource(fileDescriptor: server, queue: DispatchQueue(label: "keyling.accept.\(label)"))
        source.setEventHandler {
            let client = accept(server, nil, nil)
            guard client >= 0 else { return }
            UnixSocket.noSigPipe(client)
            DispatchQueue.global().async {
                handler(client)
                close(client)
            }
        }
        source.resume()
        acceptSources.append(source)
    }

    private static var acceptSources: [DispatchSourceRead] = []

    // MARK: agent.sock

    private static func handle(_ fd: Int32) {
        guard PeerCheck.isKeyling(socket: fd), let peer = PeerIdentity.of(socket: fd),
              let line = UnixSocket.readLine(fd), let request = try? JSONDecoder().decode(Agent.Request.self, from: line)
        else { return }
        var response: Agent.Response
        do {
            response = try respond(to: request, peer: peer)
        } catch {
            response = Agent.Response(failure: error)
        }
        if let data = try? JSONEncoder().encode(response) { try? UnixSocket.writeLine(fd, data) }
        if request.op == "shutdown", response.ok { stop() }
    }

    /// Loads the record itself and checks it is the one the caller saw, so the cache can only
    /// ever serve the exact record the user unlocked.
    private static func record(_ request: Agent.Request) throws -> (String, SecretRecord, SecretPolicy) {
        guard let id = request.id, let digest = request.digest else { throw CLIError("missing id or digest") }
        let record = try Secrets.load(id)
        guard record.digest == digest else { throw CLIError("the stored \(id) record changed; try again", kind: .retryLater(seconds: nil)) }
        return (id, record, try record.decodedPolicy())
    }

    /// For `status` only, which the CLI polls 4 times a second while Touch ID is up: served from
    /// the record cache, so a poll reads attributes and never the bytes. It only reports whether
    /// a grant is open; every op that hands out a value or opens a grant uses record().
    private static func cachedDigest(_ request: Agent.Request) throws -> (String, String) {
        guard let id = request.id, let digest = request.digest else { throw CLIError("missing id or digest") }
        let record = try Secrets.cachedLoad(id)
        guard record.digest == digest else { throw CLIError("the stored \(id) record changed; try again", kind: .retryLater(seconds: nil)) }
        return (id, digest)
    }

    /// No app name: macOS shows it already, in the dialog's title.
    static func checkReason(by who: String?) -> String {
        PromptText.touchID("test Touch ID from the background helper", by: who, context: "unlocks nothing")
    }

    private static func respond(to request: Agent.Request, peer: PeerIdentity) throws -> Agent.Response {
        var response = Agent.Response(ok: true)
        switch request.op {
        case "get":
            let (id, record, policy) = try record(request)
            if !policy.isProxy {
                let caller = Callers.describe(pid: peer.pid)
                guard let grantee = Grantee.of(caller, pid: peer.pid) else { break }
                let key = GrantStore.Key(id: id, digest: record.digest, grantee: grantee)
                response.value = grants.use(key)
            }
        case "put":
            let (id, record, policy) = try record(request)
            guard let value = request.value else { throw CLIError("bad put") }
            let caller = Callers.describe(pid: peer.pid)
            guard let grantee = Grantee.of(caller, pid: peer.pid) else { throw CLIError("can't tell who is asking; try again") }
            // `--window 0` on a program that gets the value itself: ask every time.
            if policy.isProxy || policy.windowSeconds > 0 {
                openGrant(.init(id: id, digest: record.digest, grantee: grantee), value: value, caller: caller, policy: policy)
            }
            // No banner after a Touch ID the user just gave; one when nothing asked (tier C, no prompt pending).
            let prompted = policy.tierValue != .c && broker.isBusy
            broker.end(id, approved: true)
            let settings = WatchFiles.load(WatchSettings.self, from: WatchPaths.support.settings) ?? WatchSettings()
            if !prompted, settings.allows(.unlock) {
                AgentNotify.post("\(id) unlocked", body: "It opened without a Touch ID prompt. If that wasn't you, lock it from the menu bar.")
            }
        case "status":
            let (id, digest) = try cachedDigest(request)
            let caller = Callers.describe(pid: peer.pid)
            response.windowOpen = Grantee.of(caller, pid: peer.pid).map { grants.isOpen(.init(id: id, digest: digest, grantee: $0)) } ?? false
        case "session-open":
            (response.windowOpen, response.port) = try openSession(request, peer: peer)
        case "prompt-begin":
            guard let id = request.id else { throw CLIError("missing id") }
            switch broker.begin(id, asker: peer.pid) {
            case .go:
                response.admission = "go"
                alerts.begin("touch:\(id)", kind: .touchID, secretId: id, caller: Callers.describe(pid: peer.pid), pid: peer.pid)
            case .wait(let until):
                response.admission = "wait"
                response.waitSeconds = max(until.timeIntervalSinceNow, 0.05)
            case .refuse(let message, let kind):
                response.admission = "refuse"
                response.error = message
                response.kind = kind
            }
        case "prompt-end":
            if let id = request.id {
                broker.end(id, approved: request.approved ?? false)
                alerts.end("touch:\(id)", approved: request.approved ?? false)
            }
        case "notify":
            let caller = Callers.describe(pid: peer.pid)
            let (who, repo) = AlertCenter.origin(caller: caller, pid: peer.pid)
            switch try alerts.notify(request.note ?? "", who: who, repo: repo, caller: caller.group) {
            case .discord: response.value = "ok: sent to the user's Discord"
            case .local(let why): response.value = "ok: shown as a notification on the Mac (\(why))"
            }
        case "delete-notice":
            AgentNotify.post(DeleteGuard.deleteNoticeTitle, body: String((request.note ?? "").prefix(500)))
        case "stuck-begin":
            // Only the delete guard's popup arrives this way; gh and Touch ID are noted in here.
            guard let key = request.id, key.count <= 64, request.note == StuckKind.deleteApproval.rawValue else { throw CLIError("bad stuck event") }
            alerts.begin("hook:" + key, kind: .deleteApproval, caller: Callers.describe(pid: peer.pid), pid: peer.pid)
        case "stuck-end":
            if let key = request.id { alerts.end("hook:" + key, approved: request.approved ?? false) }
        case "list":
            let open = grants.list()
            response.ids = Set(open.map(\.id)).sorted()
            response.grants = open
            response.repos = grants.approvedRepos()
        case "lock":
            // With an id only its grants close, with a grantee too only that one; an agent that ignored
            // either would lock more, never less.
            switch (request.id, request.grantee, request.repo) {
            case (let id?, nil, let repo?): grants.forgetRepos(id: id, repo: repo)
            case (let id?, let grantee?, _): response.ids = grants.close(id: id, grantee: grantee)
            case (let id?, nil, nil):
                response.ids = grants.close(id: id)
                grants.forgetRepos(id: id)
            default:
                response.ids = grants.closeAll()
                grants.forgetRepos()
            }
        case "shutdown":
            // Stopping the agent would forget the backoff; during one, only the user's pkill stops it.
            if let until = broker.cooldownUntil, until > Date() { throw CLIError("not during a Touch ID cooldown", kind: .retryLater(seconds: nil)) }
        case "web-fill":
            // The caller is the peer the kernel names, so the Firefox is chosen from its process tree.
            let (id, field) = try webFillRequest(request)
            requestsRunning.enter()
            defer { requestsRunning.leave() }
            response.value = try WebFill.fill(id: id, field: field, requested: request.pid, caller: peer.pid, inAgent: true)
        case "browser":
            if Callers.isSandboxed(pid: getpid()) { throw CLIError(sandboxedBrowser, kind: .needsUser) }
            requestsRunning.enter()
            defer { requestsRunning.leave() }
            response.value = try AgentBrowser.launch(headless: request.headless ?? false)
        case "browser-stop":
            response.value = AgentBrowser.stopAll()
        case "queue-approve", "queue-reject":
            // The queue is the user's: an agent running `keyling queue` may neither approve nor reject
            // (rejecting needs no Touch ID, and could drop another session's work).
            let caller = Callers.describe(pid: peer.pid)
            guard caller.callerClass != .claudeCode else {
                throw CLIError("only the user approves or rejects queued GitHub actions", kind: .refused)
            }
            // It inherits the sandbox of the command that started it, which may not write the queue file.
            if Callers.isSandboxed(pid: getpid()) { throw CLIError(sandboxedQueue) }
            requestsRunning.enter()
            defer { requestsRunning.leave() }
            if request.op == "queue-reject" {
                // No Touch ID guards a reject, so only a caller that is surely the user may: the app (its
                // menu and window) or a terminal. Read after the arguments, the signature check fails
                // if the pid is no longer that process.
                guard mayRejectQueued(caller.callerClass, peerArguments: SystemProcessSource().arguments(peer.pid)),
                      PeerCheck.ownRequirement.map(peer.satisfies) == true
                else {
                    throw CLIError("only the user rejects queued GitHub actions: in the Keyling menu or window, or with "
                        + "`keyling queue reject` in a terminal", kind: .refused)
                }
                try queue.reject(Set(request.ids ?? []))
                response.queue = queue.entries
            } else {
                response.queue = try queue.approve(Set(request.ids ?? []), by: caller.who ?? caller.label)
            }
        case "check-touch-id":
            let who = Callers.describe(pid: peer.pid).who
            try broker.run("check:\(UUID().uuidString)") { try TouchID.confirm(checkReason(by: who)) }
        #if DEBUG
        case "debug-prompt":
            try TouchID.confirm(checkReason(by: Callers.describe(pid: peer.pid).who))
        #endif
        default:
            throw CLIError("unknown op")
        }
        return response
    }

    static let sandboxedBrowser = "Keyling's background agent was started from inside the sandbox, so Chrome can't start from it. "
        + "Do not retry. Ask the user to run `keyling __stop-agent` in their own terminal with the Keyling app open, then try again."

    static let sandboxedQueue = "Keyling's background agent was started from inside the sandbox, so it can't change the GitHub queue; "
        + "nothing ran. Run `keyling __stop-agent` in your own terminal, then try again: Keyling starts a new agent."

    /// `peerArguments`: the peer's argv. Keyling's binary is the app only without a command
    /// (main.swift), so an orphaned `keyling queue reject` re-parented to launchd isn't taken for it.
    static func mayRejectQueued(_ caller: CallerClass, peerArguments: [String]?) -> Bool {
        if caller == .human { return true }
        guard caller == .unknown, let argv = peerArguments, let zero = argv.first,
              URL(fileURLWithPath: zero).lastPathComponent != ShellSandbox.executableName else { return false }
        return argv.dropFirst().first.map(isAppLaunchArgument) ?? true
    }

    static func webFillRequest(_ request: Agent.Request) throws -> (id: String, field: String) {
        guard let id = request.id, !id.isEmpty, id.count <= 128, id == "-" || !id.hasPrefix("-"), !id.contains(where: \.isNewline),
              let field = request.field, WebFill.fields.contains(field)
        else { throw CLIError("bad web fill request") }
        return (id, field)
    }

    /// Opens a grant for `key.grantee` and ends what waited for it: that caller's stuck event and
    /// any absence noted for the secret (someone answered).
    static func openGrant(_ key: GrantStore.Key, value: String, caller: CallerInfo, policy: SecretPolicy, repos: Set<String> = []) {
        grants.open(key, value: value, label: key.grantee.label(caller), presenceIdle: key.grantee.presenceIdle(policy),
                    repos: repos)
        alerts.granted(key.id, stuckKey: lockedKey(key))
    }

    /// The stuck event of one grantee waiting for a locked secret.
    static func lockedKey(_ key: GrantStore.Key) -> String { "locked:\(key.id):\(key.grantee.key)" }

    private static func openSession(_ request: Agent.Request, peer: PeerIdentity) throws -> (Bool, Int?) {
        let (id, record, policy) = try record(request)
        guard policy.isProxy, let name = policy.profile, let profile = ProxyProfile.named(name), policy.cdhash != nil else {
            throw CLIError("\(id) is not a proxy secret")
        }
        guard let capability = request.capability, capability.hasPrefix("klcap_"), capability.count == 70 else {
            throw CLIError("bad capability")
        }
        let caller = Callers.describe(pid: peer.pid)
        guard let grantee = Grantee.of(caller, pid: peer.pid) else { throw CLIError("can't tell who is asking; try again") }
        // The listener comes first: once the session exists, its program may start any moment.
        let port = profile.isTCP ? Int(try TCPListeners.ensure(id: id, policy: policy, profile: profile)) : nil
        try sessions.open(.init(pid: peer.pid, id: id, digest: record.digest, capability: capability, noPrompt: request.noPrompt ?? false,
                                caller: caller, grantee: grantee, policy: policy, record: record))
        return (grants.isOpen(.init(id: id, digest: record.digest, grantee: grantee)) || policy.tierValue == .c, port)
    }

    // MARK: Cooldown across restarts

    private static var cooldownFile: String { Support.path("cooldown-until") }

    /// Written the moment the cooldown changes and when the agent stops, so a restart keeps it.
    static func writeCooldown(_ until: Date?) {
        if let until, until > Date() {
            try? String(until.timeIntervalSince1970).write(toFile: cooldownFile, atomically: true, encoding: .utf8)
            chmod(cooldownFile, 0o600)
        } else {
            unlink(cooldownFile)
        }
    }

    /// A restart during a cooldown keeps the cooldown and says so. (Deleting the file first
    /// still resets it: same-user code can do that, which is why this is a brake, not a wall.)
    private static func restoreCooldown() {
        guard let text = try? String(contentsOfFile: cooldownFile, encoding: .utf8), let t = Double(text) else { return }
        let until = Date(timeIntervalSince1970: t)
        guard until > Date() else {
            unlink(cooldownFile)
            return
        }
        broker.restore(cooldownUntil: min(until, Date().addingTimeInterval(PromptBroker.maxBackoff)))
        AgentNotify.post("Keyling restarted during a Touch ID cooldown",
                         body: "Something stopped the agent after repeated denials. The cooldown continues. If that wasn't you, check ~/Library/Logs/Keyling.")
    }
}

/// Requests still running, so the idle sweep does not stop the agent under them.
final class InFlight {
    private let lock = NSLock()
    private var count = 0

    func enter() { lock.withLock { count += 1 } }
    func leave() { lock.withLock { count -= 1 } }
    var isEmpty: Bool { lock.withLock { count == 0 } }
}

/// Notifications from the agent. A non-bundled DEBUG binary can't use UserNotifications, so
/// there (and in the harness) they go to notifications.log instead.
enum AgentNotify {
    private static var useLog: Bool { DebugSeams.harness || Bundle.main.bundleIdentifier == nil }

    static func requestPermission() {
        guard !useLog else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    static func post(_ title: String, body: String) {
        let title = PromptText.clean(title, cap: 80)
        let body = PromptText.clean(body)
        guard !useLog else { return log("\(title): \(body)") }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    static func log(_ line: String) {
        AppendLog.write("\(ISO8601DateFormatter().string(from: Date()))  \(PromptText.clean(line))\n",
                        to: Support.path("notifications.log"))
    }
}

/// Appends to a 0600 log file.
enum AppendLog {
    private static let lock = NSLock()

    static func write(_ line: String, to path: String) {
        lock.withLock {
            let fd = Darwin.open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return }
            defer { close(fd) }
            fchmod(fd, 0o600)
            _ = line.utf8CString.withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress, $0.count - 1) }
        }
    }
}
