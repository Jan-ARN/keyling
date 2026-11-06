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

    var key: String { "\(pid)/\(started)" }
}

/// Everything Watch asks the system about processes, so tests can feed fixtures.
protocol WatchProcessSource {
    func list() -> [WatchProcEntry]
    func path(_ pid: Int32) -> String?
    func arguments(_ pid: Int32) -> [String]?
    func cwd(_ pid: Int32) -> String?
    func signer(_ pid: Int32) -> WatchSigner
    func isKeyling(_ pid: Int32, path: String) -> Bool
    func isClaudeCode(_ pid: Int32) -> Bool
    /// A browser, by its code signature (team, or Apple's Safari and WebKit identifiers).
    func isBrowser(_ pid: Int32) -> Bool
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

    func isKeyling(_ pid: Int32, path: String) -> Bool {
        guard path == WatchSignature.ownPath else { return false }
        guard let requirement = PeerCheck.ownRequirement else { return false }
        return Callers.satisfies(pid: pid, requirement)
    }

    func isClaudeCode(_ pid: Int32) -> Bool { Callers.isClaudeCode(pid: pid) }

    func isBrowser(_ pid: Int32) -> Bool {
        if Callers.satisfies(pid: pid, WatchBrowserFiles.browserRequirement) { return true }
        guard Callers.satisfies(pid: pid, "anchor apple"), let identifier = WatchSignature.identifier(pid: pid) else { return false }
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
    static let ownPath: String = (Bundle.main.executablePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }) ?? ""

    private static let developerID = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    private static let appStore = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists"

