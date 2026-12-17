import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// The app keeps running after its window closes, as Keyling in the menu bar: a solid shield while
/// everything is locked, an outline (with the time left) while any caller holds a grant. Only the app
/// registers with LaunchServices; the agent never does, so Launchpad and the Dock always reach
/// this process.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarLock?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar = MenuBarLock()
        WatchCenter.shared.start()
        WatchCenter.shared.refreshPermission()
        AddOns.start()
        UpdateCenter.shared.start()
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
    private var grants: [GrantInfo] = []
    private var repos: [RepoApproval] = []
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
            let latest = Agent.approvals()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                (grants, repos) = (latest.grants, latest.repos)
                show()
            }
        }
    }

    private func show() {
        let alarm = WatchCenter.shared.needsAttention
        let summary = MenuBarLock.summary(grants)
        let image = MenuBarLock.icon(awake: !grants.isEmpty, alert: alarm)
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

    /// What the menu bar says next to the icon: nothing while locked, the soonest end for one
    /// grant ("14m"), and the count in front for several ("3 · 9m").
    static func summary(_ grants: [GrantInfo], now: Date = Date()) -> (title: String, spoken: String) {
        guard let soonest = grants.map(\.until).min() else { return ("", "Keyling: locked") }
        let count = grants.count > 1 ? "\(grants.count)" : nil
        let title = [count, short(soonest.timeIntervalSince(now))].compactMap { $0 }.joined(separator: " · ")
        let spoken = "Keyling: \(grants.count) unlocked, next locks in \(long(soonest.timeIntervalSince(now))) at most"
        return (title, spoken)
    }

    /// "14m" under an hour, "7h" above (agents' grants last up to 8 h).
    static func short(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(ceil(seconds / 60)))
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
    }

    static func long(_ seconds: TimeInterval) -> String { WindowText.short(max(1, Int(ceil(seconds / 60)))) }

    /// The Volt shield, 18 points: solid with a keyhole while locked, an outline while unlocked, and
    /// with Watch's alert a notched shield with "!" and a badge, drawn in system red instead of as a
    /// template until the user opens Watch. The three differ in shape, not only in colour.
    static func icon(awake: Bool, alert: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setFillColor((alert ? NSColor.systemRed : NSColor.black).cgColor)
            if alert {
                ctx.addPath(ShieldGlyph.alert)
                ctx.fillPath(using: .evenOdd)
                ctx.fillEllipse(in: CGRect(x: 15 - 2.4, y: 3.2 - 2.4, width: 4.8, height: 4.8))
            } else if awake {
                ctx.addPath(ShieldGlyph.outline)
                ctx.setStrokeColor(NSColor.black.cgColor)
                ctx.setLineWidth(1.5)
                ctx.setLineJoin(.round)
                ctx.strokePath()
                ctx.addPath(ShieldGlyph.keyhole)
                ctx.fillPath()
            } else {
                ctx.addPath(ShieldGlyph.solid)
                ctx.addPath(ShieldGlyph.keyhole)
                ctx.fillPath(using: .evenOdd)
            }
            return true
        }
        image.isTemplate = !alert
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if grants.isEmpty {
            let locked = disabled("All Locked")
            locked.subtitle = "Each caller's first use asks for Touch ID"
            locked.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
            menu.addItem(locked)
        } else {
            menu.addItem(.sectionHeader(title: "Unlocked"))
            for grant in grants {
                let lock = action("Lock \(grant.id) · \(grant.label)", #selector(lockOne(_:)))
                lock.representedObject = grant
                lock.image = NSImage(systemSymbolName: "lock.open", accessibilityDescription: nil)
                lock.subtitle = MenuBarLock.grantLine(grant)
                menu.addItem(lock)
            }
            if grants.count > 1 {
                let all = action("Lock All", #selector(lockNow))
                all.image = NSImage(systemSymbolName: "lock", accessibilityDescription: nil)
                menu.addItem(all)
            }
        }
        if !repos.isEmpty {
            menu.addItem(.sectionHeader(title: "Claude Code May Write To"))
            for approval in repos {
                let forget = action("Ask Again for \(approval.repo)", #selector(forgetRepo(_:)))
                forget.representedObject = approval
                forget.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
                forget.subtitle = MenuBarLock.approvalLine(approval)
                menu.addItem(forget)
            }
        }
        menu.addItem(.separator())
        menu.addItem(ClaudeCodeModeItem.make())
        let watch = WatchCenter.shared
        menu.addItem(disabled("Watch · \(watch.summary)"))
        for detector in WatchDetector.allCases where detector != .decoys && !watch.snapshot.settings.isOn(detector) {
            menu.addItem(disabled("Watch: \(detector.title) is off"))
        }
        menu.addItem(action("Open Watch…", #selector(openWatch)))
        if watch.snapshot.unseenAlerts > 0 { menu.addItem(action("Mark All Seen", #selector(markAllSeen))) }
        menu.addItem(.separator())
        menu.addItem(action("Open Keyling", #selector(openWindow)))
        let login = action("Start at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        UpdateCenter.shared.addMenuItems(to: menu)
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

    /// "since 10:42 · ends by 18:42 at the latest".
    static func grantLine(_ grant: GrantInfo) -> String {
        let time = DateFormatter()
        time.timeStyle = .short
        return "since \(time.string(from: grant.since)) · ends by \(time.string(from: grant.until)) at the latest"
    }

    /// "gh · approved 10:42 · until 22:42".
    static func approvalLine(_ approval: RepoApproval) -> String {
        let time = DateFormatter()
        time.timeStyle = .short
        return "\(approval.id) · approved \(time.string(from: approval.since)) · until \(time.string(from: approval.until))"
    }

    @objc private func forgetRepo(_ sender: NSMenuItem) {
        guard let approval = sender.representedObject as? RepoApproval else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Agent.forget(id: approval.id, repo: approval.repo)
            self?.poll()
        }
    }

    @objc private func lockOne(_ sender: NSMenuItem) {
        guard let grant = sender.representedObject as? GrantInfo else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Agent.lock(id: grant.id, grantee: grant.grantee)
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

/// The menu-bar shield's paths, in the design's 18-point space (y down).
private enum ShieldGlyph {
    static let solid = path("M9 1.5 15 3.8V8.6C15 12.4 12.4 15 9 16.5 5.6 15 3 12.4 3 8.6V3.8Z")
    static let outline = path("M9 2.3 14.25 4.3V8.6C14.25 11.9 12 14.2 9 15.6 6 14.2 3.75 11.9 3.75 8.6V4.3Z")
    static let keyhole = path("M10 9.1V12H8V9.1A1.8 1.8 0 1 1 10 9.1Z")
    /// Notched where the badge sits, with the "!" cut out.
    static let alert = path("M9 1.5 11.3 2.4A4 4 0 0 0 15 8.1V8.6C15 12.4 12.4 15 9 16.5 5.6 15 3 12.4 3 8.6V3.8ZM8 4.5H10V10H8ZM9 11.5A1 1 0 1 0 9 13.5 1 1 0 1 0 9 11.5Z")

    private static func path(_ d: String) -> CGPath { ((try? SVGPath.parse(d)) ?? Path()).cgPath }
}
