import Foundation
import Security

/// Posts Keyling's own alerts to the user's Discord webhook. Keyling opens the sealed record itself;
/// nothing an agent runs ever holds the webhook URL.
enum DiscordAlertPoster {
    /// A Discord secret that can carry alerts: tier C, so posting never waits for Touch ID.
    struct Webhook: Equatable, Identifiable {
        var secretId: String
        var events: [String]
        var id: String { secretId }
    }

    static func webhooks(_ secrets: [SecretOps.Info]) -> [Webhook] {
        secrets.filter { $0.policy.profile == ProxyProfile.discord.name && $0.policy.tierValue == .c }
            .map { Webhook(secretId: $0.id, events: $0.policy.valueNames ?? []) }
            .filter { !$0.events.isEmpty }
            .sorted { $0.secretId < $1.secretId }
    }

    /// `allowed_mentions` empty: even a mention that got past the cleaning pings nobody.
    static func body(_ text: String) -> Data {
        let object: [String: Any] = ["content": text, "allowed_mentions": ["parse": [String]()]]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    static func head(pair: String, length: Int) -> Data {
        Data(("POST /api/webhooks/\(pair) HTTP/1.1\r\nHost: \(DiscordPolicy.host)\r\nUser-Agent: Keyling\r\n"
            + "Content-Type: application/json\r\nContent-Length: \(length)\r\nConnection: close\r\n\r\n").utf8)
    }

    /// The `id/token` for `event`, from the record's sealed value.
    static func pair(in value: String, event: String) throws -> String {
        guard let hooks = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: String], let pair = hooks[event],
              pair.range(of: DiscordPolicy.pairPattern, options: .regularExpression) != nil
        else { throw CLIError("the Discord secret has no webhook named \(PromptText.quoted(event, cap: 40))") }
        return pair
    }

    /// The chosen webhook's `id/token`: the kept copy while the record is unchanged, else from the
    /// sealed record, which is then kept for next time.
    static func webhookPair(_ settings: DiscordAlertSettings, store: DiscordWebhookStore = .keychain,
                            load: (String) throws -> SecretRecord = Secrets.load,
                            open: (SecretRecord) throws -> String = { try Secrets.open($0, reason: "post a Keyling alert") }) throws -> String {
        guard let id = settings.secretId, let event = settings.event else { throw CLIError("no Discord webhook chosen") }
        let record = try load(id)
        let policy = try record.decodedPolicy()
        guard policy.profile == ProxyProfile.discord.name, policy.tierValue == .c else {
            throw CLIError("\(id) is not a Discord webhook that opens without Touch ID")
        }
        let account = id + "/" + event
        if let kept = store.read(account), kept.digest == record.digest { return kept.pair }
        let pair = try pair(in: try open(record), event: event)
        do { try store.write(account, pair, record.digest) } catch {
            AgentNotify.log("Discord webhook not kept for alerts while the screen is locked: \(error)")
        }
        return pair
    }

    static func post(_ text: String, settings: DiscordAlertSettings) throws {
        let pair = try webhookPair(settings)
        let body = body(text)
        let upstream = try Upstream(host: DiscordPolicy.host)
        try upstream.connect()
        try upstream.send(head(pair: pair, length: body.count) + body)
        var response = Data()
        while response.count < 16, let chunk = try upstream.receive(timeout: 20) { response += chunk }
        let status = Int(String(decoding: response.dropFirst(9).prefix(3), as: UTF8.self)) ?? 0
        guard (200..<300).contains(status) else { throw CLIError("Discord answered \(status == 0 ? "nothing" : String(status))") }
    }
}

/// The alert webhook's `id/token`, kept in the login keychain where only Keyling reads it without a
/// dialog. The sealed record's Secure Enclave key can't be used while the screen is locked, which
/// is exactly when alerts are needed. A deliberate trade-off: the webhook only lets its holder post
/// to that channel. Kept with the record's digest, so a changed record is opened again.
struct DiscordWebhookStore {
    var read: (_ account: String) -> (pair: String, digest: String)?
    var write: (_ account: String, _ pair: String, _ digest: String) throws -> Void

    static let service = "keyling-discord-alert"

