import AppKit
import Darwin
import Foundation

/// The outside tools the fill commands run (xcrun, adb), with fixed paths and a minimal
/// environment, so the caller's PATH, DEVELOPER_DIR or ADB_* can't swap the tool or the device.
enum FillTools {
    static let xcrun = "/usr/bin/xcrun"

    /// adb from Android Studio's SDK or Homebrew, in that order. Never from PATH.
    static var adbCandidates: [String] {
        [Home.path + "/Library/Android/sdk/platform-tools/adb", "/opt/homebrew/bin/adb"]
    }

    /// adb as Google ships it (Android SDK and the Homebrew cask): Developer ID of Google's team.
    /// Both install folders are writable by the user, so the running adb is checked before it gets a password.
    static let adbRequirement = "anchor apple generic and certificate leaf[subject.OU] = \"EQHXZ8M8AV\""

    static func adb() throws -> String {
        guard let path = adbCandidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw CLIError("adb not found in \(adbCandidates.joined(separator: " or "))")
        }
        return path
    }

    static func environment(home: String = Home.path) -> [String: String] {
        ["PATH": "/usr/bin:/bin", "HOME": home]
    }

    /// Android: an emulator, a USB serial, or a local adb-over-TCP port. Never a remote host.
    static func isAndroidDevice(_ s: String) -> Bool {
        s.range(of: #"^emulator-[0-9]{1,5}$"#, options: .regularExpression) != nil
            || s.range(of: #"^[A-Za-z0-9-]{4,64}$"#, options: .regularExpression) != nil
            || s.range(of: #"^127\.0\.0\.1:[0-9]{1,5}$"#, options: .regularExpression) != nil
    }

    /// iOS Simulator: a UDID or "booted".
    static func isSimulator(_ s: String) -> Bool {
        s == "booted" || s.range(of: #"^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}$"#, options: .regularExpression) != nil
    }

    /// What adb prints on its own when it starts or replaces its server. Not about the input.
    static func isHarmlessToolLine(_ line: String) -> Bool {
        let l = line.trimmingCharacters(in: .whitespaces)
        return l.isEmpty || l.hasPrefix("* daemon not running") || l.hasPrefix("* daemon started")
            || l.hasPrefix("adb server version") || l.hasPrefix("adb server is out of date")
    }

    /// Runs `tool` with `args`, feeding `stdin`, and returns its standard output. Error output is
    /// scrubbed of `secret`. `afterInput` is added to errors that happen once the input was sent.
    @discardableResult
    static func run(_ tool: String, _ args: [String], stdin input: String, secret: String?, expectSilence: Bool = false,
                    requirement: String? = nil, afterInput: String = "") throws -> String {
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        let pid = try spawnSuspended(tool, args, stdin: inPipe, stdout: outPipe, stderr: errPipe)
        // The kernel's view of the code in that pid, so a file swapped after a check of the path
        // can't slip in. The child is still suspended: it can't exit before the check (a quick
        // `adb version` used to, and then read as unsigned), and a refused tool never runs at all.
        if let requirement, !CodeSigning.satisfies(pid: pid, requirement) {
            kill(pid, SIGKILL)
            _ = waitForExit(pid)
            throw CLIError("\(tool) is not signed by its vendor (expected \(requirement)); refusing to give it the \(secret == nil ? "input" : "secret")", kind: .refused)
        }
        kill(pid, SIGCONT)
        // Both pipes are drained at once, so a tool that fills one while we wait on the other can't stall.
        let errBox = DataBox()
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global().async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        inPipe.fileHandleForWriting.write(Data(input.utf8))
        try inPipe.fileHandleForWriting.close()
        let output = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        reading.wait()
        let exitStatus = waitForExit(pid)
        let errors = String(decoding: errBox.data, as: UTF8.self)
        // adb shell exits 0 even when `input` fails, so any output counts as a failure there,
        // except the lines adb prints about its own server.
        let complaints = ((expectSilence ? output : "") + "\n" + errors)
            .split(separator: "\n").map(String.init).filter { !isHarmlessToolLine($0) }
        var said = complaints.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if let secret, !secret.isEmpty { said = said.replacingOccurrences(of: secret, with: "•••") }
        let name = URL(fileURLWithPath: tool).lastPathComponent
        guard exitStatus == 0, !expectSilence || said.isEmpty else {
            throw CLIError("\(name) failed: \(said.isEmpty ? "exit \(exitStatus)" : said)" + afterInput)
        }
        return output
    }

    private final class DataBox: @unchecked Sendable { var data = Data() }

    /// Starts `tool` stopped before its first instruction; SIGCONT lets it run. Only the three
    /// pipes reach it (POSIX_SPAWN_CLOEXEC_DEFAULT).
    private static func spawnSuspended(_ tool: String, _ args: [String], stdin: Pipe, stdout: Pipe, stderr: Pipe) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdin.fileHandleForReading.fileDescriptor, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout.fileHandleForWriting.fileDescriptor, 1)
        posix_spawn_file_actions_adddup2(&actions, stderr.fileHandleForWriting.fileDescriptor, 2)
        let cArgs = ([tool] + args).map { strdup($0) } + [nil]
        let cEnv = environment().map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (cArgs + cEnv).forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, tool, &actions, &attributes, cArgs, cEnv)
        // The child holds its own copies now; ours would keep the pipes from ever reaching EOF.
        try? stdin.fileHandleForReading.close()
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()
        guard status == 0 else { throw CLIError("could not start \(tool): \(String(cString: strerror(status)))") }
        return pid
    }

    /// The exit code, or 128 + the signal that killed it.
    private static func waitForExit(_ pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    // MARK: Android

    /// The shell script `adb shell` reads on stdin to type `value`, so the value never sits in this
    /// Mac's argv. `input text` turns every `%s` inside one argument into a space and can't type a
    /// space itself, so spaces go as key events and a `%` before an `s` ends one argument.
    static func androidInputScript(_ value: String) -> String {
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var commands: [String] = []
        for (i, word) in value.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
            if i > 0 { commands.append("input keyevent 62") }
            var part = ""
            for ch in word {
                if ch == "s", part.hasSuffix("%") {
                    commands.append("input text " + quoted(part))
                    part = ""
                }
                part.append(ch)
            }
            if !part.isEmpty { commands.append("input text " + quoted(part)) }
        }
        return (commands.isEmpty ? "true" : commands.joined(separator: " && ")) + "\nexit\n"
    }

    struct AndroidDevice: Equatable {
        var serial: String
        var state: String
    }

    /// The rows of `adb devices`: `serial<TAB>state`. Lines about adb's own server are skipped.
    static func parseAdbDevices(_ out: String) -> [AndroidDevice] {
        out.split(separator: "\n").compactMap { line in
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard parts.count >= 2, !line.hasPrefix("*"), !line.hasPrefix("List of") else { return nil }
            return AndroidDevice(serial: String(parts[0]), state: String(parts[1]))
        }
    }

    /// The one device to type into: the requested one if it is ready, else the only ready one.
    static func pickAndroidDevice(_ devices: [AndroidDevice], requested: String?) throws -> String {
        func why(_ d: AndroidDevice) -> String {
            switch d.state {
            case "unauthorized": "\(d.serial) is unauthorized: ask the user to accept the USB debugging prompt on the device"
            case "offline": "\(d.serial) is offline: reconnect it or restart the emulator"
            default: "\(d.serial) is \(d.state)"
            }
        }
        let listed = devices.map { "\($0.serial) (\($0.state))" }.joined(separator: ", ")
        if let requested {
            guard let d = devices.first(where: { $0.serial == requested }) else {
                throw CLIError("adb has no device \(requested)" + (devices.isEmpty ? "; nothing is connected" : "; connected: \(listed)"))
            }
            guard d.state == "device" else { throw CLIError(why(d)) }
            return d.serial
        }
        let ready = devices.filter { $0.state == "device" }
        if ready.count == 1 { return ready[0].serial }
        if ready.isEmpty {
            throw CLIError(devices.first.map(why) ?? "no Android device or emulator is connected (adb devices lists none)")
        }
        throw CLIError("several Android devices are connected (\(ready.map(\.serial).joined(separator: ", "))); pass --device <serial>")
    }

    /// A reason not to type when the device clearly shows no app window to type into. Nil when the
    /// window looks like an app or the output can't be read.
    static func androidFocusProblem(_ dumpsys: String) -> String? {
        // Several displays list one focus each: one app window among them is enough.
        let foci = dumpsys.split(separator: "\n").filter { $0.contains("mCurrentFocus=") }
            .map { $0.components(separatedBy: "mCurrentFocus=").last ?? "" }
        guard let focus = foci.first else { return nil }
        if foci.contains(where: { f in !f.hasPrefix("null") && !["NotificationShade", "StatusBar", "Keyguard", "Application Not Responding",
                                                                "Application Error"].contains(where: { f.contains($0) }) }) { return nil }
        if focus.hasPrefix("null") {
            return "nothing on the device has input focus (the screen may be off or the app still starting). Tap the field, then fill again."
        }
        for name in ["NotificationShade", "StatusBar", "Keyguard"] where focus.contains(name) {
            return "the device shows the lock screen or the notification shade, not the app. Unlock or close it, tap the field, then fill again."
        }
        if focus.contains("Application Not Responding") || focus.contains("Application Error") {
            return "the device shows an app-not-responding dialog. Close it, tap the field, then fill again."
        }
        return nil
    }

    /// Any process of the user's can read the simulator pasteboard and the Mac clipboard it syncs to,
    /// so a password goes there only for a person at a terminal. simctl has no way to type text,
    /// so for an agent there is no direct path: refuse. The email is no secret (`keyling list` shows it).
    static func iosPasteboardRefusal(id: String, field: String, caller: CallerClass) -> String? {
        guard field == "password", caller != .human else { return nil }
        return "Keyling does not put a password on the simulator pasteboard for an agent: any program can read it there. "
            + "Ask the user to type the password in the simulator, or to run `keyling fill \(id) password --target ios` in their own terminal."
    }

    // MARK: Pasteboard cleanup

    static let clearLaterCommand = "__clear-later"
    static let clearDelay: UInt32 = 120

    /// The login whose password `keyling fill` last put on the pasteboard. Only the id: a hash of
    /// the password, as kept here before, is an offline-crackable copy of it.
    static var pasteboardOwnerURL: URL { Home.caches.appendingPathComponent("Keyling/pasteboard-login") }
    private static let legacyHashName = "pasteboard-sha256"

    static func rememberPasteboard(id: String, at url: URL = pasteboardOwnerURL) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try id.write(to: url, atomically: true, encoding: .utf8)
        forgetPasteboard(at: url, keepOwner: true)
    }

    /// Also removes the password hash older versions left next to it.
    static func forgetPasteboard(at url: URL = pasteboardOwnerURL, keepOwner: Bool = false) {
        if !keepOwner { try? FileManager.default.removeItem(at: url) }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appendingPathComponent(legacyHashName))
    }

    static func pasteboardOwner(at url: URL = pasteboardOwnerURL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8)).flatMap { isClearLaterID($0) ? $0 : nil }
    }

    static func isClearLaterID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && !id.hasPrefix("-") && !id.contains(where: \.isNewline)
    }

    /// The login id, never anything derived from the password: this argv is visible to `ps`.
    static func clearLaterArguments(device: String, id: String) -> [String] {
        [ChildProcess.ownExecutable, clearLaterCommand, device, id]
    }

    /// Clears the simulator's and the Mac's pasteboard after 120 s if they still hold the login's
    /// password, in a detached process so the CLI can return now. False when that process didn't start.
    @discardableResult
    static func clearLater(device: String, id: String) -> Bool {
        ChildProcess.spawnDetached(clearLaterArguments(device: device, id: id), env: environment().map { "\($0.key)=\($0.value)" }) == 0
    }

    static func clearLaterMain(_ args: [String], password: (String) -> String? = { try? Keychain.password($0) }) -> Int32 {
        guard args.count == 2, isSimulator(args[0]), isClearLaterID(args[1]) else { return 2 }
        sleep(clearDelay)
        // Without the password to compare, still wipe the simulator's (a test device); leave the Mac's.
        let value = password(args[1])
        let simulator = try? run(xcrun, ["simctl", "pbpaste", args[0]], stdin: "", secret: nil)
        if value == nil || simulator == value {
            _ = try? run(xcrun, ["simctl", "pbcopy", args[0]], stdin: "", secret: nil)
        }
        if let value, NSPasteboard.general.string(forType: .string) == value { NSPasteboard.general.clearContents() }
        if pasteboardOwner() == args[1] { forgetPasteboard() }
        return 0
    }
}

