import AppKit
import Foundation
import UserNotifications

/// Where Watch keeps its files. Tests pass a temporary folder.
struct WatchPaths {
    var folder: String
    var events: String { folder + "/watch-events.json" }
    var baseline: String { folder + "/watch-baseline.json" }
    var allowlist: String { folder + "/watch-allowlist.json" }
    var settings: String { folder + "/watch-settings.json" }
    var unlockNotices: String { folder + "/" + UnlockNotice.fileName }

    static var support: WatchPaths { WatchPaths(folder: Support.folder.path) }
}

protocol WatchNotifier {
    func post(title: String, body: String)
    func post(title: String, body: String, actions: UnlockActions)
}

extension WatchNotifier {
    func post(title: String, body: String, actions: UnlockActions) { post(title: title, body: body) }
}

/// UserNotifications in the bundled app; a log line where there is no bundle (tests, DEBUG binary).
final class SystemWatchNotifier: NSObject, WatchNotifier, UNUserNotificationCenterDelegate {
    private var bundled: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    func start() {
        guard bundled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let lock = UNNotificationAction(identifier: UnlockActions.lockAction, title: "Lock", options: [])
        let stop = UNNotificationAction(identifier: UnlockActions.stopAction, title: "Lock & Stop App", options: [.destructive])
        center.setNotificationCategories([UNNotificationCategory(identifier: UnlockActions.category, actions: [lock, stop],
                                                                 intentIdentifiers: [])])
    }

    func post(title: String, body: String, actions: UnlockActions) {
        guard bundled else { return AgentNotify.log("\(title): \(body)") }
        let content = UNMutableNotificationContent()
        content.title = PromptText.clean(title, cap: 80)
        content.body = PromptText.clean(body)
        content.sound = .default
        content.categoryIdentifier = UnlockActions.category
        content.userInfo = actions.userInfo
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func post(title: String, body: String) {
        guard bundled else { return AgentNotify.log("\(title): \(body)") }
        let content = UNMutableNotificationContent()
        content.title = PromptText.clean(title, cap: 80)
        content.body = PromptText.clean(body)
        content.sound = .default
        content.userInfo = ["watch": true]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let actions = UnlockActions(userInfo: info),
           [UnlockActions.lockAction, UnlockActions.stopAction].contains(response.actionIdentifier) {
            let stop = response.actionIdentifier == UnlockActions.stopAction
            DispatchQueue.global(qos: .userInitiated).async {
                Agent.lock(id: actions.id)
                let stopped = stop && UnlockActions.stop(pid: actions.pid, program: actions.program)
                let what = stopped ? "Locked \(actions.id) and stopped \(actions.program ?? "the app")"
                    : stop ? "Locked \(actions.id); the app had already quit" : "Locked \(actions.id)"
                AgentNotify.log(what)
                DispatchQueue.main.async { self.post(title: "Keyling", body: what) }
            }
        } else if info["watch"] != nil {
            DispatchQueue.main.async { WatchCenter.shared.open() }
        }
        completionHandler()
    }
}

/// The background half of Watch. Everything runs on one serial utility queue; only the published
/// snapshot hops to the main thread.
final class Watcher {
    struct Snapshot {
        var events: [WatchEvent] = []
        var unseenAlerts = 0
        var switches: [WatchSwitch: WatchSwitchState] = [:]
        var lastChecked: [WatchDetector: Date] = [:]
        var settings = WatchSettings()
        var rules: [WatchRule] = []
        var canInspectWindows = true
    }

    let queue = DispatchQueue(label: "keyling.watch", qos: .utility)
    private let paths: WatchPaths
    private let processes: WatchProcessSource
    private let processScanner: WatchProcessScanner
    private let windowScanner: WatchWindowScanner
    private let windowSource: WatchWindowSource
    private let files: WatchFileSource
    private let runner: WatchCommandRunner
    private let notifier: WatchNotifier
    private let home: String
    private let publish: (Snapshot) -> Void

