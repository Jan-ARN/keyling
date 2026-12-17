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
    var decoys: String { folder + "/" + WatchDecoys.fileName }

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
    /// UNUserNotificationCenter needs an app bundle; it throws in tests and the bare DEBUG binary.
    static var bundled: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }
    private var bundled: Bool { Self.bundled }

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
        // No sound: a new caller on an open unlock is worth a glance, not an interruption.
        deliver(title: title, body: body, sound: false, category: UnlockActions.category, userInfo: actions.userInfo)
    }

    func post(title: String, body: String) {
        deliver(title: title, body: body, userInfo: ["watch": true])
    }

    /// A banner that opens the app rather than Watch (a finished release).
    func postPlain(title: String, body: String) {
        deliver(title: title, body: body)
    }

    /// `didReceive` routes a tap by `userInfo`, and `willPresent` stays silent when there is no sound.
    private func deliver(title: String, body: String, sound: Bool = true, category: String? = nil,
                         userInfo: [AnyHashable: Any] = [:]) {
        guard bundled else { return AgentNotify.log("\(title): \(body)") }
        let content = UNMutableNotificationContent()
        content.title = PromptText.clean(title, cap: 80)
        content.body = PromptText.clean(body)
        if sound { content.sound = .default }
        if let category { content.categoryIdentifier = category }
        content.userInfo = userInfo
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.sound == nil ? [.banner, .list] : [.banner, .sound, .list])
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
        } else {
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate()
            }
        }
        completionHandler()
    }
}

/// The background half of Watch. Everything runs on one serial utility queue; only the published
/// snapshot hops to the main thread.
final class Watcher {
    struct Snapshot: Equatable {
        var events: [WatchEvent] = []
        var switches: [WatchSwitch: WatchSwitchState] = [:]
        var lastChecked: [WatchDetector: Date] = [:]
        var settings = WatchSettings()
        var rules: [WatchRule] = []
        var canInspectWindows = true

        var unseenAlerts: Int { events.filter(\.isNew).count }