/// Paths and checks for the web-fill helper, which the app bundle runs on the CLI's behalf.
enum WebFillChecks {
    /// A stored server as web fill reads it. `scheme` and `port` are set only when the server names them.
    struct ServerRule: Equatable {
        var scheme: String?
        var host: String
        var port: Int?
        var text: String
    }

    /// `app.example.com`, `localhost:3000`, `http://127.0.0.1:8080/login`, `[::1]:3000`. Nil for
    /// anything without a host or with a scheme other than http(s).
    static func serverRule(_ server: String) -> ServerRule? {
        let text = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = text.lowercased()
        guard !s.isEmpty else { return nil }
        let named = s.contains("://")
        guard let url = URL(string: named ? s : "https://" + s), let raw = url.host, !raw.isEmpty else { return nil }
        let scheme = named ? url.scheme : nil
        if let scheme, !["http", "https"].contains(scheme) { return nil }
        return ServerRule(scheme: scheme, host: bare(raw), port: url.port, text: text)
    }

    private static func bare(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        return h.hasSuffix(".") ? String(h.dropLast()) : h
    }

    /// This Mac: plain http is fine here without the server saying so.
    static func isLoopback(_ host: String) -> Bool {
        let h = bare(host)
        return h == "localhost" || h.hasSuffix(".localhost") || h == "127.0.0.1" || h == "::1"
    }

