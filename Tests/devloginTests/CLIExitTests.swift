@testable import devlogin
import XCTest

final class ExitKindTests: XCTestCase {
    func testCodes() {
        XCTAssertEqual(ExitKind.usage.code, 64)
        XCTAssertEqual(ExitKind.needsUser.code, 69)
        XCTAssertEqual(ExitKind.retryLater(seconds: 30).code, 75)
        XCTAssertEqual(ExitKind.refused.code, 77)
        XCTAssertEqual(ExitKind.other.code, 1)
    }

    func testExplicitKindWins() {
        XCTAssertEqual(ExitKind.of(CLIError("Touch ID was denied", kind: .other)), .other)
        XCTAssertEqual(ExitKind.of(CLIError("anything", kind: .refused)), .refused)
    }

    func testClassifiesKnownMessages() {
        let cases: [(String, ExitKind)] = [
            ("usage: keyling remove <id>", .usage),
            ("missing value for --device", .usage),
            ("unknown option --exce (known: --exec)", .usage),
            ("Touch ID was denied", .needsUser),
            ("nobody confirmed Touch ID within 60 s", .needsUser),
            ("Touch ID was not confirmed (cancelled)", .needsUser),
            ("'acme' is not enabled for agents. Ask the user to fill it in.", .needsUser),
            ("Keyling needs the Accessibility permission to type into Firefox.", .needsUser),
            ("trufflehog is not installed (brew install trufflehog)", .needsUser),
            ("Touch ID was denied 3 times in a row; not asking again for 30 s", .retryLater(seconds: 30)),
            ("not during a Touch ID cooldown", .retryLater(seconds: nil)),
            ("timed out waiting for another Touch ID prompt", .retryLater(seconds: nil)),
            ("adb is not signed by its vendor (expected …); refusing to give it the secret", .refused),
            ("Keyling never allows DELETE /x: it is covered by the hard deny", .refused),
            ("--jq may not read the environment", .refused),
            ("could not listen on 127.0.0.1:4000: in use", .other),
        ]
        for (message, kind) in cases { XCTAssertEqual(ExitKind.classify(message: message), kind, message) }
    }

    func testLockedKeychainNeedsTheUser() {
        let error = KeychainError(message: LoginKeychain.lockedMessage)
        XCTAssertEqual(ExitKind.of(error), .needsUser)
        XCTAssertTrue(ExitKind.message(for: error).hasPrefix("Needs the user: the login keychain is locked; do not retry."))
        let viaAgent = CLIError(LoginKeychain.lockedMessage)
        XCTAssertEqual(ExitKind.of(viaAgent), .needsUser)
        XCTAssertFalse(ExitKind.message(for: viaAgent).contains("security unlock-keychain"), "no user-only command for agents")
    }

    func testSeconds() {
        XCTAssertEqual(ExitKind.seconds(in: "not asking again for 120 s"), 120)
        XCTAssertEqual(ExitKind.seconds(in: "try again in 10 s"), 10)
        XCTAssertNil(ExitKind.seconds(in: "for 30 seconds"))
        XCTAssertNil(ExitKind.seconds(in: "no number"))
    }

    func testRenderLeadsWithWhoActs() {
        XCTAssertEqual(ExitKind.needsUser.render("gh is locked."), "Needs the user: gh is locked; do not retry.")
        XCTAssertEqual(ExitKind.needsUser.render("gh is locked. The user unlocks it"),
                       "Needs the user: gh is locked. The user unlocks it. Do not retry.")
        XCTAssertEqual(ExitKind.refused.render("aliases are off under Keyling"), "Refused by policy: aliases are off under Keyling")
        XCTAssertEqual(ExitKind.retryLater(seconds: 30).render("gh: cooldown"), "Try again in 30 s: gh: cooldown")
        XCTAssertEqual(ExitKind.retryLater(seconds: nil).render("busy"), "Try again later: busy")
        XCTAssertEqual(ExitKind.usage.render("usage: keyling lock [<id>]"), "usage: keyling lock [<id>]")
        XCTAssertEqual(ExitKind.needsUser.render("Needs the user: already worded"), "Needs the user: already worded", "never doubled")
    }

