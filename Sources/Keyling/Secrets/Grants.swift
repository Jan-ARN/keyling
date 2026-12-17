import AppKit
import Foundation
import IOKit.pwr_mgt

/// Who one Touch ID approves: a Claude Code session (its claude process), the user at one terminal
/// or editor app, or any other caller as its own process. The anchor's start time is part of it,
/// so a process that later gets the same pid inherits nothing.
struct Grantee: Hashable {
    var callerClass: CallerClass
    var pid: pid_t
    /// Microseconds since 1970 (ProcessStart).
    var started: UInt64

    var key: String { "\(callerClass.rawValue):\(pid)@\(started)" }

    /// `pid`: the process that asks (the gh session). nil when the anchor is already gone.
    static func of(_ caller: CallerInfo, pid: pid_t) -> Grantee? {
        guard let anchor = caller.callerClass == .unknown ? pid : caller.top, let started = ProcessStart.of(anchor) else { return nil }
        return Grantee(callerClass: caller.callerClass, pid: anchor, started: started)
    }

    /// The user's own tier A grant lasts while they use the Mac, at most the sealed idle time
    /// without keyboard or mouse. Every other grant lasts while its grantee runs.
    func presenceIdle(_ policy: SecretPolicy) -> TimeInterval? {
        guard callerClass == .human, policy.tierValue == .a else { return nil }
        return TimeInterval(max(policy.windowSeconds, 60))
    }

    /// What one approval covers, for its prompt: `action` plus how long it lasts, as the text and
    /// PromptText's `window`. A program that gets the value itself with `--window 0` gets it once.
    func approval(_ action: String, policy: SecretPolicy, caller: CallerInfo) -> (what: String, window: Int?) {
        if !policy.isProxy, policy.windowSeconds == 0 { return (action, 0) }
        if let idle = presenceIdle(policy) { return (action, Int(idle)) }
        return (action + " for \(label(caller)) until it ends", nil)
    }

    /// "Claude Code session in ~/workspace/x", "you in ghostty", "gh started by python3 ← launchd".
    func label(_ caller: CallerInfo, cwd: (pid_t) -> String? = SystemProcessSource().cwd, name: (pid_t) -> String = Callers.name) -> String {
        let text: String = switch callerClass {
        case .claudeCode: "Claude Code session" + (cwd(pid).map { " in " + Home.tilde($0) } ?? "")
        case .human: "you in \(name(pid))"
        case .unknown: name(pid) + (caller.label == "unknown" ? " (no parent)" : " started by \(caller.label)")
        }
        return PromptText.clean(text, cap: 80)
    }
}

enum ProcessStart {
    /// When `pid` started, in microseconds since 1970, or nil when there is no such process.
    static func of(_ pid: pid_t) -> UInt64? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard pid > 0, sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return UInt64(t.tv_sec) * 1_000_000 + UInt64(t.tv_usec)
    }
}

/// One open grant, as the menu bar and `keyling lock` see it.
struct GrantInfo: Codable, Equatable {
    var id: String
    /// Grantee.key: names this one grant for revoking it.
    var grantee: String
    var label: String
    var since: Date
    /// The latest it lasts: the 8 h cap, or sooner for the user's own grant once they stop using the Mac.
    var until: Date
}

/// A repo the user approved writes to: every Claude Code session with its own grant writes there
/// without asking again until `until`.
struct RepoApproval: Codable, Equatable {
    var id: String
    var repo: String
    var since: Date
    var until: Date
}

/// Unlocks per caller: a decrypted secret kept in the agent's memory after one Touch ID, usable
/// only by the grantee that approved it. Keyed by (id, record digest, grantee), so neither a
/// different record under the same id nor another caller ever reaches the value. A grant ends
/// when its grantee exits, after 8 h, on sleep, logout or `keyling lock`; the user's own tier A
/// grant also ends after idle time at the Mac and on screen lock.
final class GrantStore {
    struct Key: Hashable {
        var id: String
        var digest: String
        var grantee: Grantee
    }

    private struct Grant {
        var value: String
        var opened: Date
        var label: String
        var presenceIdle: TimeInterval?
        /// Repos written under it, "owner/repo" in lower case.
        var repos: Set<String>
    }

    static let hardCap: TimeInterval = 8 * 3600
    /// How long the first write to a repo, approved in one Claude Code session, covers the others.
    static let repoApprovalLife: TimeInterval = 12 * 3600

