import CryptoKit
import Foundation

/// A gh action that waits for the user, and what became of it.
struct QueueEntry: Codable, Equatable, Identifiable {
    var id: Int
    var intent: GitHubIntent
    /// The secret it runs with, and the record as it was then: a changed record (a new token, a
    /// new policy) skips it.
    var secretId: String
    var digest: String
    var caller: CallerClass
    /// "Claude Code session in ~/workspace/x".
    var askedBy: String
    var asked: Date
    /// nil while it waits.
    var outcome: Outcome?

    struct Outcome: Codable, Equatable {
        enum Kind: String, Codable {
            case done, failed, skipped, rejected
        }

        var kind: Kind
        var text: String
        var at: Date
    }

    var isWaiting: Bool { outcome == nil }

    /// What running it depends on: the action, and the secret and caller it runs as.
    var fingerprint: Data {
        struct Running: Encodable {
            var intent: GitHubIntent, secretId: String, digest: String, caller: CallerClass
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = (try? encoder.encode(Running(intent: intent, secretId: secretId, digest: digest, caller: caller))) ?? Data()
        return Data(SHA256.hash(data: bytes))
    }
}

/// The queue file, `<support>/github-queue.json` (0600). Only the agent writes it; the app reads it.
/// With the sandbox on, agents can't write it, so an entry can't change between the user seeing it
/// and approving it; with it off, an entry that no longer matches what the agent queued is skipped.
/// Ids are never reused.
struct QueueFile: Codable, Equatable {
    var nextId = 1
    var entries: [QueueEntry] = []

    static let fileName = "github-queue.json"
    static var path: String { Support.path(fileName) }
    /// After this an entry is gone, waiting or not.
    static let lifetime: TimeInterval = 24 * 3600

    /// An empty queue when there is no file; an error when there is one that can't be read.
    static func read(from path: String = path, now: Date = Date()) throws -> QueueFile {
        guard let data = FileManager.default.contents(atPath: path) else { return QueueFile() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var file = try decoder.decode(QueueFile.self, from: data)
        file.entries.removeAll { now.timeIntervalSince($0.asked) >= lifetime || $0.asked > now.addingTimeInterval(60) }
        return file
    }

    static func load(from path: String = path, now: Date = Date()) -> QueueFile { (try? read(from: path, now: now)) ?? QueueFile() }

    /// The next id after every number still legible in a file that no longer decodes.
    static func nextId(salvagedFrom data: Data) -> Int {
        let text = String(decoding: data, as: UTF8.self)
        let pattern = try! NSRegularExpression(pattern: #""(nextId|id)"\s*:\s*([0-9]{1,9})"#)
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reduce(1) { next, match in
            guard let key = Range(match.range(at: 1), in: text), let number = Range(match.range(at: 2), in: text).flatMap({ Int(text[$0]) })
            else { return next }
            return max(next, text[key] == "nextId" ? number : number + 1)
        }
    }

    func save(to path: String = path) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        try WatchFiles.write(encoder.encode(self), to: path)
    }

    var waiting: [QueueEntry] { entries.filter(\.isWaiting) }
}

/// The agent's side of the queue: adds what an agent asked for while the user was away, and runs
/// what the user approved.
final class GitHubQueue {
    /// Beyond this many waiting entries an action is refused, as without the queue: a looping agent can't bury the list.
    static let maxWaiting = 30

    private let lock = NSLock()
    /// Ids being sent now: a second approval (the menu and the CLI at once) can't send them again.
    private var running: Set<Int> = []
    /// Each entry this agent queued, as it queued it. With the sandbox off any of the user's
    /// processes can write the file, so what runs must match this, not merely what the file says.
    private var queued: [Int: Data] = [:]
    /// The next id as far as this agent knows, so a file that went missing or unreadable can't hand out a number again.
    private var nextId = 1
    private let path: String
    private let now: () -> Date
    private let log: (QueueEntry, QueueEntry.Outcome.Kind, _ status: Int) -> Void
    private let note: (String) -> Void

    init(path: String = QueueFile.path, now: @escaping () -> Date = Date.init,
         log: @escaping (QueueEntry, QueueEntry.Outcome.Kind, Int) -> Void = GitHubQueue.writeLog,
         note: @escaping (String) -> Void = AgentNotify.log) {
        self.path = path
        self.now = now
        self.log = log
        self.note = note
    }

    /// One proxy.log line per outcome, with GitHub's status when it was sent (else 0).
    static func writeLog(_ entry: QueueEntry, _ kind: QueueEntry.Outcome.Kind, _ status: Int) {
        let request = entry.intent.request
        ProxyLog.write(.init(pid: 0, caller: entry.caller.rawValue, method: request.method, path: request.path, status: status,
                             rule: "queue-\(kind.rawValue)", profile: ProxyProfile.github.name, id: entry.secretId))
    }

