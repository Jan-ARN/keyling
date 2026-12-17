import Foundation

/// The one place that decides when Touch ID may be asked. Parallel requests share one prompt,
/// prompts are at least 10 s apart, and after 3 denials in a row it stops asking for a while
/// (30 s, doubling, at most 5 min). An approval resets that.
final class PromptBroker {
    enum Admission: Equatable {
        /// Ask now; call `end` with the answer.
        case go
        /// Someone else is asking, or the last prompt was too recent. Check again after this.
        case wait(until: Date)
        case refuse(String, kind: ExitKind)
    }

    static let spacing: TimeInterval = 10
    static let deniesBeforeBackoff = 3
    static let maxBackoff: TimeInterval = 300
    /// A prompt whose asker vanished without answering counts as over after this long.
    static let pendingTimeout: TimeInterval = 75

    private struct Pending {
        var since: Date
        /// The process that will answer; its prompt is over when it is gone (Ctrl-C, Esc in Claude Code).
        var asker: pid_t
    }

    private let lock = NSLock()
    private var pending: [String: Pending] = [:]
    /// The last failed prompt of each topic: its answer is the answer for whoever waited for it.
    private var failures: [String: (at: Date, error: Error)] = [:]
    private var lastPromptEnd: Date?
    private var denials = 0
    private(set) var cooldownUntil: Date?
    private let now: () -> Date
    private let isAlive: (pid_t) -> Bool
    /// Called (under the broker's lock) whenever the cooldown starts, grows or ends, so the agent
    /// can keep it on disk at once rather than on its next 5 s sweep.
    var onCooldownChange: ((Date?) -> Void)?

    init(now: @escaping () -> Date = Date.init, isAlive: @escaping (pid_t) -> Bool = PromptBroker.processExists) {
        self.now = now
        self.isAlive = isAlive
    }

    static func processExists(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Drops prompts that are over without an answer (timed out, or the asker is gone). They count
    /// as a denial, so killing the asker can't skip the spacing or the backoff.
    private func prunePending(_ t: Date) {
        for (key, p) in pending where t.timeIntervalSince(p.since) >= Self.pendingTimeout || !isAlive(p.asker) {
            pending[key] = nil
            record(approved: false, at: t)
        }
    }

    private func record(approved: Bool, at t: Date) {
        lastPromptEnd = t
        let before = cooldownUntil
        if approved {
            denials = 0
            cooldownUntil = nil
        } else {
            denials += 1
            if denials >= Self.deniesBeforeBackoff {
                let backoff = 30 * pow(2, Double(denials - Self.deniesBeforeBackoff))
                cooldownUntil = t.addingTimeInterval(min(backoff, Self.maxBackoff))
            }
        }
        if cooldownUntil != before { onCooldownChange?(cooldownUntil) }
    }

    /// Picks up a cooldown that a previous agent left on disk: it keeps refusing until then, and
    /// the next denial backs off further instead of starting over.
    func restore(cooldownUntil until: Date) {
        lock.withLock {
            guard until > now() else { return }
            cooldownUntil = until
            denials = max(denials, Self.deniesBeforeBackoff)
        }
    }

    func begin(_ key: String, asker: pid_t = getpid()) -> Admission {
        lock.withLock {
            let t = now()
            prunePending(t)
            if let until = cooldownUntil, until > t {
                let seconds = Int(until.timeIntervalSince(t).rounded(.up))
                return .refuse("Touch ID was denied \(denials) times in a row; not asking again for \(seconds) s",
                               kind: .retryLater(seconds: seconds))
            }
            if !pending.isEmpty { return .wait(until: t.addingTimeInterval(0.25)) }
            if let last = lastPromptEnd, t.timeIntervalSince(last) < Self.spacing {
                return .wait(until: last.addingTimeInterval(Self.spacing))
            }
            pending[key] = Pending(since: t, asker: asker)
            return .go
        }
    }

    func end(_ key: String, approved: Bool) {
        lock.withLock {
            guard pending.removeValue(forKey: key) != nil else { return }
            record(approved: approved, at: now())
        }
    }

    private func noteFailure(_ topic: String, _ error: Error) {
        lock.withLock {
            let t = now()
            failures = failures.filter { t.timeIntervalSince($0.value.at) < Self.pendingTimeout + Self.spacing }
            failures[topic] = (t, error)
        }
    }

    var isBusy: Bool {
        lock.withLock {
            let t = now()
            prunePending(t)
            return !pending.isEmpty || (cooldownUntil.map { $0 > t } ?? false)
        }
    }

    /// Runs `prompt` unless, while waiting, `satisfied` becomes true (a parallel call's prompt
    /// approved it) or `stop` has an answer (the user turned out to be away). `topic`: the question
    /// the prompt asks; when a prompt of the same topic fails while this one waits, its error is
    /// this one's answer too, so a denial is not asked again of every parallel call.
    func run(_ key: String, topic: String? = nil, satisfied: () -> Bool = { false }, stop: () -> Error? = { nil },
             sleep: (TimeInterval) -> Void = { usleep(UInt32($0 * 1_000_000)) }, prompt: () throws -> Void) throws {
        let since = now()
        let deadline = since.addingTimeInterval(Self.pendingTimeout + Self.spacing)
        while now() < deadline {
            if satisfied() { return }
            if let answer = stop() { throw answer }
            if let topic, let failure = lock.withLock({ failures[topic] }), failure.at >= since { throw failure.error }
            switch begin(key) {
            case .go:
                do {
                    try prompt()
                    end(key, approved: true)
                    return
                } catch {
                    if let topic { noteFailure(topic, error) }
                    end(key, approved: false)
                    throw error
                }
            case .wait(let until):
                sleep(min(max(until.timeIntervalSince(now()), 0.05), 0.25))
            case .refuse(let message, let kind):
                throw CLIError(message, kind: kind)
            }
        }
        throw CLIError("timed out waiting for another Touch ID prompt", kind: .retryLater(seconds: nil))
    }
}
