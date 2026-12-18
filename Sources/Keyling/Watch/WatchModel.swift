import Foundation

// MARK: - Events

/// What Watch looks for. Each can be switched off on its own.
enum WatchDetector: String, Codable, CaseIterable, Identifiable {
    case passwordPrompts, keychain, autostart, switches, scanners, cookies, unlockUse, plaintextKeys, installs, decoys, worms, protectedFiles

    /// Checks that no longer run. Their cases stay so saved settings and old events still decode:
    /// unlock notices were all noise, and the plain-text key scan is `keyling scan` on demand.
    static let retired: Set<WatchDetector> = [.unlockUse, .plaintextKeys]

    /// The checks that run, for every list of switches.
    static var allCases: [WatchDetector] {
        [.passwordPrompts, .keychain, .autostart, .worms, .switches, .scanners, .cookies, .unlockUse, .plaintextKeys, .installs, .decoys, .protectedFiles]
            .filter { !retired.contains($0) }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .passwordPrompts: "Fake password windows"
        case .keychain: "Keychain grabbing"
        case .autostart: "New autostart entries"
        case .switches: "Safety switches"
        case .scanners: "Secret scanners"
        case .cookies: "Browser cookie theft"
        case .unlockUse: "New apps using an unlock"
        case .plaintextKeys: "Keys saved in plain text"
        case .installs: "Installers and Homebrew"
        case .decoys: "Decoy secrets"
        case .worms: "npm and AI-agent worms"
        case .protectedFiles: "Files you watch"
        }
    }

    var explanation: String {
        switch self {
        case .passwordPrompts:
            "Password boxes from scripts or unsigned programs. Stealers fake the macOS password dialog to get your login password."
        case .keychain:
            "Programs other than you in a terminal that read passwords out of your keychain with the security tool, which is how stealers empty it."
        case .autostart:
            "New login programs, changed shell startup files, and new Claude Code hooks, skills, MCP servers, editor tasks and extensions, git or ssh config commands. Malware uses these to run again at every login, terminal or session."
        case .switches:
            "macOS protections such as SIP, Gatekeeper and FileVault. Malware or a bad guide may turn them off."
        case .scanners:
            "Tools like trufflehog that search your files for tokens. Worms such as Shai-Hulud download one and scan your home folder."
        case .cookies:
            "Programs other than the browser that name its cookie or saved-password files. Stealers copy them to log in as you."
        case .unlockUse:
            "A note when a program other than the one you unlocked a secret for starts using it while it is unlocked."
        case .plaintextKeys:
            "A daily offline trufflehog scan of old Claude Code chats, shell history, downloads and .env files. Malware finds keys there with a plain search, no Touch ID needed."
        case .installs:
            "Installer commands piped from the internet into a shell, new Homebrew taps and trusted entries, tools in Homebrew's bin folder replaced by something outside Homebrew, and Homebrew's safety settings."
        case .decoys:
            "Fake wallets, browser logins, cloud tokens and an SSH key where only stealers and worms look. A program that reads or copies one makes an alert. Off until you turn it on: it adds files to your home folder."
        case .worms:
            "What npm install worms start: a Bun download from an install script, a secret scanner no terminal started, a GitHub Actions runner being registered, an AI coding agent started with its permission checks off. Also a one-time note when ~/.npmrc holds a token."
        case .protectedFiles:
            "The files you marked \"watch\" with keyling protect: an alert when one changes, is deleted, or is opened by a program that isn't yours. Opens by Finder, Spotlight, backups, your editor or your terminal stay quiet."
        }
    }
}

enum WatchSeverity: String, Codable { case alert, info }

/// A process as Watch saw it. Arguments are redacted before they are stored.
struct WatchProcess: Codable, Equatable, Hashable {
    var pid: Int32
    /// Kernel start time (seconds since 1970, with microseconds), so a reused pid is not mistaken for this one.
    var started: Double
    var path: String
    var arguments: [String]
    var signer: String
    /// Nearest first, e.g. ["node", "zsh", "ghostty"].
    var chain: [String]

    var name: String { URL(fileURLWithPath: path).lastPathComponent }
    /// Still running as this process, not a later one that got the same pid.
    var isRunning: Bool { ProcessStart.of(pid).map { abs(Double($0) / 1e6 - started) < 0.001 } ?? false }
    var chainText: String { chain.isEmpty ? "unknown" : chain.joined(separator: " ← ") }
}

