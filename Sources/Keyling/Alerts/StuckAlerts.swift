import CoreGraphics
import Foundation

/// "Tell me on Discord when an agent is stuck". Written only by the app; the sandbox keeps
/// agents from writing it, so they cannot switch alerts on or point them at another channel.
struct DiscordAlertSettings: Codable, Equatable {
    var enabled = false
    /// A tier C `discord` secret and the event in it whose webhook gets the alerts.
    var secretId: String?
    var event: String?
    /// How long an agent waits, and how long the user has been away, before Keyling posts.
    var minutes = DiscordAlertSettings.defaultMinutes

    static let defaultMinutes = 2
    static let minuteChoices = [1, 2, 5, 10, 15, 30]
    static let fileName = "discord-alerts.json"
    static var path: String { Support.path(fileName) }

    var isReady: Bool { enabled && secretId != nil && event != nil }

    static func load(from path: String = path) -> DiscordAlertSettings {
        guard let data = FileManager.default.contents(atPath: path),
              var settings = try? JSONDecoder().decode(DiscordAlertSettings.self, from: data) else { return DiscordAlertSettings() }
        settings.minutes = min(max(settings.minutes, 1), 60)
        return settings
    }

    func save(to path: String = DiscordAlertSettings.path) throws {
        if path == Self.path { try Support.ensureFolder() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try WatchFiles.write(encoder.encode(self), to: path)
    }
}

/// The user is away when the screen is locked or nothing was typed or clicked for `minutes`.
struct AwayProbe {
    var idleSeconds: () -> TimeInterval
    var screenLocked: () -> Bool

    func isAway(minutes: Int) -> Bool { screenLocked() || idleSeconds() >= TimeInterval(minutes * 60) }

    static let system = AwayProbe(
        idleSeconds: {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        },
        screenLocked: {
            if DebugSeams.isAway { return true }
            guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
            return session["CGSSessionScreenIsLocked"] as? Bool ?? false
        })
}

/// Something an agent waits on that only the user can give.
enum StuckKind: String, Codable {
    case locked, touchID, deleteApproval
    /// GitHub actions an agent left in the queue. One per absence, however many there are.
    case queued
}

struct StuckEvent: Equatable {
    var key: String
    var kind: StuckKind
    /// The secret it waits on, when there is one: the event ends when the caller's grant opens.
    var secretId: String?
    var who: String
    var repo: String?
    var started: Date
    /// The prompt or popup is over without an answer; the agent still waits.
    var unanswered = false
    var posted = false
    /// For `queued`: how many actions went into the queue during this absence.
    var count = 1

    var waitingFor: String {
        switch kind {
        case .locked: "\(AlertText.label(secretId ?? "a secret", cap: 30)) is locked for it. Approve Touch ID on the Mac when it asks again"
        case .touchID: "a Touch ID request went unanswered. Open Keyling on the Mac"
        case .deleteApproval: "a delete needs your approval and nobody answered. Check the agent on the Mac"
        case .queued: "\(count == 1 ? "a GitHub action is" : "\(count) GitHub actions are") queued for your approval. "
            + "Approve or reject them in Keyling on the Mac"
        }
    }
}

/// The open stuck events. One per key: a gh call that hits the lock again keeps its first start.
final class StuckTracker {
    /// After this an unresolved event is dropped, posted or not.
    static let lifetime: TimeInterval = 30 * 60

    private let lock = NSLock()
    private var events: [String: StuckEvent] = [:]
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    /// True when this starts the event; a repeat only counts once more.
    @discardableResult
    func begin(_ key: String, kind: StuckKind, secretId: String? = nil, who: String, repo: String?) -> Bool {
        lock.withLock {
            prune()
            guard events[key] == nil else {
                events[key]?.count += 1
                return false
            }
            events[key] = StuckEvent(key: key, kind: kind, secretId: secretId, who: who, repo: repo, started: now())
            return true
        }
    }

    /// Ends the queue's event once the user typed or clicked since it began: they are back, and
    /// the next absence gets its own message.
    func userIsBack(idleSeconds: TimeInterval) {
        lock.withLock {
            let t = now()
            events = events.filter { $0.value.kind != .queued || idleSeconds >= t.timeIntervalSince($0.value.started) }
        }
    }

    /// The prompt or popup closed. Approved, or any typing or clicking since it opened (the user was
    /// there and said no), ends it. Otherwise nobody answered and the agent still waits.
    func end(_ key: String, approved: Bool, idleSeconds: TimeInterval) {
        lock.withLock {
            guard let event = events[key] else { return }
            if approved || idleSeconds < now().timeIntervalSince(event.started) {
                events[key] = nil
            } else {
                events[key]?.unanswered = true
            }
        }
    }

    /// Unposted events that have waited at least `minutes`.
    func due(minutes: Int) -> [StuckEvent] {
        lock.withLock {
            prune()
            let t = now()
            return events.values.filter { !$0.posted && t.timeIntervalSince($0.started) >= TimeInterval(minutes * 60) }
                .sorted { ($0.started, $0.key) < ($1.started, $1.key) }
        }
    }

