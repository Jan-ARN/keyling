import Darwin
import Foundation

/// Proxy sessions: one per `devlogin exec`, bound to the CLI's pid. The CLI opens it, then
/// execs the pinned program in the same pid. The kernel tells the agent (kqueue) about every
/// exec and the exit; a session accepts connections only after exactly one exec, only from
/// the same pidversion as its first connection, and dies on a second exec or the exit.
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
    private let lock = NSLock()
    private var sessions: [pid_t: Session] = [:]
    private let kq = kqueue()

    deinit { close(kq) }

    /// Watches `session.pid` before returning, so the exec that follows can't be missed.
    func open(_ session: Session) throws {
        var change = Darwin.kevent(ident: UInt(session.pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ENABLE),
                            fflags: Self.noteExec | Self.noteExit, data: 0, udata: nil)
        guard kevent(kq, &change, 1, nil, 0, nil) == 0 else {
            throw CLIError("could not watch process \(session.pid): \(String(cString: strerror(errno)))")
        }
        lock.withLock { sessions[session.pid] = session }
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
                    if e.fflags & Self.noteExit != 0 {
                        sessions[pid] = nil
                    } else if e.fflags & Self.noteExec != 0, var s = sessions[pid] {
                        s.execs += 1
                        sessions[pid] = s.execs > 1 ? nil : s
                    }
                }
                wait = timespec(tv_sec: 0, tv_nsec: 0)
            }
        }
    }

    /// The session a connection from (pid, pidversion) belongs to, or nil.
    func authorize(pid: pid_t, pidversion: UInt32) -> Session? {
        drain()
        return lock.withLock {
            guard var s = sessions[pid], s.execs == 1 else { return nil }
            if let running = s.runningPidversion {
                return running == pidversion ? s : nil
            }
            s.runningPidversion = pidversion
            sessions[pid] = s
            return s
        }
    }

    func session(pid: pid_t) -> Session? { lock.withLock { sessions[pid] } }

    func grantFollowUp(pid: pid_t, now: Date = Date()) {
        lock.withLock { sessions[pid]?.followUpUntil = now.addingTimeInterval(Self.followUpWindow) }
    }

    /// Uses up the follow-up a confirmed merge granted, if it is still fresh.
    func takeFollowUp(pid: pid_t, now: Date = Date()) -> Bool {
        lock.withLock {
            guard let until = sessions[pid]?.followUpUntil else { return false }
            sessions[pid]?.followUpUntil = nil
            return until > now
        }
    }

    var isEmpty: Bool { lock.withLock { sessions.isEmpty } }
}