    /// Throws when the file could not be written: nothing changed then, whatever `body` did.
    private func change<T>(_ body: (inout QueueFile) -> T) throws -> T {
        try lock.withLock {
            var file: QueueFile
            do { file = try QueueFile.read(from: path, now: now()) } catch {
                file = keepUnreadable(error)
            }
            file.nextId = max(file.nextId, nextId, (file.entries.map(\.id).max() ?? 0) + 1)
            let result = body(&file)
            nextId = file.nextId
            do { try file.save(to: path) } catch {
                note("the GitHub queue was not saved: \(error)")
                throw CLIError("the GitHub queue was not saved: \(error)")
            }
            return result
        }
    }

    /// Its entries are lost to the queue, but the bytes stay in `<file>.bad` for the user to look at.
    private func keepUnreadable(_ error: Error) -> QueueFile {
        let data = FileManager.default.contents(atPath: path) ?? Data()
        do { try WatchFiles.write(data, to: path + ".bad") } catch { note("the unreadable GitHub queue was not kept: \(error)") }
        note("the GitHub queue file could not be read (\(error)); its waiting entries are dropped, a copy is in \(QueueFile.fileName).bad")
        var file = QueueFile()
        file.nextId = QueueFile.nextId(salvagedFrom: data)
        return file
    }

    var entries: [QueueEntry] { lock.withLock { QueueFile.load(from: path, now: now()).entries } }

    var hasWaiting: Bool { entries.contains(where: \.isWaiting) }

    /// The entry's id. The same action from the same secret already waiting keeps its id, so a
    /// retry never queues it twice. nil when the queue is full or can't be saved.
    func add(_ intent: GitHubIntent, secretId: String, digest: String, caller: CallerClass, askedBy: String) -> Int? {
        (try? change { file in
            var entry = QueueEntry(id: file.nextId, intent: intent, secretId: secretId, digest: digest, caller: caller,
                                   askedBy: askedBy, asked: now())
            // Asked again (after a restart too): the agent vouches for it as it is asked now.
            if let same = file.waiting.first(where: { $0.intent == intent && $0.secretId == secretId }) {
                entry.id = same.id
                queued[same.id] = entry.fingerprint
                return same.id
            }
            guard file.waiting.count < Self.maxWaiting else { return nil }
            file.nextId += 1
            file.entries.append(entry)
            queued[entry.id] = entry.fingerprint
            return entry.id
        }) ?? nil
    }

    func reject(_ ids: Set<Int>) throws {
        for id in ids { try record(id, .rejected, "rejected") }
    }

    func record(_ id: Int, _ kind: QueueEntry.Outcome.Kind, _ text: String, status: Int = 0) throws {
        let recorded: QueueEntry? = try change { file in
            guard let i = file.entries.firstIndex(where: { $0.id == id && $0.isWaiting }) else { return nil }
            file.entries[i].outcome = .init(kind: kind, text: text, at: now())
            queued[id] = nil
            return file.entries[i]
        }
        if let recorded { log(recorded, kind, status) }
    }