    private static func isIPAddress(_ host: String) -> Bool {
        let h = bare(host)
        return h.contains(":") || h.range(of: #"^[0-9.]+$"#, options: .regularExpression) != nil
    }

    /// The page's host is one of the login's hosts, or a subdomain of a real domain among them. A
    /// suffix alone is not enough: `evilexample.com` is not on `example.com`. IP addresses and
    /// localhost names match only exactly.
    static func hostMatches(_ host: String, _ expected: [String]) -> Bool {
        let host = bare(host)
        return expected.map(bare).contains { e in
            host == e || (!isIPAddress(e) && !isLoopback(e) && host.hasSuffix("." + e))
        }
    }

    /// scheme://host[:port] as the page shows it, for messages.
    static func origin(of page: URL) -> String {
        let host = page.host.map(bare) ?? "?"
        return "\(page.scheme?.lowercased() ?? "?")://\(host.contains(":") ? "[\(host)]" : host)" + (page.port.map { ":\($0)" } ?? "")
    }

    /// Nil when the page may get this login's values, else what is wrong, in words for the agent.
    /// A server that names a port or scheme needs exactly that; one without a scheme is https-only
    /// except on this Mac (localhost, 127.0.0.1, [::1], *.localhost).
    static func pageProblem(_ page: URL, servers: [String]) -> String? {
        let rules = servers.compactMap(serverRule)
        let names = rules.map(\.text).joined(separator: ", ")
        guard let scheme = page.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let raw = page.host, !raw.isEmpty
        else { return "this login is for \(names), but the page is not an http(s) page" }
        let host = bare(raw)
        let port = page.port ?? (scheme == "https" ? 443 : 80)
        let sameHost = rules.filter { hostMatches(host, [$0.host]) }
        guard let first = sameHost.first else { return "this login is for \(names), but the page is on \(origin(of: page))" }
        func schemeFits(_ r: ServerRule) -> Bool { r.scheme.map { $0 == scheme } ?? (scheme == "https" || isLoopback(host)) }
        func portFits(_ r: ServerRule) -> Bool { r.port.map { $0 == port } ?? true }
        if sameHost.contains(where: { schemeFits($0) && portFits($0) }) { return nil }
        let page = origin(of: page)
        if !schemeFits(first) {
            if let named = first.scheme {
                return "this login's server \(first.text) is \(named) only, but the page is \(page). If this is the same app, ask the user to add \(page) as a server of this login in Keyling."
            }
            return "this login's server \(first.text) has no http://, so it only matches https pages, but the page is \(page). If the site really runs on plain http, ask the user to change the server to http://\(first.text) in Keyling."
        }
        return "this login's server \(first.text) names port \(first.port.map(String.init) ?? "?"), but the page is \(page). If this is the same app, ask the user to add \(page) as a server of this login in Keyling."
    }

    // MARK: Which Firefox

    /// A Firefox started by WebDriver (the Firefox MCP): it carries -marionette or
    /// -remote-debugging-port; the user's own Firefox doesn't.
    struct FirefoxProcess: Equatable {
        var pid: Int32
        var parent: Int32
        /// Seconds since it started.
        var age: Int
        /// The last folder of its -profile, e.g. `rust_mozprofileAbC123`.
        var profile: String?

        var label: String {
            "\(pid)  started \(FirefoxProcess.describe(age: age)) ago" + (profile.map { "  profile \($0)" } ?? "")
        }

        static func describe(age: Int) -> String {
            age < 120 ? "\(age) s" : age < 7200 ? "\(age / 60) min" : age < 172_800 ? "\(age / 3600) h" : "\(age / 86400) days"
        }
    }

    /// `ps -axo pid=,ppid=,etime=,args=`: every process's parent, and the automated Firefoxes.
    static func parsePs(_ text: String) -> (parents: [Int32: Int32], firefoxes: [FirefoxProcess]) {
        var parents: [Int32: Int32] = [:]
        var firefoxes: [FirefoxProcess] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count >= 3, let pid = Int32(parts[0]), let parent = Int32(parts[1]) else { continue }
            parents[pid] = parent
            guard parts.count == 4, parts[3].contains(".app/Contents/MacOS/firefox") else { continue }
            let words = parts[3].split(separator: " ").map(String.init)
            guard words.contains(where: { $0 == "-marionette" || $0 == "--marionette" || $0.hasPrefix("-remote-debugging-port")
                    || $0.hasPrefix("--remote-debugging-port") })
            else { continue }
            var profile: String?
            if let i = words.firstIndex(where: { $0 == "-profile" || $0 == "--profile" }) {
                let path = words[(i + 1)...].prefix { !$0.hasPrefix("-") }.joined(separator: " ")
                if !path.isEmpty { profile = URL(fileURLWithPath: path).lastPathComponent }
            }
            firefoxes.append(FirefoxProcess(pid: pid, parent: parent, age: elapsedSeconds(String(parts[2])) ?? 0, profile: profile))
        }
        return (parents, firefoxes)
    }

