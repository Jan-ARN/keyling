import XCTest
@testable import Keyling

final class AgentBrowserTests: XCTestCase {
    func testTheEndpointComesFromDevToolsActivePort() {
        XCTAssertEqual(AgentBrowser.endpoint(devToolsActivePort: "61234\n/devtools/browser/0f6c-11\n"),
                       "ws://127.0.0.1:61234/devtools/browser/0f6c-11")
        XCTAssertNil(AgentBrowser.endpoint(devToolsActivePort: "61234\n"), "written half-way")
        XCTAssertNil(AgentBrowser.endpoint(devToolsActivePort: "0\n/devtools/browser/x"))
        XCTAssertNil(AgentBrowser.endpoint(devToolsActivePort: "61234\n/json/version"))
    }

    func testChromeGetsOnlyFixedArguments() {
        let args = AgentBrowser.arguments(profile: "/p", headless: true)
        XCTAssertEqual(args.first, AgentBrowser.chromeExecutable)
        XCTAssertEqual(Array(args.dropFirst()), ["--remote-debugging-port=0", "--user-data-dir=/p", "--no-first-run",
                                                 "--no-default-browser-check", "--headless", "about:blank"])
        XCTAssertFalse(AgentBrowser.arguments(profile: "/p", headless: false).contains("--headless"))
    }

    func testTheSandboxRefusesWindowedBrowsersButNotTheHeadlessShell() throws {
        let pattern = try NSRegularExpression(pattern: ShellSandbox.guiBrowserPattern)
        let matches = { (path: String) in pattern.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil }
        XCTAssertTrue(matches("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"))
        XCTAssertTrue(matches("/Users/u/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"))
        XCTAssertTrue(matches("/Applications/Firefox.app/Contents/MacOS/firefox"))
        XCTAssertFalse(matches("/Users/u/Library/Caches/ms-playwright/chromium_headless_shell-1255/chrome-headless-shell-mac-arm64/chrome-headless-shell"))
        XCTAssertFalse(matches("/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/chrome_crashpad_handler"))
        XCTAssertTrue(ShellSandbox.protectedSupportFiles.contains(AgentBrowser.profilesName), "agents could plant files in a profile")
    }

    func testARefusedBrowserLaunchGetsTheBrowserHint() {
        XCTAssertTrue(SandboxHint.isBrowserRefusal(
            "browserType.launch: spawn /Applications/Google Chrome.app/Contents/MacOS/Google Chrome EPERM"))
        XCTAssertTrue(SandboxHint.isBrowserRefusal("zsh: operation not permitted: /Applications/Firefox.app/Contents/MacOS/firefox"))
        XCTAssertFalse(SandboxHint.isBrowserRefusal("rm: build: Operation not permitted"))
        let event = #"{"tool_name":"Bash","hook_event_name":"PostToolUseFailure","tool_input":{"command":"node shots.mjs"},"error":"Error: spawn /Applications/Google Chrome.app/Contents/MacOS/Google Chrome EPERM"}"#
        XCTAssertEqual(SandboxHint.context(for: Data(event.utf8))?.text, SandboxHint.Case.browser.text)
    }
}