    func testProxyMessagesKeepTheirPrefix() {
        XCTAssertEqual(ProxyRefusal.clientMessage(status: 403, rule: "locked", message: "blocked by Keyling: gh is locked; only the user can unlock it"),
                       "blocked by Keyling: Needs the user: gh is locked; only the user can unlock it; do not retry. (see: keyling rules)")
        XCTAssertEqual(ProxyRefusal.clientMessage(status: 403, rule: "not-allowed", message: "blocked by Keyling: write POST /x not allowed"),
                       "blocked by Keyling: Refused by policy: write POST /x not allowed (see: keyling rules)")
        XCTAssertEqual(ProxyRefusal.clientMessage(status: 403, rule: "locked",
                                                  message: "blocked by Keyling: gh is locked (Touch ID was denied 3 times in a row; not asking again for 30 s)"),
                       "blocked by Keyling: Try again in 30 s: gh is locked (Touch ID was denied 3 times in a row; not asking again for 30 s) (see: keyling rules)")
        XCTAssertEqual(ProxyRefusal.clientMessage(status: 403, rule: "merge:background", message: "blocked by Keyling: merge needs Touch ID"),
                       "blocked by Keyling: Needs the user: merge needs Touch ID; do not retry. (see: keyling rules)")
        XCTAssertEqual(ProxyRefusal.clientMessage(status: 502, rule: "bad-secret", message: "Keyling: the stored value cannot go in a header"),
                       "Keyling: the stored value cannot go in a header", "server errors are left alone")
    }
}

final class CLIHelpTests: XCTestCase {
    func testHelpIsOnlyBeforeDoubleDash() {
        XCTAssertEqual(CLIHelp.request(["scan", "--help"]), ["scan"])
        XCTAssertEqual(CLIHelp.request(["check-touch-id", "-h"]), ["check-touch-id"])
        XCTAssertEqual(CLIHelp.request(["secret", "add", "-h"]), ["secret", "add"])
        XCTAssertEqual(CLIHelp.request(["help", "secret", "window"]), ["secret", "window"])
        XCTAssertEqual(CLIHelp.request(["help"]), [])
        XCTAssertEqual(CLIHelp.request(["secret", "repin", "--help"]), ["repin"], "secret repin is an alias of repin")
        XCTAssertNil(CLIHelp.request(["exec", "gh", "--", "pr", "view", "--help"]), "gh's own --help reaches gh")
        XCTAssertNil(CLIHelp.request(["scan", "--redact"]))
    }

    func testEveryCommandHasItsOwnUsage() {
        var commands = cliCommands.subtracting(["help", "--help", "-h", "--version"])
        #if DEBUG
        commands.remove("debug-prompt")
        #endif
        for command in commands {
            let text = CLIHelp.text(for: [command])
            XCTAssertTrue(text.hasPrefix("usage:\n"), "\(command) has no usage entry")
            XCTAssertTrue(text.contains("keyling \(command)") || text.contains("| \(command)"), command)
            XCTAssertLessThan(text.count, fullUsage.count, command)
        }
    }

    func testSubcommandsAndAlternatives() {
        XCTAssertTrue(CLIHelp.text(for: ["secret", "window"]).contains("keyling secret window <id> <minutes>"))
        XCTAssertFalse(CLIHelp.text(for: ["secret", "window"]).contains("secret add"))
        XCTAssertTrue(CLIHelp.text(for: ["lock"]).contains("unlock <id> | lock"))
        XCTAssertTrue(CLIHelp.text(for: ["secret", "remove"]).contains("secret list | remove"))
        XCTAssertFalse(CLIHelp.text(for: ["remove"]).contains("secret list"), "`keyling remove` is the login one")
        XCTAssertTrue(CLIHelp.text(for: ["secret", "nope"]).contains("keyling secret add"), "an unknown subcommand shows the group")
    }
}

final class DoctorTests: XCTestCase {
    func testFormatAlignsAndMarks() {
        let text = Doctor.format([.init(.ok, "Agent", "running"), .init(.fix, "Login keychain", "locked"), .init(.info, "adb", "not found")])
        XCTAssertEqual(text, """
        ok   Agent           running
        FIX  Login keychain  locked
        -    adb             not found
        """)
        XCTAssertEqual(Doctor.summary([.init(.ok, "a", "")]), "Nothing to fix.")
        XCTAssertTrue(Doctor.summary([.init(.fix, "a", ""), .init(.fix, "b", "")]).hasPrefix("2 to fix"))
    }