    private var log = WatchEventLog()
    private var baseline = WatchBaseline()
    private var rules: [WatchRule] = []
    private var settings = WatchSettings()
    private var switches: [WatchSwitch: WatchSwitchState] = [:]
    private var lastChecked: [WatchDetector: Date] = [:]
    private var rcSignature: [String] = []
    private var timers: [DispatchSourceTimer] = []
    private var folderStream: WatchFolderStream?
    private var forkWatch: WatchForkWatch?
    private var lastBurst = Date.distantPast
    private var burstPending = false

    init(paths: WatchPaths, processes: WatchProcessSource = SystemProcessSource(), windows: WatchWindowSource = SystemWindowSource(),
         files: WatchFileSource = SystemFileSource(), runner: WatchCommandRunner = SystemCommandRunner(),
         notifier: WatchNotifier, home: String = Home.path, publish: @escaping (Snapshot) -> Void) {
        self.paths = paths
        self.processes = processes
        self.processScanner = WatchProcessScanner(source: processes, home: home)
        self.windowSource = windows
        self.windowScanner = WatchWindowScanner(windows: windows, processes: processes)
        self.files = files
        self.runner = runner
        self.notifier = notifier
        self.home = home
        self.publish = publish
    }

    // MARK: Start

    func start() {
        queue.async { [self] in
            load()
            checkAutostart(silent: !baseline.recorded)
            checkSwitches()
            baseline.recorded = true
            WatchFiles.save(baseline, to: paths.baseline)
            rcSignature = WatchStat.signature(WatchAutostart.rcFiles(home: home))
            scanProcesses()
            every(2, leeway: 0.5) { [weak self] in self?.scanProcesses() }
            every(2, leeway: 0.5) { [weak self] in self?.readUnlockNotices() }
            every(10, leeway: 2) { [weak self] in self?.pollStartupFiles() }
            every(300, leeway: 30) { [weak self] in self?.checkAutostart(silent: false) }
            every(600, leeway: 60) { [weak self] in self?.checkSwitches() }
            folderStream = WatchFolderStream(paths: WatchAutostart.launchDirs(home: home) + [WatchAutostart.btmDir(home: home)], queue: queue) { [weak self] in
                self?.checkAutostart(silent: false)
            }
            forkWatch = WatchForkWatch(queue: queue) { [weak self] in self?.burst() }
            push()
        }
    }

    private func every(_ seconds: Double, leeway: Double, _ work: @escaping () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(Int(leeway * 1000)))
        timer.setEventHandler(handler: work)
        timer.resume()
        timers.append(timer)
    }

    private func load() {
        log = WatchFiles.load(WatchEventLog.self, from: paths.events) ?? WatchEventLog()
        baseline = WatchFiles.load(WatchBaseline.self, from: paths.baseline) ?? WatchBaseline()
        settings = WatchFiles.load(WatchSettings.self, from: paths.settings) ?? WatchSettings()
        if let saved = WatchFiles.load([WatchRule].self, from: paths.allowlist) {
            rules = saved
        } else {
            rules = WatchAllowlist.defaults(home: home)
            WatchFiles.save(rules, to: paths.allowlist)
        }
    }

    // MARK: Scans

