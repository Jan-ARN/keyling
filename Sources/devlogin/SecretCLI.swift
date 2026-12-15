import Darwin
import Foundation

/// `keyling secret …`, `exec`, `unlock`, `lock`, `repin` and `policy`: tokens for terminal tools
/// that only reach the one program they are pinned to, after a fingerprint. gh runs in proxy
/// mode: it only ever holds a capability, and Keyling's agent adds the real token per request.
enum SecretCLI {
    #if DEBUG
    static let commands: Set = ["secret", "exec", "unlock", "lock", "repin", "policy", "check-touch-id", "config", "debug-prompt"]
    #else
    static let commands: Set = ["secret", "exec", "unlock", "lock", "repin", "policy", "check-touch-id", "config"]
    #endif

    static var usage: String { usageHead + profileUsage + usageTail }

    static let usageHead = """
      keyling secret add <id> --exec <absolute path> --env <VAR> [--window <minutes>] [--expires <date>] [--renew-url <url>]
          Stores a token (read from stdin, not echoed) behind Touch ID. gh is used through Keyling's
          proxy and never sees the token; other programs get it in <VAR>. --window: idle minutes one
          fingerprint lasts (default 15; at most 8 h in a row). Replacing an existing id asks for Touch ID.
    """

    /// Built from the profiles, so an add-on's profiles show up with their options.
    static var profileUsage: String {
        let profiles = ProxyProfile.all.filter { $0.name != ProxyProfile.github.name }
        let width = profiles.map(\.name.count).max() ?? 0
        return "\n  keyling secret add <id> --profile <\(profiles.map(\.name).joined(separator: "|"))> --exec <absolute path> [options]\n"
            + "      A token used only through Keyling's proxy; the program holds a capability instead.\n"
            + profiles.map { "        \($0.name.padding(toLength: width, withPad: " ", startingAt: 0))  \($0.usage)\n" }.joined()
            + """
                    --tier A|B|C: A = 15 min idle and closes on screen lock (gh), B = one Touch ID per 8 h
                    (PostHog), C = no Touch ID, still sealed (Discord). Each profile has its own default.

              """
    }

    static let usageTail = """
      keyling secret setup-gh [--user <github login>]
          Writes gh's config for the proxy (ssh for git, no aliases, no token).
      keyling secret list | remove <id>                 remove asks for Touch ID
      keyling secret expires <id> <YYYY-MM-DD|90d|none>   (Touch ID)
      keyling secret renew-url <id> <https://github.com/…|none>   (Touch ID)
      keyling secret window <id> <minutes>              (Touch ID)
      keyling secret environment <id> <prod|dev>        profiles with prod and dev rules: which apply (Touch ID)
      keyling repin <id> [--exec <path>]                trust the program after an update and unlock (Touch ID)
      keyling policy allow [<id>] '<METHOD /path/with/*>'   allow one more write through the proxy (Touch ID)
      keyling exec <id>[,<id>…] -- <args…>
          Runs the pinned program. Asks for Touch ID unless the window is open. Several ids (proxy
          profiles other than gh, all pinned to the same program) give it one session each, e.g.
          keyling exec posthog,discord -- ~/code/my-bot/serve.js (the program is node).
          KEYLING_NO_PROMPT=1 fails quietly instead of asking (for background jobs).
      keyling unlock <id> | lock [<id>]
          Open the window now, or close one window or all of them.
      keyling check-touch-id
          Shows one Touch ID prompt from the background agent (nothing is unlocked).
      keyling config lazy-unlock [on|off]
          on: a locked proxy secret (gh, PostHog, …) asks for Touch ID at the first request that
          needs it (offline calls never ask). off: it asks before the program starts. Alone: shows it.
    """

    static var lazyUnlockPath: String { Support.path("lazy-unlock") }

