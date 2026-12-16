import XCTest
@testable import Keyling

/// The pure parts of fill: which page a login may be typed into, which Firefox, how adb gets the text,
/// and the login commands' options.
final class WebFillOriginTests: XCTestCase {
    private func allowed(_ servers: [String], _ page: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let url = URL(string: page) else { XCTFail("bad URL \(page)", file: file, line: line); return false }
        return WebFillChecks.pageProblem(url, servers: servers) == nil
    }

    func testOriginTable() {
        let rows: [([String], String, Bool)] = [
            // localhost: http is fine, a named port must match, no port means any port, never subdomains.
            (["localhost:3000"], "http://localhost:3000/login", true),
            (["localhost:3000"], "https://localhost:3000/login", true),
            (["localhost:3000"], "http://localhost:4000/login", false),
            (["localhost"], "http://localhost:4000/", true),
            (["localhost"], "http://app.localhost:3000/", false),
            (["app.localhost"], "http://app.localhost:3000/", true),
            (["https://localhost:3000"], "http://localhost:3000/", false),
            (["127.0.0.1:8080"], "http://127.0.0.1:8080/", true),
            (["127.0.0.1:8080"], "http://127.0.0.1:8081/", false),
            (["[::1]:3000"], "http://[::1]:3000/", true),
            (["[::1]:3000"], "http://[::1]:3001/", false),
            // Real domains: https only unless the server says http, subdomains allowed.
            (["team.example.com"], "https://team.example.com/login", true),
            (["TEAM.example.com"], "https://team.example.com/login", true),
            (["team.example.com"], "http://team.example.com/login", false),
            (["team.example.com"], "https://eu.team.example.com/", true),
            (["team.example.com"], "https://evil-team.example.com/", false),
            (["team.example.com"], "https://example.com/", false),
            (["team.example.com"], "https://team.example.com:8443/", true),
            (["team.example.com:443"], "https://team.example.com/", true),
            (["team.example.com:443"], "https://team.example.com:8443/", false),
            (["http://team.example.com"], "http://team.example.com/", true),
            (["http://team.example.com"], "https://team.example.com/", false),
            (["https://team.example.com/login"], "https://team.example.com/other", true),
            // LAN addresses are not this Mac: https unless the server says http, never subdomains.
            (["192.168.1.5"], "http://192.168.1.5/", false),
            (["192.168.1.5"], "https://192.168.1.5/", true),
            (["http://192.168.1.5:8080"], "http://192.168.1.5:8080/", true),
            (["192.168.1.5"], "https://1.192.168.1.5/", false),
            // Any one server is enough; non-web pages never.
            (["https://team.example.com", "localhost:3000"], "http://localhost:3000/", true),
            (["team.example.com"], "file:///etc/passwd", false),
            (["team.example.com"], "about:blank", false),
            (["ws://team.example.com"], "https://team.example.com/", false),
        ]
        for (servers, page, expected) in rows {
            XCTAssertEqual(allowed(servers, page), expected, "\(servers) on \(page)")
        }
    }

    func testMessagesSayWhatToChange() throws {
        let http = try XCTUnwrap(WebFillChecks.pageProblem(URL(string: "http://team.example.com/")!, servers: ["team.example.com"]))
        XCTAssertTrue(http.contains("http://team.example.com in Keyling"), http)
        let port = try XCTUnwrap(WebFillChecks.pageProblem(URL(string: "http://localhost:4000/")!, servers: ["localhost:3000"]))
        XCTAssertTrue(port.contains("port 3000") && port.contains("http://localhost:4000"), port)
        let other = try XCTUnwrap(WebFillChecks.pageProblem(URL(string: "https://evil.com/")!, servers: ["team.example.com"]))
        XCTAssertTrue(other.contains("page is on https://evil.com"), other)
    }

    func testServerRules() {
        XCTAssertEqual(WebFillChecks.serverRule(" localhost:3000 "), .init(scheme: nil, host: "localhost", port: 3000, text: "localhost:3000"))
        XCTAssertEqual(WebFillChecks.serverRule("HTTP://Team.example.com/x")?.scheme, "http")
        XCTAssertEqual(WebFillChecks.serverRule("[::1]:3000")?.host, "::1")
        XCTAssertNil(WebFillChecks.serverRule(""))
        XCTAssertNil(WebFillChecks.serverRule("ftp://team.example.com"))
        XCTAssertEqual(WebFill.expectedHost("https://Team.example.com/login"), "team.example.com")
    }
}

