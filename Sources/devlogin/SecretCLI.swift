import Darwin
import Foundation

/// `devlogin secret …`, `exec`, `unlock` and `lock`: tokens for terminal tools (gh and the like)
/// that only reach the one program they are pinned to, after a fingerprint.
enum SecretCLI {
    static let usage = """
      devlogin secret add <id> --exec <absolute path> --env <VAR> [--window <minutes>] [--expires <date>]
          Stores a token (read from stdin, not echoed) behind Touch ID. It is only ever handed to
          that program, in that environment variable. --window: minutes one fingerprint lasts
          (default 15, 0 = every time).
          --expires <YYYY-MM-DD|90d>: remind from 7 days before, refuse after. --renew-url: where to
          make a new one (default for gh: the GitHub token page).
      devlogin secret expires <id> <YYYY-MM-DD|90d|none>
      devlogin secret list | remove <id>
      devlogin secret repin <id> [--exec <path>]    after the program was updated (Touch ID)
      devlogin secret window <id> <minutes>         change the unlock window (Touch ID)
      devlogin exec <id> -- <args…>
          Runs the pinned program with the token in its environment. Asks for Touch ID unless the
          window is open. DEVLOGIN_NO_PROMPT=1 fails instead of asking.
      devlogin unlock <id> | lock
          Open the window now, or close every window.
    """

    static func run(_ raw: [String]) throws {
        switch raw[0] {
        case "exec": try exec(Array(raw.dropFirst()))
        case "unlock":
            guard raw.count == 2 else { throw CLIError("usage: devlogin unlock <id>") }
            let (record, policy) = try loadChecked(raw[1])
            let reminder = try Expiry.check(record, id: raw[1])
            if let reminder { FileHandle.standardError.write(Data("devlogin: \(reminder)\n".utf8)) }
            _ = try value(raw[1], record: record, policy: policy, action: "unlock", interactive: true, reminder: reminder)
            print("ok: \(raw[1]) is unlocked for \(policy.windowSeconds / 60) min")
        case "lock":
            let closed = Agent.lock()
            print(closed.isEmpty ? "ok: nothing was unlocked" : "ok: locked \(closed.joined(separator: ", "))")
        default: try secret(Array(raw.dropFirst()))
        }
    }

    // MARK: secret …

    private static func secret(_ raw: [String]) throws {
        guard let sub = raw.first else { throw CLIError(usage) }
        let args = try ArgList(Array(raw.dropFirst()))
        switch sub {
        case "list":
            let open = Set(Agent.unlockedIDs())
            for id in try Secrets.ids() {
                let record = try Secrets.load(id)
                let policy = try record.decodedPolicy()
                let state = open.contains(id) ? "unlocked" : "locked"
                let expiry = record.expires.map { "  expires \(Expiry.describe($0))" } ?? ""
                print("\(id)  \(policy.envVar) → \(policy.requestedPath)  window \(policy.windowSeconds / 60) min\(expiry)  [\(state)]")
            }
        case "add":
            guard let id = args.positional.first, let exec = args.options["exec"], let envVar = args.options["env"] else {
                throw CLIError("usage: devlogin secret add <id> --exec <path> --env <VAR> [--window <minutes>]")
            }
            guard id == slugify(id) else { throw CLIError("id may only contain lowercase letters, digits and dashes") }
            guard envVar.range(of: "^[A-Z_][A-Z0-9_]*$", options: .regularExpression) != nil else {
                throw CLIError("--env must be an environment variable name like GH_TOKEN")
            }
            guard (try? Secrets.load(id)) == nil else { throw CLIError("'\(id)' exists; remove it first") }
            let binary = try Secrets.resolvedPath(exec)
            let policy = SecretPolicy(id: id, requestedPath: exec, binary: binary, binarySHA256: try Secrets.sha256(ofFile: binary),
                                      envVar: envVar, windowSeconds: try minutes(args.options["window"] ?? "15") * 60)
            let expires = try args.options["expires"].flatMap(Expiry.parse)
            let value = try readSecretInput()
            var record = try Secrets.seal(value, policy: policy)
            record.expires = expires
            record.renewURL = args.options["renew-url"]
                ?? (URL(fileURLWithPath: binary).lastPathComponent == "gh" ? "https://github.com/settings/tokens" : nil)
            try Secrets.save(record, id: id)
            print("added \(id): only \(binary) gets it, as \(envVar), after Touch ID"
                + (expires.map { "; expires \(Expiry.describe($0))" } ?? "; no expiry set (add one with `devlogin secret expires`)"))
        case "remove":
            guard let id = args.positional.first else { throw CLIError("usage: devlogin secret remove <id>") }
            _ = try Secrets.load(id)
            try Secrets.delete(id)
            _ = Agent.lock()
            print("removed \(id)")
        case "expires":
            guard args.positional.count == 2 else { throw CLIError("usage: devlogin secret expires <id> <YYYY-MM-DD|90d|none>") }
            var record = try Secrets.load(args.positional[0])
            record.expires = try Expiry.parse(args.positional[1])
            try Secrets.save(record, id: args.positional[0])
            print("ok: \(args.positional[0]) " + (record.expires.map { "expires \(Expiry.describe($0))" } ?? "has no expiry"))
        case "repin", "window":
            guard let id = args.positional.first else { throw CLIError(usage) }
            let record = try Secrets.load(id)
            var policy = try record.decodedPolicy()
            let old = policy
            if sub == "window" {
                guard args.positional.count == 2 else { throw CLIError("usage: devlogin secret window <id> <minutes>") }
                policy.windowSeconds = try minutes(args.positional[1]) * 60
            } else {
                policy.requestedPath = args.options["exec"] ?? old.requestedPath
                policy.binary = try Secrets.resolvedPath(policy.requestedPath)
                policy.binarySHA256 = try Secrets.sha256(ofFile: policy.binary)
            }
            let reason = sub == "window"
                ? "change the unlock window of \(id) to \(policy.windowSeconds / 60) min"
                : "trust \(policy.binary) with \(id)"
            let value = try Secrets.open(record, reason: reason)
            var resealed = try Secrets.seal(value, policy: policy)
            resealed.expires = record.expires
            resealed.renewURL = record.renewURL
            try Secrets.save(resealed, id: id)
            _ = Agent.lock()
            print("ok: \(reason)")
        default:
            throw CLIError(usage)
        }
    }