struct WatchEvent: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var date: Date
    var lastDate: Date? = nil
    var count: Int = 1
    var detector: WatchDetector
    var severity: WatchSeverity
    var title: String
    var detail: String
    var process: WatchProcess? = nil
    /// A file the event is about (an autostart plist, a shell startup file).
    var file: String? = nil
    var seen: Bool = false
    /// What "That was me" would allow. Nil when there is nothing precise to allow.
    var suggestedRule: WatchRule? = nil
    /// The program an older Keyling paused (SIGSTOP) for this event, so it can still be resumed.
    var frozen: WatchProcess? = nil
    /// Set by checks whose finding is a stealer's or worm's own move (a loader file, a dead-man
    /// switch, a Homebrew tool swapped for something else, a lookalike brew site). See `rank`.
    var critical: Bool? = nil

    /// An alert nobody has looked at yet: the only kind drawn in rose.
    var isNew: Bool { severity == .alert && !seen }

    /// 3: breaks through a snooze (fake password boxes, keychain or cookie grabs by code, and
    /// events marked critical); 2: other alerts; 1: info, which never makes a banner.
    var rank: Int {
        guard severity == .alert else { return 1 }
        if critical == true || [.passwordPrompts, .keychain, .cookies].contains(detector) { return 3 }
        return 2
    }

    /// Two events are the same when they say the same thing about the same program or file.
    var coalesceKey: String {
        [detector.rawValue, severity.rawValue, title, detail, process?.path ?? "", file ?? ""].joined(separator: "\u{1f}")
    }
}

// MARK: - Event log: capped, coalesced, rate-limited

struct WatchEventLog: Codable, Equatable {
    static let cap = 500
    /// Identical events this close together become one with a count.
    static let coalesceWindow: TimeInterval = 600

    /// Oldest first.
    private(set) var events: [WatchEvent] = []
    /// pid+start+detector keys that already alerted once.
    private(set) var alerted: Set<String> = []

    /// Adds an event. Returns true when it is new (worth a notification), false when it was coalesced
    /// into an earlier one or the same process already alerted for this detector.
    @discardableResult
    mutating func add(_ event: WatchEvent) -> Bool {
        if let process = event.process {
            let key = "\(process.pid)/\(process.started)/\(event.detector.rawValue)/\(event.severity.rawValue)"
            if alerted.contains(key) { return false }
            alerted.insert(key)
            if alerted.count > 4 * Self.cap { alerted = [key] }
        }
        if let index = events.lastIndex(where: { $0.coalesceKey == event.coalesceKey }),
           event.date.timeIntervalSince(events[index].lastDate ?? events[index].date) < Self.coalesceWindow {
            events[index].count += 1
            events[index].lastDate = event.date
            if event.severity == .alert { events[index].seen = false }
            return false
        }
        events.append(event)
        if events.count > Self.cap { events.removeFirst(events.count - Self.cap) }
        return true
    }

    mutating func markSeen(_ id: UUID? = nil) {
        for i in events.indices where id == nil || events[i].id == id { events[i].seen = true }
    }

}

// MARK: - Allowlist ("That was me")

/// One precise exception. Every field that is set must match. Kept as data in
/// watch-allowlist.json so the user (or a support answer) can read and edit it.
struct WatchRule: Codable, Equatable, Identifiable, Hashable {
    var id: UUID = UUID()
    var detector: WatchDetector
    /// Exact path of the flagged program (or a plist/rc file for autostart).
    var program: String? = nil
    /// Each of these must appear in the program's joined arguments.
    var argumentsContain: [String]? = nil
    /// For keychain reads: the security subcommand, e.g. find-generic-password.
    var verbs: [String]? = nil
    /// For keychain reads: allowed `-s` service names. A trailing * matches a prefix.
    var services: [String]? = nil
    /// An ancestor must be this program (by name) running a script under `ancestorScriptPrefix`.
    var ancestorName: String? = nil
    var ancestorScriptPrefix: String? = nil
    /// For autostart: the SHA-256 of the file content that was accepted.
    var fileHash: String? = nil
    var note: String = ""

    /// The same exception, whatever its id or note.
    func allowsTheSame(as other: WatchRule) -> Bool {
        var same = other
        same.id = id
        same.note = note
        return same == self
    }

    var summary: String {
        var parts: [String] = []
        if let program { parts.append(program) }
        if let verbs { parts.append(verbs.joined(separator: ", ")) }
        if let services { parts.append("services " + services.joined(separator: ", ")) }
        if let argumentsContain { parts.append("arguments with " + argumentsContain.map { "“\($0)”" }.joined(separator: " ")) }
        if let ancestorName { parts.append("under \(ancestorName) \(ancestorScriptPrefix ?? "")") }
        if fileHash != nil { parts.append("this exact content") }
        return parts.joined(separator: " · ")
    }
}