final class FirefoxPickTests: XCTestCase {
    func testPsParsing() {
        let ps = """
            1     0 10-02:03:04 /sbin/launchd
          500     1       01:00 /Applications/Firefox.app/Contents/MacOS/firefox -marionette -foreground -no-remote -profile /var/folders/x/T/rust_mozprofileAbC
          600     1       05:00 /Applications/Firefox.app/Contents/MacOS/firefox
          700     1       02:00 /Applications/Firefox.app/Contents/MacOS/firefox --remote-debugging-port=0 --profile /tmp/my profile
          800   500       00:05 /Applications/Firefox.app/Contents/MacOS/plugin-container.app/Contents/MacOS/plugin-container -marionette
          900     1       00:05 /usr/bin/vim notes-about-firefox -marionette.txt
        """
        let (parents, firefoxes) = WebFillChecks.parsePs(ps)
        XCTAssertEqual(firefoxes, [
            .init(pid: 500, parent: 1, age: 60, profile: "rust_mozprofileAbC"),
            .init(pid: 700, parent: 1, age: 120, profile: "my profile"),
        ])
        XCTAssertEqual(parents[800], 500)
        XCTAssertEqual(firefoxes[0].label, "500  started 60 s ago  profile rust_mozprofileAbC")
        XCTAssertTrue(WebFillChecks.severalFirefoxes(firefoxes).contains("\n  700  started 2 min ago  profile my profile"))
    }

    func testElapsed() {
        XCTAssertEqual(WebFillChecks.elapsedSeconds("01:00"), 60)
        XCTAssertEqual(WebFillChecks.elapsedSeconds("02:03:04"), 7384)
        XCTAssertEqual(WebFillChecks.elapsedSeconds("1-00:00:01"), 86401)
        XCTAssertNil(WebFillChecks.elapsedSeconds("abc"))
        XCTAssertNil(WebFillChecks.elapsedSeconds("1:2:3:4"))
    }

    func testOwnFirefoxIsTheOneUnderTheSameAgent() {
        // Terminal 100 → zsh 200 → claude 300 → MCP 310 → geckodriver 320 → Firefox 330;
        // Terminal 100 → zsh 250 → claude 400 → MCP 410 → geckodriver 420 → Firefox 430;
        // the CLI: claude 300 → shell 350 → keyling 360.
        let parents: [Int32: Int32] = [100: 1, 200: 100, 300: 200, 310: 300, 320: 310, 330: 320,
                                       250: 100, 400: 250, 410: 400, 420: 410, 430: 420, 350: 300, 360: 350, 210: 100, 370: 210]
        let a = WebFillChecks.FirefoxProcess(pid: 330, parent: 320, age: 10, profile: nil)
        let b = WebFillChecks.FirefoxProcess(pid: 430, parent: 420, age: 10, profile: nil)
        let orphan = WebFillChecks.FirefoxProcess(pid: 530, parent: 1, age: 10, profile: nil)
        XCTAssertEqual(WebFillChecks.ownFirefox([a, b, orphan], parents: parents, caller: 360), a)
        // Run from a plain Terminal tab (370), only Terminal is shared: no guess.
        XCTAssertNil(WebFillChecks.ownFirefox([a, b], parents: parents, caller: 370))
        // Two under the same agent: no guess either.
        let a2 = WebFillChecks.FirefoxProcess(pid: 331, parent: 320, age: 10, profile: nil)
        XCTAssertNil(WebFillChecks.ownFirefox([a, a2], parents: parents, caller: 360))
    }
}

final class WebFillAgentTests: XCTestCase {
    private let parents: [Int32: Int32] = [100: 1, 200: 100, 300: 200, 310: 300, 330: 310, 410: 200, 430: 410, 350: 300, 360: 350]
    private let a = WebFillChecks.FirefoxProcess(pid: 330, parent: 310, age: 10, profile: nil)
    private let b = WebFillChecks.FirefoxProcess(pid: 430, parent: 410, age: 10, profile: nil)