        /// Equal but for when each check last ran. The process scan moves those every 2 s.
        func differsOnlyInTimes(from other: Snapshot) -> Bool {
            var same = other
            same.lastChecked = lastChecked
            return same == self && Set(lastChecked.keys) == Set(other.lastChecked.keys)
        }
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
    /// A repo's skill that came with a clone or pull (`WatchSkillOrigin`) is no news.
    var skillCameFromRemote: (String) -> Bool = WatchSkillOrigin.cameFromRemote
    private var burstPending = false
    private var decoys: [WatchDecoys.Planted] {
        get { processScanner.decoys }
        set { processScanner.decoys = newValue }
    }
    private var decoysPlanted = Date.distantPast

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
            checkDevHooks(silent: baseline.devHooksRecorded != true)
            checkSwitches()
            baseline.recorded = true
            baseline.devHooksRecorded = true
            WatchFiles.save(baseline, to: paths.baseline)
            rcSignature = WatchStat.signature(WatchAutostart.rcFiles(home: home))
            devHookSignature = WatchStat.signature(WatchDevHooks.pollPaths(home: home))
            claudeJSONStat = WatchStat.signature([WatchDevHooks.claudeJSON(home: home)])
            claudeJSONMCP = WatchDevHooks.mcpSignature(files.read(WatchDevHooks.claudeJSON(home: home)))
            // Before the first scan, so the shells it finds are watched from the start, not from the next tick.
            forkWatch = WatchForkWatch(queue: queue) { [weak self] in self?.burst() }
            scanProcesses()
            every(2, leeway: 0.5) { [weak self] in self?.scanProcesses() }
            every(2, leeway: 0.5) { [weak self] in self?.readUnlockNotices() }
            updateDecoyTimer()
            every(10, leeway: 2) { [weak self] in self?.pollStartupFiles() }
            every(Self.fullPassSeconds, leeway: Self.fullPassLeeway) { [weak self] in
                self?.checkAutostart(silent: false)
                self?.checkDevHooks(silent: false) // repos: a git pull can bring a hook
            }
            every(600, leeway: 60) { [weak self] in self?.checkSwitches() }
            every(3600, leeway: 300) { [weak self] in self?.scanKeysIfDue() }
            queue.asyncAfter(deadline: .now() + 120) { [weak self] in self?.scanKeysIfDue() }
            folderStream = WatchFolderStream(paths: WatchAutostart.launchDirs(home: home) + [WatchAutostart.btmDir(home: home)], queue: queue) { [weak self] in
                self?.checkAutostart(silent: false)
            }
            push()
        }
    }

    static let fullPassSeconds: Double = 300
    static let fullPassLeeway: Double = 30

    private func every(_ seconds: Double, leeway: Double, _ work: @escaping () -> Void) {
        timers.append(timer(seconds, leeway: leeway, work))
    }

    private func timer(_ seconds: Double, leeway: Double, _ work: @escaping () -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(Int(leeway * 1000)))
        timer.setEventHandler(handler: work)
        timer.resume()
        return timer
    }

    private var decoyTimer: DispatchSourceTimer?
    var decoyTimerRunning: Bool { decoyTimer != nil }

    /// A wakeup every second costs battery; only planted decoys need it.
    private func updateDecoyTimer() {
        let wanted = settings.isOn(.decoys) && !decoys.isEmpty
        if wanted, decoyTimer == nil {
            decoyTimer = timer(1, leeway: 0.2) { [weak self] in self?.checkDecoys() }
        } else if !wanted, let running = decoyTimer {
            running.cancel()
            decoyTimer = nil
        }
    }

    private func load() {
        log = WatchFiles.load(WatchEventLog.self, from: paths.events) ?? WatchEventLog()
        baseline = WatchFiles.load(WatchBaseline.self, from: paths.baseline) ?? WatchBaseline()
        settings = WatchFiles.load(WatchSettings.self, from: paths.settings) ?? WatchSettings()
        settingsSignature = WatchStat.signature([paths.settings])
        decoys = WatchFiles.load([WatchDecoys.Planted].self, from: paths.decoys) ?? []
        if let saved = WatchFiles.load([WatchRule].self, from: paths.allowlist) {
            rules = saved
        } else {
            rules = WatchAllowlist.defaults(home: home)
            WatchFiles.save(rules, to: paths.allowlist)
        }
    }

    // MARK: Scans

    static let processDetectors: [WatchDetector] = [.keychain, .scanners, .cookies, .installs, .decoys]

    /// Process table and windows, every 2 s (and in short bursts after a watched script forks).
    func scanProcesses() {
        let watchesProcesses = ([.passwordPrompts] + Self.processDetectors).contains(where: settings.isOn)
        guard watchesProcesses else { return }
        defer { flushBanners() }
        // The scan also refreshes the table the window check uses.
        let findings = processScanner.scan(enabled: settings.isOn)
        let now = Date()
        for d in Self.processDetectors where settings.isOn(d) { lastChecked[d] = now }
        record(findings)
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
            // Most forks are gone again before this runs (`git` under a prompt, `sed` in a script).
            let findings = Self.processDetectors.contains(where: settings.isOn) && processScanner.hasNewProcess()
                ? processScanner.scan(enabled: settings.isOn) : []
            // A new shell (Claude Code's `zsh -c …`) is watched from now on; look once more right away,
            // since its own child may already be running.
            if !processScanner.runnerPids.subtracting(before).isEmpty {
                queue.asyncAfter(deadline: .now() + 0.03) { [weak self] in self?.followUp() }
            }
            record(findings)
            flushBanners()
            forkWatch?.watch(processScanner.runnerPids)
            if !findings.isEmpty { push() }
        }
    }

    private func followUp() {
        guard processScanner.hasNewProcess() else { return }
        let findings = processScanner.scan(enabled: settings.isOn)
        record(findings)
        flushBanners()
        forkWatch?.watch(processScanner.runnerPids)
        if !findings.isEmpty { push() }
    }

    /// `brew trust` entries typed in a terminal in the last 15 minutes: the trust.json change
    /// they cause is then info, not an alert.
    private var typedTrust: [String: Date] = [:]

    private func record(_ findings: [WatchProcessScanner.Finding]) {
        let now = Date()
        for f in findings {
            if f.detector == .installs, f.subject.verb == "trust", f.severity == .info {
                for name in f.subject.arguments.dropFirst(2) { typedTrust[name.lowercased()] = now }
            }
            guard !WatchAllowlist.allows(rules, f.subject) else { continue }
            let frozen = f.freeze.flatMap { kill($0.pid, SIGSTOP) == 0 ? $0 : nil }
            record(WatchEvent(date: now, detector: f.detector, severity: f.severity, title: f.title, detail: f.detail,
                              process: f.process, suggestedRule: f.suggested, frozen: frozen, critical: f.critical ? true : nil))
        }
    }

    private var devHookSignature: [String] = []

    /// Every second while decoys are on: a read moved a decoy's access time.
    private func checkDecoys() {
        guard settings.isOn(.decoys), !decoys.isEmpty else { return }
        let installed = WatchDecoys.takenOver(decoys, home: home)
        if !installed.isEmpty {
            WatchDecoys.remove(installed, home: home)
            decoys.removeAll(where: installed.contains)
            WatchFiles.save(decoys, to: paths.decoys)
            updateDecoyTimer()
        }
        let tripped = WatchDecoys.tripped(decoys, home: home)
        guard !tripped.isEmpty else { return }
        defer { for d in tripped { WatchDecoys.arm(home + "/" + d.path) } }
        guard Date().timeIntervalSince(decoysPlanted) > WatchDecoys.settleSeconds else { return }
        if let finding = processScanner.decoyReader(tripped) {
            record([finding])
        } else {
            let names = tripped.map { "~/" + $0.path }
            record(WatchEvent(date: Date(), detector: .decoys, severity: .alert,
                              title: "Something read a decoy: \(names[0])" + (names.count > 1 ? " and \(names.count - 1) more" : ""),
                              detail: "Keyling planted these fakes for stealers; nothing normal touches them. The program was gone before Keyling could pause it. Check what ran just now.",
                              file: home + "/" + tripped[0].path, critical: true))
        }
        flushBanners()
        push()
    }

    private func setDecoys(on: Bool) {
        if on {
            decoys += WatchDecoys.plant(home: home)
            decoysPlanted = Date()
        } else {
            WatchDecoys.remove(decoys, home: home)
            decoys = []
        }
        WatchFiles.save(decoys, to: paths.decoys)
        updateDecoyTimer()
    }

    func pollStartupFiles() {
        let now = WatchStat.signature(WatchAutostart.rcFiles(home: home))
        if now != rcSignature {
            rcSignature = now
            checkAutostart(silent: false)
        }
        let hooks = WatchStat.signature(WatchDevHooks.pollPaths(home: home))
        let mcpChanged = claudeJSONMCPChanged()
        if hooks != devHookSignature || mcpChanged {
            devHookSignature = hooks
            checkDevHooks(silent: false)
        }
    }

    private var claudeJSONStat: [String] = []
    private var claudeJSONMCP: String?
    /// Full dev-hook passes run, for tests.
    private(set) var devHookPasses = 0

    /// `~/.claude.json` changes all the time (counters, caches); only a change to its MCP servers
    /// is worth the full pass over every repo.
    private func claudeJSONMCPChanged() -> Bool {
        let path = WatchDevHooks.claudeJSON(home: home)
        let stat = WatchStat.signature([path])
        guard stat != claudeJSONStat else { return false }
        claudeJSONStat = stat
        let mcp = WatchDevHooks.mcpSignature(files.read(path))
        guard mcp != claudeJSONMCP else { return false }
        claudeJSONMCP = mcp
        return true
    }

    private var keyScanRunning = false

    /// Once a day, off the Watch queue: trufflehog takes minutes. A key not in the last report
    /// alerts once; `keyling scan` from a terminal also writes the report, so keys the user already saw
    /// there don't alert again.
    func scanKeysIfDue(now: Date = Date()) {
        guard settings.isOn(.plaintextKeys), !keyScanRunning, KeyScan.trufflehog() != nil else { return }
        let previous = KeyScan.loadReport()
        if let previous { lastChecked[.plaintextKeys] = previous.date }
        if let previous, now.timeIntervalSince(previous.date) < 24 * 3600 { return }
        keyScanRunning = true
        DispatchQueue.global(qos: .background).async { [weak self] in
            let located = Result { try KeyScan.scan() }
            self?.queue.async { [weak self] in
                guard let self else { return }
                keyScanRunning = false
                switch located {
                case .failure(let error):
                    // Tried today; try again tomorrow rather than every hour.
                    KeyScan.save(KeyScan.Report(date: Date(), findings: previous?.findings ?? [], error: "\(error)"))
                case .success(let found):
                    let report = KeyScan.report(found, denied: KeyScan.lastDenied)
                    KeyScan.save(report)
                    record(keyEvents(new: report, old: previous))
                    flushBanners()
                }
                lastChecked[.plaintextKeys] = Date()
                push()
            }
        }
    }

    private func record(_ events: [WatchEvent]) { for e in events { record(e) } }

    /// Keys that weren't in the last report: one alert for one key, one summary alert for several,
    /// so a noisy scan can't flood the list.
    func keyEvents(new: KeyScan.Report, old: KeyScan.Report?) -> [WatchEvent] {
        let known = Set(old?.findings.map(\.fingerprint) ?? [])
        let short = { (path: String) in Home.tilde(path, home: self.home) }
        let fresh = new.keys.filter { !known.contains($0.fingerprint) }
        if fresh.count > 1 {
            var kinds: [String: Int] = [:]
            for key in fresh { kinds[key.detector, default: 0] += 1 }
            let list = kinds.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
                .map { $0.value > 1 ? "\($0.value) \($0.key)" : $0.key }.joined(separator: ", ")
            let files = Set(fresh.flatMap { $0.places.map(\.file) })
            let first = fresh[0].places[0].file
            let inClaude = fresh.contains { $0.places.contains { KeyScan.isClaudeHistory($0.file, home: self.home) } }
            return [WatchEvent(date: new.date, detector: .plaintextKeys, severity: .alert,
                               title: "\(fresh.count) new keys saved in plain text",
                               detail: "\(list), in \(short(first))" + (files.count > 1 ? " and \(files.count - 1) other file\(files.count == 2 ? "" : "s")" : "")
                                   + ". Run `keyling scan` to list them. Rotate the real ones"
                                   + (inClaude ? ", then run `keyling scan --redact` to blank the copies in Claude Code's history." : ", then move them into Keyling."),
                               file: first)]
        }
        return fresh.map { key in
            let first = key.places[0]
            let more = key.places.count - 1
            let inClaude = key.places.contains { KeyScan.isClaudeHistory($0.file, home: self.home) }
            return WatchEvent(date: new.date, detector: .plaintextKeys, severity: .alert,
                              title: "\(key.detector) key saved in plain text",
                              detail: "In \(short(first.file)), line \(first.line)" + (more > 0 ? ", and \(more) other place\(more == 1 ? "" : "s")" : "")
                                  + " (key #\(key.fingerprint)). Rotate it if it is real"
                                  + (inClaude ? ", then run `keyling scan --redact` to blank the copies in Claude Code's history." : ", then move it into Keyling."),
                              file: first.file)
        }
    }

    /// Lines the agent left in the inbox: each is a new caller of an open unlock. Read even when
    /// the check is off, so the inbox stays empty; only fresh lines notify.
    /// Claude Code (signature-checked) running the secret's client through shells, and a command
    /// typed in a terminal, are recorded without a banner (`Line.routine`, set by the agent).
    /// Several fresh callers in one read make one banner, with the buttons for the first.
    func readUnlockNotices() {
        refreshSettings()
        let lines = UnlockNotice.take(from: paths.unlockNotices)
        guard settings.isOn(.unlockUse) else { return }
        let first = lastChecked[.unlockUse] == nil
        lastChecked[.unlockUse] = Date()
        var loud: [(UnlockNotice.Line, WatchEvent)] = []
        for line in lines {
            let event = UnlockNotice.event(for: line)
            record(event, notify: false)
            if Date().timeIntervalSince(line.date) < UnlockNotice.freshFor, line.routine != true { loud.append((line, event)) }
        }
        if let (line, _) = loud.first, settings.allows(.unlock) {
            let more = loud.count > 1 ? " (and \(loud.count - 1) more)" : ""
            notifier.post(title: "Keyling Watch", body: Self.unlockNotification(id: line.id) + more,
                          actions: UnlockActions(id: PromptText.clean(line.id, cap: 40), pid: line.pid,
                                                 program: line.program.map { PromptText.clean($0, cap: 40) }))
        }
        if first || !lines.isEmpty { push() }
    }

    private var settingsSignature: [String] = []

    /// Picks up a snooze (or other setting) a CLI wrote into watch-settings.json.
    private func refreshSettings() {
        let now = WatchStat.signature([paths.settings])
        guard now != settingsSignature else { return }
        let changed = !settingsSignature.isEmpty
        settingsSignature = now
        guard changed, let saved = WatchFiles.load(WatchSettings.self, from: paths.settings), saved != settings else { return }
        settings = saved
        push()
    }

    // MARK: Snooze

    /// Banners off until `until` (nil: on again). Events are still recorded; rank-3 alerts still show.
    func snooze(until: Date?) {
        queue.async { [self] in
            settings.snoozedUntil = until
            WatchFiles.save(settings, to: paths.settings)
            settingsSignature = WatchStat.signature([paths.settings])
            push()
        }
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
                                      : WatchRule(detector: .autostart, program: change.path, fileHash: change.hash, note: "change I made"),
                                  critical: WatchAutostart.deadMan(change).isEmpty ? nil : true))
            }
            flushBanners()
        }
        push()
    }

    /// Claude Code hooks and MCP servers, editor tasks and extensions, git and ssh config. Same
    /// baseline, switch and allowlist as autostart entries.
    func checkDevHooks(silent: Bool) {
        guard settings.isOn(.autostart) else { return }
        devHookPasses += 1
        let before = baseline
        let (current, scope) = WatchDevHooks.collect(files: files, home: home, codeRoots: CodeFolders.absolute(home: home))
        let result = WatchAutostart.diff(old: baseline.files, current: current, textPaths: Set(current.keys).union(baseline.files.keys.filter(scope)),
                                         scope: scope)
        baseline.files = result.files
        // Kinds added in a later version (extension keys, Homebrew) learn silently once.
        let quietKinds = (baseline.devHooksVersion ?? 1) < WatchDevHooks.baselineVersion ? WatchDevHooks.laterKinds : []
        baseline.devHooksVersion = WatchDevHooks.baselineVersion
        let binChanges = checkBrewBin(silent: silent || !quietKinds.isEmpty)
        if baseline != before { WatchFiles.save(baseline, to: paths.baseline) }
        guard !silent else { return }
        let now = Date()
        typedTrust = typedTrust.filter { now.timeIntervalSince($0.value) < 900 }
        var skills: [WatchAutostartChange] = []
        for change in result.changes {
            let kind = WatchDevHooks.kind(of: change.path)
            if quietKinds.contains(kind) { continue }
            // A baseline from before v6 has no pins: learn them without an alert.
            if !quietKinds.isEmpty, WatchDevHooks.onlyPinsChanged(change) { continue }
            // A worktree going away removes nothing that could run, and a removed skill runs nothing.
            // (Skills of a `git worktree add` checkout that only repeat its repo's drop out this way.)
            if change.kind == .removed, WatchDevHooks.isWorktree(change.path) || kind == .claudeSkill { continue }
            let subject = WatchSubject(detector: .autostart, program: change.path, fileHash: change.hash)
            if WatchAllowlist.allows(rules, subject) { continue }
            if kind == .claudeSkill {
                if !change.path.hasPrefix(home + "/.claude/"), skillCameFromRemote(change.path) { continue }
                skills.append(change)
                continue
            }
            var d = WatchDevHooks.describe(change)
            let isBrew = [WatchDevHooks.Kind.brewEnv, .brewTrust, .brewTaps].contains(kind)
            // `brew trust x` typed in a terminal a moment ago: The user knows.
            if kind == .brewTrust, change.kind != .removed,
               change.shows.allSatisfy({ typedTrust[WatchBrew.trustedName($0).lowercased()] != nil }) {
                d.severity = .info
            }
            record(WatchEvent(date: now, detector: isBrew ? .installs : .autostart, severity: d.severity, title: d.title, detail: d.detail,
                              file: kind == .brewTaps ? nil : change.path,
                              suggestedRule: change.kind == .removed || d.severity == .info ? nil
                                  : WatchRule(detector: .autostart, program: change.path, fileHash: change.hash, note: "change I made"),
                              critical: kind == .wormFile ? true : nil))
        }
        for group in WatchDevHooks.skillsByCheckout(skills) {
            let d = WatchDevHooks.describeSkills(group)
            // One rule can allow one skill's content; a group's "That was me" would cover only its first.
            record(WatchEvent(date: now, detector: .autostart, severity: d.severity, title: d.title, detail: d.detail, file: group[0].path,
                              suggestedRule: group.count == 1
                                  ? WatchRule(detector: .autostart, program: group[0].path, fileHash: group[0].hash, note: "change I made") : nil))
        }
        for (prefix, change) in binChanges {
            let event = WatchBrew.event(for: change, prefix: prefix, now: now)
            let subject = WatchSubject(detector: .installs, program: prefix + "/bin/" + change.name, arguments: [change.now])
            if WatchAllowlist.allows(rules, subject) { continue }
            record(event)
        }
        flushBanners()
        if !result.changes.isEmpty || !binChanges.isEmpty { push() }
    }

    /// /opt/homebrew/bin (and /usr/local/bin under an Intel Homebrew): a link that leaves the
    /// Cellar, or a plain file where a link was. Updates the baseline; returns what to say.
    private func checkBrewBin(silent: Bool) -> [(String, WatchBrew.BinChange)] {
        guard settings.isOn(.installs) else { return [] }
        var stored = baseline.brewBin ?? [:]
        var out: [(String, WatchBrew.BinChange)] = []
        for prefix in WatchBrew.prefixes(files: files) {
            guard let now = WatchBrew.binEntries(prefix: prefix, files: files) else { continue }
            if let old = stored[prefix], !silent {
                out += WatchBrew.binChanges(old: old, new: now).map { (prefix, $0) }
            }
            stored[prefix] = now
        }
        baseline.brewBin = stored
        return out
    }

    func checkSwitches() {
        guard settings.isOn(.switches) else { return }
        let now = WatchSwitch.readAll(runner, files: files)
        for (_, severity, title, detail) in WatchSwitch.changes(old: baseline.switches, new: now) {
            record(WatchEvent(date: Date(), detector: .switches, severity: severity, title: title, detail: detail))
        }
        for (s, state) in now where state != .unknown { baseline.switches[s.rawValue] = state }
        checkBrewHardening()
        flushBanners()
        switches = now
        WatchFiles.save(baseline, to: paths.baseline)
        lastChecked[.switches] = Date()
        push()
    }

    /// Homebrew's brew.env hardening: one info event when something is newly missing, never a
    /// daily repeat. Changes to the files themselves alert through the dev-hook baseline.
    private func checkBrewHardening() {
        guard !WatchBrew.prefixes(files: files).isEmpty else { return }
        var env: [String: Data] = [:]
        for path in WatchBrew.configPaths(home: home) where path.hasSuffix("/brew.env") {
            if let data = files.read(path) { env[path] = data }
        }
        let issues = WatchBrew.hardeningIssues(env, home: home)
        if let event = WatchBrew.hardeningEvent(issues: issues, previous: baseline.brewHardening) { record(event) }
        baseline.brewHardening = issues.map(\.id)
    }

    // MARK: Events

    /// Alerts make a banner when they are new; the banner waits for the end of the check pass
    /// (`flushBanners`), so findings that arrive together make one. Unlock notices post their own.
    private func record(_ event: WatchEvent, notify: Bool = true) {
        var event = event
        event.title = WatchRedact.text(event.title)
        event.detail = WatchRedact.text(event.detail)
        let isNew = log.add(event)
        let isNotice = event.detector == .unlockUse
        guard isNew || isNotice else { return }
        WatchFiles.save(log, to: paths.events)
        if notify, isNotice || event.severity == .alert { pendingBanners.append(event) }
    }

    private var pendingBanners: [WatchEvent] = []

    /// Posts what this pass found: one banner, led by the worst. Snoozed, only rank 3 shows.
    private func flushBanners(now: Date = Date()) {
        let events = pendingBanners
        pendingBanners = []
        let quiet = !settings.allows(.watch, at: now)
        if let banner = Self.banner(for: events, snoozed: quiet) {
            notifier.post(title: "Keyling Watch", body: banner)
        }
    }

    /// The one banner for a pass, or nil. Pure, for tests.
    static func banner(for events: [WatchEvent], snoozed: Bool) -> String? {
        let shown = snoozed ? events.filter { $0.rank >= 3 } : events
        // Stable: the first of the highest rank leads.
        guard let lead = shown.enumerated().max(by: { ($0.element.rank, -$0.offset) < ($1.element.rank, -$1.offset) })?.element else { return nil }
        let rest = shown.count - 1
        return notification(for: lead) + (rest > 0 ? " Also \(rest) more finding\(rest == 1 ? "" : "s") in Keyling." : "")
    }

    /// The kind of finding in a plain sentence. Never the event's own text: program names, paths and
    /// arguments come from whatever Watch saw, and a banner is no place for them.
    static func notification(for e: WatchEvent) -> String {
        switch e.detector {
        case .passwordPrompts: return "A program is asking for your password. It is probably fake: don't type it. Open Keyling to see which."
        case .keychain: return "A program reached into your keychain. If you didn't start it, open Keyling."
        case .autostart: return "Something new will start on its own. If you didn't set it up, open Keyling."
        case .switches: return "A macOS safety switch changed. If you didn't change it, open Keyling."
        case .scanners: return "A program is searching your files for tokens. If you didn't start it, open Keyling."
        case .cookies: return "A program reached for your browser's login cookies. If you didn't start it, open Keyling."
        case .unlockUse: return "A new program is using an unlocked secret. If you don't know it, lock it from the menu bar."
        case .plaintextKeys: return "A key was saved in plain text. Open Keyling to see where."
        case .installs: return "Something was installed. If it wasn't you, open Keyling."
        case .decoys: return e.frozen == nil ? "A program read one of Keyling's decoy secrets. Open Keyling to see which."
            : "Keyling paused a program that read a decoy secret. Open Keyling to stop or resume it."
        }
    }

    static func unlockNotification(id: String) -> String {
        "A new program is using \(PromptText.clean(id, cap: 40)) while it is unlocked. If you don't know it, lock it from the menu bar."
    }

    private var published: (snapshot: Snapshot, at: Date)?
    /// How stale "Last checked" may get when nothing else changes.
    static let timesRefresh: TimeInterval = 30

    /// Every publish redraws the whole window, so a scan that only moved its time publishes
    /// at most every `timesRefresh`.
    private func push() {
        let snapshot = Snapshot(events: log.events.reversed(), switches: switches,
                                lastChecked: lastChecked, settings: settings, rules: rules, canInspectWindows: windowSource.canInspect)
        let now = Date()
        if let published, snapshot == published.snapshot
            || snapshot.differsOnlyInTimes(from: published.snapshot) && now.timeIntervalSince(published.at) < Self.timesRefresh { return }
        published = (snapshot, now)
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
            if let rule = event.suggestedRule, !rules.contains(where: { $0.allowsTheSame(as: rule) }) {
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

    func setNotifications(on: Bool) {
        changeSettings { $0.notificationsOff = on ? nil : true }
    }

    func setMuted(_ kind: NotifyKind, _ muted: Bool) {
        changeSettings { settings in
            var kinds = settings.mutedKinds ?? []
            if muted { kinds.insert(kind) } else { kinds.remove(kind) }
            settings.mutedKinds = kinds.isEmpty ? nil : kinds
        }
    }

    private func changeSettings(_ change: @escaping (inout WatchSettings) -> Void) {
        queue.async { [self] in
            change(&settings)
            WatchFiles.save(settings, to: paths.settings)
            settingsSignature = WatchStat.signature([paths.settings])
            push()
        }
    }

    func setDetector(_ d: WatchDetector, on: Bool) {
        queue.async { [self] in
            if d == .decoys {
                settings.decoysOn = on ? true : nil
                setDecoys(on: on)
            } else if on { settings.off.remove(d) } else { settings.off.insert(d) }
            WatchFiles.save(settings, to: paths.settings)
            settingsSignature = WatchStat.signature([paths.settings])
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

    /// Sends the signal (SIGKILL ends, SIGCONT resumes) only if the process is still the same one
    /// (pid and start time), so a reused pid is safe.
    func send(_ signal: Int32, to process: WatchProcess, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            let alive = processes.list().first { $0.pid == process.pid && $0.started == process.started }
            let ok = alive != nil && kill(process.pid, signal) == 0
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

/// The main-thread face of Watch, for the menu bar and the Watch screen.
final class WatchCenter: ObservableObject {
    static let shared = WatchCenter()

    @Published private(set) var snapshot = Watcher.Snapshot()
    /// Bumped when the menu or a notification asks to show the Watch screen.
    @Published var openRequests = 0
    /// Red menu bar icon: an unseen alert arrived after the user last opened the Watch screen.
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
    func previewPermission(_ p: Permission) { permission = p }
    #endif

    /// `@Published` fires on every set, even of the same value, and each fire redraws the window.
    private func update(_ s: Watcher.Snapshot) {
        if s != snapshot { snapshot = s }
        // Kept until a snapshot carries the rule: one already on its way here was taken before the click.
        let settled = allowing.filter { id in
            guard let event = s.events.first(where: { $0.id == id }) else { return true }
            return Self.coveringRule(event, in: s) != nil
        }
        if !settled.isEmpty { allowing.subtract(settled) }
        let attention = s.events.contains { $0.severity == .alert && !$0.seen && ($0.lastDate ?? $0.date) > lastOpened }
        if attention != needsAttention { needsAttention = attention }
    }

    /// The user looked: the icon goes back to normal (events stay unseen until handled).
    func acknowledge() {
        lastOpened = Date()
        if needsAttention { needsAttention = false }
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

    /// "That was me" clicks whose rule no snapshot carries yet, so the row says so at once.
    @Published private(set) var allowing: Set<UUID> = []

    /// Once per event: the row turns to "Allowed" before Watch has written the allowlist.
    func allow(_ event: WatchEvent) {
        guard event.suggestedRule != nil, !isAllowed(event) else { return }
        allowing.insert(event.id)
        watcher?.allow(event)
    }

    func isAllowed(_ event: WatchEvent) -> Bool {
        allowing.contains(event.id) || Self.coveringRule(event, in: snapshot) != nil
    }

    /// The allowlist rule that already is what the event's "That was me" would add.
    private static func coveringRule(_ event: WatchEvent, in s: Watcher.Snapshot) -> WatchRule? {
        event.suggestedRule.flatMap { rule in s.rules.first { $0.allowsTheSame(as: rule) } }
    }

    func markAllSeen() {
        acknowledge()
        watcher?.markSeen(nil)
    }

    // MARK: Notifications

    enum Permission: Equatable { case unknown, allowed, denied, unavailable }

    @Published private(set) var permission: Permission = .unknown

    /// Asks macOS what it allows; the bell shows a way to System Settings when it says no.
    func refreshPermission() {
        guard SystemWatchNotifier.bundled else {
            permission = .unavailable
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async {
                switch status {
                case .authorized, .provisional, .ephemeral: self.permission = .allowed
                case .denied: self.permission = .denied
                default: self.permission = .unknown
                }
            }
        }
    }

    func setNotifications(on: Bool) {
        watcher?.setNotifications(on: on)
        guard on, SystemWatchNotifier.bundled else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            DispatchQueue.main.async { self.refreshPermission() }
        }
    }

    func setMuted(_ kind: NotifyKind, _ muted: Bool) { watcher?.setMuted(kind, muted) }

    /// A banner for something outside Watch (a finished release), under the same switches.
    func notify(_ kind: NotifyKind, title: String, body: String) {
        guard snapshot.settings.allows(kind) else { return }
        notifier.postPlain(title: title, body: body)
    }

    static func openNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Pause banners for an hour or until tomorrow morning; nil resumes them.
    func snooze(_ choice: WatchSnooze.Choice?) {
        watcher?.snooze(until: choice.map { WatchSnooze.until($0) })
    }

    var snoozeText: String? { WatchSnooze.describe(snapshot.settings) }

    var summary: String {
        let n = snapshot.unseenAlerts
        return n == 0 ? "All quiet" : n == 1 ? "1 warning" : "\(n) warnings"
    }
}