    private struct RepoKey: Hashable {
        var id: String
        var digest: String
        var repo: String
    }

    private let lock = NSLock()
    private var grants: [Key: Grant] = [:]
    /// When each approval was given.
    private var repoApprovals: [RepoKey: Date] = [:]
    private let now: () -> Date
    private let cap: TimeInterval
    private let idleSeconds: () -> TimeInterval
    private let isAlive: (Grantee) -> Bool
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(cap: TimeInterval = GrantStore.hardCap, now: @escaping () -> Date = Date.init,
         idleSeconds: @escaping () -> TimeInterval = AwayProbe.system.idleSeconds,
         isAlive: @escaping (Grantee) -> Bool = { ProcessStart.of($0.pid) == $0.started }) {
        self.cap = cap
        self.now = now
        self.idleSeconds = idleSeconds
        self.isAlive = isAlive
    }

    private func until(_ g: Grant, at t: Date) -> Date {
        let capped = g.opened.addingTimeInterval(cap)
        guard let idle = g.presenceIdle else { return capped }
        // Touch ID is no keyboard or mouse event: idle time counts from the approval at most.
        let away = min(idleSeconds(), t.timeIntervalSince(g.opened))
        return min(capped, t.addingTimeInterval(idle - away))
    }

    private func isLive(_ key: Key, _ g: Grant, at t: Date) -> Bool { until(g, at: t) > t && isAlive(key.grantee) }

    /// The live grant for `key`; a dead one is forgotten.
    private func live(_ key: Key) -> Grant? {
        guard let g = grants[key] else { return nil }
        guard isLive(key, g, at: now()) else {
            grants[key] = nil
            return nil
        }
        return g
    }

    /// Replaces the grantee's grant for this id (an older record's included). `repos`: writes the
    /// approval already named.
    func open(_ key: Key, value: String, label: String, presenceIdle: TimeInterval?, repos named: Set<String> = []) {
        let repos = Self.canonical(named)
        lock.withLock {
            grants = grants.filter { $0.key.id != key.id || $0.key.grantee != key.grantee }
            grants[key] = Grant(value: value, opened: now(), label: label, presenceIdle: presenceIdle,
                                repos: repos)
            approve(key, repos)
        }
    }

    /// GitHub names are case-insensitive: "Jan-ARN/x" and "jan-arn/x" are one repo.
    private static func canonical(_ repos: Set<String>) -> Set<String> { Set(repos.map { $0.lowercased() }) }

    /// Only Claude Code sessions share: another agent or an unknown program may be anything.
    private func approve(_ key: Key, _ repos: Set<String>) {
        guard key.grantee.callerClass == .claudeCode else { return }
        for repo in repos { repoApprovals[RepoKey(id: key.id, digest: key.digest, repo: repo)] = now() }
    }

    private func isApproved(_ key: Key, _ repo: String) -> Bool {
        guard key.grantee.callerClass == .claudeCode,
              let since = repoApprovals[RepoKey(id: key.id, digest: key.digest, repo: repo)] else { return false }
        return now().timeIntervalSince(since) < Self.repoApprovalLife
    }

    func use(_ key: Key) -> String? { lock.withLock { live(key)?.value } }

    func isOpen(_ key: Key) -> Bool { use(key) != nil }

    func hasWritten(_ key: Key, _ named: Set<String>) -> Bool {
        let repos = Self.canonical(named)
        return lock.withLock {
            guard let g = live(key) else { return false }
            return repos.allSatisfy { g.repos.contains($0) || isApproved(key, $0) }
        }
    }

    /// `approved`: the user approved writing to these repos, so other Claude Code sessions may too.
    func noteWritten(_ key: Key, _ named: Set<String>, approved: Bool) {
        let repos = Self.canonical(named)
        lock.withLock {
            guard live(key) != nil else { return }
            grants[key]?.repos.formUnion(repos)
            if approved { approve(key, repos) }
        }
    }

    func approvedRepos() -> [RepoApproval] {
        lock.withLock {
            let t = now()
            return repoApprovals.compactMap { key, since in
                let until = since.addingTimeInterval(Self.repoApprovalLife)
                return until > t ? RepoApproval(id: key.id, repo: key.repo, since: since, until: until) : nil
            }.sorted { ($0.since, $0.id, $0.repo) < ($1.since, $1.id, $1.repo) }
        }
    }