/// What the rules are matched against. `ancestors` carry their resolved script path, if any.
struct WatchSubject {
    struct Ancestor { var name: String; var script: String? }
    var detector: WatchDetector
    var program: String?
    var arguments: [String] = []
    var verb: String? = nil
    var service: String? = nil
    var ancestors: [Ancestor] = []
    var fileHash: String? = nil
}

enum WatchAllowlist {
    /// Built in from the add-on, and also written into the file on first run so it can be edited.
    static func defaults(home: String = Home.path) -> [WatchRule] {
        AddOns.watchRules(home: home)
    }

    static func matches(_ rule: WatchRule, _ s: WatchSubject) -> Bool {
        guard rule.detector == s.detector else { return false }
        if let program = rule.program, !pathMatches(program, s.program ?? "", prefix: false) { return false }
        if let needles = rule.argumentsContain {
            let joined = s.arguments.joined(separator: " ")
            if !needles.allSatisfy({ joined.contains($0) }) { return false }
        }
        if let verbs = rule.verbs, !verbs.contains(s.verb ?? "") { return false }
        if let services = rule.services {
            guard let service = s.service, services.contains(where: { glob($0, service) }) else { return false }
        }
        if let name = rule.ancestorName {
            let prefix = rule.ancestorScriptPrefix
            let found = s.ancestors.contains { a in
                a.name == name && (prefix == nil || (a.script.map { pathMatches(prefix!, $0, prefix: true) } ?? false))
            }
            if !found { return false }
        }
        if let hash = rule.fileHash, hash != s.fileHash { return false }
        return true
    }

    static func allows(_ rules: [WatchRule], _ s: WatchSubject) -> Bool { rules.contains { matches($0, s) } }

    /// A rule path with a `*` folder (where a version number was) matches any one folder there,
    /// never a deeper or shallower path. Without `*` it is the old exact (or prefix) match.
    static func pathMatches(_ pattern: String, _ path: String, prefix: Bool) -> Bool {
        let parts = pattern.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.contains("*") else { return prefix ? path.hasPrefix(pattern) : path == pattern }
        let have = path.split(separator: "/", omittingEmptySubsequences: false)
        guard prefix ? have.count >= parts.count : have.count == parts.count else { return false }
        for (i, p) in parts.enumerated() {
            let h = have[i]
            if p == "*" {
                if h.isEmpty || h == "." || h == ".." { return false }
            } else if prefix && i == parts.count - 1 {
                if !h.hasPrefix(p) { return false }
            } else if p != h {
                return false
            }
        }
        return true
    }

    static func glob(_ pattern: String, _ value: String) -> Bool {
        pattern.hasSuffix("*") ? value.hasPrefix(String(pattern.dropLast())) : pattern == value
    }
}

// MARK: - Redaction

