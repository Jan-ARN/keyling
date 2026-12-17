@testable import Keyling
import XCTest

final class DoctorClaudeCodeTests: XCTestCase {
    let home = "/Users/x", installed = "/Users/x/Applications/Keyling.app/Contents/MacOS/keyling"
    let shell = "/Users/x/.local/bin/keyling-shell", cli = "/Users/x/.local/bin/keyling"

    private func resolve(_ links: [String: String]) -> (String) -> String? {
        { path in path == self.installed ? self.installed : links[path] }
    }

    func testShellPrefix() {
        let good = resolve([shell: installed])
        func check(_ value: String?, _ resolve: (String) -> String?, signed: Bool = true) -> Doctor.Check {
            Doctor.shellPrefixCheck(value, home: home, installed: installed, resolve: resolve, isSigned: { _ in signed })
        }
        XCTAssertEqual(check(shell, good).state, .ok)
        XCTAssertEqual(check(nil, good).state, .info, "popup-only mode is a documented choice")
        XCTAssertEqual(check("~/.local/bin/keyling-shell", good).state, .fix)
        XCTAssertEqual(check(cli, resolve([cli: installed])).state, .fix, "the plain CLI name would not sandbox")
        XCTAssertTrue(check(shell, resolve([:])).detail.contains("is missing"))
        XCTAssertTrue(check(shell, resolve([shell: "/tmp/evil"])).detail.contains("leads to /tmp/evil"))
        XCTAssertTrue(check(shell, good, signed: false).detail.contains("no valid code signature"))
    }

    func testDeleteHook() {
        func settings(_ command: String, matcher: String? = ClaudeSetup.deleteGuard.matcher) -> [String: Any] {
            var group: [String: Any] = ["hooks": [["type": "command", "command": command]]]
            group["matcher"] = matcher
            return ["hooks": ["PreToolUse": [group]]]
        }
        func check(_ settings: [String: Any]?, _ links: [String: String] = [:]) -> Doctor.Check {
            Doctor.deleteHookCheck(settings, home: home, installed: installed, resolve: resolve(links))
        }
        let linked = [cli: installed]
        XCTAssertEqual(check(settings("~/.local/bin/keyling delete-guard"), linked).state, .ok)
        XCTAssertEqual(check(settings("/Users/x/.local/bin/keyling delete-guard", matcher: nil), linked).state, .ok)
        XCTAssertTrue(check(settings("~/.local/bin/keyling delete-guard", matcher: "Write|Edit"), linked).detail.contains("leaves out Bash"))
        let bashOnly = check(settings("~/.local/bin/keyling delete-guard", matcher: "Bash"), linked)
        XCTAssertEqual(bashOnly.state, .fix, "doctor wants every tool setup installs the hook for")
        XCTAssertTrue(bashOnly.detail.contains("leaves out Write, Edit, MultiEdit, NotebookEdit"), bashOnly.detail)
        XCTAssertTrue(check(settings("keyling delete-guard"), linked).detail.contains("without a full path"))
        XCTAssertTrue(check(settings("~/.local/bin/keyling delete-guard")).detail.contains("is missing"))
        XCTAssertTrue(check(settings("~/.local/bin/keyling delete-guard")).detail.contains("./build.sh install"), "setup can't fix a broken install")
        let stale = check(settings("/old/build/keyling delete-guard"), [cli: installed, "/old/build/keyling": "/old/build/keyling"])
        XCTAssertTrue(stale.detail.contains("the user runs `keyling setup claude`"), stale.detail)
        XCTAssertTrue(check(settings("/gone/keyling delete-guard"), linked).detail.contains("`keyling setup claude`"))
        XCTAssertTrue(check(settings("~/.local/bin/keyling sandbox-hint"), linked).detail.hasPrefix("not registered"))
        XCTAssertEqual(check(nil).state, .fix)
    }

    func testOffModeIsOneLineNotAFix() {
        func checks(_ settings: String?) -> [Doctor.Check] {
            Doctor.claudeCodeChecks(settings.map { Data($0.utf8) }, home: home, installed: installed,
                                    resolve: resolve([cli: installed]), isSigned: { _ in true })
        }
        XCTAssertEqual(checks(#"{"model":"x"}"#).map(\.state), [.info])
        XCTAssertEqual(checks(nil).map(\.state), [.info])
        XCTAssertEqual(checks("{ broken").map(\.state), [.fix], "a broken file is no choice")
        let popup = #"{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"~/.local/bin/keyling delete-guard"}]}]}}"#
        XCTAssertEqual(checks(popup).map(\.name), ["Prompt hook", "Shell sandbox", "Delete hook"], "popup mode still checks each hook")
    }

    func testKeylingHookIsTheProgramAndItsFirstWord() {
        XCTAssertEqual(Doctor.keylingHook("\"/Users/a b/.local/bin/keyling\" delete-guard"), "delete-guard")
        XCTAssertEqual(Doctor.keylingHook("~/.local/bin/devlogin prompt-check"), "prompt-check")
        XCTAssertNil(Doctor.keylingHook("echo keyling delete-guard"))
        XCTAssertNil(Doctor.keylingHook("/x/keyling list"))
    }

    func testTheSandboxHintIsNeededAfterFailedCallsToo() {
        let hook: [String: Any] = ["matcher": "Bash", "hooks": [["type": "command", "command": "~/.local/bin/keyling sandbox-hint"]]]
        XCTAssertEqual(Doctor.sandboxHintCheck(["hooks": ["PostToolUse": [hook]]]).state, .fix)
        XCTAssertEqual(Doctor.sandboxHintCheck(["hooks": ["PostToolUse": [hook], "PostToolUseFailure": [hook]]]).state, .ok)
    }

    func testTheSessionBriefIsChecked() {
        let hook: [String: Any] = ["hooks": [["type": "command", "command": "~/.local/bin/keyling rules --brief"]]]
        XCTAssertEqual(Doctor.sessionBriefCheck(["hooks": ["SessionStart": [hook]]]).state, .ok)
        XCTAssertEqual(Doctor.sessionBriefCheck(["hooks": ["PostToolUse": [hook]]]).state, .fix)
        XCTAssertEqual(Doctor.sessionBriefCheck(nil).state, .fix)
    }

    /// Every session pays for the brief in context.
    func testTheSessionBriefIsShort() {
        XCTAssertLessThanOrEqual(AgentRules.brief.split(separator: "\n").count, 15)
        XCTAssertLessThan(AgentRules.brief.count, 1500)
        XCTAssertTrue(AgentRules.brief.contains("keyling rules"))
    }
}
