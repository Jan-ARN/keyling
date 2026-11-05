import Darwin
import Foundation

/// Proxy sessions: one per secret a `keyling exec` names, bound to the CLI's pid. The CLI opens
/// them, then execs the pinned program in the same pid. The kernel tells the agent (kqueue)
/// about every exec and the exit; a session accepts connections only after exactly one exec,
/// only from the same pidversion as its first connection, and dies on a second exec or the
/// exit. One process may hold sessions for several secrets, at most one per profile.
final class SessionTable {
    struct Session {
        let pid: pid_t
        let id: String
        let digest: String
        let capability: String
        let noPrompt: Bool
        let caller: CallerInfo
        let policy: SecretPolicy
        let record: SecretRecord
        var execs = 0
        var runningPidversion: UInt32?
        /// Set by a confirmed merge: the one follow-up request it pays for (gh pr merge
        /// --delete-branch deletes the head branch right after merging), until this time.
        var followUpUntil: Date?
    }

    /// How long after a confirmed merge its follow-up may come.
    static let followUpWindow: TimeInterval = 120

    private static let noteExec = UInt32(truncatingIfNeeded: NOTE_EXEC)
    private static let noteExit = UInt32(truncatingIfNeeded: NOTE_EXIT)
    private struct Key: Hashable {
        let pid: pid_t
        let id: String
    }

    private let lock = NSLock()
    private var sessions: [Key: Session] = [:]
    private let kq = kqueue()

    deinit { close(kq) }

    /// Watches `session.pid` before returning, so the exec that follows can't be missed.
    func open(_ session: Session) throws {
        var change = Darwin.kevent(ident: UInt(session.pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ENABLE),
                            fflags: Self.noteExec | Self.noteExit, data: 0, udata: nil)
        try lock.withLock {
            let profile = session.policy.profile
            if sessions.contains(where: { $0.key.pid == session.pid && $0.key.id != session.id && $0.value.policy.profile == profile }) {
                throw CLIError("one program can hold one \(profile ?? "proxy") secret at a time")
            }
        }
        guard kevent(kq, &change, 1, nil, 0, nil) == 0 else {
            throw CLIError("could not watch process \(session.pid): \(String(cString: strerror(errno)))")
        }
        lock.withLock { sessions[Key(pid: session.pid, id: session.id)] = session }
    }

    /// Applies every exec and exit the kernel has reported so far. Two execs that happen before
    /// a drain arrive as one event; the per-connection cdhash check covers that case.
    func drain(timeout: TimeInterval = 0) {
        var events = [Darwin.kevent](repeating: Darwin.kevent(), count: 32)
        var wait = timespec(tv_sec: Int(timeout), tv_nsec: Int((timeout - floor(timeout)) * 1e9))
        lock.withLock {
            while true {
                let n = kevent(kq, nil, 0, &events, Int32(events.count), &wait)
                guard n > 0 else { return }
                for e in events.prefix(Int(n)) {
                    let pid = pid_t(e.ident)
                    for key in sessions.keys where key.pid == pid {
                        if e.fflags & Self.noteExit != 0 {
                            sessions[key] = nil
                        } else if e.fflags & Self.noteExec != 0, var s = sessions[key] {
                            s.execs += 1
                            sessions[key] = s.execs > 1 ? nil : s
                        }
                    }
                }
                wait = timespec(tv_sec: 0, tv_nsec: 0)
            }
        }
    }

    /// The session a connection from (pid, pidversion) belongs to, or nil. `profile` picks the
    /// session for the socket the connection came in on; nil takes the pid's only one.
    func authorize(pid: pid_t, pidversion: UInt32, profile: String? = nil) -> Session? {
        drain()
        return lock.withLock {
            guard let key = key(pid: pid, profile: profile) else { return nil }
            return pin(key, pidversion: pidversion)
        }
    }

    /// For a TCP listener, which belongs to one record: the session of `id` in `pid`.
    func authorize(pid: pid_t, pidversion: UInt32, id: String) -> Session? {
        drain()
        return lock.withLock { pin(Key(pid: pid, id: id), pidversion: pidversion) }
    }

    /// Exactly one exec, and the pidversion of the first connection on every later one.
    private func pin(_ key: Key, pidversion: UInt32) -> Session? {
        guard var s = sessions[key], s.execs == 1 else { return nil }
        if let running = s.runningPidversion {
            return running == pidversion ? s : nil
        }
        s.runningPidversion = pidversion
        sessions[key] = s
        return s
    }

    private func key(pid: pid_t, profile: String?) -> Key? {
        sessions.first { $0.key.pid == pid && (profile == nil || $0.value.policy.profile == profile) }?.key
    }

    func session(pid: pid_t) -> Session? { lock.withLock { key(pid: pid, profile: nil).flatMap { sessions[$0] } } }

    /// The live sessions of one record, for the TCP peer check.
    func sessions(id: String) -> [Session] {
        drain()
        return lock.withLock { sessions.values.filter { $0.id == id && $0.execs == 1 } }
    }

    func grantFollowUp(pid: pid_t, profile: String? = nil, now: Date = Date()) {
        lock.withLock {
            guard let key = key(pid: pid, profile: profile) else { return }
            sessions[key]?.followUpUntil = now.addingTimeInterval(Self.followUpWindow)
        }
    }

    /// Uses up the follow-up a confirmed merge granted, if it is still fresh.
    func takeFollowUp(pid: pid_t, profile: String? = nil, now: Date = Date()) -> Bool {
        lock.withLock {
            guard let key = key(pid: pid, profile: profile), let until = sessions[key]?.followUpUntil else { return false }
            sessions[key]?.followUpUntil = nil
            return until > now
        }
    }

    var isEmpty: Bool { lock.withLock { sessions.isEmpty } }
}
