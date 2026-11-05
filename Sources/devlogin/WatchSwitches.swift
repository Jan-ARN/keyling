import Foundation

/// Runs a system tool by absolute path with an argv array. Never a shell.
protocol WatchCommandRunner {
    func run(_ path: String, _ args: [String]) -> (status: Int32, output: String)?
}

struct SystemCommandRunner: WatchCommandRunner {
    func run(_ path: String, _ args: [String]) -> (status: Int32, output: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": Home.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return (p.terminationStatus, String(decoding: data.prefix(64 * 1024), as: UTF8.self))
    }
}

/// protected: the safe state. Developer Mode is safe when it is *off*.
enum WatchSwitchState: String, Codable { case protected, unprotected, unknown }

enum WatchSwitch: String, CaseIterable, Codable, Identifiable {
    case sip, gatekeeper, fileVault, developerMode, firewall, xprotect

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sip: "System Integrity Protection"
        case .gatekeeper: "Gatekeeper"
        case .fileVault: "FileVault"
        case .developerMode: "Developer Mode"
        case .firewall: "Firewall"
        case .xprotect: "XProtect updates"
        }
    }

    var explanation: String {
        switch self {
        case .sip: "Stops even admin programs from changing macOS itself."
        case .gatekeeper: "Checks that downloaded apps come from known developers."
        case .fileVault: "Encrypts the disk, so a stolen Mac doesn't give away your files."
        case .developerMode: "Off is safer: when on, debuggers can read other programs' memory, including Keyling's."
        case .firewall: "Blocks unexpected incoming connections. Nice to have; macOS is fine without it."
        case .xprotect: "Lets macOS install Apple's malware signatures automatically."
        }
    }

    /// Only these raise an alert when they turn unsafe. The others are shown for information.
    var alerts: Bool { ![.firewall, .xprotect].contains(self) }

    func label(_ state: WatchSwitchState) -> String {
        switch (self, state) {
        case (_, .unknown): "Unknown"
        case (.developerMode, .protected): "Off"
        case (.developerMode, .unprotected): "On"
        case (.xprotect, .protected): "Automatic"
        case (.xprotect, .unprotected): "Off"
        case (_, .protected): "On"
        case (_, .unprotected): "Off"
        }
    }

    var command: (path: String, args: [String])? {
        switch self {
        case .sip: ("/usr/bin/csrutil", ["status"])
        case .gatekeeper: ("/usr/sbin/spctl", ["--status"])
        case .fileVault: ("/usr/bin/fdesetup", ["status"])
        case .developerMode: ("/usr/sbin/DevToolsSecurity", ["-status"])
        case .firewall: ("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"])
        case .xprotect: nil
        }
    }

    /// Reads each tool's own words. Anything unexpected is "unknown", never "protected".
    func parse(_ output: String) -> WatchSwitchState {
        let t = output.lowercased()
        switch self {
        case .sip:
            if t.contains("custom configuration") { return .unprotected }
            if t.contains("status: enabled") { return .protected }
            if t.contains("status: disabled") { return .unprotected }
        case .gatekeeper:
            if t.contains("assessments enabled") { return .protected }
            if t.contains("assessments disabled") { return .unprotected }
        case .fileVault:
            if t.contains("decryption in progress") || t.contains("filevault is off") { return .unprotected }
            if t.contains("filevault is on") || t.contains("encryption in progress") { return .protected }
        case .developerMode:
            if t.contains("currently disabled") { return .protected }
            if t.contains("currently enabled") { return .unprotected }
        case .firewall:
            if t.contains("state = 0") || t.contains("firewall is disabled") { return .unprotected }
            if t.contains("state = 1") || t.contains("state = 2") || t.contains("firewall is enabled") { return .protected }
        case .xprotect:
            if t == "1" || t == "true" { return .protected }
            if t == "0" || t == "false" { return .unprotected }
        }
        return .unknown
    }

    static let softwareUpdatePlist = "/Library/Preferences/com.apple.SoftwareUpdate.plist"

    /// XProtect's setting is a plain preference file; no process needed.
    static func xprotectValue(_ data: Data?) -> String {
        guard let data, let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return "" }
        // Absent means the default, which is on.
        guard let value = plist["ConfigDataInstall"] else { return "1" }
        return (value as? Bool).map { $0 ? "1" : "0" } ?? "\(value)"
    }

    static func readAll(_ runner: WatchCommandRunner, files: WatchFileSource) -> [WatchSwitch: WatchSwitchState] {
        var out: [WatchSwitch: WatchSwitchState] = [:]
        for s in allCases {
            if let command = s.command {
                out[s] = runner.run(command.path, command.args).map { s.parse($0.output) } ?? .unknown
            } else {
                out[s] = s.parse(xprotectValue(files.read(softwareUpdatePlist)))
            }
        }
        return out
    }

    /// Events for switches that changed: an alert when one went from safe to unsafe, info otherwise.
    /// Unknown readings never alert and don't overwrite a known state.
    static func changes(old: [String: WatchSwitchState], new: [WatchSwitch: WatchSwitchState]) -> [(WatchSwitch, WatchSeverity, String, String)] {
        var out: [(WatchSwitch, WatchSeverity, String, String)] = []
        for s in allCases {
            guard let now = new[s], now != .unknown, let before = old[s.rawValue], before != .unknown, before != now else { continue }
            if now == .unprotected && s.alerts {
                let verb = s == .developerMode ? "was turned on" : "was turned off"
                out.append((s, .alert, "\(s.title) \(verb)",
                            "\(s.explanation) If you didn't change this yourself, something else did."))
            } else {
                out.append((s, .info, "\(s.title) is now \(s.label(now))", s.explanation))
            }
        }
        return out
    }
}
