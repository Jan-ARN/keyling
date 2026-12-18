import Darwin
import Foundation
import Security

/// One row of the kernel's process table.
struct WatchProcEntry: Equatable {
    var pid: Int32
    var ppid: Int32
    var started: Double
    /// The kernel's short name (16 characters at most).
    var comm: String

    var key: WatchProcKey { WatchProcKey(pid: pid, started: started) }
}

/// A process by pid and start time, so a reused pid is a new process. Integers, not text: the
/// table has ~900 rows and is keyed on every scan.
struct WatchProcKey: Hashable {
    var pid: Int32
    var started: Double
}

/// Everything Watch asks the system about processes, so tests can feed fixtures.
protocol WatchProcessSource {
    func list() -> [WatchProcEntry]
    /// Only the pids: a fraction of `list()`'s cost, for deciding whether a full scan is worth it.
    func pids() -> [Int32]
    func path(_ pid: Int32) -> String?
    func arguments(_ pid: Int32) -> [String]?
    func cwd(_ pid: Int32) -> String?
    func signer(_ pid: Int32) -> WatchSigner
    func isKeyling(_ pid: Int32, path: String) -> Bool
    func isClaudeCode(_ pid: Int32) -> Bool
    /// A browser, by its code signature (team, or Apple's Safari and WebKit identifiers).
    func isBrowser(_ pid: Int32) -> Bool
    /// File descriptor 0 is a pipe: a shell fed by `curl … |`.
    func stdinIsPipe(_ pid: Int32) -> Bool
    func openFiles(_ pid: Int32) -> [String]
}

extension WatchProcessSource {
    func pids() -> [Int32] { list().map(\.pid) }
    func stdinIsPipe(_ pid: Int32) -> Bool { false }
    func openFiles(_ pid: Int32) -> [String] { [] }
}

/// The kernel: sysctl KERN_PROC_ALL for the table (one call for every process), KERN_PROCARGS2 for
/// arguments, proc_pidpath for the binary, and the code signature of the running process.
struct SystemProcessSource: WatchProcessSource {
    func list() -> [WatchProcEntry] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        size += size / 8 // room for processes started in between
        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return procs.prefix(size / MemoryLayout<kinfo_proc>.stride).map { p in
            var comm = p.kp_proc.p_comm
            let name = withUnsafeBytes(of: &comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let t = p.kp_proc.p_un.__p_starttime
            return WatchProcEntry(pid: p.kp_proc.p_pid, ppid: p.kp_eproc.e_ppid,
                                  started: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000, comm: name)
        }
    }

    func pids() -> [Int32] {
        let needed = proc_listallpids(nil, 0)
        guard needed > 0 else { return [] }
        // Room for processes started in between; a full buffer just means a full scan follows.
        var buffer = [Int32](repeating: 0, count: Int(needed) + 64)
        let got = buffer.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return Array(buffer.prefix(Int(max(0, got))))
    }

    func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    func arguments(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return WatchProcArgs.parse(Array(buffer.prefix(size)))
    }

