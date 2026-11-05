import AppKit
import Foundation
import IOKit.pwr_mgt

/// Unlock windows: a decrypted secret kept in the agent's memory after one Touch ID. Keyed by
/// (id, record digest), so a different record under the same id never reaches the value.
/// Each use extends a window; it ends after the idle time, at the hard cap, on screen lock,
/// sleep, logout or `devlogin lock`.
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

    func open(_ key: Key, value: String, idle: TimeInterval) {
        lock.withLock {
            windows = windows.filter { $0.key.id != key.id }
            let t = now()
            windows[key] = Window(value: value, opened: t, lastUse: t, idle: max(idle, 1))
        }
    }

    /// The value if the window is open, extending it. nil (and forgotten) once it has closed.
    func use(_ key: Key) -> String? {
        lock.withLock {
            guard var w = windows[key] else { return nil }
            let t = now()
            guard closesAt(w) > t else {
                windows[key] = nil
                return nil
            }
            w.lastUse = t
            windows[key] = w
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
    func closeAll() -> [String] {
        lock.withLock {
            let ids = Set(windows.keys.map(\.id)).sorted()
            windows.removeAll()
            return ids
        }
    }

    func sweep() {
        lock.withLock {
            let t = now()
            windows = windows.filter { closesAt($0.value) > t }
        }
    }

    var isEmpty: Bool { lock.withLock { windows.isEmpty } }

    static let lockNotifications: [Notification.Name] = [
        // Not display sleep: the screen lock that follows it (when a password is required) closes
        // the window anyway, and display sleep alone would cost a prompt after every short pause.
        NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
        Notification.Name("com.apple.screenIsLocked"),
        Notification.Name("com.apple.logoutContinued"), NSWorkspace.willPowerOffNotification,
    ]

    /// Closes every window when any of `names` is posted on `center`.
    func closeOn(_ names: [Notification.Name] = WindowStore.lockNotifications, center: NotificationCenter) {
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.closeAll() }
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
