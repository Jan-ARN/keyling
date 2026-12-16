import AppKit
import ApplicationServices
import Foundation

/// Web logins: types an account's email or password into the Firefox that the Firefox MCP started.
///
/// The CLI never touches the secret here. It relaunches the app bundle through LaunchServices
/// (`open`), so macOS attributes the Accessibility permission to Keyling itself rather than to
/// whatever terminal or agent ran the command. Inside an agent's sandbox the Keyling agent does
/// that relaunch (op `web-fill`). That helper process reads the keychain, checks
/// that the focused element really is the right kind of field, and types the value as keystrokes.
enum WebFill {
    static let helperCommand = "__web-type"
    static let waitingNote = "waiting: keychain"
    static let cancelNote = "cancelled"
    /// `keyling doctor --target web`: what the helper sees in Firefox. Reads no login and types nothing.
    static let probeField = "probe"

    static let fields = ["email", "password", probeField]
    static let helperWait: TimeInterval = 30
    static let keychainWait: TimeInterval = 120

    // MARK: CLI side

    /// Inside an agent's sandbox `open` is refused, so the Keyling agent starts the helper instead.
    static func run(id: String, field: String, pid: String?) throws {
        if let pid, Int32(pid) == nil { throw CLIError("--device for web is the Firefox pid (a number)") }
        let requested = pid.flatMap { Int32($0) }
        let sandboxed = ProcessInfo.processInfo.environment["KEYLING_SANDBOX"] == "1"
        print(sandboxed ? try Agent.webFill(id: id, field: field, pid: requested)
                        : try fill(id: id, field: field, requested: requested, caller: getpid()))
    }

    /// Picks the Firefox for `caller` and has the helper type. Runs in the CLI, or in the agent with
    /// the pid agent.sock's audit token gives for the CLI. Returns what the CLI prints.
    static func fill(id: String, field: String, requested: Int32?, caller: pid_t, inAgent: Bool = false) throws -> String {
        let pid = try chooseFirefox(requested, caller: caller)
        return try runHelper(helperCommand, arguments: [id, field], extra: pid.map { [String($0)] } ?? [],
                             sandboxed: inAgent ? sandboxedAgent(id: id, field: field, pid: pid) : nil,
                             noAnswer: "Run `keyling doctor --target web` once to see what it sees in Firefox, then fill again once. "
                                 + "If that fails too, show the user both outputs.")
    }

