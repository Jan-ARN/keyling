import AppKit
import ApplicationServices
import Foundation

/// iOS Simulator logins for agents: Keyling.app types the email or password into the simulator
/// window as keystrokes, the way WebFill types into Firefox. Nothing goes on a pasteboard (simctl
/// pbcopy syncs to the Mac clipboard, which every program can read), and the CLI never holds the
/// password. The simulator passes Mac keys to the device only while its window is in front, so
/// the helper brings that window forward, types, and gives the front back.
enum IOSFill {
    static let helperCommand = "__ios-type"
    static let fields = ["email", "password"]

    // MARK: CLI side

    static func run(id: String, field: String, device: String) throws {
        let sandboxed = ProcessInfo.processInfo.environment["KEYLING_SANDBOX"] == "1"
        print(sandboxed ? try Agent.iosFill(id: id, field: field, device: device) : try fill(id: id, field: field, device: device))
    }

    /// Runs in the CLI, or in the agent for a CLI inside the sandbox. Returns what the CLI prints.
    static func fill(id: String, field: String, device: String, inAgent: Bool = false) throws -> String {
        try WebFill.runHelper(helperCommand, arguments: [id, field], extra: [device],
                              sandboxed: inAgent ? sandboxedAgent(id: id, field: field, device: device) : nil,
                              noAnswer: "Take a screenshot to see what the simulator shows, then fill again once. If that fails too, ask the user to type it.")
    }

    static func sandboxedAgent(id: String, field: String, device: String) -> String {
        let flag = device == "booted" ? "" : " --device \(device)"
        return "Keyling's background agent was started from inside the sandbox, so it can't start the typing helper; nothing was typed. "
            + "Do not retry. Ask the user to run `keyling fill \(id) \(field) --target ios\(flag)` in their own terminal, or to type the login themselves."
    }

    // MARK: Helper side (runs inside Keyling.app)

    static func helperMain(_ args: [String]) -> Int32 {
        WebFill.serveHelper(args, fields: fields) { id, field, statusPath, extra in
            guard let device = extra.first, FillTools.isSimulator(device) else { throw CLIError("bad device") }
            return try type(id: id, field: field, device: device, statusPath: statusPath)
        }
    }