    func testChoosesFromTheCallersTree() throws {
        XCTAssertEqual(try WebFillChecks.chooseFirefox(requested: nil, firefoxes: [a], parents: parents, caller: 360), 330)
        XCTAssertEqual(try WebFillChecks.chooseFirefox(requested: nil, firefoxes: [a, b], parents: parents, caller: 360), 330)
        XCTAssertEqual(try WebFillChecks.chooseFirefox(requested: 430, firefoxes: [a, b], parents: parents, caller: 360), 430)
    }

    func testRefusesWhatItCannotTell() {
        XCTAssertThrowsError(try WebFillChecks.chooseFirefox(requested: nil, firefoxes: [], parents: parents, caller: 360)) {
            XCTAssertEqual("\($0)", WebFillChecks.noAutomatedFirefox)
        }
        XCTAssertThrowsError(try WebFillChecks.chooseFirefox(requested: 999, firefoxes: [a], parents: parents, caller: 360)) {
            XCTAssertTrue("\($0)".hasPrefix("process 999 is not a Firefox started by the Firefox MCP"))
        }
        // A caller outside both trees (a launchd child) gets no guess.
        XCTAssertThrowsError(try WebFillChecks.chooseFirefox(requested: nil, firefoxes: [a, b], parents: [500: 1], caller: 500)) {
            XCTAssertTrue("\($0)".hasPrefix("several Firefox windows"))
        }
    }

    func testListsProcessesWithoutPs() throws {
        let (parents, _) = WebFillChecks.parsePs(try WebFillChecks.runningProcesses())
        XCTAssertEqual(parents[getpid()], getppid())
        XCTAssertNotNil(WebFillChecks.arguments(of: getpid()))
    }