    /// Starts the app bundle as `command id field <status path> extra…` and waits for its answer.
    /// `sandboxed` is the message for when `open` is refused (an agent started inside the sandbox).
    static func runHelper(_ command: String, arguments: [String], extra: [String], sandboxed: String?, noAnswer: String) throws -> String {
        let status = try WebFillChecks.newStatusPath()
        let bundle = URL(fileURLWithPath: ChildProcess.ownExecutable)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard bundle.pathExtension == "app" else { throw CLIError("filling by keystrokes needs the installed Keyling.app", kind: .needsUser) }

        // Through LaunchServices, so macOS asks Accessibility about Keyling and not about the caller.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", "-g", "-W", "-a", bundle.path, "--args", command] + arguments + [status.path] + extra
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            throw CLIError(sandboxed ?? "could not start Keyling's helper: \(error.localizedDescription)")
        }
        // `open -W` sometimes returns before the helper is done, so wait for its answer file instead.
        var deadline = Date().addingTimeInterval(helperWait)
        var result: String?
        var waitingForUser = false
        while result == nil && Date() < deadline {
            result = try? String(contentsOf: status, encoding: .utf8)
            if result == waitingNote {
                // The helper is about to read the keychain. Normally that takes no time; when macOS
                // asks the user first, give them time instead of failing and inviting a retry.
                if !waitingForUser {
                    waitingForUser = true
                    deadline = Date().addingTimeInterval(keychainWait)
                }
                result = nil
            }
            if result == nil { usleep(50_000) }
        }
        if p.isRunning { p.terminate() }
        guard let answer = result else {
            // The helper is not our child and may still be waiting on a dialog: leave a note in
            // its answer file so it does not type after we have reported a failure.
            try? cancelNote.write(to: status, atomically: true, encoding: .utf8)
            if waitingForUser {
                throw CLIError("macOS is asking the user for the keychain password and got no answer. Ask the user to answer the dialog (it may be behind other windows), then run the fill again.",
                               kind: .needsUser)
            }
            throw CLIError("Keyling's helper did not answer in \(Int(helperWait)) s; nothing was typed. " + noAnswer)
        }
        try? FileManager.default.removeItem(at: status)
        if answer.hasPrefix("ok\n") { return String(answer.dropFirst(3)) }
        if answer.hasPrefix("ok") { return answer }
        throw failure(inAnswer: answer)
    }

    /// The helper's answer file holds "error <exit code>: <message>" on failure: the helper is
    /// another process, and the code keeps the kind from depending on the message's wording.
    static func failureAnswer(_ error: Error) -> String {
        "error \(ExitKind.of(error).code): \(error)"
    }

    static func failure(inAnswer answer: String) -> CLIError {
        let head = answer.prefix { $0 != ":" }
        guard head.hasPrefix("error "), let code = Int32(head.dropFirst("error ".count)) else { return CLIError(answer) }
        return CLIError(String(answer.dropFirst(head.count + 2)), kind: ExitKind(code: code))
    }

    /// The agent inherits the sandbox of the command that started it (an agent's gh call, say),
    /// and then `open` is refused to it too. The user's own terminal has no sandbox.
    static func sandboxedAgent(id: String, field: String, pid: Int32?) -> String {
        let device = pid.map { " --device \($0)" } ?? ""
        let command = field == probeField ? "keyling doctor --target web\(device)" : "keyling fill \(id) \(field) --target web\(device)"
        return "Keyling's background agent was started from inside the sandbox, so it can't start the typing helper; nothing was typed. "
            + "Do not retry. Ask the user to run `\(command)` in their own terminal, or to type the login into Firefox themselves."
    }

    /// The helper is started by launchd, so only here is the caller's process tree known. The
    /// helper checks whatever pid it gets again. Nil leaves it to the helper.
    private static func chooseFirefox(_ requested: Int32?, caller: pid_t) throws -> Int32? {
        guard let text = try? WebFillChecks.runningProcesses() else { return requested }
        let (parents, firefoxes) = WebFillChecks.parsePs(text)
        return try WebFillChecks.chooseFirefox(requested: requested, firefoxes: firefoxes, parents: parents, caller: caller)
    }

    // MARK: Helper side (runs inside Keyling.app)

    static func helperMain(_ args: [String]) -> Int32 {
        serveHelper(args, fields: fields) { id, field, statusPath, extra in
            let pid = extra.first.flatMap { Int32($0) }
            return field == probeField ? try probe(pid: pid, experiment: id == "experiment") : try type(id: id, field: field, pid: pid, statusPath: statusPath)
        }
    }

    /// The helper's frame: checks its arguments (`id field <status path> extra…`), runs one fill at a
    /// time, and writes `work`'s answer to the status file.
    static func serveHelper(_ args: [String], fields: [String],
                            work: (_ id: String, _ field: String, _ statusPath: String, _ extra: [String]) throws -> String) -> Int32 {
        guard args.count >= 3 else { return 2 }
        let (id, field, statusPath) = (args[0], args[1], args[2])
        guard fields.contains(field), WebFillChecks.isValidStatusPath(statusPath) else { return 2 }
        // One fill at a time: a second helper would ask and type on top of the first.
        let lock = open(WebFillChecks.statusFolder.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
        defer { if lock >= 0 { close(lock) } }
        let result: String
        if lock >= 0, flock(lock, LOCK_EX | LOCK_NB) != 0 {
            result = failureAnswer(CLIError("another fill is still running (it may be waiting for the user). Wait for it to finish; do not start a second one.",
                                            kind: .retryLater(seconds: nil)))
        } else {
            do {
                result = try work(id, field, statusPath, Array(args.dropFirst(3)))
            } catch {
                result = failureAnswer(error)
            }
        }
        // A caller that gave up left its note here; then there is nobody to answer.
        if (try? String(contentsOfFile: statusPath, encoding: .utf8)) == cancelNote {
            try? FileManager.default.removeItem(atPath: statusPath)
        } else {
            try? result.write(toFile: statusPath, atomically: true, encoding: .utf8)
        }
        return 0
    }

    /// macOS shows its Accessibility dialog on every call that asks for it, so ask at most once an hour.
    static func accessibilityAllowed() -> Bool {
        if AXIsProcessTrusted() { return true }
        let marker = WebFillChecks.statusFolder.appendingPathComponent("accessibility-asked").path
        let asked = (try? FileManager.default.attributesOfItem(atPath: marker)[.modificationDate]) as? Date
        if asked.map({ Date().timeIntervalSince($0) > 3600 }) ?? true {
            FileManager.default.createFile(atPath: marker, contents: nil)
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: marker)
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        return false
    }

    private static func type(id: String, field: String, pid explicitPid: Int32?, statusPath: String) throws -> String {
        let account = try Keychain.get(id)
        guard account.meta.agentAllowed else { throw CLIError("'\(id)' is not enabled for agents", kind: .needsUser) }
        guard account.meta.platform.allows(target: "web") else { throw CLIError("'\(id)' is a mobile-only login") }

        guard accessibilityAllowed() else {
            throw CLIError("Keyling needs the Accessibility permission to type into Firefox. Ask the user to allow "
                + "Keyling in System Settings > Privacy & Security > Accessibility, then try again.", kind: .needsUser)
        }

        let servers = account.meta.servers
        guard !servers.compactMap(WebFillChecks.serverRule).isEmpty else {
            throw CLIError("'\(id)' has no server, so Keyling can't tell which site it belongs to. "
                + "Ask the user to add the server to this login in the Keyling app.")
        }
        let pid = try automatedFirefox(explicitPid)
        guard WebFillChecks.isFirefox(pid: pid), let app = NSRunningApplication(processIdentifier: pid) else {
            throw CLIError("process \(pid) is not Firefox signed by Mozilla", kind: .refused)
        }

        let appElement = AXUIElementCreateApplication(pid)
        // A busy Firefox otherwise holds each question for 6 s.
        AXUIElementSetMessagingTimeout(appElement, 2)
        // Firefox only builds its accessibility tree for web content once a client asks for it.
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        // The MCP clicks through WebDriver: that focuses the field inside the page, but Firefox
        // often does not report it as the focused element. locateField then finds the field in
        // the page itself, and brings Firefox forward only when nothing else works: coming to
        // the front takes the keyboard away from whatever the user is doing.
        let target = try locateField(field, in: appElement, app: app, pid: pid)
        let host = try checkHost(of: target, servers: servers)
        let value = try fieldValue(account, id: id, field: field, statusPath: statusPath)
        // The page may have changed meanwhile: check everything once more before the first key.
        var now: AXUIElement?
        var moved: Error = CLIError("the focus moved before typing; click the \(field) field again, then fill again")
        for _ in 0..<3 {
            do {
                let candidate = holdsFocus(target, in: appElement) ? target : try locateField(field, in: appElement, app: app, pid: pid, wait: 0.3)
                try check(candidate, field: field)
                guard try checkHost(of: candidate, servers: servers) == host else { throw CLIError("the page changed before typing; nothing was typed") }
                now = candidate
                break
            } catch {
                moved = error
                usleep(100_000)
            }
        }
        guard let now else { throw moved }
        let before = characterCount(of: now)
        // Between chunks: is the text still arriving in this field? Where Firefox reports the
        // focus, ask it; where it doesn't (WebDriver), the field must keep growing.
        let reportsFocus = holdsFocus(now, in: appElement)
        var lastCount = before
        let sent = typeText(value, pid: pid) {
            if reportsFocus {
                for attempt in 0..<2 {
                    guard let el = try? focusedElement(in: appElement, tries: 1) else { return true }
                    if CFEqual(el, now) || focusFlag(now) == true { return true }
                    guard attribute(el, kAXRoleAttribute) != nil else { return true }
                    if (try? check(el, field: field)) != nil, let url = webAreaURL(from: el), WebFillChecks.origin(of: url) == host { return true }
                    if attempt == 0 { usleep(50_000) }
                }
                return false
            }
            guard let last = lastCount else { return true }
            for _ in 0..<6 {
                if let count = characterCount(of: now), count > last { lastCount = count; return true }
                usleep(50_000)
            }
            return false
        }
        if sent < value.count {
            throw CLIError("the focus left the \(field) field while typing: \(sent) of \(value.count) characters were sent, "
                + "and the rest was not. The field (or wherever the focus went) may hold part of the \(field): clear it, "
                + "click the \(field) field, then fill again once.")
        }
        // Key events to an app that is not in front can be dropped; say so instead of "ok".
        if let before {
            var after = before
            for _ in 0..<10 {
                usleep(100_000)
                after = characterCount(of: now) ?? after
                if after - before == value.count { break }
            }
            // Not an error: some pages report their fields oddly. The caller should look before going on.
            if before > 0, after - before == value.count {
                return "ok: typed \(field) of \(id) into Firefox (\(host)), but the field already held \(before) characters and now holds both. Clear it and fill again."
            }
            if after - before != value.count {
                return "ok: sent \(field) of \(id) to Firefox (\(host)), but the field reports \(max(0, after - before)) of \(value.count) characters. Check with a screenshot before submitting."
            }
        }
        return "ok: typed \(field) of \(id) into Firefox (\(host))"
    }

    /// The email, or the password from the keychain. The note tells the waiting caller that macOS
    /// may be asking the user first; a caller that gave up meanwhile gets nothing typed.
    static func fieldValue(_ account: Account, id: String, field: String, statusPath: String) throws -> String {
        guard field == "password" else { return account.meta.email }
        try? waitingNote.write(toFile: statusPath, atomically: true, encoding: .utf8)
        let value = try Keychain.password(id)
        if (try? String(contentsOfFile: statusPath, encoding: .utf8)) == cancelNote {
            throw CLIError("the caller stopped waiting; nothing was typed")
        }
        return value
    }

    // MARK: Probe

    /// What Keyling sees right now, for `keyling doctor --target web`. Roles, counts and the page
    /// address without its query: never a field's value.
    /// Development aid behind `keyling doctor --target web --experiment`: tries the ways of giving
    /// the page's text field the focus and reports what Firefox answers. Types one "x" into that
    /// text field and removes it again; touches no password field and reads no value.
    private static func experiments(on field: AXUIElement, app: NSRunningApplication?, appElement: AXUIElement, pid: Int32) -> [String] {
        var out = ["-- experiments on the text field --"]
        func names(_ copy: (AXUIElement, UnsafeMutablePointer<CFArray?>) -> AXError) -> String {
            var array: CFArray?
            return copy(field, &array) == .success ? ((array as? [String]) ?? []).joined(separator: " ") : "?"
        }
        out.append("attributes: " + names(AXUIElementCopyAttributeNames))
        out.append("actions: " + names(AXUIElementCopyActionNames))
        func settable(_ name: String) -> String {
            var yes: DarwinBoolean = false
            return AXUIElementIsAttributeSettable(field, name as CFString, &yes) == .success ? (yes.boolValue ? "yes" : "no") : "?"
        }
        out.append("settable: AXFocused \(settable(kAXFocusedAttribute)), AXValue \(settable(kAXValueAttribute)), AXSelectedTextRange \(settable(kAXSelectedTextRangeAttribute))")
        func state() -> String {
            let focused = (attribute(appElement, kAXFocusedUIElementAttribute)).map { attribute($0 as! AXUIElement, kAXRoleAttribute) as? String ?? "?" } ?? "none"
            let flag = attribute(field, kAXFocusedAttribute).map { "\($0)" } ?? "unreadable"
            return "app focus \(focused), field flag \(flag), chars \(characterCount(of: field).map(String.init) ?? "?"), firefox \(app?.isActive == true ? "front" : "back")"
        }
        out.append("start: " + state())
        if let app { bringForward(app, appElement) }
        usleep(300_000)
        out.append("after bringing forward: " + state())
        let e1 = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        usleep(400_000)
        out.append("set AXFocused -> error \(e1.rawValue): " + state())
        var range = CFRange(location: 0, length: 0)
        if let value = AXValueCreate(.cfRange, &range) {
            let e2 = AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value)
            usleep(400_000)
            out.append("set AXSelectedTextRange -> error \(e2.rawValue): " + state())
        }
        let e3 = AXUIElementPerformAction(field, kAXPressAction as CFString)
        usleep(400_000)
        out.append("AXPress -> error \(e3.rawValue): " + state())
        _ = typeText("x", pid: pid) { true }
        usleep(400_000)
        out.append("typed one x: " + state())
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            if let event = CGEvent(keyboardEventSource: source, virtualKey: 51, keyDown: down) { event.flags = []; event.postToPid(pid) }
        }
        usleep(400_000)
        out.append("after backspace: " + state())
        // A real click in the middle of the field, sent to Firefox only.
        var point = CGPoint.zero, size = CGSize.zero
        if let p = attribute(field, kAXPositionAttribute), let z = attribute(field, kAXSizeAttribute),
           AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(z as! AXValue, .cgSize, &size) {
            let middle = CGPoint(x: point.x + size.width / 2, y: point.y + size.height / 2)
            out.append("field frame: \(Int(point.x)),\(Int(point.y)) \(Int(size.width))x\(Int(size.height))")
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                if let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: middle, mouseButton: .left) {
                    event.postToPid(pid)
                }
            }
            usleep(500_000)
            out.append("mouse click sent to Firefox only: " + state())
        }
        return out
    }

    private static func probe(pid explicitPid: Int32?, experiment: Bool = false) throws -> String {
        var lines = ["ok"]
        let trusted = AXIsProcessTrusted()
        lines.append("Accessibility for Keyling.app: \(trusted ? "granted" : "NOT granted (System Settings › Privacy & Security › Accessibility)")")
        let front = NSWorkspace.shared.frontmostApplication
        lines.append("Front app: \(front?.localizedName ?? "?") (pid \(front?.processIdentifier ?? 0))")
        let pid = try automatedFirefox(explicitPid)
        let app = NSRunningApplication(processIdentifier: pid)
        lines.append("Firefox from the MCP: pid \(pid), \(app?.isActive == true ? "in front" : "in the background")")
        guard trusted else { return lines.joined(separator: "\n") }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 2)
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        func describe(_ el: AXUIElement) -> String {
            let role = attribute(el, kAXRoleAttribute) as? String ?? "?"
            let subrole = attribute(el, kAXSubroleAttribute) as? String
            return subrole.map { "\(role) / \($0)" } ?? role
        }
        if let focused = attribute(appElement, kAXFocusedUIElementAttribute) {
            lines.append("Focused element Firefox reports: \(describe(focused as! AXUIElement))")
        } else {
            lines.append("Focused element Firefox reports: none")
        }
        guard let area = pageArea(in: appElement) else {
            lines.append("Page: none found in the front window")
            return lines.joined(separator: "\n")
        }
        if let url = (attribute(area, "AXURL") as? URL) ?? (attribute(area, "AXURL") as? String).flatMap(URL.init(string:)) {
            lines.append("Page: \(WebFillChecks.origin(of: url))\(url.path)")
        }
        let all = descendants(of: area)
        lines.append("Page tree: \(all.count) elements\(all.isEmpty ? " (Firefox shows only the whole page; reload it once)" : "")")
        for (field, name) in [("email", "Text fields"), ("password", "Password fields")] {
            let fields = all.filter { isField($0, field) }
            let flagged = fields.filter { focusFlag($0) == true }.count
            lines.append("\(name): \(fields.count), with the focus flag: \(flagged)")
        }
        if experiment, let text = all.first(where: { isField($0, "email") }) {
            lines.append(contentsOf: experiments(on: text, app: app, appElement: appElement, pid: pid))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Finding the field

    /// Makes Firefox the front app. `activate()` alone is often refused for a helper started in the
    /// background, so the request also goes through Accessibility, which is not.
    private static func bringForward(_ app: NSRunningApplication, _ appElement: AXUIElement) {
        guard !app.isActive else { return }
        app.activate(options: [.activateAllWindows])
        AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if let window = contentWindow(of: appElement) {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        for _ in 0..<40 where !app.isActive { usleep(25_000) }
    }

    private static func contentWindow(of appElement: AXUIElement) -> AXUIElement? {
        if let w = attribute(appElement, kAXFocusedWindowAttribute) ?? attribute(appElement, kAXMainWindowAttribute) {
            return (w as! AXUIElement)
        }
        return (attribute(appElement, kAXWindowsAttribute) as? [AXUIElement])?.first
    }

    /// The element's own "I have the focus" flag; nil when Firefox doesn't say.
    private static func focusFlag(_ element: AXUIElement) -> Bool? {
        attribute(element, kAXFocusedAttribute) as? Bool
    }

    private static func holdsFocus(_ element: AXUIElement, in appElement: AXUIElement) -> Bool {
        if let focused = attribute(appElement, kAXFocusedUIElementAttribute), CFEqual(focused, element) { return true }
        return focusFlag(element) == true
    }

    private static func isField(_ element: AXUIElement, _ field: String) -> Bool {
        (try? check(element, field: field)) != nil
    }

    /// Up to `limit` elements under `root`, nearest first, for at most a second.
    private static func descendants(of root: AXUIElement, limit: Int = 4000) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var queue = [root]
        var index = 0
        let deadline = Date().addingTimeInterval(1)
        while index < queue.count, out.count < limit, Date() < deadline {
            let element = queue[index]
            index += 1
            guard let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            out.append(contentsOf: children)
            queue.append(contentsOf: children)
        }
        return out
    }

    /// The page shown in Firefox's front window: the nearest web area with an http(s) address.
    private static func pageArea(in appElement: AXUIElement) -> AXUIElement? {
        if let focused = attribute(appElement, kAXFocusedUIElementAttribute) {
            var current: AXUIElement? = (focused as! AXUIElement)
            for _ in 0..<60 {
                guard let el = current else { break }
                if isPage(el) { return el }
                current = attribute(el, kAXParentAttribute).map { $0 as! AXUIElement }
            }
        }
        guard let window = contentWindow(of: appElement) else { return nil }
        return descendants(of: window, limit: 1500).first(where: isPage)
    }

    private static func isPage(_ element: AXUIElement) -> Bool {
        guard attribute(element, kAXRoleAttribute) as? String == "AXWebArea" else { return false }
        let url = (attribute(element, "AXURL") as? URL) ?? (attribute(element, "AXURL") as? String).flatMap(URL.init(string:))
        return ["http", "https"].contains(url?.scheme?.lowercased() ?? "")
    }

    /// The field to type into. First what Firefox reports as focused. When it only reports the page
    /// (a WebDriver click in a background window), the field in the page that carries the focus
    /// flag; and when none does, the page's only field of that kind, which is then given the focus.
    /// Never a guess between several fields.
    private static func locateField(_ field: String, in appElement: AXUIElement, app: NSRunningApplication, pid: Int32, wait: TimeInterval = 1.0) throws -> AXUIElement {
        let start = Date()
        var lastError: Error = CLIError("could not find the focused field in Firefox")
        repeat {
            if let value = attribute(appElement, kAXFocusedUIElementAttribute) {
                let candidate = value as! AXUIElement
                do {
                    try check(candidate, field: field)
                    return candidate
                } catch {
                    lastError = error
                    // Something other than the page has the focus (another field, the address bar): say so.
                    if attribute(candidate, kAXRoleAttribute) as? String != "AXWebArea", Date().timeIntervalSince(start) >= wait { throw error }
                }
            }
            usleep(100_000)
        } while Date().timeIntervalSince(start) < wait

        // The tree may still be building right after it was first asked for.
        var area = pageArea(in: appElement)
        var fields: [AXUIElement] = []
        for _ in 0..<20 {
            if let area {
                fields = descendants(of: area).filter { isField($0, field) }
                if !fields.isEmpty { break }
            }
            usleep(100_000)
            if area == nil || childCount(area!) == 0 { area = pageArea(in: appElement) }
        }
        guard let area else { throw lastError }
        if let flagged = fields.first(where: { focusFlag($0) == true }) { return flagged }
        if fields.isEmpty {
            if childCount(area) == 0 {
                throw CLIError("Firefox shows this tab to Keyling only as a whole page. Reload the page once, click the \(field) field, then fill again.")
            }
            throw CLIError("this page has no \(field == "email" ? "text" : "password") field that Keyling can see. Take a snapshot and check that the login form is showing.")
        }
        // A Firefox driven by WebDriver keeps the focus inside the page and tells Accessibility
        // nothing about it. A key still lands in the field the page has focused, so ask the page
        // that way: one neutral key, see which field grew, take the key back.
        do {
            return try fieldTakingKeys(field, in: area, pid: pid)
        } catch is NoFieldTookKey {}
        // Nothing took the key. A Firefox in the background may not be passing keys on: bring it
        // forward and ask once more.
        bringForward(app, appElement)
        do {
            return try fieldTakingKeys(field, in: area, pid: pid)
        } catch is NoFieldTookKey {}
        // The page has no focused field at all. With exactly one field of this kind there is
        // nothing to choose: give it the focus, and believe it only when a key then lands in it.
        if fields.count == 1 {
            AXUIElementSetAttributeValue(fields[0], kAXFocusedAttribute as CFString, kCFBooleanTrue)
            usleep(150_000)
            if let hit = try? fieldTakingKeys(field, in: area, pid: pid), CFEqual(hit, fields[0]) { return hit }
        }
        throw CLIError("no field on the page took a key, so the focus is not in a text field. Click the \(field) field, then fill again once; "
            + "if it repeats, run `keyling doctor --target web` and show the user the output.")
    }

    private struct NoFieldTookKey: Error {}

    /// Sends one "x" and a backspace to Firefox and returns the field whose length changed. No part
    /// of a login is typed to find out. Throws when the key landed in the wrong kind of field or
    /// in none.
    private static func fieldTakingKeys(_ field: String, in area: AXUIElement, pid: Int32) throws -> AXUIElement {
        let all = descendants(of: area).filter { isField($0, "email") || isField($0, "password") }
        let before = all.map { characterCount(of: $0) }
        _ = typeText("x", pid: pid) { true }
        var hit: Int?
        for _ in 0..<12 where hit == nil {
            usleep(50_000)
            hit = all.indices.first { i in before[i].map { characterCount(of: all[i]) == $0 + 1 } ?? false }
        }
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            if let event = CGEvent(keyboardEventSource: source, virtualKey: 51, keyDown: down) { event.flags = []; event.postToPid(pid) }
        }
        guard let hit else { throw NoFieldTookKey() }
        for _ in 0..<12 where characterCount(of: all[hit]) != before[hit] { usleep(50_000) }
        guard isField(all[hit], field) else {
            throw CLIError("the focus is in a \(field == "email" ? "password" : "text") field, not the \(field) field. Click the \(field) field, then fill again once.")
        }
        return all[hit]
    }

    /// How many characters a field holds, when Firefox says; nil when it doesn't.
    private static func characterCount(of element: AXUIElement) -> Int? {
        if let n = attribute(element, kAXNumberOfCharactersAttribute) as? Int { return n }
        return (attribute(element, kAXValueAttribute) as? String)?.count
    }

    private static func check(_ element: AXUIElement, field: String) throws {
        let role = attribute(element, kAXRoleAttribute) as? String
        let subrole = attribute(element, kAXSubroleAttribute) as? String
        let isSecure = subrole == (kAXSecureTextFieldSubrole as String)
        if field == "password", !isSecure {
            throw CLIError(role == "AXWebArea"
                ? "Firefox shows this tab to Keyling only as a whole page. Reload the page, click the password field, then try again."
                : "the focused element is not a password field (\(role ?? "?")). Click the password field first.")
        }
        if field == "email",
           ![kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String].contains(role ?? "") || isSecure {
            // A tab loaded before anything asked Firefox for accessibility has no tree: only the page shows.
            if role == "AXWebArea" {
                throw CLIError("Firefox shows this tab to Keyling only as a whole page. Reload the page, click the email field, then try again.")
            }
            throw CLIError("the focused element is not a plain text field (\(isSecure ? "password field" : role ?? "?")). Click the email field first.")
        }
    }

    /// The Firefox started by WebDriver (the MCP) carries -marionette; the user's own Firefox doesn't.
    /// A pid passed in must be one of those too, not just any Mozilla-signed Firefox.
    private static func automatedFirefox(_ requested: Int32?) throws -> Int32 {
        let firefoxes = WebFillChecks.parsePs(try WebFillChecks.runningProcesses()).firefoxes
        if let requested {
            guard firefoxes.contains(where: { $0.pid == requested }) else { throw CLIError(WebFillChecks.notAutomated(requested, firefoxes)) }
            return requested
        }
        switch firefoxes.count {
        case 0: throw CLIError(WebFillChecks.noAutomatedFirefox)
        case 1: return firefoxes[0].pid
        default: throw CLIError(WebFillChecks.severalFirefoxes(firefoxes))
        }
    }

    private static func childCount(_ element: AXUIElement) -> Int {
        var count: CFIndex = 0
        return AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success ? count : 0
    }

    private static func focusedElement(in app: AXUIElement, tries: Int = 5) throws -> AXUIElement {
        for _ in 0..<tries {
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

    /// Only pages on one of the login's servers (see WebFillChecks.pageProblem). Returns the page's
    /// origin, so later checks can tell that the page is still the same.
    private static func checkHost(of element: AXUIElement, servers: [String]) throws -> String {
        guard let url = webAreaURL(from: element), url.host != nil else {
            throw CLIError("could not read the page URL to check it against this login's server")
        }
        if let problem = WebFillChecks.pageProblem(url, servers: servers) { throw CLIError(problem) }
        return WebFillChecks.origin(of: url)
    }

    static func expectedHost(_ server: String) -> String? {
        WebFillChecks.serverRule(server)?.host
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// Sends each character as a key event to that process only. Without `usKey` the event carries
    /// just the character (layout-independent); with it, also the US-layout key and Shift, for apps
    /// that read keys rather than characters. Asks `stillThere` before every further `checkEvery`
    /// characters and stops when it says no. Returns how many characters were sent.
    static func typeText(_ text: String, pid: Int32, usKey: ((Character) -> USKey?)? = nil, checkEvery: Int = 8,
                         stillThere: () -> Bool) -> Int {
        // Its own key state and explicit modifiers: a Command key the user happens to hold must not
        // turn a character into a shortcut.
        let source = CGEventSource(stateID: .privateState)
        func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags, type: CGEventType? = nil, units: [UniChar] = []) {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
            if let type { event.type = type }
            event.flags = flags
            if !units.isEmpty { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
            event.postToPid(pid)
        }
        var sent = 0
        for ch in text {
            if sent > 0, sent % checkEvery == 0, !stillThere() { return sent }
            sent += 1
            let units = Array(String(ch).utf16)
            let key = usKey?(ch)
            let flags: CGEventFlags = key?.shift == true ? .maskShift : []
            if key?.shift == true { post(USKey.shiftCode, down: true, flags: .maskShift, type: .flagsChanged) }
            for down in [true, false] { post(key?.code ?? 0, down: down, flags: flags, units: units) }
            if key?.shift == true { post(USKey.shiftCode, down: false, flags: [], type: .flagsChanged) }
            usleep(6_000)
        }
        return sent
    }
}
