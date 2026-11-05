import AppKit
import ApplicationServices
import Foundation

/// Web logins: types an account's email or password into the Firefox that the Firefox MCP started.
///
/// The CLI never touches the secret here. It relaunches the app bundle through LaunchServices
/// (`open`), so macOS attributes the Accessibility permission to Dev Login itself rather than to
/// whatever terminal or agent ran the command. That helper process reads the keychain, checks
/// that the focused element really is the right kind of field, and types the value as keystrokes.
enum WebFill {
    static let helperCommand = "__web-type"

    // MARK: CLI side

    static func run(id: String, field: String, pid: String?) throws {
        if let pid, Int32(pid) == nil { throw CLIError("--device for web is the Firefox pid (a number)") }
        let status = try WebFillChecks.newStatusPath()
        defer { try? FileManager.default.removeItem(at: status) }
        let bundle = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
            .resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard bundle.pathExtension == "app" else { throw CLIError("web fill needs the installed DevLogin.app") }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", "-g", "-W", "-a", bundle.path, "--args", helperCommand, id, field, status.path] + (pid.map { [$0] } ?? [])
        p.standardError = FileHandle.nullDevice
        try p.run()
        // `open -W` sometimes returns before the helper is done, so wait for its answer file instead.
        let deadline = Date().addingTimeInterval(30)
        var result: String?
        while result == nil && Date() < deadline {
            result = try? String(contentsOf: status, encoding: .utf8)
            if result == nil { usleep(50_000) }
        }
        if p.isRunning { p.terminate() }
        let answer = result ?? "error: Dev Login helper did not answer"
        if answer.hasPrefix("ok") { print(answer) } else { throw CLIError(String(answer.dropFirst("error: ".count))) }
    }

    // MARK: Helper side (runs inside DevLogin.app)

    static func helperMain(_ args: [String]) -> Int32 {
        guard args.count >= 3 else { return 2 }
        let (id, field, statusPath) = (args[0], args[1], args[2])
        guard ["email", "password"].contains(field), WebFillChecks.isValidStatusPath(statusPath) else { return 2 }
        let result: String
        do {
            result = try type(id: id, field: field, pid: args.count > 3 ? Int32(args[3]) : nil)
        } catch {
            result = "error: \(error)"
        }
        try? result.write(toFile: statusPath, atomically: true, encoding: .utf8)
        return 0
    }

    private static func type(id: String, field: String, pid explicitPid: Int32?) throws -> String {
        let account = try Keychain.get(id)
        guard account.meta.agentAllowed else { throw CLIError("'\(id)' is not enabled for agents") }
        guard account.meta.platform.allows(target: "web") else { throw CLIError("'\(id)' is a mobile-only login") }

        let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        guard trusted else {
            throw CLIError("Dev Login needs the Accessibility permission to type into Firefox. Ask the user to allow "
                + "Dev Login in System Settings > Privacy & Security > Accessibility, then try again.")
        }

        guard let expected = expectedHost(account.meta.server) else {
            throw CLIError("'\(id)' has no server, so Dev Login can't tell which site it belongs to. "
                + "Ask the user to add the server to this login in the Dev Login app.")
        }
        let pid = try explicitPid ?? automatedFirefox()
        guard WebFillChecks.isFirefox(pid: pid), let app = NSRunningApplication(processIdentifier: pid) else {
            throw CLIError("process \(pid) is not Firefox signed by Mozilla")
        }

        let appElement = AXUIElementCreateApplication(pid)
        // Firefox only builds its accessibility tree for web content once a client asks for it.
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        // Focus changes from a click reach the accessibility tree a moment later, so give it time to settle.
        var focused: AXUIElement?
        var lastError: Error = CLIError("could not find the focused field in Firefox")
        for _ in 0..<15 {
            do {
                let candidate = try focusedElement(in: appElement)
                try check(candidate, field: field)
                focused = candidate
                break
            } catch {
                lastError = error
                usleep(100_000)
            }
        }
        guard let focused else { throw lastError }

        let host = try checkHost(of: focused, expected: expected)
        let value = field == "email" ? account.meta.email : try Keychain.password(id)
        app.activate()
        for _ in 0..<40 where !app.isActive { usleep(25_000) }
        // The page may have changed while Firefox came forward: check everything again.
        let now = try focusedElement(in: appElement)
        guard CFEqual(now, focused) else { throw CLIError("the focus moved before typing; click the field again") }
        try check(now, field: field)
        guard try checkHost(of: now, expected: expected) == host else { throw CLIError("the page changed before typing") }
        typeText(value, pid: pid)
        return "ok: typed \(field) of \(id) into Firefox (\(host))"
    }