    private static func type(id: String, field: String, device requested: String, statusPath: String) throws -> String {
        let account = try Keychain.get(id)
        guard account.meta.agentAllowed else { throw CLIError("'\(id)' is not enabled for agents", kind: .needsUser) }
        guard account.meta.platform.allows(target: "ios") else { throw CLIError("'\(id)' can't be used with --target ios") }
        guard WebFill.accessibilityAllowed() else {
            throw CLIError("Keyling needs the Accessibility permission to type into the simulator. Ask the user to allow "
                + "Keyling in System Settings > Privacy & Security > Accessibility, then try again.", kind: .needsUser)
        }
        let listing = try FillTools.run(FillTools.xcrun, ["simctl", "list", "devices", "booted", "-j"], stdin: "", secret: nil)
        let device = try IOSFillChecks.pickDevice(IOSFillChecks.parseBooted(Data(listing.utf8)), requested: requested)
        let app = try simulatorApp()
        let pid = app.processIdentifier
        if app.bundleIdentifier == IOSFillChecks.legacyBundleID,
           IOSFillChecks.hardwareKeyboardOff(CFPreferencesCopyAppValue("DevicePreferences" as CFString, IOSFillChecks.legacyBundleID as CFString)
                                                 as? [String: Any], udid: device.udid) {
            throw CLIError(IOSFillChecks.hardwareKeyboardHint + " Nothing was typed.", kind: .needsUser)
        }

        let value = try WebFill.fieldValue(account, id: id, field: field, statusPath: statusPath)
        if let bad = IOSFillChecks.firstUntypable(value) {
            throw CLIError("the \(field) has a character (\(bad.unicodeScalars.first.map { "U+" + String($0.value, radix: 16, uppercase: true) } ?? "?")) "
                + "that a US keyboard can't type, so Keyling types only ASCII into the simulator. Ask the user to type it.")
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 2)
        guard let window = deviceWindow(in: appElement, name: device.name) else {
            throw CLIError("no simulator window shows \(device.name). Open that device's window (or select its tab) in the simulator app, then fill again. Nothing was typed.")
        }
        func stillThere() -> Bool {
            frontWindowOwner() == pid && (focusedWindowTitle(appElement).map { IOSFillChecks.windowMatches(title: $0, deviceName: device.name) } ?? false)
        }
        let previous = NSWorkspace.shared.frontmostApplication
        let broughtForward = !stillThere()
        if broughtForward {
            app.activate(options: [.activateAllWindows])
            AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            for _ in 0..<40 where !stillThere() { usleep(25_000) }
            guard stillThere() else {
                throw CLIError("could not bring the \(device.name) window to the front, so nothing was typed. Ask the user to click the simulator window once, then fill again.")
            }
            // The simulator takes a moment after activation before it passes keys on to the device.
            usleep(250_000)
        }
        // A check before every key: the front must still be this device's window.
        let sent = WebFill.typeText(value, pid: pid, usKey: IOSFillChecks.usKey, checkEvery: 1, stillThere: stillThere)
        if broughtForward, stillThere(), let previous, previous.processIdentifier != pid {
            usleep(150_000)
            // Like bringing the simulator forward: activate() alone is often refused to a background helper.
            previous.activate()
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(previous.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        if sent < value.count {
            throw CLIError("another window came to the front while typing: \(sent) of \(value.count) characters were sent to \(device.name), "
                + "and the rest was not. The field may hold part of the \(field): clear it, tap the \(field) field, then fill again once.")
        }
        return "ok: typed \(field) of \(id) into \(device.name) (\(device.udid)) as keystrokes. Keyling can't read the field: "
            + "take a screenshot and check that it shows \(value.count) characters before submitting. If it stayed empty, the simulator is not "
            + "passing the Mac keyboard to the device (Simulator: I/O > Keyboard > Connect Hardware Keyboard); ask the user to type it."
    }

    /// The simulator app that is running and signed by Apple: Simulator, or DeviceHub in Xcode 27.
    private static func simulatorApp() throws -> NSRunningApplication {
        let apps = IOSFillChecks.bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .filter { CodeSigning.satisfies(pid: $0.processIdentifier, IOSFillChecks.simulatorRequirement) }
        guard let app = apps.first else {
            throw CLIError("the simulator app (Simulator, or DeviceHub in Xcode 27) is not running or not signed by Apple. Open it, then fill again.")
        }
        guard apps.count == 1 else { throw CLIError("both Simulator and DeviceHub are running; quit one of them, then fill again.") }
        return app
    }

    private static func deviceWindow(in appElement: AXUIElement, name: String) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first { title(of: $0).map { IOSFillChecks.windowMatches(title: $0, deviceName: name) } ?? false }
    }

    private static func focusedWindowTitle(_ appElement: AXUIElement) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value) == .success, let value else { return nil }
        return title(of: value as! AXUIElement)
    }

    private static func title(of window: AXUIElement) -> String? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success ? value as? String : nil
    }

    /// The owner of the frontmost normal window, asked from the window server each time.
    /// NSWorkspace's answer only changes while a run loop runs, and the helper doesn't run one.
    private static func frontWindowOwner() -> pid_t? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.first { ($0[kCGWindowLayer as String] as? Int) == 0 }?[kCGWindowOwnerPID as String] as? pid_t
    }
}

/// A key on the US layout: its virtual key code and whether it needs Shift.
struct USKey: Equatable {
    static let shiftCode: CGKeyCode = 56
    var code: CGKeyCode
    var shift: Bool
}