    func testRequestRoundTrip() throws {
        let request = Agent.Request(op: "web-fill", id: "team-admin", field: "password", pid: 4242)
        let decoded = try JSONDecoder().decode(Agent.Request.self, from: JSONEncoder().encode(request))
        XCTAssertEqual(decoded.op, "web-fill")
        XCTAssertEqual(decoded.field, "password")
        XCTAssertEqual(decoded.pid, 4242)
        let old = try JSONDecoder().decode(Agent.Request.self, from: Data(#"{"op":"list"}"#.utf8))
        XCTAssertNil(old.field)
        XCTAssertNil(old.pid)
    }

    func testRequestValidation() throws {
        XCTAssertEqual(try AgentServer.fillRequest(.init(op: "web-fill", id: "a", field: "email"), fields: WebFill.fields).field, "email")
        XCTAssertEqual(try AgentServer.fillRequest(.init(op: "web-fill", id: "-", field: "probe"), fields: WebFill.fields).field, "probe")
        for bad in [Agent.Request(op: "web-fill", id: "a", field: "token"), .init(op: "web-fill", field: "email"),
                    .init(op: "web-fill", id: "", field: "email"), .init(op: "web-fill", id: "--x", field: "email"),
                    .init(op: "web-fill", id: "a\nb", field: "email"), .init(op: "web-fill", id: "a")] {
            XCTAssertThrowsError(try AgentServer.fillRequest(bad, fields: WebFill.fields))
        }
    }

    func testSandboxedAgentSaysWhatToDo() {
        XCTAssertEqual(WebFill.sandboxedAgent(id: "team-admin", field: "password", pid: 4242),
                       "Keyling's background agent was started from inside the sandbox, so it can't start the typing helper; nothing was typed. "
                           + "Do not retry. Ask the user to run `keyling fill team-admin password --target web --device 4242` in their own terminal, "
                           + "or to type the login into Firefox themselves.")
        XCTAssertTrue(WebFill.sandboxedAgent(id: "-", field: WebFill.probeField, pid: nil).contains("`keyling doctor --target web`"))
    }

    func testInFlightKeepsTheAgentUp() {
        let inFlight = InFlight()
        XCTAssertTrue(inFlight.isEmpty)
        inFlight.enter()
        XCTAssertFalse(inFlight.isEmpty)
        inFlight.leave()
        XCTAssertTrue(inFlight.isEmpty)
    }
}

final class AndroidFillTests: XCTestCase {
    func testInputScript() {
        let rows: [(String, String)] = [
            ("abc", "input text 'abc'"),
            ("pa%ss", "input text 'pa%' && input text 'ss'"),
            ("%s%s", "input text '%' && input text 's%' && input text 's'"),
            ("%%s", "input text '%%' && input text 's'"),
            ("100%", "input text '100%'"),
            ("a  b", "input text 'a' && input keyevent 62 && input keyevent 62 && input text 'b'"),
            (" a", "input keyevent 62 && input text 'a'"),
            ("a ", "input text 'a' && input keyevent 62"),
            ("it's", "input text 'it'\\''s'"),
            ("$(id);`x`\"\\", "input text '$(id);`x`\"\\'"),
            ("", "true"),
        ]
        for (value, script) in rows {
            XCTAssertEqual(FillTools.androidInputScript(value), script + "\nexit\n", value)
        }
    }

    func testDevicesAndPick() throws {
        let out = "* daemon not running; starting now at tcp:5037\n* daemon started successfully\nList of devices attached\n"
            + "emulator-5554\tdevice\nR58M123\tunauthorized\n\n"
        let devices = FillTools.parseAdbDevices(out)
        XCTAssertEqual(devices, [.init(serial: "emulator-5554", state: "device"), .init(serial: "R58M123", state: "unauthorized")])

        XCTAssertEqual(try FillTools.pickAndroidDevice(devices, requested: nil), "emulator-5554")
        XCTAssertEqual(try FillTools.pickAndroidDevice(devices, requested: "emulator-5554"), "emulator-5554")
        func fails(_ list: [FillTools.AndroidDevice], _ requested: String?, _ needle: String) {
            XCTAssertThrowsError(try FillTools.pickAndroidDevice(list, requested: requested)) {
                XCTAssertTrue("\($0)".contains(needle), "\($0)")
            }
        }
        fails(devices, "R58M123", "unauthorized")
        fails(devices, "emulator-5556", "has no device")
        fails([], nil, "no Android device")
        fails([.init(serial: "emulator-5554", state: "offline")], nil, "offline")
        fails([.init(serial: "a1b2", state: "device"), .init(serial: "c3d4", state: "device")], nil, "several")
        XCTAssertEqual(try FillTools.pickAndroidDevice([.init(serial: "a1b2", state: "device"), .init(serial: "c3d4", state: "device")],
                                                       requested: "c3d4"), "c3d4")
    }

    func testFocusCheckIsSoft() {
        XCTAssertNil(FillTools.androidFocusProblem("  mCurrentFocus=Window{1a2b u0 com.example/com.example.MainActivity}\n"))
        XCTAssertNil(FillTools.androidFocusProblem(""))
        XCTAssertNotNil(FillTools.androidFocusProblem("  mCurrentFocus=null\n"))
        XCTAssertNil(FillTools.androidFocusProblem("  mCurrentFocus=null\n  mCurrentFocus=Window{1a2b u0 com.example/.Main}\n"))
        XCTAssertNotNil(FillTools.androidFocusProblem("  mCurrentFocus=Window{1a2b u0 NotificationShade}\n"))
        XCTAssertNotNil(FillTools.androidFocusProblem("  mCurrentFocus=Window{1a2b u0 Application Not Responding: com.example}\n"))
    }

    func testAdbServerChatterIsNotAFailure() throws {
        XCTAssertTrue(FillTools.isHarmlessToolLine("* daemon started successfully"))
        XCTAssertTrue(FillTools.isHarmlessToolLine("* daemon not running; starting now at tcp:5037"))
        XCTAssertFalse(FillTools.isHarmlessToolLine("Exception occurred while executing 'text':"))
        // Harmless lines on stderr don't fail a silent run; anything else does, without the secret.
        XCTAssertNoThrow(try FillTools.run("/bin/sh", ["-c", "echo '* daemon started successfully' >&2"], stdin: "", secret: nil, expectSilence: true))
        XCTAssertThrowsError(try FillTools.run("/bin/sh", ["-c", "cat >&2"], stdin: "pw-123 broke", secret: "pw-123", expectSilence: true,
                                               afterInput: " (note)")) {
            XCTAssertEqual("\($0)", "sh failed: ••• broke (note)")
        }
    }
}

final class CommandArgsTests: XCTestCase {
    func testKnownOptionsParse() throws {
        let fill = try CommandArgs(login: "fill", ["dev-owner", "password", "--target", "web", "--device", "4211"])
        XCTAssertEqual(fill.positional, ["dev-owner", "password"])
        XCTAssertEqual(fill.options, ["target": "web", "device": "4211"])
        let add = try CommandArgs(login: "add", ["x", "--email", "a@b.c", "--no-agent", "--server", "localhost:3000"])
        XCTAssertEqual(add.flags, ["no-agent"])
        XCTAssertEqual(add.options["server"], "localhost:3000")
        XCTAssertEqual(try CommandArgs(login: "list", ["--json"]).flags, ["json"])
    }

    func testMisspelledOptionsFailAndNameTheValidOnes() {
        XCTAssertThrowsError(try CommandArgs(login: "fill", ["a", "password", "--target", "android", "--devcie", "emulator-5554"])) {
            XCTAssertEqual("\($0)", "unknown option --devcie for fill (known: --device, --target)")
        }
        XCTAssertThrowsError(try CommandArgs(login: "list", ["--jsn"]))
        XCTAssertThrowsError(try CommandArgs(login: "remove", ["x", "--force"])) {
            XCTAssertEqual("\($0)", "unknown option --force for remove")
        }
        XCTAssertThrowsError(try CommandArgs(login: "fill", ["a", "password", "--target"])) {
            XCTAssertTrue("\($0)".hasPrefix("missing value for --target"))
        }
    }

    func testShortErrorForTheActivityLog() {
        XCTAssertEqual(shortError(CLIError("the focus moved before typing. Click it again.")), "the focus moved before typing")
        let long = shortError(CLIError(String(repeating: "x", count: 100)))
        XCTAssertEqual(long.count, 60)
        XCTAssertTrue(long.hasSuffix("…"))
    }
}

/// iOS fill by typing: which booted device, which window, which keys.
final class IOSFillTests: XCTestCase {
    private let a = IOSFillChecks.BootedDevice(name: "iPhone 17", udid: "2C7B7CF0-47B8-45A7-A6F5-D95E9C5C8315")
    private let b = IOSFillChecks.BootedDevice(name: "iPhone 17 Pro", udid: "46904282-CC97-4509-B883-14CD33AE955B")

    func testParsesOnlyBootedDevicesFromSimctl() throws {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-3":[
          {"udid":"2C7B7CF0-47B8-45A7-A6F5-D95E9C5C8315","state":"Booted","name":"iPhone 17","isAvailable":true},
          {"udid":"F95EC066-9B77-4861-8F9D-31E6087CB2F4","state":"Shutdown","name":"iPhone Air"}]}}
        """
        XCTAssertEqual(try IOSFillChecks.parseBooted(Data(json.utf8)), [a])
        XCTAssertThrowsError(try IOSFillChecks.parseBooted(Data("not json".utf8)))
    }

    func testPicksTheOnlyBootedDeviceOrTheNamedOne() throws {
        XCTAssertEqual(try IOSFillChecks.pickDevice([a], requested: "booted"), a)
        XCTAssertEqual(try IOSFillChecks.pickDevice([a, b], requested: b.udid.lowercased()), b)
        XCTAssertThrowsError(try IOSFillChecks.pickDevice([], requested: "booted"))
        XCTAssertThrowsError(try IOSFillChecks.pickDevice([a, b], requested: "booted")) { XCTAssertTrue("\($0)".contains("--device")) }
        XCTAssertThrowsError(try IOSFillChecks.pickDevice([a], requested: b.udid))
    }

    func testRefusesTwoBootedDevicesWithTheSameName() {
        let twin = IOSFillChecks.BootedDevice(name: "iPhone 17", udid: "FDDDFE3A-D84E-4245-9C4A-BF9B4B58032E")
        XCTAssertThrowsError(try IOSFillChecks.pickDevice([a, twin], requested: a.udid))
    }

    func testWindowTitleMatchesOnlyItsOwnDevice() {
        XCTAssertTrue(IOSFillChecks.windowMatches(title: "iPhone 17 – iOS 26.3.1", deviceName: "iPhone 17"))
        XCTAssertTrue(IOSFillChecks.windowMatches(title: "iPhone 17", deviceName: "iPhone 17"))
        XCTAssertTrue(IOSFillChecks.windowMatches(title: "iPhone 17 - iOS 26.3", deviceName: "iPhone 17"))
        XCTAssertFalse(IOSFillChecks.windowMatches(title: "iPhone 17 Pro – iOS 26.3.1", deviceName: "iPhone 17"))
        XCTAssertFalse(IOSFillChecks.windowMatches(title: "iPhone 17 – iOS 26.3.1", deviceName: "iPhone 17 Pro"))
        XCTAssertFalse(IOSFillChecks.windowMatches(title: "Device Hub", deviceName: "iPhone 17"))
    }

    func testUSKeysForPrintableASCIIOnly() {
        XCTAssertEqual(IOSFillChecks.usKey("a"), USKey(code: 0, shift: false))
        XCTAssertEqual(IOSFillChecks.usKey("A"), USKey(code: 0, shift: true))
        XCTAssertEqual(IOSFillChecks.usKey("b"), USKey(code: 11, shift: false))
        XCTAssertEqual(IOSFillChecks.usKey("1"), USKey(code: 18, shift: false))
        XCTAssertEqual(IOSFillChecks.usKey("!"), USKey(code: 18, shift: true))
        XCTAssertEqual(IOSFillChecks.usKey("@"), USKey(code: 19, shift: true))
        XCTAssertEqual(IOSFillChecks.usKey("\\"), USKey(code: 42, shift: false))
        XCTAssertEqual(IOSFillChecks.usKey("\""), USKey(code: 39, shift: true))
        XCTAssertEqual(IOSFillChecks.usKey(" "), USKey(code: 49, shift: false))
        XCTAssertEqual(IOSFillChecks.usKey("~"), USKey(code: 50, shift: true))
        for ch: Character in ["\n", "\t", "§", "±", "ä", "€", "🔑"] { XCTAssertNil(IOSFillChecks.usKey(ch), "\(ch)") }
        // Every printable ASCII character has a key.
        for scalar in (32...126).compactMap(Unicode.Scalar.init) { XCTAssertNotNil(IOSFillChecks.usKey(Character(scalar)), "\(scalar)") }
        XCTAssertNil(IOSFillChecks.firstUntypable("Secr3t!#pass"))
        XCTAssertEqual(IOSFillChecks.firstUntypable("pässword"), "ä")
    }

    func testHardwareKeyboardOffOnlyWhenSimulatorSaysSo() {
        XCTAssertTrue(IOSFillChecks.hardwareKeyboardOff([a.udid: ["ConnectHardwareKeyboard": false]], udid: a.udid))
        XCTAssertFalse(IOSFillChecks.hardwareKeyboardOff([a.udid: ["ConnectHardwareKeyboard": true]], udid: a.udid))
        XCTAssertFalse(IOSFillChecks.hardwareKeyboardOff([b.udid: ["ConnectHardwareKeyboard": false]], udid: a.udid))
        XCTAssertFalse(IOSFillChecks.hardwareKeyboardOff(nil, udid: a.udid))
    }

    func testIOSFillRequestTakesOnlyEmailOrPassword() throws {
        XCTAssertEqual(try AgentServer.fillRequest(.init(op: "ios-fill", id: "a", field: "password", device: "booted"), fields: IOSFill.fields).field, "password")
        XCTAssertThrowsError(try AgentServer.fillRequest(.init(op: "ios-fill", id: "a", field: "probe"), fields: IOSFill.fields))
    }

    func testSandboxedAgentMessageNamesTheDevice() {
        XCTAssertTrue(IOSFill.sandboxedAgent(id: "demo", field: "password", device: a.udid).contains("`keyling fill demo password --target ios --device \(a.udid)`"))
        XCTAssertTrue(IOSFill.sandboxedAgent(id: "demo", field: "email", device: "booted").contains("`keyling fill demo email --target ios`"))
    }
}
