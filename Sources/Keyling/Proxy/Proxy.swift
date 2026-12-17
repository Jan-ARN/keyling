import Foundation

/// The injecting proxy: gh talks plain HTTP over `<support>/gh.sock` (its `http_unix_socket`
/// setting) and only ever holds a capability. Keyling checks who is calling and what they ask
/// for, then sends the request to GitHub over TLS with the real token. gh never sees the token,
/// so reading gh's environment or memory gains nothing.
enum Proxy {
    /// Listens on the profile's socket. TCP profiles listen per record instead (see TCPListeners).
    static func start(profile: ProxyProfile) throws {
        guard let socket = profile.socketName else { return }
        let fd = try UnixSocket.listen(Support.path(socket))
        AgentServer.serve(fd, label: profile.name) { handle($0, profile: profile) }
    }

    struct Outcome {
        var status: Int
        var rule: String
        var message: String
    }

    /// `listener`: the TCP listener the connection came in on (its record and port), nil for a
    /// Unix socket.
    static func handle(_ fd: Int32, profile: ProxyProfile, listener: TCPListenerID? = nil) {
        UnixSocket.setTimeout(fd, seconds: 30)
        var log = ProxyLog.Line(pid: 0, caller: "-", method: "-", path: "-", status: 0, rule: "", profile: profile.name)
        defer { ProxyLog.write(log) }
        do {
            try serve(fd, profile: profile, listener: listener, log: &log)
        } catch let outcome as ProxyRefusal {
            log.status = outcome.status
            log.rule = outcome.rule
            try? UnixSocket.writeAll(fd, HTTPHead.response(status: outcome.status, message: outcome.clientMessage))
        } catch let queued as ProxyQueued {
            log.status = queued.status
            log.rule = "queued"
            try? UnixSocket.writeAll(fd, queued.response)
        } catch {
            // A failure after the response head went out is the end of that response, not a
            // second one: the client already has its status line.
            guard log.status == 0 else { return }
            log.status = 502
            log.rule = "upstream-error"
            try? UnixSocket.writeAll(fd, HTTPHead.response(status: 502, message: "Keyling: upstream failed"))
        }
    }

    /// Who is calling, by the kernel's account, and the session it belongs to.
    private static func identify(_ fd: Int32, profile: ProxyProfile, listener: TCPListenerID?) throws -> (SessionTable.Session, pid_t) {
        if let listener {
            guard let found = TCPPeer.identify(fd, listener: listener) else {
                throw ProxyRefusal(403, "no-session", "blocked by Keyling: this connection does not come from a \(profile.name) session")
            }
            return found
        }
        guard let peer = PeerIdentity.of(socket: fd) else { throw ProxyRefusal(403, "no-peer", "blocked by Keyling: unknown peer") }
        let noSession = profile.name == ProxyProfile.github.name
            ? "blocked by Keyling: this process has no gh session; run gh through keyling"
            : "blocked by Keyling: this process has no \(profile.name) session; run it through keyling exec"
        guard let session = AgentServer.sessions.authorize(pid: peer.pid, pidversion: peer.pidversion, profile: profile.name) else {
            throw ProxyRefusal(403, "no-session", noSession)
        }
        guard let cdhash = session.policy.cdhash, peer.satisfies(CodeHash.requirement(cdhash: cdhash)) else {
            throw ProxyRefusal(403, "cdhash", "blocked by Keyling: this is not the program that was trusted; only the user can "
                + "trust a new one (`keyling repin \(session.id)`)")
        }
        guard peer.isIntact else { throw ProxyRefusal(403, "code-integrity", "blocked by Keyling: the program is being debugged or invalid") }
        return (session, peer.pid)
    }