/// The checks behind iOS typing that need no simulator.
enum IOSFillChecks {
    static let legacyBundleID = "com.apple.iphonesimulator"
    static let bundleIDs = ["com.apple.dt.Devices", legacyBundleID]
    static let simulatorRequirement = "anchor apple and (identifier \"com.apple.dt.Devices\" or identifier \"com.apple.iphonesimulator\")"
    static let hardwareKeyboardHint = "The simulator passes the Mac keyboard to the device only with its hardware keyboard connected: "
        + "in Simulator, I/O > Keyboard > Connect Hardware Keyboard."

    /// An agent's fill is typed; a person at a terminal still gets the pasteboard, which they paste right away.
    static func typesFor(_ caller: CallerClass) -> Bool { caller != .human }

    struct BootedDevice: Equatable {
        var name: String
        var udid: String
    }

    /// `xcrun simctl list devices booted -j`.
    static func parseBooted(_ json: Data) throws -> [BootedDevice] {
        struct Listing: Decodable {
            struct Device: Decodable { var name: String; var udid: String; var state: String }
            var devices: [String: [Device]]
        }
        guard let listing = try? JSONDecoder().decode(Listing.self, from: json) else { throw CLIError("could not read the list of booted simulators") }
        return listing.devices.values.flatMap { $0 }.filter { $0.state == "Booted" }
            .map { BootedDevice(name: $0.name, udid: $0.udid) }.sorted { $0.udid < $1.udid }
    }

    /// The window title is the only link from a window to its device, so two booted devices with
    /// the same name can't be told apart: refuse rather than type into the wrong one.
    static func pickDevice(_ booted: [BootedDevice], requested: String) throws -> BootedDevice {
        let device: BootedDevice
        if requested == "booted" {
            guard let only = booted.first else { throw CLIError("no simulator is booted") }
            guard booted.count == 1 else {
                throw CLIError("several simulators are booted (\(booted.map { "\($0.name) \($0.udid)" }.joined(separator: ", "))); pass --device <udid>")
            }
            device = only
        } else {
            guard let match = booted.first(where: { $0.udid.caseInsensitiveCompare(requested) == .orderedSame }) else {
                throw CLIError("simulator \(requested) is not booted")
            }
            device = match
        }
        if booted.filter({ $0.name == device.name }).count > 1 {
            throw CLIError("several booted simulators are named \(device.name), and Keyling tells their windows apart only by name. Shut the others down, then fill again.")
        }
        return device
    }

    /// Simulator and DeviceHub title a device's window "iPhone 17 – iOS 26.3.1", or just the name.
    static func windowMatches(title: String, deviceName: String) -> Bool {
        title == deviceName || [" – ", " - "].contains { title.hasPrefix(deviceName + $0) }
    }

    /// Simulator's own setting, per device. Unset means connected.
    static func hardwareKeyboardOff(_ devicePreferences: [String: Any]?, udid: String) -> Bool {
        (devicePreferences?[udid] as? [String: Any])?["ConnectHardwareKeyboard"] as? Bool == false
    }

    static func firstUntypable(_ value: String) -> Character? {
        value.first { usKey($0) == nil }
    }

    // Each character sits at the index of its key code (10 is the ISO key, which a US keyboard lacks).
    private static let unshifted = Array("asdfhgzxcv§bqweryt123465=97-80]ou[ip\nlj'k;\\,/nm.\t `")
    private static let shifted = Array("ASDFHGZXCV±BQWERYT!@#$^%+(&_*)}OU{IP\nLJ\"K:|<?NM>\t ~")

    static func usKey(_ ch: Character) -> USKey? {
        guard ch != "\n", ch != "\t", ch != "§", ch != "±" else { return nil }
        if let i = unshifted.firstIndex(of: ch) { return USKey(code: CGKeyCode(i), shift: false) }
        if let i = shifted.firstIndex(of: ch) { return USKey(code: CGKeyCode(i), shift: true) }
        return nil
    }
}