    /// The running code by pid (the kernel's view, so no file hashing), not the file on disk.
    static func of(pid: Int32) -> WatchSigner {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return .unknown }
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
        if satisfies(code, "anchor apple") { return .apple }
        if satisfies(code, developerID) { return .developerID }
        if satisfies(code, appStore) { return .appStore }
        if satisfies(code, "anchor apple generic") { return .development }
        return .unknown
    }

    /// The signing identifier of the running code (e.g. com.apple.Safari). Check validity first.
    static func identifier(pid: Int32) -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String
    }

    private static func satisfies(_ code: SecCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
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
    }

    struct Finding {
        var detector: WatchDetector
        var severity: WatchSeverity
        var title: String
        var detail: String
        var process: WatchProcess
        var subject: WatchSubject
        var suggested: WatchRule?
    }

    private let source: WatchProcessSource
    private let home: String
    private let readScript: (String) -> String?
    private var known: [String: Known] = [:]
    private var primed = false

    init(source: WatchProcessSource, home: String = Home.path, readScript: @escaping (String) -> String? = WatchProcessScanner.readSmallText) {
        self.source = source
        self.home = home
        self.readScript = readScript
    }

    /// The process table of the last scan.
    private(set) var table: [WatchProcEntry] = []

    /// Processes Watch should keep an eye on between scans (for the fork/exec burst).
    private(set) var runnerPids: Set<Int32> = []

    /// One scan. The first one only learns what is already running, except for programs that are
    /// still dangerous now (an open password dialog, a scanner at work).
    func scan(enabled: (WatchDetector) -> Bool) -> [Finding] {
        let entries = source.list()
        table = entries
        var byPid: [Int32: WatchProcEntry] = [:]
        for e in entries { byPid[e.pid] = e }
        var fresh: [Known] = []
        var alive = Set<String>()
        for e in entries {
            alive.insert(e.key)
            if known[e.key] != nil { continue }
            var k = Known(entry: e, path: source.path(e.pid) ?? e.comm, arguments: source.arguments(e.pid) ?? [e.comm])
            let name = WatchRules.base(k.path)
            // `claude` too, so the shells Claude Code starts are seen right after they fork.
            k.isRunner = WatchRules.isScriptRunner(WatchProc(name: name)) || WatchRules.shells.contains(name) || name == "claude"
            known[e.key] = k
            fresh.append(k)
        }
        if known.count > alive.count { known = known.filter { alive.contains($0.key) } }
        runnerPids = Set(known.values.lazy.filter(\.isRunner).map(\.entry.pid))
        let first = !primed
        primed = true
        var findings: [Finding] = []
        for k in fresh {
            findings += evaluate(k, byPid: byPid, enabled: enabled, firstScan: first)
        }
        return findings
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
                let runner = chain.first(where: WatchRules.isScriptRunner)
                let subject = WatchSubject(detector: .keychain, program: k.path, arguments: proc.arguments, verb: f.verb,
                                           service: f.service, ancestors: chain.map { .init(name: $0.name, script: $0.script) })
                let what = f.verb == "dump-keychain" ? "copy your whole keychain"
                    : f.verb == "export" ? "export keys from your keychain"
                    : f.verb == "unlock-keychain" ? "unlock your keychain"
                    : f.service.map(Self.isBrowserKey) == true ? "read the key to your browser's cookies (\(WatchRedact.text(f.service!)))"
                    : "read a saved password" + (f.service.map { " (\(WatchRedact.text($0)))" } ?? "")
                let title = f.runner.map { "\($0) tried to \(what)" } ?? "Keychain read from a terminal"
                let detail = f.runner != nil
                    ? "A program started by \(f.runner!) used the security tool to \(what). If you didn't start this, it may be a password stealer."
                    : "Someone used the security tool to \(what) from a terminal. If that was you, all is well."
                // Info events (typed in a terminal) never notify, so they suggest nothing: a rule
                // without a runner would also cover a stealer reading the same item.
                let rule = f.severity == .info ? nil
                    : WatchRule(detector: .keychain, program: k.path, argumentsContain: [Self.argumentText(proc.arguments)],
                                verbs: [f.verb], services: f.service.map { [$0] },
                                ancestorName: runner?.name, ancestorScriptPrefix: runner?.script, note: "keychain read I expected")
                out.append(Finding(detector: .keychain, severity: f.severity, title: title, detail: detail, process: proc, subject: subject,
                                   suggested: rule))
            }
        }

        if enabled(.scanners) {
            if let scanner = WatchRules.scannerName(me) {
                let chain = self.chain(of: k.entry, byPid: byPid)
                let proc = record(k, chain: chain)
                let temporary = WatchRules.isTemporaryPlace(k.path, home: home)
                out.append(Finding(detector: .scanners, severity: .alert,
                                   title: "\(scanner) is searching for secrets",
                                   detail: (temporary ? "It runs from a temporary folder, the way worms download it. " : "")
                                       + "Secret scanners find tokens in your files. Worms like Shai-Hulud use them to steal keys.",
                                   process: proc,
                                   subject: WatchSubject(detector: .scanners, program: k.path, arguments: proc.arguments),
                                   suggested: WatchRule(detector: .scanners, program: k.path, argumentsContain: [Self.argumentText(proc.arguments)],
                                                        note: "scanner I run myself")))
            } else if !firstScan, ["find", "grep", "egrep", "rg", "ag", "ggrep"].contains(name) {
                let chain = self.chain(of: k.entry, byPid: byPid)
                if let severity = WatchRules.classifyTokenSearch(me, chain: chain) {
                    let proc = record(k, chain: chain)
                    out.append(Finding(detector: .scanners, severity: severity,
                                       title: "\(name) is searching for tokens",
                                       detail: "It looks for GitHub, AWS, npm or Slack tokens"
                                           + (severity == .alert ? ", started by a script. Worms do this before they steal keys." : "."),
                                       process: proc,
                                       subject: WatchSubject(detector: .scanners, program: k.path, arguments: proc.arguments),
                                       suggested: WatchRule(detector: .scanners, program: k.path,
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
                                   suggested: WatchRule(detector: .cookies, program: k.path, argumentsContain: [Self.argumentText(proc.arguments)],
                                                        note: "browser file access I expected")))
            }
        }
        return out
    }

    /// Ancestors, nearest first, named and checked for Keyling and Claude Code.
    func chain(of entry: WatchProcEntry, byPid: [Int32: WatchProcEntry], limit: Int = 8) -> [WatchProc] {
        var out: [WatchProc] = []
        var ppid = entry.ppid
        while out.count < limit, ppid > 1, let parent = byPid[ppid] {
            let k = known[parent.key] ?? Known(entry: parent, path: source.path(parent.pid) ?? parent.comm,
                                               arguments: source.arguments(parent.pid) ?? [parent.comm])
            let name = WatchRules.base(k.path)
            var p = WatchProc(pid: parent.pid, name: name, path: k.path, arguments: k.arguments)
            p.isKeyling = source.isKeyling(parent.pid, path: k.path)
            p.isClaudeCode = !p.isKeyling && source.isClaudeCode(parent.pid)
            if WatchRules.isInterpreter(name) || WatchRules.isPython(name) { p.script = script(of: k) }
            out.append(p)
            ppid = parent.ppid
        }
        return out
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