    // DEVLOGIN_NO_PROMPT is kept after the rename to Keyling: background jobs already set it.
    private static var noPrompt: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["KEYLING_NO_PROMPT"] == "1" || env["DEVLOGIN_NO_PROMPT"] == "1"
    }

    static func run(_ raw: [String]) throws {
        switch raw[0] {
        case "exec": try exec(Array(raw.dropFirst()))
        case "unlock":
            guard raw.count == 2 else { throw CLIError("usage: keyling unlock <id>") }
            try unlockCommand(raw[1])
        case "lock":
            guard raw.count <= 2 else { throw CLIError("usage: keyling lock [<id>]") }
            if raw.count == 2 {
                guard try SecretOps.all().contains(where: { $0.id == raw[1] }) else { throw CLIError("no secret named \(raw[1])") }
                print(Agent.lock(id: raw[1]).isEmpty ? "ok: \(raw[1]) was not unlocked" : "ok: locked \(raw[1])")
            } else {
                let closed = Agent.lock()
                print(closed.isEmpty ? "ok: nothing was unlocked" : "ok: locked \(closed.joined(separator: ", "))")
            }
        case "repin":
            let args = try ArgList(Array(raw.dropFirst()), allowed: ["exec"])
            guard let id = args.positional.first else { throw CLIError("usage: keyling repin <id> [--exec <path>]") }
            let policy = try repinAndUnlock(id, program: args.options["exec"])
            print("ok: \(id) now trusts \(policy.binary) and is unlocked")
        case "policy":
            let args = Array(raw.dropFirst())
            guard args.first == "allow", (2...3).contains(args.count) else { throw CLIError("usage: keyling policy allow [<id>] '<METHOD /path>'") }
            let id = args.count == 3 ? args[1] : "gh"
            let policy = try SecretOps.allow(id, rule: args.last!)
            print("ok: \(id) also allows: \((policy.extraAllow ?? []).joined(separator: ", "))")
        case "check-touch-id":
            // The installed agent (bundled, windowless) raises the prompt, so this proves what
            // lazy unlock and step-up rely on. Decrypts nothing.
            try Agent.checkTouchID()
            print("ok: the agent can show Touch ID. Lazy unlock is \(lazyUnlock ? "on" : "off (turn it on: keyling config lazy-unlock on)")")
        case "config":
            try config(Array(raw.dropFirst()))
        #if DEBUG
        case "debug-prompt":
            try Agent.debugPrompt()
            print("ok: the agent showed Touch ID. Lazy unlock is \(lazyUnlock ? "on" : "off (turn it on: keyling config lazy-unlock on)")")
        #endif
        default: try secret(Array(raw.dropFirst()))
        }
    }

    // MARK: secret …

    /// `keyling config lazy-unlock [on|off]`. The setting is the presence of a file the agent and
    /// the CLI check; anyone who can write the support folder could toggle it anyway.
    private static func config(_ raw: [String]) throws {
        guard raw.first == "lazy-unlock", raw.count <= 2, raw.count == 1 || ["on", "off"].contains(raw[1]) else {
            throw CLIError("usage: keyling config lazy-unlock [on|off]", kind: .usage)
        }
        if raw.count == 2 {
            if raw[1] == "on" {
                try Support.ensureFolder()
                guard FileManager.default.createFile(atPath: lazyUnlockPath, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                    throw CLIError("could not write \(lazyUnlockPath)")
                }
            } else if FileManager.default.fileExists(atPath: lazyUnlockPath) {
                try FileManager.default.removeItem(atPath: lazyUnlockPath)
            }
        }
        print("lazy-unlock: \(lazyUnlock ? "on" : "off")")
    }

    private static func secret(_ raw: [String]) throws {
        guard let sub = raw.first else { throw CLIError("usage: keyling secret <add|list|remove|setup-gh|expires|renew-url|window|environment> …", kind: .usage) }
        // `keyling secret repin` is the same command as `keyling repin`.
        if sub == "repin" { return try run(["repin"] + raw.dropFirst()) }
        let args = try ArgList(Array(raw.dropFirst()), allowed: sub == "setup-gh" ? ["user"]
            : sub == "add" ? ["exec", "env", "profile", "window", "expires", "renew-url", "upstream", "environment", "tier", "port",
                              "origin-port", "projects"] : [])
        switch sub {
        case "list":
            for s in try SecretOps.all() { print(listLine(s)) }
        case "add":
            let options = try profileOptions(args)
            guard let id = args.positional.first, let exec = args.options["exec"], options != nil || args.options["env"] != nil else {
                throw CLIError("usage: keyling secret add <id> --exec <path> (--env <VAR> | --profile <name> …) [--window <minutes>] [--expires <date>]")
            }
            let expires = try args.options["expires"].flatMap(Expiry.parse)
            let window = try minutes(args.options["window"] ?? "15")
            _ = try Secrets.resolvedPath(exec)
            _ = try RenewURL.validated(args.options["renew-url"])
            let policy = try SecretOps.add(id: id, program: exec, envVar: args.options["env"], windowMinutes: window, expires: expires,
                                           renewURL: args.options["renew-url"], value: try readSecretInput(prompt: options?.profile == "discord"
                                               ? "Webhooks as JSON {\"event\": \"https://discord.com/api/webhooks/…\"} (not shown): " : "Token (not shown): "),
                                           options: options)
            let how = policy.isProxy ? "through Keyling's proxy (it never sees the token)" : "as \(policy.envVar)"
            print("added \(id): only \(policy.binary) can use it, \(how), after Touch ID"
                + (expires.map { "; expires \(Expiry.describe($0))" } ?? "; no expiry set (add one with `keyling secret expires`)"))
        case "setup-gh":
            try GhSetup.write(user: args.options["user"])
            print("ok: wrote \(GhSetup.configDir)/config.yml" + (args.options["user"] == nil ? "" : " and hosts.yml"))
        case "expires":
            guard args.positional.count == 2 else { throw CLIError("usage: keyling secret expires <id> <YYYY-MM-DD|90d|none>") }
            let date = try Expiry.parse(args.positional[1])
            try SecretOps.setExpiry(args.positional[0], date)
            print("ok: \(args.positional[0]) " + (date.map { "expires \(Expiry.describe($0))" } ?? "has no expiry"))
        case "environment":
            guard args.positional.count == 2, ["prod", "dev"].contains(args.positional[1]) else {
                throw CLIError("usage: keyling secret environment <id> <prod|dev>")
            }
            try SecretOps.setEnvironment(args.positional[0], args.positional[1])
            print("ok: \(args.positional[0]) now uses the \(args.positional[1]) rules")
        case "renew-url":
            guard args.positional.count == 2 else { throw CLIError("usage: keyling secret renew-url <id> <url|none>") }
            let url = args.positional[1] == "none" ? nil : args.positional[1]
            try SecretOps.setRenewURL(args.positional[0], url)
            print("ok")
        case "remove":
            guard let id = args.positional.first else { throw CLIError("usage: keyling secret remove <id>") }
            try SecretOps.remove(id)
            print("removed \(id)")
        case "window":
            guard args.positional.count == 2 else { throw CLIError("usage: keyling secret window <id> <minutes>") }
            let policy = try SecretOps.setWindow(args.positional[0], minutes: try minutes(args.positional[1]))
            print("ok: \(policy.id) stays unlocked for \(policy.windowSeconds / 60) idle min after Touch ID")
        default:
            throw CLIError("unknown command 'secret \(sub)'. Run `keyling help secret`.", kind: .usage)
        }
    }

    /// One line per secret: never a value, only where it goes and how long one Touch ID lasts.
    static func listLine(_ s: SecretOps.Info) -> String {
        let p = s.policy
        let expiry = s.expires.map { "  expires \(Expiry.describe($0))" } ?? ""
        guard p.isProxy, let profile = p.profile, profile != ProxyProfile.github.name else {
            let mode = p.isProxy ? "proxy" : p.envVar
            return "\(s.id)  \(mode) → \(p.requestedPath)  window \(p.windowSeconds / 60) min\(expiry)"
        }
        let tier = p.tierValue
        let window = switch tier {
        case .a: "tier A, \(p.windowSeconds / 60) min idle"
        case .b: "tier B, 8 h"
        case .c: "tier C, no prompt"
        }
        var parts = ["\(s.id)  \(profile) → \(p.upstream ?? "?")"]
        if let environment = p.environment { parts.append(environment) }
        if let port = p.port { parts.append("127.0.0.1:\(port)") }
        if let origin = p.originPort { parts.append("for http://localhost:\(origin)") }
        if let projects = p.projects { parts.append("projects \(projects.map(String.init).joined(separator: ","))") }
        if let names = p.valueNames { parts.append("\(names.count) webhooks: \(names.joined(separator: ", "))") }
        parts.append("program \(p.requestedPath)")
        parts.append(window)
        return parts.joined(separator: "  ") + expiry
    }

    // MARK: exec

    private static func exec(_ raw: [String]) throws {
        guard raw.count >= 2, raw[1] == "--" else { throw CLIError("usage: keyling exec <id>[,<id>…] -- <args…>") }
        let ids = raw[0].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard !ids.contains(""), Set(ids).count == ids.count else { throw CLIError("usage: keyling exec <id>[,<id>…] -- <args…>") }
        let programArgs = Array(raw.dropFirst(2))
        let records = try ids.map { id in
            let record = try Secrets.load(id)
            return (id, record, try record.decodedPolicy())
        }
        if records.count == 1, let (id, record, policy) = records.first {
            if !policy.isProxy { return try execWithEnv(id, record: record, policy: policy, args: programArgs) }
            if policy.profile == ProxyProfile.github.name { return try execProxy(id, record: record, policy: policy, args: programArgs) }
        }
        try execProfiles(records, args: programArgs)
    }

    /// One program with sessions for one or more non-gh proxy secrets (`keyling exec posthog,discord -- …`).
    /// All of them must trust the same program, and each must be a different profile.
    private static func execProfiles(_ records: [(String, SecretRecord, SecretPolicy)], args: [String]) throws {
        var items: [(id: String, record: SecretRecord, policy: SecretPolicy, profile: ProxyProfile)] = []
        for (id, record, policy) in records {
            guard policy.isProxy, let profile = policy.profile.flatMap(ProxyProfile.named), profile.name != ProxyProfile.github.name else {
                throw CLIError("\(id) can't be combined: only proxy secrets other than gh's go together", kind: .usage)
            }
            items.append((id, record, policy, profile))
        }
        guard let first = items.first else { throw CLIError("no secret named") }
        guard items.allSatisfy({ $0.policy.binary == first.policy.binary && $0.policy.cdhash == first.policy.cdhash }) else {
            throw CLIError("\(items.map(\.id).joined(separator: ", ")) trust different programs; add them for the same one", kind: .usage)
        }
        guard Set(items.map(\.profile.name)).count == items.count else {
            throw CLIError("two secrets of the same profile in one exec", kind: .usage)
        }
        for item in items {
            guard pinHolds(item.policy) else { throw changed(item.policy.requestedPath, id: item.id) }
            if let refusal = item.profile.refuseArgs(args) { throw CLIError(refusal, kind: .refused) }
            if let reminder = try Expiry.check(item.record, id: item.id) { Expiry.remindOncePerDay(reminder, id: item.id) }
        }
        var grants: [ExecEnv.Grant] = []
        for item in items {
            let capability = Capability.make()
            let (open, port) = try Agent.openSessionWithPort(id: item.id, digest: item.record.digest, capability: capability, noPrompt: noPrompt)
            // In the background a locked secret doesn't stop the program: its requests get a
            // fast "403 locked" while the program's other secrets (tier C) keep working.
            if !open, !noPrompt {
                if !lazyUnlock {
                    _ = try unlock(item.id, record: item.record, policy: item.policy, action: summary(item.policy, args)) {
                        Agent.isOpen(item.id, digest: item.record.digest)
                    }
                }
            }
            grants.append(.init(profile: item.profile, policy: item.policy, capability: capability, port: port))
        }
        for item in items { UsageLog.write(id: item.id, action: summary(item.policy, args)) }
        replace(with: first.policy.binary, args: args, env: ExecEnv.proxied(ProcessInfo.processInfo.environment, grants: grants))
    }

    private static func execProxy(_ id: String, record: SecretRecord, policy: SecretPolicy, args: [String]) throws {
        guard let profile = policy.profile.flatMap(ProxyProfile.named) else { throw CLIError("\(id) has an unknown proxy profile") }
        let base = ProcessInfo.processInfo.environment
        switch GhArgs.check(args, allowedHosts: profile.injectHosts.union(profile.passHosts)) {
        case .refuse(let why):
            throw CLIError(why, kind: .refused)
        case .noSession:
            // No token is involved, so run what the path points at now: after `brew upgrade gh`
            // the pinned Cellar folder is gone until the next networked call repins.
            let program = (try? Secrets.resolvedPath(policy.requestedPath)) ?? policy.binary
            replace(with: program, args: args, env: ExecEnv.gh(base, capability: nil, stdinIsTTY: isatty(0) == 1))
        case .session:
            break
        }
        var (record, policy) = (record, policy)
        if !pinHolds(policy) { (record, policy) = try repinOrRefuse(id) }
        let reminder = try Expiry.check(record, id: id)
        if let reminder { Expiry.remindOncePerDay(reminder, id: id) }

        let capability = Capability.make()
        let open = try Agent.openSession(id: id, digest: record.digest, capability: capability, noPrompt: noPrompt)
        if !open {
            if noPrompt { throw lockedInBackground(id) }
            if !lazyUnlock {
                _ = try unlock(id, record: record, policy: policy, action: summary(policy, args)) {
                    Agent.isOpen(id, digest: record.digest)
                }
            }
        }
        UsageLog.write(id: id, action: summary(policy, args))
        replace(with: policy.binary, args: args, env: ExecEnv.gh(base, capability: capability, stdinIsTTY: isatty(0) == 1))
    }

    private static func execWithEnv(_ id: String, record: SecretRecord, policy: SecretPolicy, args: [String]) throws {
        guard pinHolds(policy) else { throw changed(policy.requestedPath, id: id) }
        let reminder = try Expiry.check(record, id: id)
        if let reminder { Expiry.remindOncePerDay(reminder, id: id) }
        let action = summary(policy, args)
        var value = Agent.cached(id, digest: record.digest, background: noPrompt)
        if value == nil {
            if noPrompt { throw lockedInBackground(id) }
            value = try unlock(id, record: record, policy: policy, action: action) { false }
                ?? Agent.cached(id, digest: record.digest)
        }
        guard let value else { throw CLIError("\(id) is locked: the window closed right after Touch ID", kind: .retryLater(seconds: nil)) }
        UsageLog.write(id: id, action: action)
        replace(with: policy.binary, args: args, env: ExecEnv.plain(ProcessInfo.processInfo.environment, envVar: policy.envVar, value: value))
    }

    private static func replace(with binary: String, args: [String], env: [String: String]) -> Never {
        let cArgs = ([binary] + args).map { strdup($0) } + [nil]
        let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        execve(binary, cArgs, cEnv)
        FileHandle.standardError.write(Data("keyling: could not start \(binary): \(String(cString: strerror(errno)))\n".utf8))
        exit(1)
    }

    static var lazyUnlock: Bool { FileManager.default.fileExists(atPath: lazyUnlockPath) }

    /// KEYLING_NO_PROMPT and the window is closed. Keeps "is locked": scripts look for it.
    private static func lockedInBackground(_ id: String) -> CLIError {
        CLIError("\(id) is locked and this call may not ask (KEYLING_NO_PROMPT). The user unlocks it with "
            + "`keyling unlock \(id)` or in the Keyling app.", kind: .needsUser)
    }

    /// The pinned program is no longer the approved one. Only the user may trust the new one.
    private static func changed(_ path: String, id: String) -> CLIError {
        CLIError("\(path) changed since it was approved (an update, or tampering). Only the user can trust it again, "
            + "with `keyling repin \(id)` in their own terminal.", kind: .needsUser)
    }

    private static func summary(_ policy: SecretPolicy, _ args: [String]) -> String {
        PromptText.clean(([URL(fileURLWithPath: policy.binary).lastPathComponent] + args.prefix(2)).joined(separator: " "), cap: 60)
    }

    // MARK: Pinning

    /// The program at the pinned path is still the one the user trusted: same path, and for proxy mode
    /// the same cdhash (the agent checks the running code again on every connection).
    private static func pinHolds(_ policy: SecretPolicy) -> Bool {
        #if DEBUG
        if DebugSeams.skipStaticPin { return true }
        #endif
        guard (try? Secrets.resolvedPath(policy.requestedPath)) == policy.binary else { return false }
        if policy.isProxy { return CodeHash.ofFile(policy.binary) == policy.cdhash }
        return (try? Secrets.sha256(ofFile: policy.binary)) == policy.binarySHA256
    }

    /// After a gh upgrade: background callers fail quietly; interactive ones get one combined
    /// "trust and unlock" prompt that names the new version. Only a change that looks like a
    /// Homebrew upgrade (same formula, other version, both in the Cellar) is offered this way;
    /// anything else needs an explicit `keyling repin` that shows the full path.
    private static func repinOrRefuse(_ id: String) throws -> (SecretRecord, SecretPolicy) {
        let before = try Secrets.load(id).decodedPolicy()
        let now = try Secrets.resolvedPath(before.requestedPath)
        // Checked first, so even a background caller never hears "run repin" about a swap.
        guard BrewReceipt.isUpgrade(from: before.binary, to: now) else {
            throw CLIError("\(before.requestedPath) now runs \(now), which is not a Homebrew upgrade of \(before.binary). "
                + "The user has to check it before trusting it with `keyling repin \(id)` in their own terminal.", kind: .needsUser)
        }
        if noPrompt {
            throw CLIError("\(id) was updated and this call may not ask (KEYLING_NO_PROMPT). The user trusts the new version "
                + "with `keyling repin \(id)`.", kind: .needsUser)
        }
        _ = try repinAndUnlock(id, program: nil, automatic: true)
        let record = try Secrets.load(id)
        return (record, try record.decodedPolicy())
    }

    /// Another caller's repin already trusted what is installed now and opened the window.
    private static func repinDone(_ id: String) -> SecretPolicy? {
        guard let record = try? Secrets.load(id), let policy = try? record.decodedPolicy(),
              pinHolds(policy), Agent.isOpen(id, digest: record.digest) else { return nil }
        return policy
    }

    private static func repinAndUnlock(_ id: String, program: String?, automatic: Bool = false) throws -> SecretPolicy {
        let before = try Secrets.load(id).decodedPolicy()
        let path = try Secrets.resolvedPath(program ?? before.requestedPath)
        let installed = BrewReceipt.describe(path)
        // Parallel gh calls after an upgrade share the first caller's prompt.
        let satisfied = { automatic && repinDone(id) != nil }
        do { try admitPrompt(id, satisfied: satisfied) } catch is AlreadyOpen {
            if let policy = repinDone(id) { return policy }
            throw CLIError("\(id): another caller's repin did not finish", kind: .retryLater(seconds: Int(PromptBroker.spacing)))
        }
        if satisfied(), let policy = repinDone(id) {
            Agent.promptEnd(id, approved: true)
            return policy
        }
        let result: (SecretPolicy, SecretRecord, String)
        do {
            // The new program and what it gets come first; the old one is context, cut first.
            result = try SecretOps.repin(id, program: program, reason: { p in
                "trust \(installed ?? p.binary) and use \(PromptText.subject(id: id, profile: p.profile))"
            }, context: "was \(BrewReceipt.describe(before.binary) ?? before.binary)", window: true)
        } catch {
            Agent.promptEnd(id, approved: false)
            throw error
        }
        let (policy, record, value) = result
        try Agent.remember(id, digest: record.digest, value: value, note: "Trusted \(installed ?? policy.binary). Asked by: \(Callers.chain())")
        return policy
    }

    // MARK: Unlocking

    private static func unlockCommand(_ id: String) throws {
        let minutes = try unlockWindow(id, asker: nil) { FileHandle.standardError.write(Data("keyling: \($0)\n".utf8)) }
        print("ok: \(id) is unlocked for \(minutes) idle min")
    }

    /// `keyling unlock <id>`, also behind the app's Unlock buttons: the same pin check, broker
    /// and Touch ID. `asker` replaces the caller chain in the prompt (the app has none worth naming).
    /// Returns the idle minutes the window stays open.
    static func unlockWindow(_ id: String, asker: String?, reminder: (String) -> Void = { _ in }) throws -> Int {
        let record = try Secrets.load(id)
        let policy = try record.decodedPolicy()
        guard pinHolds(policy) else { throw changed(policy.requestedPath, id: id) }
        if let text = try Expiry.check(record, id: id) { reminder(text) }
        _ = try unlock(id, record: record, policy: policy, action: "unlock", asker: asker) { Agent.isOpen(id, digest: record.digest) }
        return policy.windowSeconds / 60
    }

    /// Waits for the broker's go (one prompt at a time, spaced, with backoff after denials),
    /// unless `satisfied` turns true meanwhile because another caller's prompt opened the window.
    private static func admitPrompt(_ id: String, satisfied: () -> Bool = { false }) throws {
        let deadline = Date().addingTimeInterval(PromptBroker.pendingTimeout + PromptBroker.spacing)
        var told = false
        while Date() < deadline {
            switch try Agent.promptBegin(id) {
            case .go: return
            case .wait(let until):
                if satisfied() { throw AlreadyOpen() }
                if !told, !stderrSharesStdout {
                    FileHandle.standardError.write(Data("keyling: waiting for Touch ID…\n".utf8))
                    told = true
                }
                usleep(UInt32(min(max(until.timeIntervalSinceNow, 0.05), 0.25) * 1_000_000))
            case .refuse(let message):
                // The broker's cooldown after repeated denials ("not asking again for 30 s").
                let seconds = ExitKind.seconds(in: message)
                throw CLIError("\(id): \(message)", kind: seconds == nil ? .needsUser : .retryLater(seconds: seconds))
            }
        }
        throw CLIError("\(id): another Touch ID prompt is still open", kind: .retryLater(seconds: Int(PromptBroker.spacing)))
    }

    private struct AlreadyOpen: Error {}

    /// `gh … 2>&1 | jq`: a status line on stderr would land in the data, so stay quiet then.
    private static var stderrSharesStdout: Bool {
        var out = stat(), err = stat()
        guard fstat(1, &out) == 0, fstat(2, &err) == 0 else { return false }
        return out.st_dev == err.st_dev && out.st_ino == err.st_ino && isatty(2) == 0
    }

    /// One Touch ID in this process, then the window is kept in the agent. Returns the value,
    /// or nil when another caller's prompt opened the window first.
    private static func unlock(_ id: String, record: SecretRecord, policy: SecretPolicy, action: String, asker: String? = nil,
                               satisfied: () -> Bool) throws -> String? {
        if satisfied() { return nil }
        do { try admitPrompt(id, satisfied: satisfied) } catch is AlreadyOpen { return nil }
        if satisfied() {
            Agent.promptEnd(id, approved: true)
            return nil
        }
        let callers = Callers.describe(pid: getpid())
        let reason = PromptText.touchID("use \(PromptText.subject(id: id, profile: policy.profile))", window: policy.windowSeconds,
                                        by: asker ?? callers.who ?? callers.label, context: action == "unlock" ? nil : action)
        let value: String
        do {
            value = try Secrets.open(record, reason: reason)
        } catch {
            Agent.promptEnd(id, approved: false)
            // Denied, timed out, or the fingerprints changed: each is the user's to resolve.
            throw (error as? CLIError)?.kind == nil ? CLIError(String(describing: error), kind: .needsUser) : error
        }
        do {
            try Agent.remember(id, digest: record.digest, value: value, note: "Asked by: \(asker ?? callers.label)")
        } catch {
            Agent.promptEnd(id, approved: true)
            FileHandle.standardError.write(Data("keyling: window not kept (\(error))\n".utf8))
        }
        return value
    }

    // MARK: Input

    private static func minutes(_ s: String) throws -> Int {
        guard let m = Int(s), (0...24 * 60).contains(m) else { throw CLIError("minutes must be 0…1440", kind: .usage) }
        return m
    }

    /// `--profile` and what it takes, or nil without one.
    private static func profileOptions(_ args: ArgList) throws -> ProfileOptions? {
        guard let name = args.options["profile"] else {
            let extra = ["upstream", "environment", "tier", "port", "origin-port", "projects"].filter { args.options[$0] != nil }
            if let first = extra.first { throw CLIError("--\(first) needs --profile", kind: .usage) }
            return nil
        }
        func number(_ key: String) throws -> Int? {
            try args.options[key].map { text in
                guard let n = Int(text) else { throw CLIError("--\(key) must be a number", kind: .usage) }
                return n
            }
        }
        let tier = try args.options["tier"].map { text in
            guard let t = Tier(rawValue: text.uppercased()) else { throw CLIError("--tier must be A, B or C", kind: .usage) }
            return t
        }
        let projects = try args.options["projects"].map { text in
            try text.split(separator: ",").map { part in
                guard let n = Int(part.trimmingCharacters(in: .whitespaces)), n > 0 else { throw CLIError("--projects is a comma-separated list of project numbers", kind: .usage) }
                return n
            }
        }
        return ProfileOptions(profile: name, upstream: args.options["upstream"], environment: args.options["environment"], tier: tier,
                              port: try number("port"), originPort: try number("origin-port"), projects: projects)
    }

    private static func readSecretInput(prompt: String = "Token (not shown): ") throws -> String {
        var value: String
        if isatty(0) == 1 {
            var buffer = [CChar](repeating: 0, count: 8192)
            guard readpassphrase(prompt, &buffer, buffer.count, RPP_ECHO_OFF | RPP_REQUIRE_TTY) != nil else {
                throw CLIError("no token entered", kind: .usage)
            }
            value = String(cString: buffer)
            buffer.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        } else {
            value = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw CLIError("no token on stdin", kind: .usage) }
        return value
    }
}