    static let keychain = DiscordWebhookStore(
        read: { account in
            // Any process of the user's can add an item under this service; only this team's counts. Checked
            // first: reading another signature's item makes macOS ask for the keychain password.
            guard !DebugSeams.harness, Keychain.isFromThisTeam(account, service: service),
                  var q = try? LoginKeychain.pinned(query(account)) else { return nil }
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            q[kSecReturnData as String] = true
            q[kSecReturnAttributes as String] = true
            var result: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let item = result as? [String: Any], let data = item[kSecValueData as String] as? Data,
                  let digest = item[kSecAttrGeneric as String] as? Data else { return nil }
            return (String(decoding: data, as: UTF8.self), String(decoding: digest, as: UTF8.self))
        },
        write: { account, pair, digest in
            guard !DebugSeams.harness else { return }
            // One webhook carries alerts: a copy for another choice goes.
            let removed = SecItemDelete(try LoginKeychain.pinned(query(nil)) as CFDictionary)
            if removed == errSecInvalidOwnerEdit {
                throw KeychainError(message: "another program's item is in the way: delete \"\(service)\" in Keychain Access")
            }
            guard removed == errSecSuccess || removed == errSecItemNotFound else { throw KeychainError(removed) }
            var q = try LoginKeychain.forAdding(query(account))
            q[kSecAttrLabel as String] = "Keyling: Discord alert webhook"
            q[kSecValueData as String] = Data(pair.utf8)
            q[kSecAttrGeneric as String] = Data(digest.utf8)
            let status = SecItemAdd(q as CFDictionary, nil)
            guard status == errSecSuccess else { throw KeychainError(status) }
        })

    private static func query(_ account: String?) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let account { q[kSecAttrAccount as String] = account }
        return q
    }
}

/// The agent's side: stuck events, `keyling notify`, and when to post. Runs in the agent, which
/// stays up while an event is open.
final class AlertCenter {
    enum NotifyOutcome: Equatable {
        case discord
        /// Shown as a Mac notification; the reason says why not Discord.
        case local(String)
    }

    let tracker: StuckTracker
    let away: AwayLocks
    private var ledger: AlertLedger
    private let lock = NSLock()
    private let now: () -> Date
    private let probe: AwayProbe
    private let settings: () -> DiscordAlertSettings
    private let send: (String, DiscordAlertSettings) throws -> Void
    private let local: (String, String) -> Void
    private let persist: (AlertLedger) -> Void
    private let mac: String
    private let background: (@escaping () -> Void) -> Void
    private static let posting = DispatchQueue(label: "keyling.alerts.post")

    init(now: @escaping () -> Date = Date.init, probe: AwayProbe = .system,
         settings: @escaping () -> DiscordAlertSettings = { DiscordAlertSettings.load() },
         ledger: AlertLedger = AlertLedger.load(), persist: @escaping (AlertLedger) -> Void = { $0.save() },
         send: @escaping (String, DiscordAlertSettings) throws -> Void = DiscordAlertPoster.post,
         local: @escaping (String, String) -> Void = AgentNotify.post, mac: String = AlertCenter.macName,
         background: @escaping (@escaping () -> Void) -> Void = { AlertCenter.posting.async(execute: $0) }) {
        self.now = now
        self.probe = probe
        self.settings = settings
        self.ledger = ledger
        self.persist = persist
        self.send = send
        self.local = local
        self.mac = mac
        self.background = background
        tracker = StuckTracker(now: now)
        away = AwayLocks(now: now, probe: probe)
    }

    static var macName: String { Host.current().localizedName ?? "this Mac" }

    /// Only agents: a dev server or the user's own terminal waiting on a locked secret is not news.
    /// Nor a secret the user was already told about during this absence.
    func begin(_ key: String, kind: StuckKind, secretId: String? = nil, caller: CallerInfo, pid: pid_t) {
        guard caller.callerClass != .human, !(kind == .locked && secretId.map(away.isNotified) == true) else { return }
        let (who, repo) = Self.origin(caller: caller, pid: pid)
        tracker.begin(key, kind: kind, secretId: secretId, who: who, repo: repo)
    }

    func end(_ key: String, approved: Bool) { tracker.end(key, approved: approved, idleSeconds: probe.idleSeconds()) }

    /// The unlock prompt for `secretId`, open since `asked`, failed. When nobody was at the Mac
    /// this tells the user once on the Mac; the stuck event already open goes to Discord as usual.
    func unlockPromptFailed(_ secretId: String, asked: Date) {
        guard away.promptFailed(secretId, asked: asked) else { return }
        local("\(AlertText.label(secretId, cap: 30)) is locked", AlertText.awayLocked(secretId))
    }