    /// ps's etime: `[[dd-]hh:]mm:ss`.
    static func elapsedSeconds(_ s: String) -> Int? {
        let dayParts = s.split(separator: "-")
        guard (1...2).contains(dayParts.count) else { return nil }
        let days = dayParts.count == 2 ? Int(dayParts[0]) : 0
        let clock = dayParts.last!.split(separator: ":").map { Int($0) }
        guard let days, (2...3).contains(clock.count), clock.allSatisfy({ $0 != nil }) else { return nil }
        return days * 86400 + clock.reduce(0) { $0 * 60 + $1! }
    }

    /// Among several automated Firefoxes, the one started under the same agent as `caller`: its
    /// closest shared ancestor with the caller sits deeper than any other's. Nil when that is not
    /// one clear process below launchd.
    static func ownFirefox(_ firefoxes: [FirefoxProcess], parents: [Int32: Int32], caller: Int32) -> FirefoxProcess? {
        func chain(_ pid: Int32) -> [Int32] {
            var out: [Int32] = []
            var p: Int32? = pid
            while let cur = p, cur > 1, out.count < 64, !out.contains(cur) {
                out.append(cur)
                p = parents[cur]
            }
            return out
        }
        // An app that launchd started (Terminal, tmux) is shared by every agent in it: no evidence.
        let mine = chain(caller).filter { parents[$0] != 1 }
        let ranked = firefoxes.compactMap { f -> (FirefoxProcess, Int)? in
            chain(f.parent).lazy.compactMap { mine.firstIndex(of: $0) }.first.map { (f, $0) }
        }
        guard let best = ranked.map(\.1).min(), ranked.filter({ $0.1 == best }).count == 1 else { return nil }
        return ranked.first { $0.1 == best }?.0
    }

