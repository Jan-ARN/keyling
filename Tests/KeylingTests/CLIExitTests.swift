@testable import Keyling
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
                                                  message: "blocked by Keyling: gh is locked (Touch ID was denied 3 times in a row; not asking again for 30 s)",
                                                  cause: .retryLater(seconds: 30)),
                       "blocked by Keyling: Try again in 30 s: gh is locked (Touch ID was denied 3 times in a row; not asking again for 30 s) (see: keyling rules)")
        XCTAssertTrue(ProxyRefusal.clientMessage(status: 403, rule: "locked", message: "blocked by Keyling: gh is locked (not asking again for 30 s)")
                        .hasPrefix("blocked by Keyling: Needs the user:"), "the cause decides, not the wording")
        XCTAssertEqual(ProxyRefusal.clientMessage(status: 403, rule: "merge:background", message: "blocked by Keyling: merge needs Touch ID"),
                       "blocked by Keyling: Needs the user: merge needs Touch ID; do not retry. (see: keyling rules)")
        XCTAssertEqual(ProxyRefusal.clientMessage(status: 502, rule: "bad-secret", message: "Keyling: the stored value cannot go in a header"),
                       "Keyling: the stored value cannot go in a header", "server errors are left alone")
    }
}

/// Each documented exit code, reached through a real failure. The kind travels with the error,
/// so rewording a message can never change the code an agent sees.
final class ExitKindPathTests: XCTestCase {
    private func failure(_ body: () throws -> Void) -> Error? {
        do { try body() } catch { return error }
        return nil
    }

    private func assertCode(_ code: Int32, _ error: Error?, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let error else { return XCTFail("\(name) did not fail", file: file, line: line) }
        XCTAssertEqual(ExitKind.of(error).code, code, name, file: file, line: line)
        let reworded = CLIError(String(String(describing: error).reversed()), kind: (error as? CLIError)?.kind)
        XCTAssertEqual(ExitKind.of(reworded).code, code, "\(name): the code must not depend on the wording", file: file, line: line)
    }

    func testEachDocumentedCodeFromARealFailure() {
        assertCode(64, failure { _ = try CommandArgs(["--devcie", "x"], options: ["device"]) }, "unknown option")
        assertCode(64, failure { _ = try CommandArgs(["--device"], options: ["device"]) }, "missing value")
        XCTAssertEqual(runCLI(["remove"]), 64, "keyling remove without an id")
        XCTAssertEqual(runCLI(["unlock"]), 64, "keyling unlock without an id")

        let expired = SecretRecord(policy: Data("{}".utf8), enclaveKey: Data(), ephemeralPublicKey: Data(), sealed: Data(),
                                   expires: Date(timeIntervalSinceNow: -3 * 86400))
        assertCode(69, failure { _ = try Expiry.check(expired, id: "gh") }, "expired token")

        let clock = FakeClock()
        let broker = PromptBroker(now: { clock.now })
        for _ in 0..<PromptBroker.deniesBeforeBackoff {
            XCTAssertEqual(broker.begin("gh"), .go)
            broker.end("gh", approved: false)
            clock.advance(10)
        }
        let cooldown = failure { try broker.run("gh") { XCTFail("no prompt during a cooldown") } }
        assertCode(75, cooldown, "Touch ID cooldown")
        XCTAssertEqual(cooldown.map(ExitKind.of), .retryLater(seconds: 20), "starts with \"Touch ID was denied\" yet is retried later")

        assertCode(77, failure {
            try FillTools.run("/bin/echo", [], stdin: "", secret: nil, requirement: #"identifier "com.example.not-echo""#)
        }, "unsigned tool")

        assertCode(1, failure { _ = try RoutePattern.parseExtra("GET nowhere") }, "bad rule")
    }

    func testKindCrossesTheAgentSocket() throws {
        let sent = Agent.Response(failure: CLIError("not during a Touch ID cooldown", kind: .retryLater(seconds: nil)))
        let received = try JSONDecoder().decode(Agent.Response.self, from: JSONEncoder().encode(sent))
        XCTAssertEqual(received.kind, .retryLater(seconds: nil))
        let cooldown = Agent.Response(ok: true, error: "reworded", admission: "refuse", kind: .retryLater(seconds: 30))
        XCTAssertEqual(try JSONDecoder().decode(Agent.Response.self, from: JSONEncoder().encode(cooldown)).kind, .retryLater(seconds: 30))
        XCTAssertEqual(Agent.Response(failure: KeychainError(message: LoginKeychain.lockedMessage)).kind, .needsUser)
    }

    func testKindCrossesTheWebFillHelper() {
        for kind in [ExitKind.usage, .needsUser, .retryLater(seconds: nil), .refused, .other] {
            let answer = WebFill.failureAnswer(CLIError("any: wording", kind: kind))
            let error = WebFill.failure(inAnswer: answer)
            XCTAssertEqual(error.kind, kind)
            XCTAssertEqual(error.description, "any: wording")
        }
        XCTAssertEqual(WebFill.failure(inAnswer: "garbled").description, "garbled")
    }

    /// Keyling's own messages set their kind where they are thrown: a literal that classify would
    /// recognise but that has no `kind:` would again tie the exit code to its wording.
    func testNoOwnMessageReliesOnClassify() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Keyling")
        let literal = try NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)
        let files = try FileManager.default.subpathsOfDirectory(atPath: sources.path).filter { $0.hasSuffix(".swift") }
        XCTAssertGreaterThan(files.count, 50, "the scan must reach the subfolders")
        for file in files {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            var rest = text[...]
            while let start = rest.range(of: "CLIError(") {
                let call = Self.call(in: rest[start.upperBound...])
                rest = rest[start.upperBound...]
                guard !call.contains("kind:") else { continue }
                let range = NSRange(call.startIndex..., in: call)
                let words = literal.matches(in: String(call), range: range).map { (String(call) as NSString).substring(with: $0.range(at: 1)) }
                let message = words.joined()
                guard !message.isEmpty else { continue }
                XCTAssertEqual(ExitKind.classify(message: message), .other, "\(file): \"\(message)\" needs an explicit kind")
            }
        }
    }

    /// The arguments of a call, up to its closing parenthesis; parentheses inside string literals do not count.
    private static func call(in text: Substring) -> Substring {
        var depth = 1, inString = false, escaped = false
        for i in text.indices {
            let c = text[i]
            if escaped { escaped = false; continue }
            if c == "\\" { escaped = true; continue }
            if c == "\"" { inString.toggle(); continue }
            guard !inString else { continue }
            if c == "(" { depth += 1 }
            if c == ")" { depth -= 1; if depth == 0 { return text[..<i] } }
        }
        return text
    }
}

