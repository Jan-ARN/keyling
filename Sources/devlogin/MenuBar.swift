import AppKit
import Combine
import ServiceManagement

/// The app keeps running after its window closes, as Keyling in the menu bar: asleep while
/// everything is locked, awake (with the minutes left) while a window is open. Only the app
/// registers with LaunchServices; the agent never does, so Launchpad and the Dock always reach
/// this process.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarLock?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar = MenuBarLock()
        WatchCenter.shared.start()
        DiskSpaceNudge.start()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            DispatchQueue.main.async { AppDelegate.dockIconFollowsWindows(closing: closing) }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        }
        if LoginLaunch.wasLoginLaunch {
            DispatchQueue.main.async {
                for window in NSApp.windows where window.canBecomeMain { window.close() }
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        return true
    }

    /// No window: no Dock icon, only the menu bar lock.
    static func dockIconFollowsWindows(closing: NSWindow?) {
        let open = NSApp.windows.contains { $0 !== closing && $0.isVisible && $0.canBecomeMain }
        if !open { NSApp.setActivationPolicy(.accessory) }
    }
}

enum LoginLaunch {
    /// macOS marks the open event of an app it starts at login.
    static var wasLoginLaunch: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

final class MenuBarLock: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var windows: [String: Date?] = [:]
    private var timer: Timer?
    private var watchSink: AnyCancellable?

    override init() {
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        show()
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.poll() }
        // The icon turns red as soon as Watch raises an alert, not at the next poll.
        watchSink = WatchCenter.shared.$needsAttention.receive(on: RunLoop.main).sink { [weak self] _ in self?.show() }
    }

    /// Asks the agent off the main thread; no agent means nothing is unlocked.
    private func poll() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let latest = Agent.unlockedWindows()
            DispatchQueue.main.async { [weak self] in
                self?.windows = latest
                self?.show()
            }
        }
    }

    private func show() {
        let alarm = WatchCenter.shared.needsAttention
        let summary = MenuBarLock.summary(windows)
        let image = MenuBarLock.icon(awake: !windows.isEmpty, alert: alarm)
        image.accessibilityDescription = summary.spoken + (alarm ? ", Watch has warnings" : "")
        guard let button = item.button else { return }
        button.image = image
        button.imageHugsTitle = true
        // Locked: the icon alone, so the item keeps no trailing gap.
        button.imagePosition = summary.title.isEmpty ? .imageOnly : .imageLeading
        // A plain title keeps the bar's own text colour, highlight and tint.
        button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        button.title = summary.title
    }

    /// What the menu bar says next to the icon: nothing while locked, the soonest close time
    /// for one secret ("14m"), and the count in front for several ("3 · 9m").
    static func summary(_ windows: [String: Date?], now: Date = Date()) -> (title: String, spoken: String) {
        guard !windows.isEmpty else { return ("", "Keyling: locked") }
        let soonest = windows.values.compactMap { $0 }.min()
        let time = soonest.map { short($0.timeIntervalSince(now)) }
        let count = windows.count > 1 ? "\(windows.count)" : nil
        let title = [count, time].compactMap { $0 }.joined(separator: " · ")
        var spoken = "Keyling: \(windows.count) unlocked"
        if let soonest { spoken += ", next locks in \(long(soonest.timeIntervalSince(now)))" }
        return (title, spoken)
    }

    /// "14m" under an hour, "7h" above (proxy windows of tier B and C last 8 h).
    static func short(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(ceil(seconds / 60)))
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
    }

    static func long(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(ceil(seconds / 60)))
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// The little Keyling as a template image: eyes shut while locked, open while unlocked.
    /// With `alert` it is drawn in system red instead (not a template), until Jan opens Watch.
    /// One art pixel is one point on whole-point rows, so it stays crisp at 1x and 2x.
    static func icon(awake: Bool, alert: Bool = false) -> NSImage {
        let art = Sprites.menuBarArt(awake: awake).map(Array.init)
        let width = CGFloat(art.map(\.count).max() ?? 0), height = CGFloat(art.count), barHeight = height + 4
        let image = NSImage(size: NSSize(width: width, height: barHeight), flipped: true) { _ in
            (alert ? NSColor.systemRed : NSColor.black).setFill()
            let top = (barHeight - height) / 2
            for (y, row) in art.enumerated() {
                for (x, c) in row.enumerated() where c == "K" {
                    NSRect(x: CGFloat(x), y: top + CGFloat(y), width: 1, height: 1).fill()
                }
            }
            return true
        }
        image.isTemplate = !alert
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if windows.isEmpty {
            let locked = disabled("All Locked")
            locked.subtitle = "The next use asks for Touch ID"
            locked.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
            menu.addItem(locked)
        } else {
            menu.addItem(.sectionHeader(title: "Unlocked"))
            let time = DateFormatter()
            time.timeStyle = .short
            // Soonest to close first: that is the one Jan is most likely to care about.
            let sorted = windows.sorted { ($0.value ?? .distantFuture, $0.key) < ($1.value ?? .distantFuture, $1.key) }
            for (id, closes) in sorted {
                let lock = action("Lock \(id)", #selector(lockOne(_:)))
                lock.representedObject = id
                lock.image = NSImage(systemSymbolName: "lock.open", accessibilityDescription: nil)
                lock.subtitle = closes.map {
                    "\(MenuBarLock.long($0.timeIntervalSinceNow)) left if unused · until \(time.string(from: $0))"
                } ?? "Open"
                menu.addItem(lock)
            }
            if windows.count > 1 {
                let all = action("Lock All", #selector(lockNow))
                all.image = NSImage(systemSymbolName: "lock", accessibilityDescription: nil)
                menu.addItem(all)
            }
        }
        menu.addItem(.separator())
        let watch = WatchCenter.shared
        menu.addItem(disabled("Watch · \(watch.summary)"))
        for detector in WatchDetector.allCases where !watch.snapshot.settings.isOn(detector) {
            menu.addItem(disabled("Watch: \(detector.title) is off"))
        }
        menu.addItem(action("Open Watch…", #selector(openWatch)))
        if watch.snapshot.unseenAlerts > 0 { menu.addItem(action("Mark All Seen", #selector(markAllSeen))) }
        menu.addItem(.separator())
        menu.addItem(action("Open Keyling", #selector(openWindow)))
        let login = action("Start at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(action("Quit Keyling", #selector(quit)))
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func lockOne(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Agent.lock(id: id)
            self?.poll()
        }
    }

    @objc private func lockNow() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Agent.lock()
            self?.poll()
        }
    }

    /// Reopening the app through LaunchServices lets SwiftUI make a window when none is open.
    @objc private func openWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func openWatch() {
        WatchCenter.shared.open()
        show()
    }

    @objc private func markAllSeen() {
        WatchCenter.shared.markAllSeen()
        show()
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Start at Login did not change"
            alert.informativeText = "\(error.localizedDescription)\nYou can also add Keyling in System Settings → General → Login Items."
            alert.runModal()
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
