import CryptoKit
import Darwin
import Foundation
import Security

/// The outside tools the fill commands run (xcrun, adb), with fixed paths and a minimal
/// environment, so the caller's PATH, DEVELOPER_DIR or ADB_* can't swap the tool or the device.
enum FillTools {
    static let xcrun = "/usr/bin/xcrun"

    /// adb from Android Studio's SDK or Homebrew, in that order. Never from PATH.
    static var adbCandidates: [String] {
        [Home.path + "/Library/Android/sdk/platform-tools/adb", "/opt/homebrew/bin/adb"]
    }

    /// adb as Google ships it (Android SDK and the Homebrew cask): Developer ID of Google's team.
    /// Both install folders are writable by Jan, so the running adb is checked before it gets a password.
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

    static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Runs `tool` with `args`, feeding `stdin`. Error output is scrubbed of `secret`.
    @discardableResult
    static func run(_ tool: String, _ args: [String], stdin input: String, secret: String?, expectSilence: Bool = false,
                    requirement: String? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.environment = environment()
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = outPipe
        try p.run()
        // The kernel's view of the code now running in that pid, so a swapped file can't slip in
        // between a check of the path and the exec.
        if let requirement, !Callers.satisfies(pid: p.processIdentifier, requirement) {
            p.terminate()
            p.waitUntilExit()
            throw CLIError("\(tool) is not signed by its vendor (expected \(requirement)); refusing to give it the \(secret == nil ? "input" : "secret")")
        }
        inPipe.fileHandleForWriting.write(Data(input.utf8))
        try inPipe.fileHandleForWriting.close()
        var output = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        if let secret, !secret.isEmpty { output = output.replacingOccurrences(of: secret, with: "•••") }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = URL(fileURLWithPath: tool).lastPathComponent
        // adb shell exits 0 even when `input` fails, so any output counts as a failure there.
        guard p.terminationStatus == 0, !expectSilence || trimmed.isEmpty else {
            throw CLIError("\(name) failed: \(trimmed.isEmpty ? "exit \(p.terminationStatus)" : trimmed)")
        }
        return output
    }

    // MARK: Pasteboard cleanup

    static let clearLaterCommand = "__clear-later"
    static let clearDelay: UInt32 = 30

    /// Clears the simulator's and the Mac's pasteboard after 30 s if they still hold the value,
    /// in a detached process so the CLI can return now.
    static func clearLater(device: String, value: String) {
        let executable = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath().path
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd in Int32(0)...2 { posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0) }
        let argv = [executable, clearLaterCommand, device, sha256(value)].map { strdup($0) } + [nil]
        let env = environment().map { strdup("\($0.key)=\($0.value)") } + [nil]
        var pid: pid_t = 0
        posix_spawn(&pid, executable, &actions, &attributes, argv, env)
    }

    static func clearLaterMain(_ args: [String]) -> Int32 {
        guard args.count == 2, isSimulator(args[0]), args[1].count == 64 else { return 2 }
        sleep(clearDelay)
        if let current = try? run(xcrun, ["simctl", "pbpaste", args[0]], stdin: "", secret: nil), sha256(current) == args[1] {
            _ = try? run(xcrun, ["simctl", "pbcopy", args[0]], stdin: "", secret: nil)
        }
        let mac = Process()
        mac.executableURL = URL(fileURLWithPath: "/usr/bin/pbpaste")
        let out = Pipe()
        mac.standardOutput = out
        if (try? mac.run()) != nil {
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            mac.waitUntilExit()
            if sha256(text) == args[1] { _ = try? run("/usr/bin/pbcopy", [], stdin: "", secret: nil) }
        }
        return 0
    }
}

/// Paths and checks for the web-fill helper, which the app bundle runs on the CLI's behalf.
enum WebFillChecks {
    /// Firefox as Mozilla ships it: Apple-anchored Developer ID of Mozilla's team.
    static let firefoxRequirement = "anchor apple generic and certificate leaf[subject.OU] = \"43AQ936H96\""

    /// Kept on purpose after the rename to Keyling: the temp folder and its `devlogin-` files.
    static var statusFolder: URL {
        Home.temporary.appendingPathComponent("DevLogin", isDirectory: true)
    }

    static func newStatusPath() throws -> URL {
        try FileManager.default.createDirectory(at: statusFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return statusFolder.appendingPathComponent("devlogin-\(UUID().uuidString)")
    }

    /// The helper only writes its answer to a fresh file directly inside the status folder.
    static func isValidStatusPath(_ path: String, folder: URL = statusFolder) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard url.lastPathComponent.range(of: #"^devlogin-[0-9A-F-]{36}$"#, options: .regularExpression) != nil,
              let parent = realpath(url.deletingLastPathComponent().path), let expected = realpath(folder.path)
        else { return false }
        return parent == expected && (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil
    }

    private static func realpath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func isFirefox(pid: pid_t) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(firefoxRequirement as CFString, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