    func markPosted(_ keys: [String]) { lock.withLock { for key in keys { events[key]?.posted = true } } }

    var isEmpty: Bool { lock.withLock { prune(); return events.isEmpty } }

    var all: [StuckEvent] { lock.withLock { Array(events.values) } }

    /// The queue's event lasts the whole absence, so a long one still gets a single message.
    private func prune() {
        let t = now()
        events = events.filter { $0.value.kind == .queued || t.timeIntervalSince($0.value.started) < Self.lifetime }
    }
}

/// Secrets whose Touch ID prompt went unanswered while nobody was at the Mac. For `quiet` after
/// that, agents asking for one are refused at once instead of raising another prompt; then one
/// prompt may try again. The user is told once per absence: the entry stays until they are back
/// (any typing or clicking since it began, screen unlocked) or the secret is unlocked.
final class AwayLocks {
    static let quiet: TimeInterval = 30 * 60

    private struct Absence {
        var since: Date
        var quietUntil: Date
    }

    private let lock = NSLock()
    private var absences: [String: Absence] = [:]
    private let now: () -> Date
    private let probe: AwayProbe

    init(now: @escaping () -> Date = Date.init, probe: AwayProbe) {
        self.now = now
        self.probe = probe
    }

    /// A prompt for `secretId` that opened at `asked` failed. Returns true when this starts an
    /// absence: nobody touched the Mac while it was up, and none was open yet.
    func promptFailed(_ secretId: String, asked: Date) -> Bool {
        lock.withLock {
            prune()
            let t = now()
            let open = t.timeIntervalSince(asked)
            // A prompt that failed at once (no Touch ID with the lid closed) says nothing about who is there.
            // A denied one doesn't count either: pressing Deny is a click.
            guard probe.screenLocked() || (open >= 30 && probe.idleSeconds() >= open) else { return false }
            if absences[secretId] != nil {
                absences[secretId]?.quietUntil = t.addingTimeInterval(Self.quiet)
                return false
            }
            absences[secretId] = Absence(since: t, quietUntil: t.addingTimeInterval(Self.quiet))
            return true
        }
    }

    func isQuiet(_ secretId: String) -> Bool {
        lock.withLock {
            prune()
            return absences[secretId].map { now() < $0.quietUntil } ?? false
        }
    }

    /// The user was already told about this absence.
    func isNotified(_ secretId: String) -> Bool { lock.withLock { prune(); return absences[secretId] != nil } }

    func unlocked(_ ids: Set<String>) { lock.withLock { for id in ids { absences[id] = nil } } }

    var isEmpty: Bool { lock.withLock { prune(); return absences.isEmpty } }

    private func prune() {
        guard !absences.isEmpty, !probe.screenLocked() else { return }
        let idle = probe.idleSeconds(), t = now()
        absences = absences.filter { idle >= t.timeIntervalSince($0.value.since) }
    }
}

/// What went to Discord in the last hour. The agent keeps it on disk, so a restart does not reset
/// the limits. (Deleting the file does: same-user code can, which makes this a brake, not a wall.)
struct AlertLedger: Codable, Equatable {
    struct Sent: Codable, Equatable {
        var date: Date
        /// `stuck`, or the caller group of a `keyling notify`.
        var source: String
    }

    var sent: [Sent] = []

    static let fileName = "discord-alerts-sent.json"
    static var path: String { Support.path(fileName) }

    static let stuckSource = "stuck"
    static let stuckGap: TimeInterval = 5 * 60
    static let stuckPerHour = 10
    static let notifyPerCallerPerHour = 3
    static let notifyPerHour = 10

    func recent(_ now: Date) -> [Sent] { sent.filter { now.timeIntervalSince($0.date) < 3600 && $0.date <= now.addingTimeInterval(60) } }

    /// Seconds until a stuck alert may go, or nil when it may go now.
    func stuckWait(_ now: Date) -> TimeInterval? {
        let stuck = recent(now).filter { $0.source == Self.stuckSource }.map(\.date).sorted()
        var wait: TimeInterval = 0
        if let last = stuck.last { wait = max(wait, Self.stuckGap - now.timeIntervalSince(last)) }
        if stuck.count >= Self.stuckPerHour { wait = max(wait, 3600 - now.timeIntervalSince(stuck[stuck.count - Self.stuckPerHour])) }
        return wait > 0 ? wait : nil
    }

    /// Seconds until `caller` may send again, or nil when it may now.
    func notifyWait(caller: String, _ now: Date) -> TimeInterval? {
        let messages = recent(now).filter { $0.source != Self.stuckSource }
        let own = messages.filter { $0.source == caller }.map(\.date).sorted()
        let all = messages.map(\.date).sorted()
        var wait: TimeInterval = 0
        if own.count >= Self.notifyPerCallerPerHour {
            wait = max(wait, 3600 - now.timeIntervalSince(own[own.count - Self.notifyPerCallerPerHour]))
        }
        if all.count >= Self.notifyPerHour { wait = max(wait, 3600 - now.timeIntervalSince(all[all.count - Self.notifyPerHour])) }
        return wait > 0 ? wait : nil
    }