/// The dummy credential gh holds in proxy mode: random, single-session, useless without the
/// exact process the agent bound it to.
enum Capability {
    static func make() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { fatalError("no randomness") }
        return "dlcap_" + bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// "gh 2.98.0, installed 2026-11-05 09:12" from Homebrew's Cellar path and receipt. Shown in the
/// trust prompt for information only; the pin is the cdhash. Only for real paths directly in
/// Homebrew's Cellar: a `Cellar` folder anywhere else gets the full path instead. (The Cellar is
/// writable by the user, so this narrows the fake-upgrade prompt; it doesn't rule it out.)
enum BrewReceipt {
    static var cellar: String {
        #if DEBUG
        // Resolved like the pinned binary is (Foundation turns /private/tmp into /tmp).
        if let override = DebugSeams.cellar { return URL(fileURLWithPath: override).resolvingSymlinksInPath().path }
        #endif
        return "/opt/homebrew/Cellar"
    }

    /// (formula, version) for `<cellar>/<formula>/<version>/bin/<name>`.
    static func parse(_ binary: String, cellar: String = cellar) -> (name: String, version: String)? {
        guard binary.hasPrefix(cellar + "/") else { return nil }
        let rest = binary.dropFirst(cellar.count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let plain = { (s: String) in !s.isEmpty && s != "." && s != ".." }
        guard rest.count == 4, rest[2] == "bin", rest.allSatisfy(plain) else { return nil }
        return (rest[0], rest[1])
    }

    /// The pinned binary moved the way `brew upgrade` moves it: same formula, another version.
    static func isUpgrade(from old: String, to new: String, cellar: String = cellar) -> Bool {
        guard let a = parse(old, cellar: cellar), let b = parse(new, cellar: cellar) else { return false }
        return a.name == b.name && a.version != b.version
            && URL(fileURLWithPath: old).lastPathComponent == URL(fileURLWithPath: new).lastPathComponent
    }

    static func describe(_ binary: String) -> String? {
        guard let (name, version) = parse(binary) else { return nil }
        let receipt = "\(cellar)/\(name)/\(version)/INSTALL_RECEIPT.json"
        let installed = (try? FileManager.default.attributesOfItem(atPath: receipt)[.modificationDate] as? Date)
            ?? (try? FileManager.default.attributesOfItem(atPath: binary)[.modificationDate] as? Date)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return PromptText.clean("\(name) \(version)" + (installed.map { ", installed \(f.string(from: $0))" } ?? ""), cap: 60)
    }
}

/// `--key value` options and positional words, for the secret subcommands.
private struct ArgList {
    var positional: [String] = []
    var options: [String: String] = [:]

    /// A misspelled option must fail: `repin gh --exce /path` would otherwise repin the default path.
    init(_ raw: [String], allowed: Set<String>) throws {
        var it = raw.makeIterator()
        while let arg = it.next() {
            if arg.hasPrefix("--") {
                let name = String(arg.dropFirst(2))
                guard allowed.contains(name) else {
                    throw CLIError("unknown option \(arg)" + (allowed.isEmpty ? "" : " (known: " + allowed.sorted().map { "--" + $0 }.joined(separator: ", ") + ")"))
                }
                guard let value = it.next() else { throw CLIError("missing value for \(arg)") }
                options[name] = value
            } else {
                positional.append(arg)
            }
        }
    }
}

/// One line per use in ~/Library/Logs/DevLogin/secrets.log. Never the value.
enum UsageLog {
    static func write(id: String, action: String) {
        // Kept on purpose after the rename to Keyling: the existing log folder.
        let folder = DebugSeams.harness ? Support.folder
            : Home.url.appendingPathComponent("Library/Logs/DevLogin")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(id)  \(PromptText.clean(action))  by: \(Callers.chain())\n"
        AppendLog.write(line, to: folder.appendingPathComponent("secrets.log").path)
    }
}