    var isIdle: Bool { tracker.isEmpty && away.isEmpty }

    static let queuedKey = "queue"

    /// An agent's gh action went into the queue. The first one of an absence shows on the Mac at
    /// once; Discord gets one message for the absence, like any agent that waits.
    func queued(caller: CallerInfo, pid: pid_t) {
        let (who, repo) = Self.origin(caller: caller, pid: pid)
        guard tracker.begin(Self.queuedKey, kind: .queued, who: who, repo: repo) else { return }
        local("GitHub action queued", "An agent's GitHub action waits for your approval. Approve or reject it from Keyling in the menu bar.")
    }

    /// A grant of `secretId` opened: someone answered, so the absence is over, and the caller that
    /// waited for it (`stuckKey`) no longer waits. Other callers waiting for their own grant still do.
    func granted(_ secretId: String, stuckKey: String) {
        away.unlocked([secretId])
        tracker.end(stuckKey, approved: true, idleSeconds: probe.idleSeconds())
    }

    /// Every few seconds: posts the due events in one message when the user is away and the limits
    /// allow. Events that wait for the limit go out together later.
    func tick() {
        tracker.userIsBack(idleSeconds: probe.screenLocked() ? .infinity : probe.idleSeconds())
        let settings = settings()
        guard settings.isReady else { return }
        let due = tracker.due(minutes: settings.minutes)
        guard !due.isEmpty, probe.isAway(minutes: settings.minutes) else { return }
        let go: Bool = lock.withLock {
            let t = now()
            guard ledger.stuckWait(t) == nil else { return false }
            ledger.record(AlertLedger.stuckSource, at: t)
            persist(ledger)
            return true
        }
        guard go else { return }
        let text = AlertText.stuck(due, mac: mac), send = send, tracker = tracker
        // Discord may take a while to answer; the sweep that closes unlock windows must not wait for it.
        background {
            do {
                try send(text, settings)
                tracker.markPosted(due.map(\.key))
            } catch {
                AgentNotify.log("Discord alert not sent: \(error)")
            }
        }
    }

    /// `keyling notify`: cleaned, limited, and sent to Discord only while the user is away.
    /// `caller` is a caller group; one Claude Code session is one caller whatever program it runs the CLI from.
    func notify(_ raw: String, who: String, repo: String?, caller group: String) throws -> NotifyOutcome {
        let caller = String(group.prefix { $0 != "|" })
        let text = AlertText.cleanAgentText(raw)
        guard !text.isEmpty else { throw CLIError("usage: keyling notify \"<message>\" (nothing left to send)", kind: .usage) }
        let settings = settings()
        return try lock.withLock {
            let t = now()
            if let wait = ledger.notifyWait(caller: caller, t) {
                throw CLIError("too many messages; at most \(AlertLedger.notifyPerCallerPerHour) per hour from one agent. Try again in \(Int(wait.rounded(.up))) s",
                               kind: .retryLater(seconds: Int(wait.rounded(.up))))
            }
            ledger.record(caller, at: t)
            persist(ledger)
            let message = AlertText.agentMessage(text, who: who, repo: repo, mac: mac)
            guard settings.isReady else {
                local("Message from an agent", message)
                return .local("Discord alerts are off in Keyling")
            }
            guard probe.isAway(minutes: settings.minutes) else {
                local("Message from an agent", message)
                return .local("The user is at the Mac")
            }
            do {
                try send(message, settings)
                return .discord
            } catch {
                local("Message from an agent", message)
                return .local("Discord did not take it (\(PromptText.clean("\(error)", cap: 80)))")
            }
        }
    }

    /// Who and where for a process: the short caller name plus its terminal app, and the repo folder.
    static func origin(caller: CallerInfo, pid: pid_t) -> (who: String, repo: String?) {
        var who = caller.who ?? "unknown"
        if let outer = caller.label.components(separatedBy: " ← ").last, !who.contains(outer), outer != "unknown" {
            who += ", " + outer
        }
        let repo = SystemProcessSource().cwd(pid).map { ShellSandbox.repoRoot($0) ?? $0 }
            .map { URL(fileURLWithPath: $0).lastPathComponent }
        return (who, repo)
    }
}