    /// `keyling lock`, a Lock in the app or the menu, a changed policy. Sleep keeps them: each
    /// session still needs its own grant again after it.
    func forgetRepos(id: String? = nil, repo named: String? = nil) {
        let repo = named?.lowercased()
        lock.withLock {
            repoApprovals = repoApprovals.filter { key, since in
                !((id == nil || key.id == id) && (repo == nil || key.repo == repo))
                    && now().timeIntervalSince(since) < Self.repoApprovalLife
            }
        }
    }

    func list() -> [GrantInfo] {
        lock.withLock {
            let t = now()
            return grants.filter { isLive($0.key, $0.value, at: t) }
                .map { GrantInfo(id: $0.key.id, grantee: $0.key.grantee.key, label: $0.value.label, since: $0.value.opened, until: until($0.value, at: t)) }
                .sorted { ($0.since, $0.id, $0.grantee) < ($1.since, $1.id, $1.grantee) }
        }
    }

    @discardableResult
    func closeAll() -> [String] { close { _, _ in true } }

    /// Every grant of one secret (the menu bar's and the app's Lock).
    @discardableResult
    func close(id: String) -> [String] { close { key, _ in key.id == id } }

    /// One grant, by GrantInfo.grantee.
    @discardableResult
    func close(id: String, grantee: String) -> [String] { close { key, _ in key.id == id && key.grantee.key == grantee } }

    /// The user's own tier A grants (a screen lock); agents keep working.
    @discardableResult
    func closePresenceGrants() -> [String] { close { _, g in g.presenceIdle != nil } }

    private func close(where match: (Key, Grant) -> Bool) -> [String] {
        lock.withLock {
            let closing = grants.filter { match($0.key, $0.value) }
            for key in closing.keys { grants[key] = nil }
            return Set(closing.keys.map(\.id)).sorted()
        }
    }

    func sweep() {
        lock.withLock {
            let t = now()
            grants = grants.filter { isLive($0.key, $0.value, at: t) }
        }
    }

    /// No grant and no live repo approval: the agent may stop, since both live only in its memory.
    var isIdle: Bool {
        lock.withLock {
            let t = now()
            return grants.isEmpty && !repoApprovals.values.contains { t.timeIntervalSince($0) < Self.repoApprovalLife }
        }
    }

    /// Screen lock and switching to another user.
    static let screenLockNotifications: [Notification.Name] = [
        // Not display sleep: the screen lock that follows it (when a password is required) closes
        // the user's grants anyway, and display sleep alone would cost a prompt after every short pause.
        NSWorkspace.sessionDidResignActiveNotification, Notification.Name("com.apple.screenIsLocked"),
    ]

    /// Sleep, logout and power off: every grant closes.
    static let endNotifications: [Notification.Name] = [
        NSWorkspace.willSleepNotification, Notification.Name("com.apple.logoutContinued"), NSWorkspace.willPowerOffNotification,
    ]

    /// The agent's wiring: a screen lock closes the user's own grants, an end of the session closes everything.
    func closeOnLockAndEnd(center: NotificationCenter) {
        observe(Self.screenLockNotifications, center: center) { $0.closePresenceGrants() }
        observe(Self.endNotifications, center: center) { $0.closeAll() }
    }

    private func observe(_ names: [Notification.Name], center: NotificationCenter, _ action: @escaping (GrantStore) -> Void) {
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self.map(action) }
            observers.append((center, token))
        }
    }
}

/// Sleep straight from IOKit: the agent has no NSApplication, and NSWorkspace's sleep
/// notification is not something to rely on without one.
enum SleepWatch {
    private static var port: IONotificationPortRef?
    private static var notifier: io_object_t = 0
    private static var root: io_connect_t = 0
    private static var onSleep: () -> Void = {}

    static func start(_ handler: @escaping () -> Void) {
        onSleep = handler
        root = IORegisterForSystemPower(nil, &port, { _, _, messageType, argument in
            switch messageType {
            case 0xE000_0280: // kIOMessageSystemWillSleep (a C macro Swift does not import)
                SleepWatch.onSleep()
                IOAllowPowerChange(SleepWatch.root, Int(bitPattern: argument))
            case 0xE000_0270: // kIOMessageCanSystemSleep
                IOAllowPowerChange(SleepWatch.root, Int(bitPattern: argument))
            default: break
            }
        }, &notifier)
        guard root != 0, let port else { return }
        IONotificationPortSetDispatchQueue(port, .main)
    }
}
