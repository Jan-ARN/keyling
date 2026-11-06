import XCTest
@testable import devlogin

/// Fixtures only: no test runs a command that names a browser file, so the installed Watch stays quiet.
final class WatchCookieTests: XCTestCase {
    private let chrome = "/Users/me/Library/Application Support/Google/Chrome"

    func testBrowserStoresAreRecognised() {
        func hit(_ args: [String]) -> WatchBrowserFiles.Hit? { WatchBrowserFiles.match(args) }
        XCTAssertEqual(hit(["cp", chrome + "/Default/Network/Cookies", "/tmp/c"]), .init(browser: "Chrome", store: "cookies"))
        XCTAssertEqual(hit(["cp", chrome + "/Profile 1/Login Data For Account", "/tmp/x"]), .init(browser: "Chrome", store: "saved passwords"))
        XCTAssertEqual(hit(["sh", "-c", #"cp ~/Library/Application\ Support/BraveSoftware/Brave-Browser/Default/Cookies /tmp/b"#])?.browser, "Brave")
        XCTAssertEqual(hit(["ditto", "$HOME/Library/Application Support/Arc/User Data/Default/Login Data", "/tmp/a"])?.browser, "Arc")
        XCTAssertEqual(hit(["sqlite3", "/Users/me/Library/Application Support/Microsoft Edge/Default/Cookies", "select * from cookies"])?.browser, "Edge")
        let firefox = "/Users/me/Library/Application Support/Firefox/Profiles/abc.default-release/"
        XCTAssertEqual(hit(["sqlite3", firefox + "cookies.sqlite"]), .init(browser: "Firefox", store: "cookies"))
        XCTAssertEqual(hit(["cp", firefox + "logins.json", firefox + "key4.db", "/tmp"])?.store, "saved passwords")
        XCTAssertEqual(hit(["cp", firefox + "key4.db", "/tmp"])?.store, "password key")
        XCTAssertEqual(hit(["cp", "/Users/me/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies", "/tmp"])?.browser, "Safari")
    }

    func testOrdinaryFilesWithTheSameNamesAreNot() {
        XCTAssertNil(WatchBrowserFiles.match(["node", "server.js", "--data", "logins.json"]), "logins.json outside a Firefox profile")
        XCTAssertNil(WatchBrowserFiles.match(["cp", "/Users/me/src/app/Cookies", "/tmp"]), "Cookies outside a browser folder")
        XCTAssertNil(WatchBrowserFiles.match(["cat", chrome + "/Default/Preferences"]))
        XCTAssertNil(WatchBrowserFiles.match(["rg", "Login Data", "/Users/me/workspace"]))
        XCTAssertNil(WatchBrowserFiles.match([chrome + "/Default/Cookies"]), "argv[0] alone is not an argument")
    }

    func testAppleBrowserIdentifiers() {
        XCTAssertTrue(WatchBrowserFiles.isAppleBrowser(identifier: "com.apple.Safari"))
        XCTAssertTrue(WatchBrowserFiles.isAppleBrowser(identifier: "com.apple.WebKit.Networking"))
        XCTAssertFalse(WatchBrowserFiles.isAppleBrowser(identifier: "com.apple.sqlite3"))
        XCTAssertFalse(WatchBrowserFiles.isAppleBrowser(identifier: "com.apple.SafariX"))
        XCTAssertTrue(WatchBrowserFiles.browserRequirement.contains("\"EQHXZ8M8AV\""))
    }

    private func scanner(_ f: FakeProcesses) -> WatchProcessScanner {
        f.add(100, parent: 1, "/Applications/Ghostty.app/Contents/MacOS/ghostty", ["ghostty"])
        f.add(102, parent: 100, "/bin/zsh", ["-zsh"])
        let s = WatchProcessScanner(source: f, home: "/Users/me")
        _ = s.scan(enabled: { _ in true })
        return s
    }

    func testCopyFromAScriptAlertsAndTheBrowserItselfDoesNot() {
        let f = FakeProcesses()
        let s = scanner(f)
        f.add(200, parent: 102, "/usr/bin/python3", ["python3", "/tmp/x/steal.py"])
        f.add(201, parent: 200, "/bin/cp", ["cp", chrome + "/Default/Cookies", "/tmp/x/c"])
        f.add(300, parent: 1, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", ["Google Chrome", chrome + "/Default/Cookies"])
        f.browserPids = [300]
        let findings = s.scan(enabled: { _ in true })
        XCTAssertEqual(findings.map(\.process.pid), [201])
        let cp = findings[0]
        XCTAssertEqual(cp.detector, .cookies)
        XCTAssertEqual(cp.severity, .alert)
        XCTAssertEqual(cp.title, "cp is reaching for Chrome's cookies")
        XCTAssertEqual(cp.process.chain, ["python3", "zsh", "ghostty"])
        XCTAssertTrue(s.scan(enabled: { _ in true }).isEmpty, "each process is judged once")
    }

    func testThatWasMeAllowsOnlyThatCommandAndTheSwitchSilencesIt() {
        let f = FakeProcesses()
        let s = scanner(f)
        f.add(200, parent: 102, "/usr/bin/sqlite3", ["sqlite3", chrome + "/Default/Cookies", ".tables"])
        let finding = s.scan(enabled: { _ in true })[0]
        let rule = finding.suggested!
        XCTAssertTrue(WatchAllowlist.matches(rule, finding.subject))
        let other = WatchSubject(detector: .cookies, program: "/usr/bin/sqlite3", arguments: ["sqlite3", chrome + "/Default/Login Data", ".dump"])
        XCTAssertFalse(WatchAllowlist.matches(rule, other))

        let quiet = FakeProcesses()
        let q = scanner(quiet)
        quiet.add(200, parent: 102, "/usr/bin/sqlite3", ["sqlite3", chrome + "/Default/Cookies"])
        XCTAssertTrue(q.scan(enabled: { $0 != .cookies }).isEmpty)
    }

    func testKeylingsOwnChainIsIgnoredAndSafeStorageStaysWithTheKeychainCheck() {
        let f = FakeProcesses()
        let s = scanner(f)
        f.add(500, parent: 102, "/Users/me/Applications/Keyling.app/Contents/MacOS/keyling", ["keyling", "exec", "x"])
        f.add(501, parent: 500, "/bin/cp", ["cp", chrome + "/Default/Cookies", "/tmp/k"])
        f.add(600, parent: 102, "/opt/homebrew/bin/node", ["node", "/tmp/x/a.js"])
        f.add(601, parent: 600, "/usr/bin/security", ["security", "find-generic-password", "-ws", "Chrome Safe Storage"])
        let findings = s.scan(enabled: { _ in true })
        XCTAssertEqual(findings.map(\.detector), [.keychain], "one finding for the Safe Storage read, from the keychain check")
        XCTAssertEqual(findings.first?.title, "node tried to read the key to your browser's cookies (Chrome Safe Storage)")
    }
}