    private static func check(_ element: AXUIElement, field: String) throws {
        let role = attribute(element, kAXRoleAttribute) as? String
        let subrole = attribute(element, kAXSubroleAttribute) as? String
        let isSecure = subrole == (kAXSecureTextFieldSubrole as String)
        if field == "password", !isSecure {
            throw CLIError("the focused element is not a password field (\(role ?? "?")). Click the password field first.")
        }
        if field == "email",
           ![kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String].contains(role ?? "") || isSecure {
            throw CLIError("the focused element is not a plain text field (\(isSecure ? "password field" : role ?? "?")). Click the email field first.")
        }
    }

    /// The Firefox started by WebDriver (the MCP) carries -marionette; the user's own Firefox doesn't.
    private static func automatedFirefox() throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,args="]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let pids = text.split(separator: "\n").compactMap { line -> Int32? in
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[1].contains(".app/Contents/MacOS/firefox"),
                  parts[1].contains("-marionette") || parts[1].contains("-remote-debugging-port")
            else { return nil }
            return Int32(parts[0])
        }
        switch pids.count {
        case 0: throw CLIError("no Firefox started by the Firefox MCP is running")
        case 1: return pids[0]
        default: throw CLIError("several automated Firefox windows are running; pass --device <pid> (one of \(pids.map(String.init).joined(separator: ", ")))")
        }
    }

    private static func focusedElement(in app: AXUIElement) throws -> AXUIElement {
        for _ in 0..<20 {
            if let value = attribute(app, kAXFocusedUIElementAttribute) {
                return value as! AXUIElement
            }
            usleep(100_000)
        }
        throw CLIError("could not find the focused field in Firefox")
    }

    private static func webAreaURL(from element: AXUIElement) -> URL? {
        var current: AXUIElement? = element
        for _ in 0..<60 {
            guard let el = current else { return nil }
            if attribute(el, kAXRoleAttribute) as? String == "AXWebArea" {
                if let url = attribute(el, "AXURL") as? URL { return url }
                if let s = attribute(el, "AXURL") as? String { return URL(string: s) }
            }
            current = attribute(el, kAXParentAttribute).map { $0 as! AXUIElement }
        }
        return nil
    }

    /// Only pages on the login's server (or its subdomains).
    private static func checkHost(of element: AXUIElement, expected: String) throws -> String {
        guard let host = webAreaURL(from: element)?.host?.lowercased() else {
            throw CLIError("could not read the page URL to check it against this login's server")
        }
        guard host == expected || host.hasSuffix("." + expected) else {
            throw CLIError("this login is for \(expected), but the page is on \(host)")
        }
        return host
    }

    private static func expectedHost(_ server: String) -> String? {
        let s = server.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return nil }
        return (URL(string: s.contains("://") ? s : "https://" + s)?.host).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// Types layout-independently: each character is sent as a Unicode key event to that process only.
    private static func typeText(_ text: String, pid: Int32) {
        let source = CGEventSource(stateID: .hidSystemState)
        for ch in text {
            let units = Array(String(ch).utf16)
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event.postToPid(pid)
            }
            usleep(6_000)
        }
    }
}
