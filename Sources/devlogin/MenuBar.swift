import AppKit
import Combine
import ServiceManagement

/// The app keeps running after its window closes, as a lock in the menu bar: closed while
/// everything is locked, open (with the minutes left) while a window is open. Only the app
/// registers with LaunchServices; the agent never does, so Launchpad and the Dock always reach
/// this process.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarLock?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar = MenuBarLock()
        WatchCenter.shared.start()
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
        DispatchQueue.global(qos: .utility).async {
            let latest = Agent.unlockedWindows()
            DispatchQueue.main.async { [weak self] in
                self?.windows = latest
                self?.show()
            }
        }
    }

    private func show() {
        let locked = windows.isEmpty
        let alarm = WatchCenter.shared.needsAttention
        let image = MenuBarLock.icon(awake: !locked, alert: alarm)
        image.accessibilityDescription = (locked ? "Keyling: locked" : "Keyling: unlocked") + (alarm ? ", Watch has warnings" : "")
        item.button?.image = image
        item.button?.imagePosition = .imageLeading
        let closes = windows.values.compactMap { $0 }.max()
        item.button?.title = closes.map { " \(max(1, Int(ceil($0.timeIntervalSinceNow / 60))))m" } ?? ""
    }

    /// The little Keyling as a template image: eyes shut while locked, open while unlocked.
    /// With `alert` it is drawn in system red instead (not a template), until Jan opens Watch.
    static func icon(awake: Bool, alert: Bool = false) -> NSImage {
        let art = Sprites.menuBarArt(awake: awake).map(Array.init)
        let px: CGFloat = 1.125, width = CGFloat(art[0].count) * px, height = CGFloat(art.count) * px
        let image = NSImage(size: NSSize(width: width, height: 18), flipped: true) { _ in
            (alert ? NSColor.systemRed : NSColor.black).setFill()
            let top = (18 - height) / 2
            for (y, row) in art.enumerated() {
                for (x, c) in row.enumerated() where c == "K" {
                    NSRect(x: CGFloat(x) * px, y: top + CGFloat(y) * px, width: px, height: px).fill()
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
            menu.addItem(disabled("Locked · gh asks for Touch ID"))
        } else {
            let time = DateFormatter()
            time.timeStyle = .short
            for (id, closes) in windows.sorted(by: { $0.key < $1.key }) {
                menu.addItem(disabled(closes.map { "\(id) open · locks at \(time.string(from: $0)) if unused" } ?? "\(id) open"))
            }
            menu.addItem(action("Lock Now", #selector(lockNow)))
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