    /// Runs the waiting entries among `ids`, one Touch ID per secret for all of them. Returns the
    /// entries with their outcomes.
    /// `who`: the caller that sent the approval, named in the prompt.
    func approve(_ ids: Set<Int>, by who: String, runner: QueueRunner = .live) throws -> [QueueEntry] {
        var chosen = entries.filter { ids.contains($0.id) && $0.isWaiting }
        guard !chosen.isEmpty else { throw CLIError("nothing waiting under \(ids.sorted().map { "#\($0)" }.joined(separator: ", "))", kind: .usage) }
        // An outcome that can't be saved would leave a sent action waiting, to be sent again.
        try change { _ in }
        let known = lock.withLock { queued }
        for entry in chosen where known[entry.id] != entry.fingerprint {
            try record(entry.id, .skipped, known[entry.id] == nil ? Self.queuedBeforeRestart
                : "it changed in the queue file since Keyling queued it")
        }
        chosen.removeAll { known[$0.id] != $0.fingerprint }
        for (secretId, group) in Dictionary(grouping: chosen, by: \.secretId).sorted(by: { $0.key < $1.key }) {
            let record: SecretRecord, policy: SecretPolicy
            do { (record, policy) = try runner.load(secretId) } catch {
                for entry in group { try self.record(entry.id, .skipped, "\(secretId) can't be read: \(error)") }
                continue
            }
            let current = group.filter { $0.digest == record.digest }
            for entry in group where entry.digest != record.digest {
                try self.record(entry.id, .skipped, "\(secretId) changed since it was queued (a new token or policy)")
            }
            guard !current.isEmpty else { continue }
            let authorization = try runner.unlock(record, PromptText.touchID("approve " + Self.reason(current), by: who))
            // The prompt may have stood open a while: what was rejected or run meanwhile stays as it is.
            let claimed = claim(current.map(\.id))
            defer { lock.withLock { running.subtract(claimed) } }
            for entry in current where claimed.contains(entry.id) {
                let (kind, text, status) = Self.run(entry, policy: policy, authorization: authorization, runner: runner)
                try self.record(entry.id, kind, text, status: status)
            }
        }
        return entries.filter { ids.contains($0.id) }
    }

    /// With the sandbox off any of the user's processes can write the file, and the digest and head
    /// commit it holds with it, so an entry this agent didn't queue can't be told from a forged one.
    static let queuedBeforeRestart = "queued before Keyling restarted (or written by something else): ask the agent to queue it again"

    private func claim(_ ids: [Int]) -> Set<Int> {
        lock.withLock {
            let waiting = Set(QueueFile.load(from: path, now: now()).waiting.map(\.id))
            let claimed = Set(ids).intersection(waiting).subtracting(running)
            running.formUnion(claimed)
            return claimed
        }
    }

    /// The numbers first: the prompt cuts a long text, and every action must still be named.
    static func reason(_ entries: [QueueEntry]) -> String {
        guard entries.count > 1 else { return entries.map(\.intent.summary).joined() }
        return "\(entries.count) queued GitHub actions (" + entries.map { "#\($0.id)" }.joined(separator: ", ") + "): "
            + entries.map(\.intent.summary).joined(separator: "; ")
    }

    /// Checks again, then sends. The policy is the record's as it is now; a pull request that was
    /// closed or got new commits since is skipped, not acted on.
    static func run(_ entry: QueueEntry, policy: SecretPolicy, authorization: String,
                    runner: QueueRunner) -> (QueueEntry.Outcome.Kind, String, status: Int) {
        let request = entry.intent.request
        let extra = (policy.extraAllow ?? []).compactMap { try? RoutePattern.parseExtra($0) }
        if case .deny(let rule, _) = ProxyProfile.github.check(request, caller: entry.caller, extraAllow: extra, policy: policy) {
            return (.skipped, "Keyling's policy now refuses it (\(rule))", 0)
        }
        if let pr = entry.intent.pullRequest {
            guard let now = runner.pullRequest(entry.intent.repo, pr.number, authorization) else {
                return (.failed, "GitHub didn't say whether the pull request is still open", 0)
            }
            guard now.state == "OPEN" else { return (.skipped, "the pull request is \(now.state.lowercased()) now", 0) }
            guard now.headSha == pr.headSha else { return (.skipped, "the pull request has new commits since it was queued", 0) }
        }
        guard let (status, body) = runner.send(request, authorization) else { return (.failed, "GitHub did not answer", 0) }
        let answer = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let message = (answer?["message"] as? String).map { ": " + PromptText.clean($0, cap: 120) } ?? ""
            return (.failed, "GitHub answered \(status)\(message)", status)
        }
        if let url = answer?["html_url"] as? String { return (.done, "done: \(PromptText.clean(url, cap: 120))", status) }
        return (.done, "done", status)
    }
}

/// What running the queue touches, so tests can stand in for the keychain, Touch ID and GitHub.
struct QueueRunner {
    var load: (String) throws -> (SecretRecord, SecretPolicy)
    /// One Touch ID with `reason` as its text; the Authorization header value.
    var unlock: (SecretRecord, String) throws -> String
    var pullRequest: (_ repo: String, _ number: Int, _ authorization: String) -> GitHubIntent.PullRequestState?
    var send: (ProxyRequest, _ authorization: String) -> (Int, Data)?

    static let live = QueueRunner(
        load: { id in
            let record = try Secrets.load(id)
            return (record, try record.decodedPolicy())
        },
        unlock: { record, reason in
            var value = ""
            try AgentServer.broker.run("queue:\(UUID().uuidString)") {
                value = try Secrets.open(record, reason: reason)
            }
            guard let authorization = ProxyProfile.github.authorization(value),
                  authorization.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) })
            else { throw CLIError("the stored value cannot go in a header") }
            return authorization
        },
        pullRequest: { GitHubLookup.pullRequest(repo: $0, number: $1, authorization: $2) },
        send: { request, authorization in
            GitHubLookup.send(request.method, request.path, body: Data(request.body), authorization: authorization, timeout: 30)
        })
}

/// The queue in words, for the CLI, the menu bar and the window alike.
enum QueueText {
    /// "Claude Code session in ~/workspace/x · 10:42" (with the day when it was not today).
    static func asked(_ entry: QueueEntry, now: Date = Date()) -> String {
        let time = DateFormatter()
        time.dateStyle = Calendar.current.isDate(entry.asked, inSameDayAs: now) ? .none : .short
        time.timeStyle = .short
        return "\(entry.askedBy) · \(time.string(from: entry.asked))"
    }

    static func state(_ entry: QueueEntry) -> String {
        guard let outcome = entry.outcome else { return "waiting" }
        return outcome.kind == .done || outcome.kind == .rejected ? outcome.text : "\(outcome.kind.rawValue): \(outcome.text)"
    }

    static func list(_ entries: [QueueEntry], now: Date = Date()) -> String {
        guard !entries.isEmpty else { return "Nothing queued.\n" }
        return entries.map { entry in
            var line = "#\(entry.id)  \(entry.intent.summary)\n    asked by \(asked(entry, now: now)) · \(state(entry))\n"
            if let text = entry.intent.text { line += "    \"\(text)\"\n" }
            return line
        }.joined()
    }
}