    func testAgentStates() {
        XCTAssertEqual(Doctor.agentCheck(.answers(unlocked: [])).state, .ok)
        XCTAssertEqual(Doctor.agentCheck(.notRunning).state, .info, "the agent starts on demand")
        XCTAssertEqual(Doctor.agentCheck(.notKeyling).state, .fix)
    }

    func testGhWrapper() {
        let home = "/Users/x", wrapper = "/Users/x/.local/bin/gh"
        let good = "#!/bin/sh\nexec /Users/x/Applications/Keyling.app/Contents/MacOS/keyling exec gh -- \"$@\"\n"
        func check(_ text: String?, path: String, executables: Set<String>) -> Doctor.Check {
            Doctor.ghWrapperCheck(wrapper: wrapper, wrapperText: text, pathVariable: path, home: home, isExecutable: executables.contains)
        }
        let both: Set = [wrapper, "/opt/homebrew/bin/gh"]
        XCTAssertEqual(check(good, path: "/Users/x/.local/bin:/opt/homebrew/bin", executables: both).state, .ok)
        XCTAssertEqual(check(good, path: "~/.local/bin/:/opt/homebrew/bin", executables: both).state, .ok)
        let behind = check(good, path: "/opt/homebrew/bin:/Users/x/.local/bin", executables: both)
        XCTAssertEqual(behind.state, .fix)
        XCTAssertTrue(behind.detail.contains("/opt/homebrew/bin/gh first"))
        XCTAssertEqual(check(nil, path: "/opt/homebrew/bin", executables: both).state, .fix)
        XCTAssertEqual(check("exec /opt/homebrew/bin/gh \"$@\"", path: "/Users/x/.local/bin", executables: both).state, .fix)
    }

    func testPromptHookReadsOnlyHookCommands() {
        let on = #"{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"/Users/x/.local/bin/keyling prompt-check"}]}]},"env":{"X":"y"}}"#
        let other = #"{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"keyling prompt-check"}]}]}}"#
        XCTAssertEqual(Doctor.promptHookInstalled(Data(on.utf8)), true)
        XCTAssertEqual(Doctor.promptHookInstalled(Data(other.utf8)), false)
        XCTAssertEqual(Doctor.promptHookInstalled(Data("{}".utf8)), false)
        XCTAssertNil(Doctor.promptHookInstalled(nil))
        XCTAssertNil(Doctor.promptHookInstalled(Data("not json".utf8)))
        XCTAssertEqual(Doctor.promptHookCheck(true).state, .ok)
        XCTAssertEqual(Doctor.promptHookCheck(nil).state, .fix)
    }

    func testFirefoxFromPs() {
        let ps = """
          101 /Applications/Firefox.app/Contents/MacOS/firefox -marionette -profile /tmp/x
          102 /Applications/Firefox.app/Contents/MacOS/firefox
          103 /usr/bin/node server.js -marionette
        """
        XCTAssertEqual(Doctor.automatedFirefoxPIDs(psOutput: ps), [101])
        XCTAssertEqual(Doctor.firefoxCheck([]).state, .info)
    }

    func testSecretsWithoutReadingRecords() {
        XCTAssertEqual(Doctor.secretChecks(ids: ["gh"], unlocked: [], keychainLocked: true).map(\.name), ["Secrets"])
        let rows = Doctor.secretChecks(ids: ["gh", "posthog"], unlocked: ["gh"], keychainLocked: false)
        XCTAssertEqual(rows.prefix(2).map(\.detail), ["unlocked", "locked"])
    }

    func testWatchAndVersion() {
        let rows = Doctor.watchChecks(WatchSettings(off: [.cookies]))
        XCTAssertEqual(rows.count, WatchDetector.allCases.count)
        XCTAssertEqual(rows.first { $0.name == "Watch: \(WatchDetector.cookies.title)" }?.detail, "off")
        XCTAssertEqual(Doctor.versionString(["CFBundleShortVersionString": "1.0", "CFBundleVersion": "7"]), "1.0 (7)")
        XCTAssertNil(Doctor.versionString([:]))
    }
}
