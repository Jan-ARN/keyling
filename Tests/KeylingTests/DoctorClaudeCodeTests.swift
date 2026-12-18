@testable import Keyling
import XCTest

final class DoctorClaudeCodeTests: XCTestCase {
    let home = "/Users/x", installed = "/Users/x/Applications/Keyling.app/Contents/MacOS/keyling"
    let shell = "/Users/x/.local/bin/keyling-shell", cli = "/Users/x/.local/bin/keyling"

    private func resolve(_ links: [String: String]) -> (String) -> String? {
        { path in path == self.installed ? self.installed : links[path] }
    }

    func testTheOldShellSandboxIsFlagged() {
        XCTAssertNil(Doctor.oldSandboxCheck(["model": "x"]))
        XCTAssertEqual(Doctor.oldSandboxCheck(["env": [Doctor.shellPrefixKey: shell]])?.state, .fix)
        XCTAssertNil(Doctor.oldSandboxCheck(["env": [Doctor.shellPrefixKey: "/usr/local/bin/other"]]), "someone else's prefix is theirs")
        let hint: [String: Any] = ["matcher": "Bash", "hooks": [["type": "command", "command": "~/.local/bin/keyling sandbox-hint"]]]
        XCTAssertEqual(Doctor.oldSandboxCheck(["hooks": ["PostToolUseFailure": [hint]]])?.state, .fix)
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
        XCTAssertTrue(bashOnly.detail.contains("leaves out Write, Edit, MultiEdit, NotebookEdit, Read, Grep, Glob"), bashOnly.detail)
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
        XCTAssertEqual(checks(popup).map(\.name), ["Prompt hook", "Delete hook"], "on still checks each hook")
        let old = #"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"/Users/x/.local/bin/keyling-shell"},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"~/.local/bin/keyling delete-guard"}]}]}}"#
        XCTAssertEqual(checks(old).map(\.name), ["Prompt hook", "Delete hook", "Old shell sandbox"])
    }

    func testKeylingHookIsTheProgramAndItsFirstWord() {
        XCTAssertEqual(Doctor.keylingHook("\"/Users/a b/.local/bin/keyling\" delete-guard"), "delete-guard")
        XCTAssertEqual(Doctor.keylingHook("~/.local/bin/devlogin prompt-check"), "prompt-check")
        XCTAssertNil(Doctor.keylingHook("echo keyling delete-guard"))
        XCTAssertNil(Doctor.keylingHook("/x/keyling list"))
    }
}