    mutating func record(_ source: String, at now: Date) {
        sent = recent(now) + [Sent(date: now, source: source)]
    }

    static func load(from path: String = path) -> AlertLedger {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = FileManager.default.contents(atPath: path), let ledger = try? decoder.decode(AlertLedger.self, from: data)
        else { return AlertLedger() }
        return ledger
    }

    func save(to path: String = AlertLedger.path) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(self) else { return }
        try? WatchFiles.write(data, to: path)
    }
}

/// The words of every alert. No paths, no secrets: the Mac's name, a repo folder name, who asked.
enum AlertText {
    static let maxMessage = 200

    /// Names from process titles and folders: letters, digits and a few marks, short.
    static func label(_ text: String, cap: Int = 40) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-(),'"))
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter { allowed.contains($0) && $0.isASCII }))
        return String(PromptText.clean(kept, cap: cap * 2).prefix(cap)).trimmingCharacters(in: .whitespaces)
    }

    static func whereFrom(who: String, repo: String?) -> String {
        let repo = repo.map { label($0) }.flatMap { $0.isEmpty ? nil : $0 }
        let who = label(who)
        return (repo.map { "an agent in \($0)" } ?? "an agent") + (who.isEmpty ? "" : " (\(who))")
    }

    static func stuck(_ events: [StuckEvent], mac: String) -> String {
        guard let first = events.first else { return "" }
        let more = events.count - 1
        var text = "Keyling on \(label(mac)): \(whereFrom(who: first.who, repo: first.repo)) is waiting: \(first.waitingFor)."
        if more > 0 { text += " And \(more) more \(more == 1 ? "agent is" : "agents are") waiting." }
        return text
    }

    static func agentMessage(_ text: String, who: String, repo: String?, mac: String) -> String {
        "Keyling on \(label(mac)): \(whereFrom(who: who, repo: repo)) says: \(text)"
    }

    static func awayLocked(_ secretId: String) -> String {
        "Nobody answered Touch ID for \(label(secretId, cap: 30)). Agents that need it are told to stop and wait until you are back; "
            + "GitHub actions that can wait go into Keyling's queue for you."
    }

    static func test(mac: String) -> String {
        "Keyling on \(label(mac)): test message. Alerts about waiting agents will arrive here."
    }

    private static let urlPattern = try! NSRegularExpression(
        pattern: #"(?i)\b(?:[a-z][a-z0-9+.-]*://\S+|www\.\S+|[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|net|org|io|dev|co|gg|me|xyz|ly|ai|de)(?:[/:?#]\S*)?)"#)
    private static let mentionPatterns = [#"<[@#][!&]?[0-9]+>"#, #"(?i)@(everyone|here)\b"#, #"<a?:[A-Za-z0-9_]+:[0-9]+>"#]
        .map { try! NSRegularExpression(pattern: $0) }
    /// A long run of letters and digits with both in it reads as a token, whatever its prefix.
    /// Not across `/` or `-`: branch names and paths stay readable.
    private static let tokenLike = try! NSRegularExpression(pattern: #"[A-Za-z0-9_]{24,}"#)

    /// An agent's own words, made safe for the user's channel: one line, no links, no mentions, no
    /// key-shaped strings, at most 200 characters. Markdown that could hide text is flattened.
    static func cleanAgentText(_ raw: String, markdown: Bool = true) -> String {
        var text = PromptText.clean(raw, cap: 2000)
        for (_, regex) in PromptGuard.patterns { text = replace(regex, in: text, with: "[key removed]") }
        text = replace(try! NSRegularExpression(pattern: #"(kl|dl)cap_[A-Za-z0-9]+"#), in: text, with: "[key removed]")
        text = replace(urlPattern, in: text, with: "[link removed]")
        for regex in mentionPatterns { text = replace(regex, in: text, with: "[mention removed]") }
        text = replaceMatches(tokenLike, in: text) { match in
            match.contains(where: \.isNumber) && match.contains(where: \.isLetter) ? "[key removed]" : match
        }
        text = text.replacingOccurrences(of: "@", with: "(at)").trimmingCharacters(in: .whitespaces)
        if text.count > maxMessage { text = String(text.prefix(maxMessage - 1)) + "…" }
        return markdown ? escapeMarkdown(text) : text
    }

    /// Discord reads these as inline formatting; escaped, they show as typed. The text never starts
    /// a line (the message names its source first), so heading and list marks need nothing.
    static func escapeMarkdown(_ text: String) -> String {
        var out = ""
        for c in text {
            if "\\`*_~|".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                       withTemplate: NSRegularExpression.escapedTemplate(for: template))
    }

    private static func replaceMatches(_ regex: NSRegularExpression, in text: String, _ transform: (String) -> String) -> String {
        var out = text
        for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let r = Range(m.range, in: out) else { continue }
            out.replaceSubrange(r, with: transform(String(out[r])))
        }
        return out
    }
}