    /// Process table and windows, every 2 s (and in short bursts after a watched script forks).
    func scanProcesses() {
        let watchesProcesses = [WatchDetector.passwordPrompts, .keychain, .scanners, .cookies].contains(where: settings.isOn)
        guard watchesProcesses else { return }
        // The scan also refreshes the table the window check uses.
        let findings = processScanner.scan(enabled: settings.isOn)
        let now = Date()
        for d in [WatchDetector.keychain, .scanners, .cookies] where settings.isOn(d) { lastChecked[d] = now }
        for f in findings where !WatchAllowlist.allows(rules, f.subject) {
            record(WatchEvent(date: now, detector: f.detector, severity: f.severity, title: f.title, detail: f.detail,
                              process: f.process, suggestedRule: f.suggested))
        }
        if settings.isOn(.passwordPrompts) {
            lastChecked[.passwordPrompts] = now
            let table = processScanner.table
            let byPid = Dictionary(table.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
            for owner in windowScanner.scan(now: now, table: table, chainOf: { self.processScanner.chain(of: $0, byPid: byPid) })
            where !WatchAllowlist.allows(rules, owner.subject) {
                record(WatchEvent(date: now, detector: .passwordPrompts, severity: .alert,
                                  title: "\(owner.process.name) is asking for a password",
                                  detail: "\(owner.reason ?? "It is not an app that should ask"). Probably fake. Don't type your password.",
                                  process: owner.process,
                                  suggestedRule: owner.suggestedRule))
            }
        }
        forkWatch?.watch(processScanner.runnerPids)
        push()
    }

    /// `security` runs for a few milliseconds; a fork in a watched script triggers a quick extra scan
    /// (10 ms after a quiet spell, at most 5 per second).
    private func burst() {
        guard !burstPending else { return }
        burstPending = true
        let wait = max(0.01, 0.2 - Date().timeIntervalSince(lastBurst))
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            burstPending = false
            lastBurst = Date()
            let before = processScanner.runnerPids
            let findings = [WatchDetector.keychain, .scanners, .cookies].contains(where: settings.isOn) ? processScanner.scan(enabled: settings.isOn) : []
            // A new shell (Claude Code's `zsh -c …`) is watched from now on; look once more right away,
            // since its own child may already be running.
            if !processScanner.runnerPids.subtracting(before).isEmpty {
                queue.asyncAfter(deadline: .now() + 0.03) { [weak self] in self?.followUp() }
            }
            for f in findings where !WatchAllowlist.allows(rules, f.subject) {
                record(WatchEvent(date: Date(), detector: f.detector, severity: f.severity, title: f.title, detail: f.detail,
                                  process: f.process, suggestedRule: f.suggested))
            }
            forkWatch?.watch(processScanner.runnerPids)
            if !findings.isEmpty { push() }
        }
    }

    private func followUp() {
        let findings = processScanner.scan(enabled: settings.isOn)
        for f in findings where !WatchAllowlist.allows(rules, f.subject) {
            record(WatchEvent(date: Date(), detector: f.detector, severity: f.severity, title: f.title, detail: f.detail,
                              process: f.process, suggestedRule: f.suggested))
        }
        forkWatch?.watch(processScanner.runnerPids)
        if !findings.isEmpty { push() }
    }

    private func pollStartupFiles() {
        let now = WatchStat.signature(WatchAutostart.rcFiles(home: home))
        if now != rcSignature {
            rcSignature = now
            checkAutostart(silent: false)
        }
    }

    /// Lines the agent left in the inbox: each is a new caller of an open unlock. Read even when
    /// the check is off, so the inbox stays empty; only fresh lines notify.
    func readUnlockNotices() {
        let lines = UnlockNotice.take(from: paths.unlockNotices)
        guard settings.isOn(.unlockUse) else { return }
        let first = lastChecked[.unlockUse] == nil
        lastChecked[.unlockUse] = Date()
        for line in lines {
            let event = UnlockNotice.event(for: line)
            record(event, notify: false)
            if Date().timeIntervalSince(line.date) < UnlockNotice.freshFor {
                notifier.post(title: "Keyling Watch", body: Self.notification(for: event),
                              actions: UnlockActions(id: PromptText.clean(line.id, cap: 40), pid: line.pid,
                                                     program: line.program.map { PromptText.clean($0, cap: 40) }))
            }
        }
        if first || !lines.isEmpty { push() }
    }

    func checkAutostart(silent: Bool) {
        guard settings.isOn(.autostart) else { return }
        let crontab = WatchAutostart.readCrontab(runner)
        var (current, text, scope) = WatchAutostart.collect(files: files, home: home, crontab: crontab)
        if crontab == nil { // couldn't read it: keep what we had
            current[WatchAutostart.crontabKey] = nil
            let base = scope
            scope = { $0 != WatchAutostart.crontabKey && base($0) }
        }
        let result = WatchAutostart.diff(old: baseline.files, current: current, textPaths: text, scope: scope)
        baseline.files = result.files
        WatchFiles.save(baseline, to: paths.baseline)
        lastChecked[.autostart] = Date()
        if !silent {
            for change in result.changes {
                let subject = WatchSubject(detector: .autostart, program: change.path, fileHash: change.hash)
                if WatchAllowlist.allows(rules, subject) { continue }
                let d = WatchAutostart.describe(change)
                record(WatchEvent(date: Date(), detector: .autostart, severity: d.severity, title: d.title, detail: d.detail,
                                  file: change.path == WatchAutostart.crontabKey ? nil : change.path,
                                  suggestedRule: change.kind == .removed ? nil
                                      : WatchRule(detector: .autostart, program: change.path, fileHash: change.hash, note: "change I made")))
            }
        }
        push()
    }

