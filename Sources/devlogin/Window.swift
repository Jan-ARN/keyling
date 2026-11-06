import AppKit
import Foundation
import IOKit.pwr_mgt

/// Unlock windows: a decrypted secret kept in the agent's memory after one Touch ID. Keyed by
/// (id, record digest), so a different record under the same id never reaches the value.
/// Each use extends a window; it ends after the idle time, at the hard cap, on screen lock,
/// sleep, logout or `keyling lock`.
final class WindowStore {
    struct Key: Hashable {
        var id: String
        var digest: String
    }

    private struct Window {
        var value: String
        var opened: Date
        var lastUse: Date
        var idle: TimeInterval
        var tier: Tier
        /// Caller groups (CallerInfo.group) that used this window since it opened, the opener first.
        var callers: Set<String> = []
    }

    static let hardCap: TimeInterval = 8 * 3600

    private let lock = NSLock()
    private var windows: [Key: Window] = [:]
    private let now: () -> Date
    private let cap: TimeInterval
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(cap: TimeInterval = WindowStore.hardCap, now: @escaping () -> Date = Date.init) {
        self.cap = cap
        self.now = now
    }

    private func closesAt(_ w: Window) -> Date {
        min(w.lastUse.addingTimeInterval(w.idle), w.opened.addingTimeInterval(cap))
    }

    /// `opener`: the caller group that approved it. Reopening a window that is still open (a
    /// confirmed change re-seals it) keeps the callers it already knows.
    func open(_ key: Key, value: String, idle: TimeInterval, tier: Tier = .a, opener: String? = nil) {
        lock.withLock {
            let t = now()
            var callers = Set(windows.filter { $0.key.id == key.id && closesAt($0.value) > t }.values.flatMap(\.callers))
            if let opener { callers.insert(opener) }
            windows = windows.filter { $0.key.id != key.id }
            windows[key] = Window(value: value, opened: t, lastUse: t, idle: max(idle, 1), tier: tier, callers: callers)
        }
    }

    /// Records that `caller` used the open window. True only the first time since it opened, so
    /// each new caller is reported once per window; false when the window is closed.
    func noteCaller(_ key: Key, _ caller: String) -> Bool {
        lock.withLock {
            guard var w = windows[key], closesAt(w) > now(), !w.callers.contains(caller) else { return false }
            w.callers.insert(caller)
            windows[key] = w
            return true
        }
    }

    /// The value if the window is open, extending it unless `extend` is false (background jobs:
    /// a poller must not keep a window open all day). nil (and forgotten) once it has closed.
    func use(_ key: Key, extend: Bool = true) -> String? {
        lock.withLock {
            guard var w = windows[key] else { return nil }
            let t = now()
            guard closesAt(w) > t else {
                windows[key] = nil
                return nil
            }
            if extend {
                w.lastUse = t
                windows[key] = w
            }
            return w.value
        }
    }

    func isOpen(_ key: Key) -> Bool {
        lock.withLock { windows[key].map { closesAt($0) > now() } ?? false }
    }

    /// Open windows by id, with when each closes if unused.
    func openWindows() -> [String: Date] {
        lock.withLock {
            let t = now()
            var out: [String: Date] = [:]
            for (key, w) in windows where closesAt(w) > t { out[key.id] = closesAt(w) }
            return out
        }
    }

    @discardableResult
    func closeAll() -> [String] { close(tiers: Set(Tier.allCases)) }

    /// Closes one secret's window (the menu bar's per-secret Lock).
    @discardableResult
    func close(id: String) -> [String] {
        lock.withLock {
            let closing = windows.keys.filter { $0.id == id }
            for key in closing { windows[key] = nil }
            return closing.isEmpty ? [] : [id]
        }
    }

    /// Closes the windows of these tiers only (a screen lock closes tier A, not B or C).
    @discardableResult
    func close(tiers: Set<Tier>) -> [String] {
        lock.withLock {
            let closing = windows.filter { tiers.contains($0.value.tier) }
            for key in closing.keys { windows[key] = nil }
            return Set(closing.keys.map(\.id)).sorted()
        }
    }

    func sweep() {
        lock.withLock {
            let t = now()
            windows = windows.filter { closesAt($0.value) > t }
        }
    }

    var isEmpty: Bool { lock.withLock { windows.isEmpty } }

    /// Screen lock and switching to another user: tier A closes, B and C stay.
    static let screenLockNotifications: [Notification.Name] = [
        // Not display sleep: the screen lock that follows it (when a password is required) closes
        // the window anyway, and display sleep alone would cost a prompt after every short pause.
        NSWorkspace.sessionDidResignActiveNotification, Notification.Name("com.apple.screenIsLocked"),
    ]

    /// Sleep, logout and power off: every window closes.
    static let endNotifications: [Notification.Name] = [
        NSWorkspace.willSleepNotification, Notification.Name("com.apple.logoutContinued"), NSWorkspace.willPowerOffNotification,
    ]

    static let lockNotifications = screenLockNotifications + endNotifications

    /// Closes the windows of `tiers` when any of `names` is posted on `center`.
    func closeOn(_ names: [Notification.Name] = WindowStore.lockNotifications, center: NotificationCenter,
                 tiers: Set<Tier> = Set(Tier.allCases)) {
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.close(tiers: tiers) }
            observers.append((center, token))
        }
    }

    /// The agent's wiring: a screen lock closes tier A, an end of the session closes everything.
    func closeOnLockAndEnd(center: NotificationCenter) {
        closeOn(Self.screenLockNotifications, center: center, tiers: [.a])
        closeOn(Self.endNotifications, center: center)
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