    // MARK: exec

    private static func exec(_ raw: [String]) throws {
        guard raw.count >= 2, raw[1] == "--" else { throw CLIError("usage: devlogin exec <id> -- <args…>") }
        let id = raw[0]
        let programArgs = Array(raw.dropFirst(2))
        let (record, policy) = try loadChecked(id)
        try refuseLeakyArgs(binary: policy.binary, programArgs)
        let reminder = try Expiry.check(record, id: id)
        if let reminder { Expiry.remindOncePerDay(reminder, id: id) }
        let summary = ([URL(fileURLWithPath: policy.binary).lastPathComponent] + programArgs.prefix(2)).joined(separator: " ")
        let value = try value(id, record: record, policy: policy, action: summary,
                              interactive: ProcessInfo.processInfo.environment["DEVLOGIN_NO_PROMPT"] != "1",
                              reminder: reminder)
        UsageLog.write(id: id, action: summary)

        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") }
        env[policy.envVar] = value
        let argv = [policy.binary] + programArgs
        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        execve(policy.binary, cArgs, cEnv)
        throw CLIError("could not start \(policy.binary): \(String(cString: strerror(errno)))")
    }

    /// The record, after checking that the pinned program is still the one Jan approved.
    private static func loadChecked(_ id: String) throws -> (SecretRecord, SecretPolicy) {
        let record = try Secrets.load(id)
        let policy = try record.decodedPolicy()
        let current = try? Secrets.resolvedPath(policy.requestedPath)
        guard current == policy.binary, (try? Secrets.sha256(ofFile: policy.binary)) == policy.binarySHA256 else {
            throw CLIError("\(policy.requestedPath) changed since it was approved (an update, or tampering). "
                + "If you updated it, run `devlogin secret repin \(id)` in a terminal yourself.")
        }
        return (record, policy)
    }

    /// From the open window, or with one fingerprint. Prompts never overlap: concurrent callers
    /// wait for the first one's answer and then reuse its window.
    private static func value(_ id: String, record: SecretRecord, policy: SecretPolicy, action: String,
                              interactive: Bool, reminder: String? = nil) throws -> String {
        if let cached = Agent.cached(id) { return cached }
        guard interactive else { throw CLIError("\(id) is locked; run `devlogin unlock \(id)` (Touch ID)") }

        let lock = try PromptLock(id: id)
        defer { lock.release() }
        if let cached = Agent.cached(id) { return cached }
        if action != "unlock", let until = lock.deniedUntil, until > Date() {
            throw CLIError("\(id): Touch ID was just denied; not asking again for \(Int(until.timeIntervalSinceNow)) s. "
                + "Run `devlogin unlock \(id)` to ask now.")
        }
        let callers = Callers.chain()
        let window = policy.windowSeconds > 0 ? " and keep it open for \(policy.windowSeconds / 60) min" : ""
        let reason = "use \(id) for “\(action)”\(window). Asked by: \(callers)"
        let value: String
        do {
            value = try Secrets.open(record, reason: reason)
        } catch {
            if action != "unlock" { lock.markDenied(for: 60) }
            throw error
        }
        lock.markDenied(for: 0)
        if policy.windowSeconds > 0 {
            do { try Agent.remember(id, value: value, seconds: policy.windowSeconds, note: ([reminder.map { "Note: \($0)" }, "Asked by: \(callers)"].compactMap { $0 }).joined(separator: "\n")) }
            catch { FileHandle.standardError.write(Data("devlogin: window not kept (\(error))\n".utf8)) }
        }
        return value
    }