    func checkSwitches() {
        guard settings.isOn(.switches) else { return }
        let now = WatchSwitch.readAll(runner, files: files)
        for (_, severity, title, detail) in WatchSwitch.changes(old: baseline.switches, new: now) {
            record(WatchEvent(date: Date(), detector: .switches, severity: severity, title: title, detail: detail))
        }
        for (s, state) in now where state != .unknown { baseline.switches[s.rawValue] = state }
        switches = now
        WatchFiles.save(baseline, to: paths.baseline)
        lastChecked[.switches] = Date()
        push()
    }

    // MARK: Events

    /// Alerts notify when they are new. An unlock notice notifies even when it joins an earlier
    /// event: the agent already sends each caller once per window.
    private func record(_ event: WatchEvent, notify: Bool = true) {
        var event = event
        event.title = WatchRedact.text(event.title)
        event.detail = WatchRedact.text(event.detail)
        let isNew = log.add(event)
        let isNotice = event.detector == .unlockUse
        guard isNew || isNotice else { return }
        WatchFiles.save(log, to: paths.events)
        if notify, isNotice || event.severity == .alert { notifier.post(title: "Keyling Watch", body: Self.notification(for: event)) }
    }

    static func notification(for e: WatchEvent) -> String {
        let name = e.process?.name ?? ""
        switch e.detector {
        case .passwordPrompts: return "\(name) is asking for a password. Probably fake. Don't type your password. Open Keyling to see details."
        case .keychain: return "\(e.title). If you didn't start this, open Keyling to see details."
        case .autostart: return "\(e.title). If you didn't install something, open Keyling to see details."
        case .switches: return "\(e.title). If you didn't change this, open Keyling to see details."
        case .scanners: return "\(e.title). If you didn't start it, open Keyling to see details."
        case .cookies: return "\(e.title). If you didn't start it, open Keyling to see details."
        case .unlockUse: return "\(e.title). If you don't know it, lock it from the menu bar."
        }
    }

    private func push() {
        let snapshot = Snapshot(events: log.events.reversed(), unseenAlerts: log.unseenAlerts, switches: switches,
                                lastChecked: lastChecked, settings: settings, rules: rules, canInspectWindows: windowSource.canInspect)
        publish(snapshot)
    }

    // MARK: Actions from the UI

    func markSeen(_ id: UUID?) {
        queue.async { [self] in
            log.markSeen(id)
            WatchFiles.save(log, to: paths.events)
            push()
        }
    }

    func allow(_ event: WatchEvent) {
        queue.async { [self] in
            if let rule = event.suggestedRule, !rules.contains(where: { $0.detector == rule.detector && $0.summary == rule.summary }) {
                rules.append(rule)
                WatchFiles.save(rules, to: paths.allowlist)
            }
            log.markSeen(event.id)
            WatchFiles.save(log, to: paths.events)
            push()
        }
    }

    func removeRule(_ id: UUID) {
        queue.async { [self] in
            rules.removeAll { $0.id == id }
            WatchFiles.save(rules, to: paths.allowlist)
            push()
        }
    }

    func setDetector(_ d: WatchDetector, on: Bool) {
        queue.async { [self] in
            if on { settings.off.remove(d) } else { settings.off.insert(d) }
            WatchFiles.save(settings, to: paths.settings)
            if on && d == .autostart { checkAutostart(silent: false) }
            if on && d == .switches { checkSwitches() }
            push()
        }
    }

    func clear() {
        queue.async { [self] in
            log = WatchEventLog()
            WatchFiles.save(log, to: paths.events)
            push()
        }
    }

    /// Kills the process only if it is still the same one (pid and start time), so a reused pid is safe.
    func stop(_ process: WatchProcess, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            let alive = processes.list().first { $0.pid == process.pid && $0.started == process.started }
            let ok = alive != nil && kill(process.pid, SIGKILL) == 0
            DispatchQueue.main.async { completion(ok) }
        }
    }

}