    /// Which Firefox gets the keys. Decided where `caller`'s process tree is known: in the CLI, or in
    /// the agent for the CLI on the other end of agent.sock. A requested pid must be an automated one.
    static func chooseFirefox(requested: Int32?, firefoxes: [FirefoxProcess], parents: [Int32: Int32], caller: Int32) throws -> Int32 {
        if let requested {
            guard firefoxes.contains(where: { $0.pid == requested }) else { throw CLIError(notAutomated(requested, firefoxes)) }
            return requested
        }
        switch firefoxes.count {
        case 0: throw CLIError(noAutomatedFirefox)
        case 1: return firefoxes[0].pid
        default:
            guard let own = ownFirefox(firefoxes, parents: parents, caller: caller) else { throw CLIError(severalFirefoxes(firefoxes)) }
            return own.pid
        }
    }

    static let noAutomatedFirefox = "no Firefox started by the Firefox MCP is running. Open the page with the Firefox MCP first."

    static func notAutomated(_ pid: Int32, _ firefoxes: [FirefoxProcess]) -> String {
        "process \(pid) is not a Firefox started by the Firefox MCP (no -marionette or -remote-debugging-port); Keyling never types into the user's own Firefox. "
            + (firefoxes.isEmpty ? "No automated Firefox is running." : "Automated ones:\n" + firefoxes.map { "  " + $0.label }.joined(separator: "\n"))
    }