/// Keeps tokens and passwords out of everything Watch stores or shows.
enum WatchRedact {
    private static let tokenPattern = try! NSRegularExpression(
        pattern: #"(ghp_|gho_|ghu_|ghs_|ghr_|github_pat_|glpat-|glsa_|phx_|npm_|xox[abposr]-|sk-|AKIA|ASIA)[A-Za-z0-9_\-]{6,}"#)
    private static let assignment = try! NSRegularExpression(
        pattern: #"(?i)\b([A-Z0-9_]*(TOKEN|SECRET|KEY|PASS|PASSWORD|AUTH|CREDENTIAL)[A-Z0-9_]*)\s*=\s*("[^"]*"|'[^']*'|\S+)"#)

    static func text(_ s: String) -> String {
        var out = s
        out = tokenPattern.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1•••")
        out = assignment.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1=•••")
        return out
    }

    /// `security` verbs whose `-p`, `-k` or `-P` value is a password: stealers pass the login
    /// password they phished to `unlock-keychain -p`.
    private static let passwordVerbs: Set = ["unlock-keychain", "create-keychain", "set-keychain-password", "import",
                                             "set-key-partition-list", "set-generic-password-partition-list",
                                             "set-internet-password-partition-list"]

    /// Also hides the value after options that carry a password (`security add-generic-password -w x`,
    /// `security unlock-keychain -p x`) and the password in `dscl . -authonly user x`.
    static func arguments(_ args: [String]) -> [String] {
        var out: [String] = []
        var hideNext = false
        let isAdd = args.contains { $0.hasPrefix("add-") }
        let takesPassword = args.first.map { ($0 as NSString).lastPathComponent } == "security" && args.contains(where: passwordVerbs.contains)
        let authonly = args.firstIndex { $0 == "-authonly" || $0 == "authonly" }
        for (i, a) in args.enumerated() {
            if hideNext || (authonly.map { i >= $0 + 2 } ?? false) { out.append("•••"); hideNext = false; continue }
            out.append(String(text(a).prefix(400)))
            if isAdd, i > 0, a == "-w" || a == "-p" || a == "-P" { hideNext = true }
            if takesPassword, i > 0, a == "-p" || a == "-k" || a == "-P" || a == "-o" { hideNext = true }
        }
        return out
    }
}

// MARK: - Settings: per-detector switches

struct WatchSettings: Codable, Equatable {
    var off: Set<WatchDetector> = []
    /// Banners are paused until then. Events are still recorded, and rank-3 alerts still show.
    var snoozedUntil: Date? = nil
    /// Optional so a file written before these existed still decodes.
    var notificationsOff: Bool? = nil
    var mutedKinds: Set<NotifyKind>? = nil
    /// Decoys add files to the home folder, so they are off until the user turns them on.
    var decoysOn: Bool? = nil

    func isOn(_ d: WatchDetector) -> Bool {
        if WatchDetector.retired.contains(d) { return false }
        return d == .decoys ? decoysOn == true : !off.contains(d)
    }

    func isSnoozed(at now: Date = Date()) -> Bool { snoozedUntil.map { $0 > now } ?? false }

    var notifies: Bool { notificationsOff != true }

    func isMuted(_ kind: NotifyKind) -> Bool { mutedKinds?.contains(kind) ?? false }

    /// Whether a notification of this kind shows now. Rank 3 (a fake password window, a keychain
    /// grab, a worm's file) always does: switching banners off must not hide those.
    func allows(_ kind: NotifyKind, rank: Int = 0, at now: Date = Date()) -> Bool {
        if rank >= 3 { return true }
        return notifies && !isMuted(kind) && !isSnoozed(at: now)
    }
}

/// What a notification is about, each with its own mute on the Watch page's bell.
enum NotifyKind: String, Codable, CaseIterable, Identifiable {
    case watch, unlock, release

    /// The kinds the bell lists. Nothing in Keyling posts `release` (an add-on may), so a switch for
    /// it would control nothing; it stays a case so a saved mute still decodes.
    static var allCases: [NotifyKind] { [.watch, .unlock] }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .watch: "Watch findings"
        case .unlock: "Secrets unlocked or used"
        case .release: "Release finished"
        }
    }
}

/// "Pause banners": for the UI, a CLI command and the Watcher. The setting lives in
/// watch-settings.json, so a CLI in another process can set it and the app picks it up.
enum WatchSnooze {
    enum Choice: String, CaseIterable { case hour, tomorrow }

    /// One hour from now, or 8:00 tomorrow.
    static func until(_ choice: Choice, now: Date = Date(), calendar: Calendar = .current) -> Date {
        switch choice {
        case .hour: return now.addingTimeInterval(3600)
        case .tomorrow:
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
            return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow) ?? tomorrow
        }
    }

    /// Writes the snooze (nil ends it) into the settings file, keeping the other settings.
    static func set(_ until: Date?, paths: WatchPaths = .support) {
        var settings = WatchFiles.load(WatchSettings.self, from: paths.settings) ?? WatchSettings()
        settings.snoozedUntil = until
        WatchFiles.save(settings, to: paths.settings)
    }

    /// For a status line: "Banners paused until 09:30", or nil when not paused.
    static func describe(_ settings: WatchSettings, now: Date = Date()) -> String? {
        untilText(settings, now: now).map { "Banners paused until \($0). Fake password windows and keychain grabs still show." }
    }

    /// "09:30" today, with the date on another day; nil when not paused.
    static func untilText(_ settings: WatchSettings, now: Date = Date()) -> String? {
        guard let until = settings.snoozedUntil, until > now else { return nil }
        let f = DateFormatter()
        f.dateStyle = Calendar.current.isDate(until, inSameDayAs: now) ? .none : .short
        f.timeStyle = .short
        return f.string(from: until)
    }
}

/// Small JSON files in the support folder, written 0600.
enum WatchFiles {
    static func load<T: Decodable>(_ type: T.Type, from path: String) -> T? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, to path: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? write(data, to: path)
    }

    /// Replaces the file whole, and it is never readable by others, not even for a moment.
    static func write(_ data: Data, to path: String) throws {
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = path + ".tmp"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CLIError("could not write \(tmp): \(String(cString: strerror(errno)))") }
        fchmod(fd, 0o600)
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == data.count, rename(tmp, path) == 0 else {
            unlink(tmp)
            throw CLIError("could not write \(path)")
        }
    }
}