private func keventPoll(_ kq: Int32, _ events: inout [kevent], _ timeout: inout timespec) -> Int32 {
    kevent(kq, nil, 0, &events, Int32(events.count), &timeout)
}

private func keventChange(_ kq: Int32, _ change: inout kevent) -> Int32 {
    kevent(kq, &change, 1, nil, 0, nil)
}

/// kqueue NOTE_FORK/NOTE_EXEC on script runners and shells. The 2 s poll misses commands that live
/// for milliseconds (`security -w`); a fork in one of these triggers a quick extra scan.
final class WatchForkWatch {
    private let kq: Int32
    private var source: DispatchSourceRead?
    private var watched = Set<Int32>()

    init?(queue: DispatchQueue, onFork: @escaping () -> Void) {
        kq = kqueue()
        guard kq >= 0 else { return nil }
        let source = DispatchSource.makeReadSource(fileDescriptor: kq, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var events = Array(repeating: Darwin.kevent(), count: 64)
            var zero = timespec(tv_sec: 0, tv_nsec: 0)
            let n = keventPoll(kq, &events, &zero)
            var forked = false
            for e in events.prefix(max(0, Int(n))) {
                if e.fflags & UInt32(truncatingIfNeeded: NOTE_EXIT) != 0 { watched.remove(Int32(e.ident)) } else { forked = true }
            }
            if forked { onFork() }
        }
        source.resume()
        self.source = source
    }

    deinit {
        source?.cancel()
        close(kq)
    }

    func watch(_ pids: Set<Int32>) {
        let flags = UInt32(truncatingIfNeeded: NOTE_FORK) | UInt32(truncatingIfNeeded: NOTE_EXEC) | UInt32(truncatingIfNeeded: NOTE_EXIT)
        for pid in pids.subtracting(watched).prefix(2000) {
            var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_CLEAR), fflags: flags, data: 0, udata: nil)
            if keventChange(kq, &change) == 0 { watched.insert(pid) }
        }
        // Pids no longer of interest: drop them (a dead pid's filter is removed by the kernel).
        for pid in watched.subtracting(pids) {
            var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_DELETE), fflags: 0, data: 0, udata: nil)
            _ = keventChange(kq, &change)
            watched.remove(pid)
        }
    }
}

/// The main-thread face of Watch, for the menu bar and the Security screen.
final class WatchCenter: ObservableObject {
    static let shared = WatchCenter()

    @Published private(set) var snapshot = Watcher.Snapshot()
    /// Bumped when the menu or a notification asks to show the Security screen.
    @Published var openRequests = 0
    /// Red menu bar icon: an unseen alert arrived after Jan last opened the Security screen.
    @Published private(set) var needsAttention = false

    private(set) var watcher: Watcher?
    private let notifier = SystemWatchNotifier()
    private var lastOpened = Date.distantPast

    func start() {
        guard watcher == nil else { return }
        notifier.start()
        let watcher = Watcher(paths: .support, notifier: notifier) { snapshot in
            DispatchQueue.main.async { WatchCenter.shared.update(snapshot) }
        }
        self.watcher = watcher
        try? Support.ensureFolder()
        watcher.start()
    }

    #if DEBUG
    /// Render tests show fixed events without starting Watch.
    func preview(_ s: Watcher.Snapshot) { update(s) }
    #endif

    private func update(_ s: Watcher.Snapshot) {
        snapshot = s
        needsAttention = s.events.contains { $0.severity == .alert && !$0.seen && ($0.lastDate ?? $0.date) > lastOpened }
    }

    /// Jan looked: the icon goes back to normal (events stay unseen until handled).
    func acknowledge() {
        lastOpened = Date()
        needsAttention = false
    }

    func open() {
        acknowledge()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
        }
        openRequests += 1
    }

    func markAllSeen() {
        acknowledge()
        watcher?.markSeen(nil)
    }

    var summary: String {
        let n = snapshot.unseenAlerts
        return n == 0 ? "All quiet" : n == 1 ? "1 warning" : "\(n) warnings"
    }
}
