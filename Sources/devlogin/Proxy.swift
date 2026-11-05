import Foundation

/// The injecting proxy: gh talks plain HTTP over `<support>/gh.sock` (its `http_unix_socket`
/// setting) and only ever holds a capability. DevLogin checks who is calling and what they ask
/// for, then sends the request to GitHub over TLS with the real token. gh never sees the token,
/// so reading gh's environment or memory gains nothing.
enum Proxy {
    static func start(profile: ProxyProfile) throws {
        let fd = try UnixSocket.listen(Support.path(profile.socketName))
        AgentServer.serve(fd, label: profile.name) { handle($0, profile: profile) }
    }

    struct Outcome {
        var status: Int
        var rule: String
        var message: String
    }

    static func handle(_ fd: Int32, profile: ProxyProfile) {
        UnixSocket.setTimeout(fd, seconds: 30)
        var log = ProxyLog.Line(pid: 0, caller: "-", method: "-", path: "-", status: 0, rule: "")
        defer { ProxyLog.write(log) }
        do {
            try serve(fd, profile: profile, log: &log)
        } catch let outcome as ProxyRefusal {
            log.status = outcome.status
            log.rule = outcome.rule
            try? UnixSocket.writeAll(fd, HTTPHead.response(status: outcome.status, message: outcome.message))
        } catch {
            // A failure after the response head went out is the end of that response, not a
            // second one: gh already has its status line.
            guard log.status == 0 else { return }
            log.status = 502
            log.rule = "upstream-error"
            try? UnixSocket.writeAll(fd, HTTPHead.response(status: 502, message: "DevLogin: upstream failed"))
        }
    }

    private static func serve(_ fd: Int32, profile: ProxyProfile, log: inout ProxyLog.Line) throws {
        // 1-4: who is calling, by the kernel's account.
        guard let peer = PeerIdentity.of(socket: fd) else { throw ProxyRefusal(403, "no-peer", "blocked by DevLogin: unknown peer") }
        log.pid = peer.pid
        guard let session = AgentServer.sessions.authorize(pid: peer.pid, pidversion: peer.pidversion) else {
            throw ProxyRefusal(403, "no-session", "blocked by DevLogin: this process has no gh session; run gh through devlogin")
        }
        log.caller = session.caller.callerClass.rawValue
        guard let cdhash = session.policy.cdhash, peer.satisfies(CodeHash.requirement(cdhash: cdhash)) else {
            throw ProxyRefusal(403, "cdhash", "blocked by DevLogin: this is not the gh binary that was trusted")
        }
        guard peer.isIntact else { throw ProxyRefusal(403, "code-integrity", "blocked by DevLogin: gh is being debugged or invalid") }

        var reader = HTTPReader(SocketSource(fd: fd))
        let head: HTTPRequestHead
        do { head = try HTTPHead.parse(reader.readHead()) } catch { throw ProxyRefusal(400, "bad-request", "blocked by DevLogin: \(error)") }
        log.method = head.method
        log.path = head.path

        // 5: the capability, for hosts that would get the real token.
        let injects = profile.injectHosts.contains(head.host)
        if injects {
            guard let auth = head.header("authorization"), constantTimeEqual(auth, "token \(session.capability)") else {
                throw ProxyRefusal(403, "capability", "blocked by DevLogin: wrong or missing capability")
            }
        } else if !profile.isPassHost(head.host) {
            throw ProxyRefusal(421, "unknown-host", "blocked by DevLogin: \(head.host) is not a GitHub host")
        }

        // 6: the policy first, so a request that would be refused never raises Touch ID.
        var body: [UInt8]
        do { body = try reader.readBody(head.body, cap: profile.bodyCap(head.host, head.path)) } catch {
            throw ProxyRefusal(400, "bad-body", "blocked by DevLogin: \(error)")
        }
        var request = ProxyRequest(method: head.method, host: head.host, path: head.path, body: body)
        do { request.body = try profile.canonicalBody(request) } catch {
            throw ProxyRefusal(403, "body-unreadable", "blocked by DevLogin: a request body it cannot read")
        }
        let extra = (session.policy.extraAllow ?? []).compactMap { try? RoutePattern.parseExtra($0) }
        let decision = profile.isFollowUp(request) && AgentServer.sessions.takeFollowUp(pid: peer.pid)
            ? .allow(rule: "follow-up-of-merge")
            : profile.check(request, caller: session.caller.callerClass, extraAllow: extra)
        switch decision {
        case .allow(let rule), .stepUp(let rule, _): log.rule = rule
        case .deny(let rule, let message): throw ProxyRefusal(403, rule, message)
        case .unknownHost: throw ProxyRefusal(421, "unknown-host", "blocked by DevLogin: \(head.host) is not a GitHub host")
        }

        // 7: the window, checked on every request; then step-up.
        let key = WindowStore.Key(id: session.id, digest: session.digest)
        let secret = injects ? try unlockedSecret(key, session: session, head: head) : nil
        if case .stepUp(let rule, let detail) = decision {
            guard !session.noPrompt else { throw ProxyRefusal(403, "\(rule):background", "blocked by DevLogin: \(rule) needs Touch ID") }
            let reason = PromptText.touchID(PromptText.githubAction(rule: rule, method: head.method, path: head.path, target: detail),
                                            by: session.caller.who ?? session.caller.label)
            do {
                try AgentServer.broker.run("step-up:\(UUID().uuidString)") { try TouchID.confirm(reason) }
            } catch {
                throw ProxyRefusal(403, "\(rule):not-confirmed", "blocked by DevLogin: \(rule) needs Touch ID (\(error))")
            }
        }

        let upstream = try Upstream(host: head.host)
        try upstream.connect()
        let authorization = secret.map(profile.authorization)
        try upstream.send(HTTPHead.upstreamHead(head, authorization: authorization, bodyLength: request.body.count) + Data(request.body))
        try splice(from: { try upstream.receive() }, to: { try UnixSocket.writeAll(fd, $0) }, status: &log.status)
        if case .stepUp(let rule, _) = decision, profile.grantsFollowUp.contains(rule), (200..<300).contains(log.status) {
            AgentServer.sessions.grantFollowUp(pid: peer.pid)
        }
    }

