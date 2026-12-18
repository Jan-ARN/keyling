import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// The app keeps running after its window closes, as Keyling in the menu bar (MenuBarGlyph). Only the app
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
    private var queue: [QueueEntry] = []
    private var shownGlyph: MenuBarGlyph?
    private var timer: Timer?
    private var watchSink: AnyCancellable?

    override init() {
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        // The fade between glyphs needs a layer to run on.
        item.button?.wantsLayer = true
        show()
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.poll() }
        // The icon turns red as soon as Watch raises an alert, not at the next poll.
        watchSink = WatchCenter.shared.$needsAttention.receive(on: RunLoop.main).sink { [weak self] _ in self?.show() }
    }

    /// Asks the agent off the main thread; no agent means nothing is unlocked.
    private func poll() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            Agent.keepRunning()
            let latest = Agent.approvals()
            let queue = QueueFile.load().entries
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                (grants, repos, self.queue) = (latest.grants, latest.repos, queue)
                show()
            }
        }
    }

    /// The parts that cost a file read (Claude Code's settings, the code folders) are read only
    /// when the menu opens.
    private func facts(forMenu: Bool) -> MenuBarFacts {
        let watch = WatchCenter.shared
        let settings = watch.snapshot.settings
        var facts = MenuBarFacts(grants: grants, repos: repos, queue: queue, unseenAlerts: watch.snapshot.unseenAlerts,
                                 needsAttention: watch.needsAttention,
                                 checksOff: WatchDetector.allCases.filter { $0 != .decoys && !settings.isOn($0) }.count,
                                 bannersPausedUntil: WatchSnooze.untilText(settings))
        guard forMenu else { return facts }
        facts.claudeMode = ClaudeCodeModeItem.currentMode()
        facts.codeFolders = CodeFolders.load()
        facts.startsAtLogin = SMAppService.mainApp.status == .enabled
        facts.updates = UpdateCenter.shared.menuEntries
        return facts
    }

    /// The icon alone, no text: the time left is in the tooltip and the menu.
    private func show() {
        guard let button = item.button else { return }
        let facts = facts(forMenu: false)
        let glyph = facts.glyph
        button.toolTip = facts.status
        if glyph != shownGlyph {
            if shownGlyph != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = button.layer {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.2
                layer.add(fade, forKey: "glyph")
            }
            button.image = glyph.image
            shownGlyph = glyph
        }
        button.image?.accessibilityDescription = facts.status
    }

    /// "3 h", "1 h 30 min": how long a grant has left.
    static func long(_ seconds: TimeInterval) -> String { WindowText.short(max(1, Int(ceil(seconds / 60)))) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for line in facts(forMenu: true).lines { menu.addItem(menuItem(line)) }
    }

    private func menuItem(_ line: MenuLine) -> NSMenuItem {
        switch line {
        case .separator: return .separator()
        case .header(let title): return .sectionHeader(title: title)
        case .row(let row):
            let item = NSMenuItem(title: row.title, action: row.action == nil ? nil : #selector(run(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = row.action.map(ActionBox.init)
            item.subtitle = row.subtitle
            item.image = row.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            item.state = row.isOn ? .on : .off
            if !row.submenu.isEmpty {
                let submenu = NSMenu()
                for line in row.submenu { submenu.addItem(menuItem(line)) }
                item.submenu = submenu
            }
            item.isEnabled = row.isEnabled
            return item
        }
    }

    /// MenuAction is a Swift enum with payloads; representedObject needs a class.
    private final class ActionBox {
        let action: MenuAction
        init(_ action: MenuAction) { self.action = action }
    }

    @objc private func run(_ sender: NSMenuItem) {
        guard let action = (sender.representedObject as? ActionBox)?.action else { return }
        switch action {
        case .approve(let ids): changeQueue(ids, approve: true)
        case .reject(let ids): changeQueue(ids, approve: false)
        case .lock(let id, let grantee): inBackground { Agent.lock(id: id, grantee: grantee) }
        case .lockAll: inBackground { Agent.lock() }
        case .askAgain(let id, let repo): inBackground { Agent.forget(id: id, repo: repo) }
        case .openWatch:
            WatchCenter.shared.open()
            show()
        case .markAllSeen:
            WatchCenter.shared.markAllSeen()
            show()
        case .openKeyling: openWindow()
        case .toggleLogin: toggleLogin()
        case .update(let checks):
            UpdateCenter.shared.showWindow()
            if checks { UpdateCenter.shared.check() }
        case .quit: NSApp.terminate(nil)
        }
    }

    private func inBackground(_ work: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            work()
            self?.poll()
        }
    }

    /// The agent asks for Touch ID; the results show in the menu and in the Keyling window.
    private func changeQueue(_ ids: [Int], approve: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failure: Error?
            do {
                if approve { _ = try Agent.approveQueued(ids) } else { try Agent.rejectQueued(ids) }
            } catch {
                failure = error
            }
            DispatchQueue.main.async {
                self?.poll()
                guard let failure, ExitKind.of(failure) != .needsUser else { return }
                let alert = NSAlert()
                alert.messageText = "The GitHub queue did not run"
                alert.informativeText = ExitKind.message(for: failure)
                alert.runModal()
            }
        }
    }

    /// Reopening the app through LaunchServices lets SwiftUI make a window when none is open.
    private func openWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }

    private func toggleLogin() {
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
}