    func cwd(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        var path = info.pvi_cdir.vip_path
        return withUnsafeBytes(of: &path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    func signer(_ pid: Int32) -> WatchSigner { WatchSignature.of(pid: pid) }

    /// False when the list can't be read (a root shell under sudo, or the process is gone).
    func stdinIsPipe(_ pid: Int32) -> Bool {
        let stride = Int32(MemoryLayout<proc_fdinfo>.stride)
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return false }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed / stride) + 8)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count) * stride)
        guard got > 0 else { return false }
        return fds.prefix(Int(got / stride)).contains { $0.proc_fd == 0 && $0.proc_fdtype == UInt32(PROX_FDTYPE_PIPE) }
    }

    func openFiles(_ pid: Int32) -> [String] {
        let stride = Int32(MemoryLayout<proc_fdinfo>.stride)
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed / stride) + 8)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count) * stride)
        guard got > 0 else { return [] }
        return fds.prefix(Int(got / stride)).compactMap { fd in
            guard fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
            var path = info.pvip.vip_path
            return withUnsafeBytes(of: &path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    func isKeyling(_ pid: Int32, path: String) -> Bool {
        guard path == ChildProcess.ownExecutable else { return false }
        guard let requirement = PeerCheck.ownRequirement else { return false }
        return CodeSigning.satisfies(pid: pid, requirement)
    }

    func isClaudeCode(_ pid: Int32) -> Bool { Callers.isClaudeCode(pid: pid) }

    func isBrowser(_ pid: Int32) -> Bool {
        if CodeSigning.satisfies(pid: pid, WatchBrowserFiles.browserRequirement) { return true }
        guard CodeSigning.satisfies(pid: pid, "anchor apple"), let identifier = WatchSignature.identifier(pid: pid) else { return false }
        return WatchBrowserFiles.isAppleBrowser(identifier: identifier)
    }
}

enum WatchProcArgs {
    /// KERN_PROCARGS2: argc (Int32), the exec path, NUL padding, then argc NUL-terminated strings.
    static func parse(_ bytes: [UInt8]) -> [String]? {
        guard bytes.count > 4 else { return nil }
        let argc = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < bytes.count, bytes[i] != 0 { i += 1 } // exec path
        while i < bytes.count, bytes[i] == 0 { i += 1 } // padding
        var args: [String] = []
        while args.count < argc, i < bytes.count {
            let start = i
            while i < bytes.count, bytes[i] != 0 { i += 1 }
            args.append(String(decoding: bytes[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }
}

enum WatchSignature {
    private static let developerID = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    private static let appStore = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists"

    /// The running code by pid (the kernel's view, so no file hashing), not the file on disk.
    static func of(pid: Int32) -> WatchSigner {
        guard let code = CodeSigning.guest(pid: pid) else { return .unknown }
        let status = SecCodeCheckValidity(code, [], nil)
        if status == errSecCSUnsigned { return .unsigned }
        guard status == errSecSuccess else { return .invalid }
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        if SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
           SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
           let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? NSNumber,
           flags.uint32Value & 0x2 != 0 { // kSecCodeSignatureAdhoc
            return .adhoc
        }
        if CodeSigning.satisfies(code, "anchor apple") { return .apple }
        if CodeSigning.satisfies(code, developerID) { return .developerID }
        if CodeSigning.satisfies(code, appStore) { return .appStore }
        if CodeSigning.satisfies(code, "anchor apple generic") { return .development }
        return .unknown
    }

    /// The signing identifier of the running code (e.g. com.apple.Safari). Check validity first.
    static func identifier(pid: Int32) -> String? {
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard let code = CodeSigning.guest(pid: pid),
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String
    }
}

/// The 2-second process scan. Arguments are read once per new process (pid + start time), so the
/// cost follows how many processes start, not how many run.
final class WatchProcessScanner {
    struct Known {
        var entry: WatchProcEntry
        var path: String
        var arguments: [String]
        var isRunner = false
        /// Claude Code's signature, checked while the process was alive (see `isClaudeCode(_:)`).
        var claudeCode: Bool? = nil
    }

    struct Finding {
        var detector: WatchDetector
        var severity: WatchSeverity
        var title: String
        var detail: String
        var process: WatchProcess
        var subject: WatchSubject
        var suggested: WatchRule?
        var critical = false
    }

    private let source: WatchProcessSource
    private let home: String
    private let readScript: (String) -> String?
    private var known: [WatchProcKey: Known] = [:]
    /// The pids of the last scan, for `hasNewProcess`.
    private var knownPids: Set<Int32> = []
    private var primed = false

    init(source: WatchProcessSource, home: String = Home.path, readScript: @escaping (String) -> String? = WatchProcessScanner.readSmallText) {
        self.source = source
        self.home = home
        self.readScript = readScript
    }

    /// The process table of the last scan.
    private(set) var table: [WatchProcEntry] = []

    /// Decoys planted now, for commands that name one.
    var decoys: [WatchDecoys.Planted] = []
    /// Decoy path → when a scan reported a command naming it.
    private var decoysNamed: [String: Date] = [:]

    /// The tripped decoys no scan reported in the last 10 s; each report covers one trip.
    func notReportedByScan(_ tripped: [WatchDecoys.Planted], now: Date = Date()) -> [WatchDecoys.Planted] {
        decoysNamed = decoysNamed.filter { now.timeIntervalSince($0.value) < 10 }
        return tripped.filter { decoysNamed.removeValue(forKey: $0.path) == nil }
    }

    /// Processes Watch should keep an eye on between scans (for the fork/exec burst).
    private(set) var runnerPids: Set<Int32> = []
    private var runnerKeys: Set<WatchProcKey> = []

    /// One scan. The first one only learns what is already running, except for programs that are
    /// still dangerous now (an open password dialog, a scanner at work).
    func scan(enabled: (WatchDetector) -> Bool) -> [Finding] {
        let entries = source.list()
        table = entries
        var byPid: [Int32: WatchProcEntry] = [:]
        for e in entries { byPid[e.pid] = e }
        var fresh: [Known] = []
        var alive = Set<WatchProcKey>(minimumCapacity: entries.count)
        for e in entries {
            alive.insert(e.key)
            if known[e.key] != nil { continue }
            var k = learn(e)
            let name = WatchRules.base(k.path)
            // `claude` too, so the shells Claude Code starts are seen right after they fork.
            // Claude Code's binary is named after its version (~/.local/share/claude/versions/2.1.319).
            k.isRunner = WatchRules.isScriptRunner(WatchProc(name: name)) || WatchRules.shells.contains(name) || name == "claude"
                || k.path.contains("/claude/versions/")
            // Checked at first sight, while it surely runs: the Claude desktop app starts short-lived
            // `claude` processes (claude ← disclaimer ← Claude) that may be gone by the time their
            // `security` child is judged, and a gone process fails the signature check.
            if Self.mayBeClaudeCode(name: name, path: k.path) { k.claudeCode = source.isClaudeCode(e.pid) }
            known[e.key] = k
            if k.isRunner { runnerKeys.insert(e.key) }
            fresh.append(k)
        }
        if known.count > alive.count {
            known = known.filter { alive.contains($0.key) }
            runnerKeys = runnerKeys.filter(alive.contains)
        }
        knownPids = Set(entries.lazy.map(\.pid))
        runnerPids = Set(runnerKeys.lazy.map(\.pid))
        let first = !primed
        primed = true
        var findings: [Finding] = []
        for k in fresh {
            findings += evaluate(k, byPid: byPid, enabled: enabled, firstScan: first)
        }
        return findings
    }

    /// A pid the last scan didn't see. Without one a scan finds nothing to judge.
    func hasNewProcess() -> Bool {
        source.pids().contains { !knownPids.contains($0) }
    }

    /// A pid that `exec`ed: it keeps its start time, so without this the new program is never judged.
    func forget(execed pid: Int32) {
        known = known.filter { $0.key.pid != pid }
        runnerKeys = runnerKeys.filter { $0.pid != pid }
        knownPids.remove(pid)
    }

    private func evaluate(_ k: Known, byPid: [Int32: WatchProcEntry], enabled: (WatchDetector) -> Bool, firstScan: Bool) -> [Finding] {
        let name = WatchRules.base(k.path)
        let me = WatchProc(pid: k.entry.pid, name: name, path: k.path, arguments: k.arguments)
        var out: [Finding] = []

        if name == "osascript", enabled(.passwordPrompts) {
            var text = k.arguments.dropFirst().joined(separator: " ")
            if let file = k.arguments.dropFirst().last(where: { !$0.hasPrefix("-") }), !k.arguments.contains("-e"),
               let body = readScript(file) { text += " " + body }
            if WatchRules.isPasswordDialogScript(text) {
                let chain = self.chain(of: k.entry, byPid: byPid)
                if !chain.contains(where: \.isKeyling) {
                    let proc = record(k, chain: chain)
                    out.append(Finding(detector: .passwordPrompts, severity: .alert,
                                       title: "A script is asking for your password",
                                       detail: "osascript is showing a password box. That is how password stealers work. Don't type your password.",
                                       process: proc,
                                       subject: WatchSubject(detector: .passwordPrompts, program: k.path, arguments: proc.arguments),
                                       suggested: WatchRule(detector: .passwordPrompts, program: k.path,
                                                            argumentsContain: [Self.argumentText(proc.arguments)],
                                                            note: "password box I expected")))
                }
            }
        }

        if name == "security", !firstScan, enabled(.keychain) {
            let chain = self.chain(of: k.entry, byPid: byPid)
            if let f = WatchRules.classifySecurity(k.arguments, chain: chain) {
                let proc = record(k, chain: chain)
                // For a rule: the script runner, or else the program that started it.
                let runner = chain.first(where: WatchRules.isScriptRunner) ?? (f.severity == .alert ? chain.first : nil)
                let subject = WatchSubject(detector: .keychain, program: k.path, arguments: proc.arguments, verb: f.verb,
                                           service: f.service, ancestors: chain.map { .init(name: WatchRules.ruleName($0), script: $0.script) })
                let what = f.verb == "dump-keychain" ? "copy your whole keychain"
                    : f.verb == "export" ? "export keys from your keychain"
                    : f.verb == "unlock-keychain" ? "unlock your keychain"
                    : f.verb == WatchRules.commandMode ? "run keychain commands that don't show in its arguments"
                    : f.verb.hasSuffix("partition-list") ? "change which programs may read keychain items"
                    : WatchRules.writeVerbs.contains(f.verb) ? "replace the key to your browser's cookies (\(WatchRedact.text(f.service ?? "")))"
                    : f.service.map(Self.isBrowserKey) == true ? "read the key to your browser's cookies (\(WatchRedact.text(f.service!)))"
                    : "read a saved password" + (f.service.map { " (\(WatchRedact.text($0)))" } ?? "")
                let title = f.runner.map { "\($0) tried to \(what)" } ?? "Keychain read from a terminal"
                let detail = f.runner != nil
                    ? "A program started by \(f.runner!) used the security tool to \(what). If you didn't start this, it may be a password stealer."
                    : "Someone used the security tool to \(what) from a terminal. If that was you, all is well."
                // Info events (typed in a terminal) never notify, so they suggest nothing: a rule
                // without a runner would also cover a stealer reading the same item.
                let rule = f.severity == .info ? nil
                    : WatchRule(detector: .keychain, program: WatchRules.versionWildcard(k.path), argumentsContain: [Self.argumentText(proc.arguments)],
                                verbs: [f.verb], services: f.service.map { [$0] },
                                ancestorName: runner.map(WatchRules.ruleName),
                                ancestorScriptPrefix: runner?.script.map(WatchRules.versionWildcard), note: "keychain read I expected")
                out.append(Finding(detector: .keychain, severity: f.severity, title: title, detail: detail, process: proc, subject: subject,
                                   suggested: rule))
            }
        }

        if WatchRules.isPasswordCheck(me), !firstScan, enabled(.passwordPrompts) {
            let chain = self.chain(of: k.entry, byPid: byPid)
            if !chain.contains(where: \.isKeyling) {
                let proc = record(k, chain: chain)
                out.append(Finding(detector: .passwordPrompts, severity: .alert,
                                   title: "A program is testing a login password",
                                   detail: "dscl -authonly checks whether a password is right. Stealers run it on what was typed into their fake password box. If you just typed your password into a window, change it.",
                                   process: proc,
                                   subject: WatchSubject(detector: .passwordPrompts, program: k.path, arguments: proc.arguments),
                                   suggested: nil))
            }
        }

        if !firstScan, enabled(.keychain), WatchRules.copiesKeychainFile(me) || WatchRules.asksForGitHubToken(me) {
            let chain = self.chain(of: k.entry, byPid: byPid)
            if !chain.contains(where: \.isKeyling) {
                let proc = record(k, chain: chain)
                let typed = WatchRules.isInteractive(chain, home: home)
                let token = WatchRules.asksForGitHubToken(me)
                out.append(Finding(detector: .keychain, severity: typed ? .info : .alert,
                                   title: token ? "gh was asked for your GitHub token" : "\(name) is reaching for your keychain file",
                                   detail: token
                                       ? "Something ran `gh auth token`, the first thing npm worms do. With Keyling set up gh has no token to give, but something asked."
                                       : "Its arguments name a keychain file. Stealers copy the whole keychain and open it elsewhere with your login password.",
                                   process: proc,
                                   subject: WatchSubject(detector: .keychain, program: k.path, arguments: proc.arguments),
                                   suggested: typed ? nil
                                       : WatchRule(detector: .keychain, program: WatchRules.versionWildcard(k.path), argumentsContain: [Self.argumentText(proc.arguments)],
                                                   note: token ? "token read I expected" : "keychain file access I expected")))
            }
        }

        let worms = !firstScan && enabled(.worms) ? wormFindings(k, me: me, byPid: byPid) : []
        out += worms
        if enabled(.scanners), !worms.contains(where: { $0.subject.verb == WatchWorms.Marker.scanner.rawValue }) {
            // `keyling scan`'s own trufflehog, and the copy of itself it starts (its updater
            // wrapper runs the real scan as a child, even with --no-update).
            if let scanner = WatchRules.scannerName(me), !WatchRules.asksOnlyForHelp(me),
               !KeyScan.isOwnScan(k.entry.pid), !KeyScan.isOwnScan(k.entry.ppid) {
                let chain = self.chain(of: k.entry, byPid: byPid)
                let proc = record(k, chain: chain)
                let temporary = WatchRules.isTemporaryPlace(k.path, home: home)
                // `keyling scan` typed in a terminal is the user; the same command from a script or an agent is not.
                let typed = chain.first?.isKeyling == true && WatchRules.isInteractive(Array(chain.dropFirst()))
                out.append(Finding(detector: .scanners, severity: typed ? .info : .alert,
                                   title: "\(scanner) is searching for secrets",
                                   detail: (temporary ? "It runs from a temporary folder, the way worms download it. " : "")
                                       + "Secret scanners find tokens in your files. Worms like Shai-Hulud use them to steal keys.",
                                   process: proc,
                                   subject: WatchSubject(detector: .scanners, program: k.path, arguments: proc.arguments),
                                   suggested: WatchRule(detector: .scanners, program: WatchRules.versionWildcard(k.path), argumentsContain: [Self.argumentText(proc.arguments)],
                                                        note: "scanner I run myself")))
            } else if !firstScan, WatchRules.scannerName(me) == nil, let tool = WatchRules.searchTool(me) {
                let chain = self.chain(of: k.entry, byPid: byPid)
                if let severity = WatchRules.classifyTokenSearch(me, chain: chain, home: home) {
                    let proc = record(k, chain: chain)
                    out.append(Finding(detector: .scanners, severity: severity,
                                       title: "\(tool) is searching for tokens",
                                       detail: "It looks for GitHub, AWS, npm, Slack, PostHog or Anthropic tokens"
                                           + (severity == .alert ? ", started by a script or an AI agent. Worms do this before they steal keys." : "."),
                                       process: proc,
                                       subject: WatchSubject(detector: .scanners, program: k.path, arguments: proc.arguments),
                                       suggested: WatchRule(detector: .scanners, program: WatchRules.versionWildcard(k.path),
                                                            argumentsContain: [Self.argumentText(proc.arguments)],
                                                            note: "search I ran")))
                }
            }
        }
        if enabled(.cookies), let hit = WatchBrowserFiles.match(k.arguments), !source.isBrowser(k.entry.pid) {
            let chain = self.chain(of: k.entry, byPid: byPid)
            if !chain.contains(where: \.isKeyling) {
                let proc = record(k, chain: chain)
                out.append(Finding(detector: .cookies, severity: .alert,
                                   title: "\(name) is reaching for \(hit.browser)'s \(hit.store)",
                                   detail: "Its arguments name \(hit.browser)'s \(hit.store) file. Stealers copy these to log in as you elsewhere.",
                                   process: proc,
                                   subject: WatchSubject(detector: .cookies, program: k.path, arguments: proc.arguments),
                                   suggested: WatchRule(detector: .cookies, program: WatchRules.versionWildcard(k.path), argumentsContain: [Self.argumentText(proc.arguments)],
                                                        note: "browser file access I expected")))
            }
        }
        if enabled(.decoys), let decoy = WatchDecoys.match(k.arguments, planted: decoys),
           let finding = decoyFinding(k, decoy: decoy, how: "names", byPid: byPid) {
            decoysNamed[decoy.path] = Date()
            out.append(finding)
        }
        if !firstScan, enabled(.installs) {
            out += installerFindings(k, me: me, byPid: byPid, now: Date())
            out += brewFindings(k, byPid: byPid)
        }
        return out
    }

    // MARK: Install worms

    private func wormFindings(_ k: Known, me: WatchProc, byPid: [Int32: WatchProcEntry]) -> [Finding] {
        let scanner = WatchRules.scannerName(me).flatMap { WatchRules.asksOnlyForHelp(me) ? nil : $0 }
        let agentFlag = WatchWorms.uncheckedAgentFlag(me)
        let runner = WatchWorms.isActionsRunner(me)
        // Cheap checks first: most processes are none of these, and the chain costs signature checks.
        guard scanner != nil || agentFlag != nil || runner || WatchWorms.runsBunLoader(me) || WatchWorms.namesBunDownload(me) else { return [] }
        let chain = self.chain(of: k.entry, byPid: byPid)
        guard !chain.contains(where: \.isKeyling), !KeyScan.isOwnScan(k.entry.pid), !KeyScan.isOwnScan(k.entry.ppid) else { return [] }
        let typed = WatchRules.isInteractive(chain, home: home)
        let install = WatchWorms.isInstallTree(chain)
        let proc = record(k, chain: chain)
        let starter = chain.first.map { $0.isClaudeCode ? "Claude Code" : $0.name } ?? "a background program"
        func finding(_ marker: WatchWorms.Marker, _ severity: WatchSeverity, _ title: String, _ detail: String,
                     critical: Bool, rule: String?) -> Finding {
            Finding(detector: .worms, severity: severity, title: title, detail: detail, process: proc,
                    subject: WatchSubject(detector: .worms, program: k.path, arguments: proc.arguments, verb: marker.rawValue),
                    suggested: rule.map { WatchRule(detector: .worms, program: WatchRules.versionWildcard(k.path),
                                                    argumentsContain: [Self.argumentText(proc.arguments)], note: $0) },
                    critical: critical)
        }
        if WatchWorms.fetchesBun(me, chain: chain) {
            return [finding(.bunDownload, .alert, "An install script is fetching Bun",
                            "\(starter) started it inside a package install. Shai-Hulud 2.0 does this to run its token stealer outside Node. Stop the install and find the package whose script ran it.",
                            critical: true, rule: nil)]
        }
        if let scanner, !typed {
            let temporary = WatchRules.isTemporaryPlace(k.path, home: home)
            return [finding(.scanner, .alert, "\(scanner) is searching for secrets, started by \(starter)",
                            (temporary ? "It runs from a temporary folder. " : "") + (install ? "A package install started it. " : "")
                                + "No terminal started it. Worms like Shai-Hulud download TruffleHog and scan your home folder for tokens to steal.",
                            critical: install || temporary, rule: "scanner I run myself")]
        }
        if runner {
            let worm = me.arguments.contains { $0.uppercased().contains("SHA1HULUD") }
            return [finding(.actionsRunner, typed && !worm ? .info : .alert, "A GitHub Actions runner is starting on this Mac",
                            (worm ? "It is named like Shai-Hulud's runner. " : "")
                                + "Shai-Hulud 2.0 registers infected Macs as self-hosted runners so it can run commands on them later. If you didn't set one up, stop it and delete its actions-runner folder.",
                            critical: !typed || worm, rule: typed ? nil : "runner I set up")]
        }
        if let agentFlag, !typed {
            return [finding(.uncheckedAgent, .alert, "\(WatchWorms.programName(me)) started with \(agentFlag) by \(starter)",
                            "An AI coding agent was started with its permission checks off, not from a terminal"
                                + (install ? ", by a package install. s1ngularity's install script did exactly this to hunt for keys." : ". s1ngularity's install script did this to hunt for keys; if it is your own script, mark it."),
                            critical: install, rule: "agent run I expected")]
        }
        return []
    }

    private func learn(_ e: WatchProcEntry) -> Known {
        Known(entry: e, path: source.path(e.pid) ?? e.comm, arguments: source.arguments(e.pid) ?? [e.comm])
    }

    // MARK: Decoys

    /// Who read a tripped decoy: a process that still has it open, else one whose command names it.
    /// Nil when the reader is gone; then only the file is reported.
    func decoyReader(_ tripped: [WatchDecoys.Planted]) -> Finding? {
        let entries = source.list()
        let byPid = Dictionary(entries.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        for e in entries {
            let open = Set(source.openFiles(e.pid))
            if let decoy = tripped.first(where: { open.contains(home + "/" + $0.path) }) {
                return decoyFinding(known[e.key] ?? learn(e), decoy: decoy, how: "read", byPid: byPid)
            }
        }
        for e in entries {
            let k = known[e.key] ?? learn(e)
            if let decoy = WatchDecoys.match(k.arguments, planted: tripped) { return decoyFinding(k, decoy: decoy, how: "read", byPid: byPid) }
        }
        return nil
    }

    struct Opener {
        var process: WatchProcess
        var name: String
        /// Started from the user's terminal, or one of `WatchProtected.usersOwnOpeners`.
        var isUsers: Bool
        var byClaudeCode: Bool
    }

    /// Who has `file` open, else whose command names it. Nil when that program is gone.
    func opener(of file: String) -> Opener? {
        let entries = source.list()
        let byPid = Dictionary(entries.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        let found = entries.first { source.openFiles($0.pid).contains(file) }
            ?? entries.first { e in (known[e.key] ?? learn(e)).arguments.dropFirst().contains { $0.contains(file) } }
        guard let found else { return nil }
        let k = known[found.key] ?? learn(found)
        let chain = self.chain(of: found, byPid: byPid)
        let name = WatchRules.base(k.path)
        let claude = isClaudeCode(found, path: k.path) || chain.contains(where: \.isClaudeCode)
        let isUsers = source.isKeyling(found.pid, path: k.path) || WatchProtected.usersOwnOpeners.contains(name)
            || (!claude && WatchRules.isInteractive(chain, home: home))
        return Opener(process: record(k, chain: chain), name: name, isUsers: isUsers, byClaudeCode: claude)
    }

    private func decoyFinding(_ k: Known, decoy: WatchDecoys.Planted, how: String, byPid: [Int32: WatchProcEntry]) -> Finding? {
        let chain = self.chain(of: k.entry, byPid: byPid)
        var me = WatchProc(pid: k.entry.pid, name: WatchRules.base(k.path), path: k.path, arguments: k.arguments)
        me.isKeyling = source.isKeyling(k.entry.pid, path: k.path)
        me.isClaudeCode = !me.isKeyling && isClaudeCode(k.entry, path: k.path)
        guard !me.isKeyling, !chain.contains(where: \.isKeyling) else { return nil }
        let typed = WatchRules.isInteractive(chain, home: home)
        let proc = record(k, chain: chain)
        let agent = (me.isClaudeCode || chain.contains(where: \.isClaudeCode)) ? " Claude Code started it: check what it was asked to do." : ""
        return Finding(detector: .decoys, severity: typed ? .info : .alert,
                       title: "\(me.name) \(how) a decoy: ~/\(decoy.path)",
                       detail: "Keyling planted this fake for stealers; nothing normal touches it. If you don't know the program, stop it and check what else it read." + agent,
                       process: proc,
                       subject: WatchSubject(detector: .decoys, program: k.path, arguments: proc.arguments),
                       suggested: WatchRule(detector: .decoys, program: WatchRules.versionWildcard(k.path),
                                            argumentsContain: [Self.argumentText(proc.arguments)], note: "decoy read I expected"),
                       critical: !typed)
    }

    /// Ancestors, nearest first, named and checked for Keyling and Claude Code.
    func chain(of entry: WatchProcEntry, byPid: [Int32: WatchProcEntry], limit: Int = 8) -> [WatchProc] {
        var out: [WatchProc] = []
        var ppid = entry.ppid
        while out.count < limit, ppid > 1, let parent = byPid[ppid] {
            let k = known[parent.key] ?? learn(parent)
            let name = WatchRules.base(k.path)
            var p = WatchProc(pid: parent.pid, name: name, path: k.path, arguments: k.arguments)
            p.isKeyling = source.isKeyling(parent.pid, path: k.path)
            p.isClaudeCode = !p.isKeyling && isClaudeCode(parent, path: k.path)
            if WatchRules.isInterpreter(name) || WatchRules.isPython(name) { p.script = script(of: k) }
            if WatchRules.shells.contains(name) { p.stdinIsPipe = source.stdinIsPipe(parent.pid) }
            out.append(p)
            ppid = parent.ppid
        }
        return out
    }

    /// Binaries that can be Claude Code: `claude` (the CLI and the copy the desktop app bundles in
    /// …/claude-code/<version>/…/claude.app) and the CLI's version-named binary. Only a name filter
    /// to decide what to check early; the signature decides.
    static func mayBeClaudeCode(name: String, path: String) -> Bool {
        name == "claude" || path.contains("/claude/versions/") || path.hasSuffix("/claude.app/Contents/MacOS/claude")
    }

    /// The signature verdict for a process, remembered per pid and start time. The early verdict
    /// counts while the process still runs the same binary (or is gone); a new binary under the
    /// same pid (exec) is checked again.
    private func isClaudeCode(_ entry: WatchProcEntry, path: String) -> Bool {
        if let cached = known[entry.key]?.claudeCode {
            let now = source.path(entry.pid)
            if now == nil || now == known[entry.key]?.path { return cached }
        }
        let verdict = source.isClaudeCode(entry.pid)
        known[entry.key]?.claudeCode = verdict
        return verdict
    }

    // MARK: Installers and Homebrew

    /// curl/wget fetches per parent pid, for the shell that runs what they fetched.
    private var recentFetches: [Int32: (sources: [WatchRules.InstallerSource], at: Date)] = [:]
    /// Hosts reported in the last minute, so `curl | sh` seen from both ends (and from the
    /// `sh -c` around it) alerts once.
    private var reportedInstalls: [String: Date] = [:]

    /// `curl … | while read x; do …; done` and `curl … | { … }` run the right-hand side in a copy
    /// of the shell itself: same arguments as its parent, and it runs the parent's script, not
    /// what curl fetched. A real `curl | sh` starts a new shell with its own arguments.
    private func isForkOfParent(_ k: Known, byPid: [Int32: WatchProcEntry]) -> Bool {
        guard let parent = byPid[k.entry.ppid].flatMap({ known[$0.key] }) else { return false }
        return parent.arguments == k.arguments && WatchRules.base(parent.path) == WatchRules.base(k.path)
    }

    private func installerFindings(_ k: Known, me: WatchProc, byPid: [Int32: WatchProcEntry], now: Date) -> [Finding] {
        recentFetches = recentFetches.filter { now.timeIntervalSince($0.value.at) < 30 }
        reportedInstalls = reportedInstalls.filter { now.timeIntervalSince($0.value) < 60 }
        var sources: [WatchRules.InstallerSource] = []
        let isShell = WatchRules.shells.contains(me.name)
        // Only a shell's children pair a fetch with a script: Claude Code runs each command as its
        // own `zsh -c`, and a curl in one must not pair with a long command in the next.
        let parentIsShell = byPid[k.entry.ppid].flatMap { known[$0.key] }.map { WatchRules.shells.contains(WatchRules.base($0.path)) } ?? false
        if !WatchRules.fetchedSources(me).isEmpty {
            guard parentIsShell else { return [] }
            recentFetches[k.entry.ppid] = (WatchRules.fetchedSources(me), now)
            // `curl … | sh`: the shell on the other end of the pipe may already be known.
            let pipedShell = known.values.contains { o in
                o.entry.ppid == k.entry.ppid && o.entry.pid != k.entry.pid && WatchRules.shells.contains(WatchRules.base(o.path))
                    && abs(o.entry.started - k.entry.started) < 5 && source.stdinIsPipe(o.entry.pid)
                    && !isForkOfParent(o, byPid: byPid)
            }
            if pipedShell { sources = WatchRules.fetchedSources(me) }
        } else if isShell {
            if let command = WatchRules.commandString(k.arguments) {
                sources = WatchRules.installerSources(in: command)
                // `bash -c "$(curl …)"` typed: curl ran first, the shell gets the whole script.
                if sources.isEmpty, WatchRules.looksLikeScript(command), let fetched = recentFetches[k.entry.ppid] { sources = fetched.sources }
            } else if source.stdinIsPipe(k.entry.pid), !isForkOfParent(k, byPid: byPid) {
                let sibling = known.values.first { o in
                    o.entry.ppid == k.entry.ppid && o.entry.pid != k.entry.pid && ["curl", "wget"].contains(WatchRules.base(o.path))
                        && abs(o.entry.started - k.entry.started) < 5
                }
                if let sibling { sources = WatchRules.fetchedSources(WatchProc(name: WatchRules.base(sibling.path), arguments: sibling.arguments)) }
                else if let fetched = recentFetches[k.entry.ppid] { sources = fetched.sources }
            }
        }
        var out: [Finding] = []
        for s in sources where !WatchRules.isAllowedInstaller(s) {
            guard reportedInstalls[s.host] == nil else { continue }
            reportedInstalls[s.host] = now
            let chain = self.chain(of: k.entry, byPid: byPid)
            if chain.contains(where: \.isKeyling) { continue }
            let proc = record(k, chain: chain)
            // Typed or pasted, it still alerts: pasting a fake brew command is how the attack starts.
            let typed = WatchRules.isInteractive(chain, home: home)
            let lookalike = WatchRules.brewLookalike(s.host)
            let host = PromptText.clean(s.host, cap: 80)
            out.append(Finding(detector: .installs, severity: .alert,
                               title: lookalike ? "Installer from \(host), which only looks like Homebrew" : "A shell ran an installer from \(host)",
                               detail: (typed ? "A command typed or pasted into a terminal" : "A program")
                                   + " downloaded a script from \(host) and ran it."
                                   + (lookalike ? " This is not brew.sh: fake Homebrew pages from search results spread password stealers this way. Stop it, and don't type your password into anything it asks."
                                                : " Fake install pages spread password stealers this way. If you didn't mean to install from \(host), stop it and don't type your password into anything it asks."),
                               process: proc,
                               subject: WatchSubject(detector: .installs, program: nil, arguments: ["installer-host:" + s.host]),
                               suggested: lookalike ? nil
                                   : WatchRule(detector: .installs, argumentsContain: ["installer-host:" + s.host], note: "installer host I trust"),
                               critical: lookalike))
        }
        return out
    }

    private func brewFindings(_ k: Known, byPid: [Int32: WatchProcEntry]) -> [Finding] {
        guard let command = WatchRules.brewCommand(k.arguments), ["trust", "install", "upgrade", "reinstall"].contains(command.verb) else { return [] }
        let chain = self.chain(of: k.entry, byPid: byPid)
        // brew's bash front end starts its Ruby half: judge the outer one only.
        if chain.contains(where: { WatchRules.brewCommand($0.arguments) != nil }) || chain.contains(where: \.isKeyling) { return [] }
        let typed = WatchRules.isInteractive(chain, home: home)
        guard let severity = WatchRules.classifyBrew(command, typed: typed, claudeCode: WatchRules.startedByClaudeCode(chain)) else { return [] }
        let proc = record(k, chain: chain)
        let what = PromptText.clean(command.operands.joined(separator: " "), cap: 120)
        let subject = WatchSubject(detector: .installs, program: nil, arguments: ["brew", command.verb] + command.operands, verb: command.verb)
        if command.verb == "trust" {
            return [Finding(detector: .installs, severity: severity,
                            title: typed ? "You trusted \(what) in Homebrew" : "Something trusted \(what) in Homebrew",
                            detail: typed ? "Homebrew will now load it from its tap. If that was you, all is well."
                                          : "A program, not you in a terminal, told Homebrew to load \(what) from a non-official tap. Run `brew untrust \(what)` unless you asked for it.",
                            process: proc, subject: subject,
                            suggested: typed ? nil : WatchRule(detector: .installs, argumentsContain: ["brew trust " + command.operands.joined(separator: " ")],
                                                              verbs: ["trust"], note: "brew trust I expected"))]
        }
        return [Finding(detector: .installs, severity: severity, title: "brew \(command.verb) started by \(chain.first.map(WatchRules.ruleName) ?? "a background program")",
                        detail: "Homebrew \(command.verb == "install" ? "installed" : "upgraded") \(what.isEmpty ? "packages" : what) for a program, not for you in a terminal.",
                        process: proc, subject: subject, suggested: nil)]
    }

    /// The script an interpreter runs, made absolute with the process's working folder and real path.
    private func script(of k: Known) -> String? {
        guard let arg = k.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return nil }
        let absolute: String
        if arg.hasPrefix("/") { absolute = arg }
        else if let cwd = source.cwd(k.entry.pid) { absolute = (cwd as NSString).appendingPathComponent(arg) }
        else { return nil }
        return URL(fileURLWithPath: absolute).resolvingSymlinksInPath().standardized.path
    }

    private func record(_ k: Known, chain: [WatchProc]) -> WatchProcess {
        WatchProcess(pid: k.entry.pid, started: k.entry.started, path: k.path,
                     arguments: WatchRedact.arguments(k.arguments), signer: source.signer(k.entry.pid).label,
                     chain: chain.prefix(6).map { $0.isClaudeCode ? "Claude Code" : $0.name })
    }

    /// "Chrome Safe Storage" and the like: the key Chromium browsers encrypt cookies and passwords with.
    static func isBrowserKey(_ service: String) -> Bool { service.hasSuffix(" Safe Storage") }

    /// The arguments after argv[0], as one string, for a rule that matches only this command.
    static func argumentText(_ args: [String]) -> String { String(args.dropFirst().joined(separator: " ").prefix(300)) }

    static func readSmallText(_ path: String) -> String? {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size < 64 * 1024,
              let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