    /// Every process as `ps -axo pid=,ppid=,etime=,args=` prints it, read from the kernel: `ps` is
    /// setuid, and the sandbox around agents' Bash calls refuses it.
    static func runningProcesses() throws -> String {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { throw CLIError("could not list processes") }
        size += size / 4
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&mib, 3, &procs, &size, nil, 0) == 0 else { throw CLIError("could not list processes") }
        let now = Int(Date().timeIntervalSince1970)
        return procs.prefix(size / MemoryLayout<kinfo_proc>.stride).map { p in
            let pid = p.kp_proc.p_pid
            let age = max(0, now - Int(p.kp_proc.p_un.__p_starttime.tv_sec))
            let etime = String(format: "%d-%02d:%02d:%02d", age / 86400, age / 3600 % 24, age / 60 % 60, age % 60)
            return "\(pid) \(p.kp_eproc.e_ppid) \(etime) \(arguments(of: pid) ?? Callers.name(of: pid))"
        }.joined(separator: "\n")
    }

    /// A process's arguments, space-separated on one line. Nil for another user's process.
    static func arguments(of pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var i = 4
        while i < size, buffer[i] != 0 { i += 1 }
        while i < size, buffer[i] == 0 { i += 1 }
        var args: [String] = []
        while args.count < argc, i < size {
            let start = i
            while i < size, buffer[i] != 0 { i += 1 }
            args.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return args.isEmpty ? nil : args.joined(separator: " ").replacingOccurrences(of: "\n", with: " ")
    }

    static func severalFirefoxes(_ firefoxes: [FirefoxProcess]) -> String {
        "several Firefox windows started by a Firefox MCP are running, and Keyling can't tell which is yours. "
            + "Pass --device <pid> with one of these (yours is the one started when you first used the Firefox MCP; "
            + "if unsure, ask the user):\n" + firefoxes.map { "  " + $0.label }.joined(separator: "\n")
    }

    /// Firefox as Mozilla ships it: Apple-anchored Developer ID of Mozilla's team.
    static let firefoxRequirement = "anchor apple generic and certificate leaf[subject.OU] = \"43AQ936H96\""

    static var statusFolder: URL {
        Home.temporary.appendingPathComponent("Keyling", isDirectory: true)
    }

    static func newStatusPath() throws -> URL {
        try FileManager.default.createDirectory(at: statusFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return statusFolder.appendingPathComponent("keyling-\(UUID().uuidString)")
    }

    /// The helper only writes its answer to a fresh file directly inside the status folder.
    static func isValidStatusPath(_ path: String, folder: URL = statusFolder) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard url.lastPathComponent.range(of: #"^keyling-[0-9A-F-]{36}$"#, options: .regularExpression) != nil,
              let parent = realpath(url.deletingLastPathComponent().path), let expected = realpath(folder.path)
        else { return false }
        return parent == expected && (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil
    }

    private static func realpath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func isFirefox(pid: pid_t) -> Bool { CodeSigning.satisfies(pid: pid, firefoxRequirement) }
}