    private static func serve(_ fd: Int32, profile: ProxyProfile, listener: TCPListenerID?, log: inout ProxyLog.Line) throws {
        let (session, pid) = try identify(fd, profile: profile, listener: listener)
        log.pid = pid
        log.id = session.policy.id
        log.caller = session.caller.callerClass.rawValue
        let fixedHost = profile.upstream(session.policy)

        var reader = HTTPReader(SocketSource(fd: fd))
        let head: HTTPRequestHead
        do { head = try HTTPHead.parse(reader.readHead(), loopbackHost: fixedHost != nil) } catch {
            throw ProxyRefusal(400, "bad-request", "blocked by Keyling: \(error)")
        }
        log.method = head.method
        log.path = head.path
        if let refusal = profile.admit(head, session.policy) { throw ProxyRefusal(403, "browser-origin", refusal) }

        // The capability, for hosts that would get the real credential.
        let host = fixedHost ?? head.host
        let anonymous = fixedHost != nil && head.header("authorization") == nil && profile.publicRead(head.method, head.path)
        let injects = !anonymous && (fixedHost != nil || profile.injectHosts.contains(head.host))
        if anonymous {
            // A checked session asking for something public: no capability, no credential.
        } else if injects {
            if let format = profile.capabilityFormat {
                let expected = format.replacingOccurrences(of: "%s", with: session.capability)
                guard let auth = head.header("authorization"), constantTimeEqual(auth, expected) else {
                    throw ProxyRefusal(403, "capability", "blocked by Keyling: wrong or missing capability")
                }
            }
        } else if !profile.isPassHost(head.host) {
            throw ProxyRefusal(421, "unknown-host", "blocked by Keyling: \(head.host) is not a GitHub host")
        }

        // The policy first, so a request that would be refused never raises Touch ID.
        var body: [UInt8]
        do { body = try reader.readBody(head.body, cap: profile.bodyCap(host, head.path)) } catch {
            throw ProxyRefusal(400, "bad-body", "blocked by Keyling: \(error)")
        }
        var request = ProxyRequest(method: head.method, host: host, path: head.path, body: body, query: head.query)
        do { request.body = try profile.canonicalBody(request) } catch {
            throw ProxyRefusal(403, "body-unreadable", "blocked by Keyling: a request body it cannot read")
        }
        let extra = (session.policy.extraAllow ?? []).compactMap { try? RoutePattern.parseExtra($0) }
        let decision = profile.isFollowUp(request) && AgentServer.sessions.takeFollowUp(pid: pid, profile: profile.name)
            ? .allow(rule: "follow-up-of-merge")
            : profile.check(request, caller: session.caller.callerClass, extraAllow: extra, policy: session.policy)
        switch decision {
        case .allow(let rule), .stepUp(let rule, _): log.rule = rule
        case .deny(let rule, let message): throw ProxyRefusal(403, rule, message)
        case .unknownHost: throw ProxyRefusal(421, "unknown-host", "blocked by Keyling: \(head.host) is not a GitHub host")
        }

        // Before step-up: its prompt names the pull request, which needs the token to look up.
        let key = GrantStore.Key(id: session.id, digest: session.digest, grantee: session.grantee)
        let writes = profile.writeTarget(request)
        let allowedWrite: WriteTarget? = if case .allow = decision, writes != .none { writes } else { nil }
        let secret: String?
        var unlockCoveredWrite = false
        do {
            if injects {
                let unlocked = try unlockedSecret(key, session: session, head: head, write: allowedWrite)
                (secret, unlockCoveredWrite) = (unlocked.value, unlocked.prompted && allowedWrite != nil)
            } else {
                secret = nil
            }
        } catch let refusal as ProxyRefusal where refusal.rule == "locked:away" {
            throw queueInstead(refusal, request, profile: profile, session: session, authorization: nil)
        }
        let authorization = secret.flatMap(profile.authorization)
        // Nodes are placed only now, with the token. The user didn't see these repos named, so they
        // count for this grant alone, never for other Claude Code sessions.
        if unlockCoveredWrite, case .nodes(let nodes) = writes, let authorization {
            let found = nodes.compactMap { GitHubLookup.repository(node: $0, authorization: authorization) }
            if found.count == nodes.count { AgentServer.grants.noteWritten(key, Set(found), approved: false) }
        }
        if case .stepUp(let rule, let detail) = decision {
            // Records with a fixed upstream (PostHog) name it, from the sealed policy: the
            // same path means something else on prod than on dev.
            var target = detail
            if rule.hasPrefix("graphql:"), let node = detail, let authorization {
                target = GitHubLookup.pullRequest(node: node, authorization: authorization) ?? node
            }
            var what = PromptText.githubAction(rule: rule, method: head.method, path: head.path, target: target)
            if let host = profile.upstream(session.policy) {
                what += " on \(PromptText.clean(host, cap: 40)) (\(PromptText.clean(session.id, cap: 30)))"
            }
            try confirmOrQueue(what, rule: rule, session: session, head: head, request: request, profile: profile, authorization: authorization)
            if case .repos(let repos) = writes { AgentServer.grants.noteWritten(key, repos, approved: false) }
        }
        if case .allow(let rule) = decision, rule != "follow-up-of-merge", secret != nil, !unlockCoveredWrite {
            try confirmFirstWrite(writes, key: key, session: session, head: head, request: request, profile: profile, authorization: authorization)
        }

        let target: String
        if let secret {
            do { target = try profile.upstreamTarget(head, secret) } catch {
                throw ProxyRefusal(403, "no-such-value", "blocked by Keyling: \(error)")
            }
            // A stored value with a line break would add headers of its own.
            if let authorization, !authorization.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) {
                throw ProxyRefusal(502, "bad-secret", "Keyling: the stored value cannot go in a header")
            }
        } else {
            target = head.target
        }
        let upstream = try Upstream(host: host)
        try upstream.connect()
        // Cookies for localhost (other dev servers' sessions) never go to a fixed upstream.
        let alsoDrop: Set<String> = fixedHost != nil ? ["cookie", "origin", "referer"] : []
        try upstream.send(HTTPHead.upstreamHead(head, host: host, target: target, authorization: authorization,
                                                bodyLength: request.body.count, alsoDrop: alsoDrop) + Data(request.body))
        try splice(from: { try upstream.receive() }, to: { try UnixSocket.writeAll(fd, $0) }, status: &log.status)
        if case .stepUp(let rule, _) = decision, profile.grantsFollowUp.contains(rule), (200..<300).contains(log.status) {
            AgentServer.sessions.grantFollowUp(pid: pid, profile: profile.name)
        }
    }

    /// The secret if the caller's grant is open, or after the prompt that opens it. Background
    /// sessions get an immediate `403 locked`. `write`: the allowed write this request makes, named
    /// in that prompt so it doesn't ask again. `prompted`: this request's own prompt opened the grant.
    private static func unlockedSecret(_ key: GrantStore.Key, session: SessionTable.Session, head: HTTPRequestHead,
                                       write: WriteTarget?) throws -> (value: String, prompted: Bool) {
        let caller = session.caller
        if let value = AgentServer.grants.use(key) { return (value, false) }
        if session.policy.tierValue == .c {
            // No prompt by design: the Secure Enclave key of a tier C record has no fingerprint rule.
            let value = try Secrets.open(session.record, reason: "use \(session.id)")
            AgentServer.openGrant(key, value: value, caller: caller, policy: session.policy)
            return (value, false)
        }
        let locked = ProxyRefusal(403, "locked", "blocked by Keyling: \(session.id) is locked for this caller and this call may not ask; "
            + "only the user can approve it, at a Touch ID prompt from a call that may ask")
        let userAway = { awayRefusal(session.id, caller: caller.callerClass, alerts: AgentServer.alerts) }
        if let refusal = userAway() { throw refusal }
        guard waitForUser(AgentServer.lockedKey(key), secretId: session.id, caller: caller, pid: session.pid,
                          noPrompt: session.noPrompt, alerts: AgentServer.alerts) else { throw locked }
        let action = unlockAction(PromptText.subject(id: session.id, profile: session.policy.profile), writes: write,
                                  callerClass: caller.callerClass)
        let repos: Set<String> = if case .repos(let named) = write { named } else { [] }
        var prompted = false
        let (what, window) = session.grantee.approval(action, policy: session.policy, caller: caller)
        let reason = PromptText.touchID(what, window: window, by: caller.who ?? caller.label, context: "\(head.method) \(head.path)")
        let asked = Date()
        do {
            try AgentServer.broker.run("\(session.id)|\(session.grantee.key)", satisfied: { AgentServer.grants.isOpen(key) || userAway() != nil }) {
                let value = try Secrets.open(session.record, reason: reason)
                AgentServer.openGrant(key, value: value, caller: caller, policy: session.policy, repos: repos)
                prompted = true
            }
        } catch {
            // The broker's own refusals (cooldown, another prompt) say nothing about whether anyone is there.
            if ExitKind.of(error) == .needsUser { AgentServer.alerts.unlockPromptFailed(session.id, asked: asked) }
            throw userAway() ?? ProxyRefusal(403, "locked", "blocked by Keyling: \(session.id) is locked (\(error))", cause: error)
        }
        // Another request of the same grantee may have opened it while this one waited.
        guard let value = AgentServer.grants.use(key) else { throw userAway() ?? locked }
        return (value, prompted)
    }

    /// The agent now waits for the user, and Keyling tells them on Discord if that takes too long.
    /// A call that may not ask (KEYLING_NO_PROMPT) is refused at once and waits for nobody.
    static func waitForUser(_ stuckKey: String, secretId: String, caller: CallerInfo, pid: pid_t, noPrompt: Bool,
                            alerts: AlertCenter) -> Bool {
        guard !noPrompt else { return false }
        alerts.begin(stuckKey, kind: .locked, secretId: secretId, caller: caller, pid: pid)
        return true
    }

    /// An unlock that also approves a write says so, and how far that write approval reaches.
    static func unlockAction(_ subject: String, writes: WriteTarget?, callerClass: CallerClass) -> String {
        switch writes {
        case .repos(let repos):
            let reach = callerClass == .claudeCode ? " (all Claude Code sessions, 12 h)" : ""
            return "use \(subject) and write to " + repos.sorted().joined(separator: ", ") + reach
        case .nodes: return "use \(subject) and make this one GraphQL write"
        case .unknown(let what): return "use \(subject) and \(what)"
        case .some(.none), nil: return "use \(subject)"
        }
    }

    /// The first write to a repo in a grant asks once, naming the repo. A write Keyling can't place
    /// in a repo (a GraphQL shape it can't read, a node GitHub doesn't name) asks every time.
    private static func confirmFirstWrite(_ writes: WriteTarget, key: GrantStore.Key, session: SessionTable.Session,
                                          head: HTTPRequestHead, request: ProxyRequest, profile: ProxyProfile,
                                          authorization: String?) throws {
        let repos: Set<String>?
        let unplaced: String
        switch writes {
        case .none: return
        case .repos(let named):
            (repos, unplaced) = (named, "")
        case .nodes(let nodes):
            let found = authorization.map { auth in nodes.compactMap { GitHubLookup.repository(node: $0, authorization: auth) } } ?? []
            (repos, unplaced) = (found.count == nodes.count ? Set(found) : nil, "write with GraphQL to a repo Keyling can't name")
        case .unknown(let text):
            (repos, unplaced) = (nil, text)
        }
        if let repos, AgentServer.grants.hasWritten(key, repos) { return }
        let shared = key.grantee.callerClass == .claudeCode
        let lasts = shared ? " for 12 h in every Claude Code session" : " until the grant ends"
        let what = repos.map { "write to " + $0.sorted().joined(separator: ", ") + lasts } ?? unplaced
        // A parallel write to the same repos, by whoever an approval would cover, waits for this
        // prompt's answer instead of asking again: approved, denied or unanswered.
        let topic = repos.map { "first-write|\(key.id)|\(key.digest)|\(shared ? "claude-code" : key.grantee.key)|"
            + $0.map { $0.lowercased() }.sorted().joined(separator: ",") }
        try confirmOrQueue(what, rule: "first-write", session: session, head: head, request: request, profile: profile,
                           authorization: authorization, topic: topic,
                           satisfied: { repos.map { AgentServer.grants.hasWritten(key, $0) } ?? false })
        if let repos { AgentServer.grants.noteWritten(key, repos, approved: true) }
    }

    /// Touch ID for `what`, unless the user is away: then the request goes into the queue if it can
    /// wait, or is refused at once. A prompt nobody answered counts as away; one the user denied doesn't.
    private static func confirmOrQueue(_ what: String, rule: String, session: SessionTable.Session, head: HTTPRequestHead,
                                       request: ProxyRequest, profile: ProxyProfile, authorization: String?, topic: String? = nil,
                                       satisfied: () -> Bool = { false }) throws {
        let alerts = AgentServer.alerts
        let userAway = { awayRefusal(session.id, caller: session.caller.callerClass, alerts: alerts, needs: what) }
        if let refusal = userAway() {
            throw queueInstead(refusal, request, profile: profile, session: session, authorization: authorization)
        }
        let asked = Date()
        do {
            try confirm(what, rule: rule, session: session, head: head, topic: topic, satisfied: satisfied, stop: userAway)
        } catch let refusal as ProxyRefusal {
            // The user went away while this one waited for another prompt: it asks nobody.
            if refusal.rule == "locked:away" { throw queueInstead(refusal, request, profile: profile, session: session, authorization: authorization) }
            guard refusal.cause == .needsUser else { throw refusal }
            alerts.unlockPromptFailed(session.id, asked: asked)
            guard awayRefusal(session.id, caller: session.caller.callerClass, alerts: alerts) != nil else { throw refusal }
            throw queueInstead(refusal, request, profile: profile, session: session, authorization: authorization)
        }
    }

    /// A gh action a Claude Code session asked for while the user is away goes into the queue, and
    /// the agent hears so at once instead of a refusal it would retry. Anything Keyling can't name
    /// as one such action, and background calls (KEYLING_NO_PROMPT), keep `refusal`.
    private static func queueInstead(_ refusal: ProxyRefusal, _ request: ProxyRequest, profile: ProxyProfile,
                                     session: SessionTable.Session, authorization: String?) -> Error {
        guard profile.name == ProxyProfile.github.name, session.caller.callerClass == .claudeCode, !session.noPrompt,
              let intent = GitHubIntent.of(request, lookup: authorization.map(GitHubIntent.Lookup.github) ?? .none),
              let id = AgentServer.queue.add(intent, secretId: session.id, digest: session.digest, caller: session.caller.callerClass,
                                             askedBy: session.grantee.label(session.caller))
        else { return refusal }
        AgentServer.alerts.queued(caller: session.caller, pid: session.pid)
        return ProxyQueued(id: id, intent: intent, graphQL: GitHubPolicy.segments(request.path) == ["graphql"])
    }

    /// One Touch ID for this request alone, naming `what`.
    private static func confirm(_ what: String, rule: String, session: SessionTable.Session, head: HTTPRequestHead,
                                topic: String? = nil, satisfied: () -> Bool = { false }, stop: () -> ProxyRefusal? = { nil }) throws {
        guard !session.noPrompt else {
            throw ProxyRefusal(403, "\(rule):background", "blocked by Keyling: \(rule) needs Touch ID, and this call may not ask (KEYLING_NO_PROMPT)")
        }
        let reason = PromptText.touchID(what, by: session.caller.who ?? session.caller.label,
                                        context: rule == "first-write" ? "\(head.method) \(head.path)" : nil)
        let waiting = "step-up:\(UUID().uuidString)"
        AgentServer.alerts.begin(waiting, kind: .touchID, caller: session.caller, pid: session.pid)
        do {
            try AgentServer.broker.run(waiting, topic: topic, satisfied: satisfied, stop: stop) { try TouchID.confirm(reason) }
            AgentServer.alerts.end(waiting, approved: true)
        } catch let refusal as ProxyRefusal {
            AgentServer.alerts.end(waiting, approved: false)
            throw refusal
        } catch {
            AgentServer.alerts.end(waiting, approved: false)
            throw ProxyRefusal(403, "\(rule):not-confirmed", "blocked by Keyling: \(rule) needs Touch ID (\(error))", cause: error)
        }
    }

    /// An agent asking for `secretId` while the user is away and was told: refused at once, so it
    /// neither raises another unanswered prompt nor keeps polling. The user at a terminal still gets the prompt.
    /// `needs`: what else than unlocking it waits for the user (a first write to a repo).
    static func awayRefusal(_ secretId: String, caller: CallerClass, alerts: AlertCenter, needs: String? = nil) -> ProxyRefusal? {
        guard caller != .human, alerts.away.isQuiet(secretId) else { return nil }
        let what = needs.map { "\($0) needs Touch ID" } ?? "\(secretId) is locked"
        return ProxyRefusal(403, "locked:away", "blocked by Keyling: Needs the user: \(what) and the user is away "
            + "(nobody answered Touch ID). Do not poll or retry: continue other work, or stop and tell the user. Keyling has notified the user.")
    }

    /// Streams the response to gh, without Set-Cookie, and sets `status` (for the log) as soon
    /// as the head has gone out. After that a receive error only ends the stream: GitHub often
    /// drops the TLS connection without a clean close once the body is complete.
    static func splice(from receive: () throws -> Data?, to write: (Data) throws -> Void, status: inout Int) throws {
        var headBuffer: [UInt8] = []
        var headDone = false
        while true {
            let chunk: Data?
            do { chunk = try receive() } catch {
                if headDone { return }
                throw error
            }
            guard let chunk else { break }
            if headDone {
                try write(chunk)
                continue
            }
            headBuffer += chunk
            guard let end = headEnd(headBuffer) else {
                guard headBuffer.count < 64 * 1024 else { throw CLIError("upstream head too large") }
                continue
            }
            let head = Array(headBuffer[..<end])
            let code = Int(String(decoding: head.dropFirst(9).prefix(3), as: UTF8.self)) ?? 0
            try write(HTTPHead.clientResponseHead(head) + Data(headBuffer[end...]))
            status = code == 0 ? -1 : code
            headDone = true
        }
        guard headDone else { throw CLIError("upstream closed without a response") }
    }

    private static func headEnd(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        for i in 3..<bytes.count where bytes[i - 3] == 13 && bytes[i - 2] == 10 && bytes[i - 1] == 13 && bytes[i] == 10 {
            return i + 1
        }
        return nil
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// The answer to a request that went into the queue. gh shows GraphQL errors only from a 200 and
/// takes any 2xx REST answer as done (`gh workflow run` would print nothing and exit 0), so REST
/// gets 423 and GraphQL a 200 with an error; gh prints the message either way.
struct ProxyQueued: Error {
    let id: Int
    let intent: GitHubIntent
    let graphQL: Bool

    static let prefix = "Queued by Keyling"

    var message: String {
        "\(Self.prefix) for the user's approval as #\(id) (\(intent.summary)). It has not happened yet. Keep working; "
            + "don't retry, poll or do it another way. The user will approve or reject it later."
    }

    var status: Int { graphQL ? 200 : 423 }

    var response: Data {
        graphQL ? HTTPHead.response(status: 200, object: ["data": NSNull(), "errors": [["type": "KEYLING_QUEUED", "message": message]]])
            : HTTPHead.response(status: 423, message: message)
    }
}

struct ProxyRefusal: Error {
    let status: Int
    let rule: String
    let message: String
    /// The kind of the error that made a prompt fail, when one did.
    let cause: ExitKind?
    init(_ status: Int, _ rule: String, _ message: String, cause: Error? = nil) {
        self.status = status
        self.rule = rule
        self.message = message
        self.cause = cause.map(ExitKind.of)
    }

    /// What the client shows (gh prints it after "HTTP 403:"): "blocked by Keyling: " stays first,
    /// then who has to act, worded like the CLI's errors. Rules from the policies are refusals.
    var clientMessage: String { Self.clientMessage(status: status, rule: rule, message: message, cause: cause) }

    /// A prompt that failed because of the broker (cooldown, another prompt) can be retried;
    /// any other locked or unconfirmed request needs the user.
    static func clientMessage(status: Int, rule: String, message: String, cause: ExitKind? = nil) -> String {
        let prefix = "blocked by Keyling: "
        guard message.hasPrefix(prefix), (400..<500).contains(status) else { return message }
        let body = String(message.dropFirst(prefix.count))
        let kind: ExitKind
        if rule == "locked" || rule == "locked:away" || rule == "cdhash" || rule.hasSuffix(":background") || rule.hasSuffix(":not-confirmed") {
            if let cause, case .retryLater = cause { kind = cause } else { kind = .needsUser }
        } else {
            kind = .refused
        }
        return AgentRules.withHint(prefix + kind.render(body))
    }
}

/// One line per proxied request in `<support>/proxy.log` (0600): time, pid, caller class,
/// method, path without the query, status, the rule that decided, then `profile=` and `id=` (the
/// secret; `-` when the request was refused before its session was known). Never headers or bodies.
/// Lines written before the last two fields existed simply end after the rule.
enum ProxyLog {
    struct Line {
        var pid: pid_t
        var caller: String
        var method: String
        var path: String
        var status: Int
        var rule: String
        var profile: String = "-"
        var id: String = "-"
    }

    static var path: String { Support.path("proxy.log") }

    /// Above this the log moves to proxy.log.1 (one old file kept).
    static let rotateAt = 1 << 20

    static func write(_ line: Line, to path: String = path) {
        var info = stat()
        if stat(path, &info) == 0, info.st_size > rotateAt { rename(path, path + ".1") }
        let fields = [ISO8601DateFormatter().string(from: Date()), "pid=\(line.pid)", line.caller, line.method,
                      PromptText.clean(line.path, cap: 160), String(line.status), line.rule.isEmpty ? "-" : line.rule,
                      "profile=\(field(line.profile))", "id=\(field(line.id))"]
        AppendLog.write(fields.joined(separator: "  ") + "\n", to: path)
    }

    /// A tag value can't hold the field separator or a line break.
    private static func field(_ value: String) -> String {
        let clean = value.filter { !$0.isWhitespace }
        return clean.isEmpty ? "-" : clean
    }

    /// The last `count` lines, for the app.
    static func tail(_ count: Int = 50, maxBytes: Int = 64 * 1024, path: String = path) -> [String] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        var lines = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return Array(lines.suffix(count))
    }
}