final class UsersTerminalTests: XCTestCase {
    func testConfirmReadsTheAnswerOnlyFromATerminal() throws {
        XCTAssertThrowsError(try UsersTerminal.confirm("Write?", yes: false, isTerminal: false, read: { XCTFail("read a pipe"); return "y" })) {
            XCTAssertTrue("\($0)".contains("--yes"), "\($0)")
            XCTAssertEqual(ExitKind.of($0), .usage)
        }
        XCTAssertTrue(try UsersTerminal.confirm("Write?", yes: true, isTerminal: false, read: { XCTFail("asked despite --yes"); return nil }))
        XCTAssertTrue(try UsersTerminal.confirm("Write?", yes: false, isTerminal: true, read: { "Y" }))
        XCTAssertFalse(try UsersTerminal.confirm("Write?", yes: false, isTerminal: true, read: { "" }))
        XCTAssertFalse(try UsersTerminal.confirm("Write?", yes: false, isTerminal: true, read: { nil }))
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

    func testHooksAnswerHelpAtATerminal() throws {
        for hook in Doctor.hookCommands {
            let text = try XCTUnwrap(CLIHelp.answer([hook, "--help"], isTerminal: true), hook)
            let usage = hook == AgentRules.command ? "keyling rules [--json]" : "keyling prompt-check | sandbox-hint | delete-guard"
            XCTAssertTrue(text.contains(usage), text)
            XCTAssertNil(CLIHelp.answer([hook], isTerminal: true), "a plain hook call runs the hook")
            XCTAssertNil(CLIHelp.answer([hook, "--help"], isTerminal: false), "a hook entry with a stray --help keeps guarding")
        }
        XCTAssertNotNil(CLIHelp.answer(["scan", "--help"], isTerminal: false))
        XCTAssertNil(CLIHelp.answer(["nope", "--help"], isTerminal: true))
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

    func testFirefoxCheck() {
        XCTAssertEqual(Doctor.firefoxCheck([]).state, .info)
        XCTAssertEqual(Doctor.firefoxCheck([101]).state, .ok)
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