    /// The secret if the window is open (extending it), or after the lazy prompt. Background
    /// sessions get an immediate `403 locked`.
    private static func unlockedSecret(_ key: WindowStore.Key, session: SessionTable.Session, head: HTTPRequestHead) throws -> String {
        if let value = AgentServer.windows.use(key) { return value }
        let locked = ProxyRefusal(403, "locked", "blocked by DevLogin: locked; run `devlogin unlock \(session.id)`")
        guard !session.noPrompt, AgentServer.lazyUnlock else { throw locked }
        let reason = PromptText.touchID("use \(PromptText.subject(id: session.id, profile: session.policy.profile))",
                                        window: session.policy.windowSeconds, by: session.caller.who ?? session.caller.label,
                                        context: "\(head.method) \(head.path)")
        do {
            try AgentServer.broker.run(session.id, satisfied: { AgentServer.windows.isOpen(key) }) {
                let value = try Secrets.open(session.record, reason: reason)
                AgentServer.windows.open(key, value: value, idle: AgentServer.idleSeconds(session.policy))
                AgentNotify.post("\(session.id) unlocked", body: "Asked by: \(session.caller.label)")
            }
        } catch {
            throw ProxyRefusal(403, "locked", "blocked by DevLogin: locked (\(error))")
        }
        guard let value = AgentServer.windows.use(key) else { throw locked }
        return value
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

struct ProxyRefusal: Error {
    let status: Int
    let rule: String
    let message: String
    init(_ status: Int, _ rule: String, _ message: String) {
        self.status = status
        self.rule = rule
        self.message = message
    }
}

/// One line per proxied request in `<support>/proxy.log` (0600): time, pid, caller class,
/// method, path without the query, status and the rule that decided. Never headers or bodies.
enum ProxyLog {
    struct Line {
        var pid: pid_t
        var caller: String
        var method: String
        var path: String
        var status: Int
        var rule: String
    }

    static var path: String { Support.path("proxy.log") }

    /// Above this the log moves to proxy.log.1 (one old file kept).
    static let rotateAt = 1 << 20

    static func write(_ line: Line, to path: String = path) {
        var info = stat()
        if stat(path, &info) == 0, info.st_size > rotateAt { rename(path, path + ".1") }
        let fields = [ISO8601DateFormatter().string(from: Date()), "pid=\(line.pid)", line.caller, line.method,
                      PromptText.clean(line.path, cap: 160), String(line.status), line.rule.isEmpty ? "-" : line.rule]
        AppendLog.write(fields.joined(separator: "  ") + "\n", to: path)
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
