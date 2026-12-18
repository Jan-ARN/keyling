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
    /// The retired unlock notices' inbox, removed at start.
    var unlockNotices: String { folder + "/unlock-notices.jsonl" }
    var decoys: String { folder + "/" + WatchDecoys.fileName }

    static var support: WatchPaths { WatchPaths(folder: Support.folder.path) }
}

protocol WatchNotifier {
    func post(title: String, body: String)
}

/// UserNotifications in the bundled app; a log line where there is no bundle (tests, DEBUG binary).
final class SystemWatchNotifier: NSObject, WatchNotifier, UNUserNotificationCenterDelegate {
    /// UNUserNotificationCenter needs an app bundle; it throws in tests and the bare DEBUG binary.
    static var bundled: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    func start() {
        guard Self.bundled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// `didReceive` opens Watch for a tap on a banner whose `userInfo` says "watch".
    func post(title: String, body: String) {
        guard Self.bundled else { return AgentNotify.log("\(title): \(body)") }
        let content = UNMutableNotificationContent()
        content.title = PromptText.clean(title, cap: 80)
        content.body = PromptText.clean(body)
        content.sound = .default
        content.userInfo = ["watch": true]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.sound == nil ? [.banner, .list] : [.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if info["watch"] != nil {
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
    /// A repo's file or skill that came with a clone or pull (`WatchSkillOrigin`) is no news.
    var repoFileCameFromRemote: (String) -> Bool = WatchSkillOrigin.cameFromRemote
    /// What the remote's default branch has at a repo path, so a first sight of it in a new
    /// worktree or clone is an edit, not a new file.
    var repoFileOnDefaultBranch: (String) -> Data? = WatchSkillOrigin.onDefaultBranch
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
            plantMissingDecoys()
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
            forkWatch = WatchForkWatch(queue: queue) { [weak self] execed in
                guard let self else { return }
                for pid in execed { processScanner.forget(execed: pid) }
                burst()
            }
            scanProcesses()
            every(2, leeway: 0.5) { [weak self] in self?.scanProcesses() }
            every(2, leeway: 0.5) { [weak self] in self?.checkProtected() }
            updateDecoyTimer()
            every(10, leeway: 2) { [weak self] in self?.pollStartupFiles() }
            every(Self.fullPassSeconds, leeway: Self.fullPassLeeway) { [weak self] in
                self?.checkAutostart(silent: false)
                self?.checkDevHooks(silent: false) // repos: a git pull can bring a hook
            }
            every(600, leeway: 60) { [weak self] in self?.checkSwitches() }
            // Inbox of the retired unlock notices: nothing reads it any more.
            unlink(paths.unlockNotices)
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

    /// Decoys added to the catalog after they were turned on, and ones that went missing.
    private func plantMissingDecoys() {
        guard settings.isOn(.decoys) else { return }
        let added = WatchDecoys.plant(home: home)
        guard !added.isEmpty else { return }
        decoys += added
        decoysPlanted = Date()
        WatchFiles.save(decoys, to: paths.decoys)
    }

    private func load() {
        log = WatchFiles.load(WatchEventLog.self, from: paths.events) ?? WatchEventLog()
        baseline = WatchFiles.load(WatchBaseline.self, from: paths.baseline) ?? WatchBaseline()
        decoys = WatchFiles.load([WatchDecoys.Planted].self, from: paths.decoys) ?? []
        if let saved = WatchFiles.load(WatchSettings.self, from: paths.settings) {
            settings = saved
        } else if FileManager.default.fileExists(atPath: paths.settings) {
            // Decoys are planted only while they are on. Every other setting stays at its default, which watches more.
            settings.decoysOn = decoys.isEmpty ? nil : true
            reportUnreadableSettings()
        }
        settingsSignature = WatchStat.signature([paths.settings])
        if let saved = WatchFiles.load([WatchRule].self, from: paths.allowlist) {
            rules = saved
        } else {
            rules = WatchAllowlist.defaults(home: home)
            WatchFiles.save(rules, to: paths.allowlist)
        }
    }

    // MARK: Scans

    static let processDetectors: [WatchDetector] = [.keychain, .scanners, .cookies, .installs, .decoys, .worms]

    /// Process table and windows, every 2 s (and in short bursts after a watched script forks).
    func scanProcesses() {
        refreshSettings()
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
            record(WatchEvent(date: now, detector: f.detector, severity: f.severity, title: f.title, detail: f.detail,
                              process: f.process, suggestedRule: f.suggested, critical: f.critical ? true : nil))
        }
    }

    private var devHookSignature: [String] = []

    /// Every second while decoys are on: a read moved a decoy's access time.
    func checkDecoys() {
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
        let unreported = processScanner.notReportedByScan(tripped)
        guard !unreported.isEmpty else { return }
        if let finding = processScanner.decoyReader(unreported) {
            record([finding])
        } else {
            let names = unreported.map { "~/" + $0.path }
            record(WatchEvent(date: Date(), detector: .decoys, severity: .alert,
                              title: "Something read a decoy: \(names[0])" + (names.count > 1 ? " and \(names.count - 1) more" : ""),
                              detail: "Keyling planted these fakes for stealers; nothing normal touches them. The program was gone before Keyling could name it. Check what ran just now.",
                              file: home + "/" + unreported[0].path, critical: true))
        }
        flushBanners()
        push()
    }

    private var protectedSeen: [String: WatchProtected.Seen] = [:]

    /// Every 2 seconds: the files the user marked "watch". The first look only takes a baseline.
    func checkProtected() {
        guard settings.isOn(.protectedFiles) else { protectedSeen = [:]; return }
        var next: [String: WatchProtected.Seen] = [:]
        var events: [WatchEvent] = []
        for path in ProtectedPaths.load(home: home).filter(\.watch).map(\.path) {
            let before = protectedSeen[path]
            let isFile = WatchProtected.isFile(path)
            if before == nil, isFile { _ = WatchDecoys.arm(path) }
            let change = WatchProtected.compare(before, WatchProtected.seen(path))
            if change != nil, isFile { _ = WatchDecoys.arm(path) }
            next[path] = WatchProtected.seen(path)
            guard let change else { continue }
            let opener = processScanner.opener(of: path)
            if change == .opened, opener?.isUsers ?? false { continue }
            let foreign = opener.map { !$0.isUsers } ?? false
            let agent = opener?.byClaudeCode == true ? " Claude Code started it: check what it was asked to do." : ""
            events.append(WatchEvent(date: Date(), detector: .protectedFiles, severity: foreign ? .alert : .info,
                                     title: WatchProtected.title(change, path: path, home: home, by: opener?.name),
                                     detail: (foreign ? "A program that isn't yours touched a file you watch." : "Keyling couldn't tell which program it was; if it wasn't you, check what ran just now.") + agent,
                                     process: opener?.process, file: path, critical: foreign ? true : nil))
        }
        protectedSeen = next
        guard !events.isEmpty else { return }
        for e in events { record(e) }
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

    private var settingsSignature: [String] = []

    /// Picks up a snooze (or other setting) a CLI wrote into watch-settings.json.
    private func refreshSettings() {
        let now = WatchStat.signature([paths.settings])
        guard now != settingsSignature else { return }
        let changed = !settingsSignature.isEmpty
        settingsSignature = now
        guard changed else { return }
        guard let saved = WatchFiles.load(WatchSettings.self, from: paths.settings) else {
            if FileManager.default.fileExists(atPath: paths.settings) {
                reportUnreadableSettings()
                push()
            }
            return
        }
        settingsUnreadable = false
        guard saved != settings else { return }
        settings = saved
        push()
    }

    private var settingsUnreadable = false

    /// Watch goes on with the settings it has; one alert until the file reads again.
    private func reportUnreadableSettings() {
        guard !settingsUnreadable else { return }
        settingsUnreadable = true
        record(WatchEvent(date: Date(), detector: .switches, severity: .alert, title: "Watch could not read its settings",
                          detail: "watch-settings.json is damaged. Watch keeps checking with the settings it had, or with its defaults after a restart, until you change one. If you didn't edit the file, something else did.",
                          file: paths.settings))
        flushBanners()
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
    /// Homebrew's files go by the installs switch, the rest by autostart; a switched-off kind keeps its baseline.
    func checkDevHooks(silent: Bool) {
        let autostartOn = settings.isOn(.autostart), installsOn = settings.isOn(.installs)
        guard autostartOn || installsOn else { return }
        devHookPasses += 1
        let before = baseline
        let codeRoots = CodeFolders.absolute(home: home)
        let (collected, collectedScope) = WatchDevHooks.collect(files: files, home: home, codeRoots: codeRoots)
        let scope = { (path: String) in
            collectedScope(path) && (WatchDevHooks.brewKinds.contains(WatchDevHooks.kind(of: path)) ? installsOn : autostartOn)
        }
        let current = collected.filter { scope($0.key) }
        let result = WatchAutostart.diff(old: baseline.files, current: current, textPaths: Set(current.keys).union(baseline.files.keys.filter(scope)),
                                         scope: scope)
        baseline.files = result.files
        let recordedWith = baseline.devHooksVersion ?? 1
        baseline.devHooksVersion = WatchDevHooks.baselineVersion
        // A prefix without stored entries is recorded silently.
        let binChanges = checkBrewBin(silent: silent)
        if baseline != before { WatchFiles.save(baseline, to: paths.baseline) }
        guard !silent else { return }
        let now = Date()
        typedTrust = typedTrust.filter { now.timeIntervalSince($0.value) < 900 }
        var skills: [WatchAutostartChange] = []
        for found in result.changes {
            var change = found
            let kind = WatchDevHooks.kind(of: change.path)
            if WatchDevHooks.isNew(change, since: recordedWith) { continue }
            // A worktree going away removes nothing that could run, and a removed skill runs nothing.
            // (Skills of a `git worktree add` checkout that only repeat its repo's drop out this way.)
            if change.kind == .removed, WatchDevHooks.isWorktree(change.path) || kind == .claudeSkill || kind == .workflow { continue }
            let subject = WatchSubject(detector: .autostart, program: change.path, fileHash: change.hash)
            if WatchAllowlist.allows(rules, subject) { continue }
            if WatchDevHooks.knownFromGit.contains(kind), codeRoots.contains(where: { change.path.hasPrefix($0 + "/") }) {
                // Skills and workflows from the default branch stay quiet however they arrive; MCP
                // configs and editor tasks only on first sight, so a pulled change to them still shows.
                // A swapped program a file runs is news even when the file came from the remote.
                let firstSight = change.kind == .added
                if firstSight || kind == .claudeSkill || kind == .workflow, !WatchDevHooks.onlyPinsChanged(change),
                   repoFileCameFromRemote(change.path) { continue }
                if firstSight, let committed = repoFileOnDefaultBranch(change.path) {
                    guard let edit = WatchDevHooks.edit(of: change, committed: committed) else { continue }
                    change = edit
                }
            }
            if kind == .claudeSkill {
                skills.append(change)
                continue
            }
            var d = WatchDevHooks.describe(change)
            let isBrew = WatchDevHooks.brewKinds.contains(kind)
            // `brew trust x` typed in a terminal a moment ago: The user knows.
            if kind == .brewTrust, change.kind != .removed,
               change.shows.allSatisfy({ typedTrust[WatchBrew.trustedName($0).lowercased()] != nil }) {
                d.severity = .info
            }
            record(WatchEvent(date: now, detector: isBrew ? .installs : .autostart, severity: d.severity, title: d.title, detail: d.detail,
                              file: kind == .brewTaps || kind == .claudePlugin ? nil : change.path,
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
        noteUnpinnedServers(current, now: now)
        for (prefix, change) in binChanges {
            let event = WatchBrew.event(for: change, prefix: prefix, now: now)
            let subject = WatchSubject(detector: .installs, program: prefix + "/bin/" + change.name, arguments: [change.now])
            if WatchAllowlist.allows(rules, subject) { continue }
            record(event)
        }
        flushBanners()
        if !result.changes.isEmpty || !binChanges.isEmpty { push() }
    }

    /// MCP servers `npx` or `uvx` fetch without an exact version run whatever was published last.
    /// Not an attack, so one info event per newly unpinned server, never a banner.
    private func noteUnpinnedServers(_ current: [String: Data], now: Date) {
        let lines = current.filter { WatchDevHooks.kind(of: $0.key) == .mcp }
            .flatMap { String(decoding: $0.value, as: UTF8.self).split(separator: "\n").map(String.init) }
        let unpinned = Set(WatchDevHooks.unpinnedServers(lines))
        let fresh = unpinned.subtracting(baseline.unpinnedMCP ?? []).sorted()
        if baseline.unpinnedMCP != unpinned.sorted() {
            baseline.unpinnedMCP = unpinned.sorted()
            WatchFiles.save(baseline, to: paths.baseline)
        }
        guard !fresh.isEmpty else { return }
        record(WatchEvent(date: now, detector: .autostart, severity: .info,
                          title: fresh.count == 1 ? "MCP server \(fresh[0]) runs an unpinned package" : "\(fresh.count) MCP servers run unpinned packages",
                          detail: "\(fresh.prefix(8).joined(separator: ", ")): npx or uvx fetch the newest release on each start, so a hijacked release runs at once. Pin an exact version (name@1.2.3).",
                          file: nil))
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

    /// The 10-minute look at settings: macOS protections, Homebrew's hardening, an npm token.
    func checkSwitches() {
        if settings.isOn(.switches) {
            let now = WatchSwitch.readAll(runner, files: files)
            for (_, severity, title, detail) in WatchSwitch.changes(old: baseline.switches, new: now) {
                record(WatchEvent(date: Date(), detector: .switches, severity: severity, title: title, detail: detail))
            }
            for (s, state) in now where state != .unknown { baseline.switches[s.rawValue] = state }
            switches = now
            lastChecked[.switches] = Date()
        }
        if settings.isOn(.installs) { checkBrewHardening() }
        checkNpmToken()
        flushBanners()
        WatchFiles.save(baseline, to: paths.baseline)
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

    func checkNpmToken() {
        guard settings.isOn(.worms) else { return }
        let lines = files.read(WatchNpmrc.path(home: home)).map(WatchNpmrc.tokenLines) ?? []
        if !lines.isEmpty, baseline.npmToken != true {
            record(WatchEvent(date: Date(), detector: .worms, severity: .info, title: "~/.npmrc holds an npm token",
                              detail: WatchNpmrc.describe(lines: lines), file: WatchNpmrc.path(home: home)))
        }
        baseline.npmToken = !lines.isEmpty
    }

    // MARK: Events

    /// Alerts make a banner when they are new; the banner waits for the end of the check pass
    /// (`flushBanners`), so findings that arrive together make one.
    private func record(_ event: WatchEvent) {
        var event = event
        event.title = WatchRedact.text(event.title)
        event.detail = WatchRedact.text(event.detail)
        guard log.add(event) else { return }
        WatchFiles.save(log, to: paths.events)
        if event.severity == .alert { pendingBanners.append(event) }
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
        case .switches: return e.file?.hasSuffix("/watch-settings.json") == true ? "Watch could not read its settings. Open Keyling to see why."
            : "A macOS safety switch changed. If you didn't change it, open Keyling."
        case .scanners: return "A program is searching your files for tokens. If you didn't start it, open Keyling."
        case .cookies: return "A program reached for your browser's login cookies. If you didn't start it, open Keyling."
        case .unlockUse: return "A new program is using an unlocked secret. If you don't know it, lock it from the menu bar."
        case .plaintextKeys: return "A key was saved in plain text. Open Keyling to see where."
        case .installs: return "Something was installed. If it wasn't you, open Keyling."
        case .decoys: return e.frozen == nil ? "A program read one of Keyling's decoy secrets. Open Keyling to see which."
            : "Keyling paused a program that read a decoy secret. Open Keyling to stop or resume it."
        case .worms: return "A program did what npm worms do. If you didn't start it, open Keyling."
        case .protectedFiles: return "A file you watch was changed or opened. If it wasn't you, open Keyling."
        }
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
            if on && [.switches, .installs, .worms].contains(d) { checkSwitches() }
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
/// for milliseconds (`security -w`); a fork or exec in one of these triggers a quick extra scan.
final class WatchForkWatch {
    private let kq: Int32
    private var source: DispatchSourceRead?
    private var watched = Set<Int32>()

    /// `onFork` gets the pids that `exec`ed, so their new program is judged too.
    init?(queue: DispatchQueue, onFork: @escaping (_ execed: Set<Int32>) -> Void) {
        kq = kqueue()
        guard kq >= 0 else { return nil }
        let source = DispatchSource.makeReadSource(fileDescriptor: kq, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var events = Array(repeating: Darwin.kevent(), count: 64)
            var zero = timespec(tv_sec: 0, tv_nsec: 0)
            let n = keventPoll(kq, &events, &zero)
            var forked = false
            var execed = Set<Int32>()
            // EV_CLEAR folds a fork, an exec and the exit into one event: each bit counts.
            for e in events.prefix(max(0, Int(n))) {
                if e.fflags & UInt32(truncatingIfNeeded: NOTE_FORK) != 0 { forked = true }
                if e.fflags & UInt32(truncatingIfNeeded: NOTE_EXEC) != 0 { execed.insert(Int32(e.ident)) }
                if e.fflags & UInt32(truncatingIfNeeded: NOTE_EXIT) != 0 { watched.remove(Int32(e.ident)) }
            }
            if forked || !execed.isEmpty { onFork(execed) }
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