    /// Commands that would print the token. Not a sandbox (anything the program runs inherits the
    /// variable), but it keeps the token out of agent transcripts.
    private static func refuseLeakyArgs(binary: String, _ args: [String]) throws {
        guard URL(fileURLWithPath: binary).lastPathComponent == "gh" else { return }
        let words = args.filter { !$0.hasPrefix("-") }
        if words.starts(with: ["auth", "token"]) || (words.first == "auth" && args.contains { $0 == "--show-token" || $0 == "-t" }) {
            throw CLIError("refusing to print the token")
        }
    }

    private static func minutes(_ s: String) throws -> Int {
        guard let m = Int(s), (0...24 * 60).contains(m) else { throw CLIError("minutes must be 0…1440") }
        return m
    }

    private static func readSecretInput() throws -> String {
        var value: String
        if isatty(0) == 1 {
            var buffer = [CChar](repeating: 0, count: 8192)
            guard readpassphrase("Token (not shown): ", &buffer, buffer.count, RPP_ECHO_OFF | RPP_REQUIRE_TTY) != nil else {
                throw CLIError("no token entered")
            }
            value = String(cString: buffer)
            buffer.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        } else {
            value = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw CLIError("no token on stdin") }
        return value
    }
}

/// `--key value` options and positional words, for the secret subcommands.
private struct ArgList {
    var positional: [String] = []
    var options: [String: String] = [:]

    init(_ raw: [String]) throws {
        var it = raw.makeIterator()
        while let arg = it.next() {
            if arg.hasPrefix("--") {
                guard let value = it.next() else { throw CLIError("missing value for \(arg)") }
                options[String(arg.dropFirst(2))] = value
            } else {
                positional.append(arg)
            }
        }
    }
}

/// One Touch ID prompt per secret at a time, and a short pause after a denial so a looping
/// background job can't keep raising prompts until one gets approved by reflex.
private final class PromptLock {
    private let fd: Int32
    private let deniedPath: String

    init(id: String) throws {
        try FileManager.default.createDirectory(at: Agent.folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let base = Agent.folder.appendingPathComponent("prompt-\(id)").path
        deniedPath = base + ".denied"
        fd = open(base + ".lock", O_CREAT | O_RDWR, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX) == 0 else { throw CLIError("could not take the prompt lock") }
    }

    var deniedUntil: Date? {
        (try? String(contentsOfFile: deniedPath, encoding: .utf8)).flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
    }

    func markDenied(for seconds: TimeInterval) {
        if seconds <= 0 { unlink(deniedPath); return }
        try? String(Date().addingTimeInterval(seconds).timeIntervalSince1970).write(toFile: deniedPath, atomically: true, encoding: .utf8)
    }

    func release() {
        flock(fd, LOCK_UN)
        close(fd)
    }
}

/// Names of the processes that led to this call, nearest first, e.g. "zsh ← claude ← Terminal".
enum Callers {
    static func chain(limit: Int = 5) -> String {
        var names: [String] = []
        var pid = getppid()
        for _ in 0..<limit where pid > 1 {
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { break }
            var path = [CChar](repeating: 0, count: 4096)
            let name = proc_pidpath(pid, &path, UInt32(path.count)) > 0
                ? URL(fileURLWithPath: String(cString: path)).lastPathComponent
                : withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            names.append(name)
            pid = info.kp_eproc.e_ppid
        }
        return names.isEmpty ? "unknown" : names.joined(separator: " ← ")
    }
}

/// One line per use in ~/Library/Logs/DevLogin/secrets.log. Never the value.
enum UsageLog {
    static func write(id: String, action: String) {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DevLogin")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(id)  \(action)  by: \(Callers.chain())\n"
        let url = folder.appendingPathComponent("secrets.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
