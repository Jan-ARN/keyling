@testable import Keyling
import XCTest

/// `keyling setup claude` in a fake home: never the real ~/.claude/settings.json.
final class ClaudeSetupTests: XCTestCase {
    private var home = ""
    /// Not under `.claude`: Keyling's sandbox refuses writes to any `.claude/settings.json`, and these
    /// tests also run inside it.
    private var settings: String { home + "/claude/settings.json" }
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("keyling-setup-\(UUID().uuidString)").path
        try fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        home = try XCTUnwrap(Doctor.resolvedPath(base))
        let binary = home + "/Applications/Keyling.app/Contents/MacOS/keyling"
        try fm.createDirectory(atPath: (binary as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: binary, contents: Data())
        try fm.createDirectory(atPath: home + "/.local/bin", withIntermediateDirectories: true)
        for name in ["keyling", ShellSandbox.executableName] {
            try fm.createSymbolicLink(atPath: home + "/.local/bin/" + name, withDestinationPath: binary)
        }
    }

    override func tearDownWithError() throws { try? fm.removeItem(atPath: home) }

    private func setup(_ mode: ClaudeSetup.Mode) throws -> [String] {
        let plan = try ClaudeSetup.prepare(settings: settings, home: home, mode: mode)
        if !plan.changes.isEmpty { try ClaudeSetup.write(plan, settings: settings) }
        return plan.changes
    }

    private var text: String { (try? String(contentsOfFile: settings, encoding: .utf8)) ?? "" }

    /// What doctor says about the result: the two agree on what a set-up mode is.
    private func assertDoctorAgrees(_ mode: ClaudeSetup.Mode, file: StaticString = #filePath, line: UInt = #line) {
        let data = fm.contents(atPath: settings)
        let object = Doctor.settingsObject(data)
        XCTAssertEqual(ClaudeSetup.currentMode(data), mode, file: file, line: line)
        let installed = home + "/Applications/Keyling.app/Contents/MacOS/keyling"
        let delete = Doctor.deleteHookCheck(object, home: home, installed: installed, resolve: Doctor.resolvedPath).state
        XCTAssertEqual(delete, mode == .off ? .fix : .ok, "delete hook", file: file, line: line)
        XCTAssertEqual(Doctor.promptHookInstalled(data) == true, mode != .off, "prompt hook", file: file, line: line)
        let prefix = (object?["env"] as? [String: Any])?[Doctor.shellPrefixKey] as? String
        let shell = Doctor.shellPrefixCheck(prefix, home: home, installed: installed, resolve: Doctor.resolvedPath, isSigned: { _ in true })
        XCTAssertEqual(shell.state, mode == .sandbox ? .ok : .info, "shell prefix", file: file, line: line)
        if mode == .sandbox {
            XCTAssertEqual(Doctor.sandboxHintCheck(object).state, .ok, file: file, line: line)
            XCTAssertEqual(Doctor.sessionBriefCheck(object).state, .ok, file: file, line: line)
        }
    }

    func testANewFileGetsSandboxModeAndASecondRunChangesNothing() throws {
        XCTAssertEqual(try setup(.sandbox).count, 6)
        assertDoctorAgrees(.sandbox)
        let first = text
        XCTAssertEqual(try setup(.sandbox), [], "idempotent")
        XCTAssertEqual(text, first)
        XCTAssertTrue(first.contains("\"\(home)/.local/bin/keyling-shell\""), first)
        XCTAssertTrue(first.contains(#"[{ "type": "command", "command": "~/.local/bin/keyling sandbox-hint", "timeout": 5 }]"#), first)
    }

    /// The edit adds and cuts; the user's own entries keep their bytes, spacing and order.
    func testKeepsEveryOtherByte() throws {
        let original = """
        {
            "model": "opus",
            "env": { "FOO": "1.50" },
            "hooks": {
                "PreToolUse": [
                    { "matcher": "Bash", "hooks": [{ "type": "command", "command": "~/bin/my-hook" }] }
                ],
                "Stop": []
            },
            "z": 1.0e3
        }

        """
        try fm.createDirectory(atPath: home + "/claude", withIntermediateDirectories: true)
        try original.write(toFile: settings, atomically: false, encoding: .utf8)
        _ = try setup(.sandbox)
        assertDoctorAgrees(.sandbox)
        let sandbox = text
        for kept in [#""model": "opus","#, #""FOO": "1.50""#, #"{ "matcher": "Bash", "hooks": [{ "type": "command", "command": "~/bin/my-hook" }] },"#,
                     #""Stop": []"#, #""z": 1.0e3"#] {
            XCTAssertTrue(sandbox.contains(kept), kept + "\n" + sandbox)
        }
        XCTAssertTrue(sandbox.contains("\n        \"PostToolUse\": ["), "the file's own 4-space indentation:\n" + sandbox)
        _ = try setup(.off)
        assertDoctorAgrees(.off)
        XCTAssertEqual(text, original, "off takes out exactly what sandbox put in")
    }

    func testSwitchingModes() throws {
        _ = try setup(.sandbox)
        let popup = try setup(.popup)
        XCTAssertEqual(popup.filter { $0.hasPrefix("-") }.count, 4, "\(popup)")
        XCTAssertTrue(popup.allSatisfy { $0.hasPrefix("-") }, "delete-guard and prompt-check stay")
        assertDoctorAgrees(.popup)
        XCTAssertEqual(try setup(.popup), [])
        _ = try setup(.sandbox)
        assertDoctorAgrees(.sandbox)
        _ = try setup(.off)
        assertDoctorAgrees(.off)
        XCTAssertEqual(text, "{}\n")
        _ = try setup(.popup)
        assertDoctorAgrees(.popup)
    }

    func testReplacesKeylingEntriesThatDoctorWouldFlagAndThePrefixSetAside() throws {
        try fm.createDirectory(atPath: home + "/claude", withIntermediateDirectories: true)
        try #"""
        {"env":{"KEYLING_SHELL_PREFIX_OFF":"/u/.local/bin/keyling-shell"},
         "hooks":{"PreToolUse":[{"matcher":"Write|Edit","hooks":[{"type":"command","command":"keyling delete-guard"}]}]}}
        """#.write(toFile: settings, atomically: false, encoding: .utf8)
        let changes = try setup(.sandbox)
        XCTAssertTrue(changes.contains { $0.hasPrefix("- env KEYLING_SHELL_PREFIX_OFF") }, "\(changes)")
        XCTAssertTrue(changes.contains("- PreToolUse (Write|Edit): keyling delete-guard"), "\(changes)")
        assertDoctorAgrees(.sandbox)
        XCTAssertFalse(text.contains(SandboxCLI.parkedKey))
    }

    /// A full path that no longer leads to the installed app (an old name, an old build) is
    /// replaced, so doctor does not flag what setup just kept.
    func testReplacesKeylingHooksThatLeadElsewhere() throws {
        try fm.createDirectory(atPath: home + "/claude", withIntermediateDirectories: true)
        let matcher = try XCTUnwrap(ClaudeSetup.deleteGuard.matcher)
        try """
        {"hooks":{"PreToolUse":[{"matcher":"\(matcher)","hooks":[{"type":"command","command":"~/.local/bin/devlogin delete-guard"}]}],
         "UserPromptSubmit":[{"hooks":[{"type":"command","command":"/old/build/keyling prompt-check"}]}]}}
        """.write(toFile: settings, atomically: false, encoding: .utf8)
        let changes = try setup(.popup)
        XCTAssertTrue(changes.contains("- PreToolUse (\(matcher)): ~/.local/bin/devlogin delete-guard"), "\(changes)")
        XCTAssertTrue(changes.contains("- UserPromptSubmit: /old/build/keyling prompt-check"), "\(changes)")
        assertDoctorAgrees(.popup)
        XCTAssertEqual(try setup(.popup), [])
    }

    func testRefusesAnotherShellPrefixLinksAndAMissingInstall() throws {
        try fm.createDirectory(atPath: home + "/claude", withIntermediateDirectories: true)
        try #"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"/usr/local/bin/other"}}"#.write(toFile: settings, atomically: false, encoding: .utf8)
        XCTAssertThrowsError(try setup(.sandbox))
        XCTAssertEqual(try setup(.popup).count, 2, "popup leaves the other prefix alone")
        XCTAssertTrue(text.contains("/usr/local/bin/other"))

        try fm.removeItem(atPath: settings)
        try fm.createSymbolicLink(atPath: settings, withDestinationPath: home + "/elsewhere.json")
        XCTAssertThrowsError(try setup(.popup))
        try fm.removeItem(atPath: settings)

        try fm.removeItem(atPath: home + "/.local/bin/" + ShellSandbox.executableName)
        XCTAssertThrowsError(try setup(.sandbox)) { XCTAssertTrue("\($0)".contains("keyling-shell"), "\($0)") }
        XCTAssertEqual(try setup(.popup).count, 2, "popup needs only the keyling link")
    }

    /// Dotfiles link settings.json, or the whole folder: setup edits the file the link leads to
    /// and leaves the link in place. A link that leads nowhere is refused.
    func testEditsTheFileALinkedSettingsLeadsTo() throws {
        let real = home + "/dotfiles/claude/settings.json"
        try fm.createDirectory(atPath: home + "/dotfiles/claude", withIntermediateDirectories: true)
        try #"{"theme":"dark"}"#.write(toFile: real, atomically: false, encoding: .utf8)
        try fm.createDirectory(atPath: home + "/claude", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: settings, withDestinationPath: real)
        let target = try XCTUnwrap(ClaudeSettings.editTarget(settings))
        XCTAssertEqual(target, real)
        try ClaudeSetup.write(ClaudeSetup.prepare(settings: target, home: home, mode: .popup), settings: target)
        XCTAssertEqual(Uninstall.kind(settings), .link, "the link stays")
        XCTAssertEqual(ClaudeSetup.currentMode(fm.contents(atPath: settings)), .popup)

        try fm.removeItem(atPath: home + "/claude")
        try fm.createSymbolicLink(atPath: home + "/claude", withDestinationPath: home + "/dotfiles/claude")
        XCTAssertEqual(ClaudeSettings.editTarget(settings), real, "a linked folder")
        try fm.removeItem(atPath: real)
        XCTAssertEqual(ClaudeSettings.editTarget(settings), real, "a missing file in a linked folder is made there")

        try fm.removeItem(atPath: home + "/claude")
        try fm.createDirectory(atPath: home + "/claude", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: settings, withDestinationPath: home + "/nowhere.json")
        XCTAssertNil(ClaudeSettings.editTarget(settings))
        try fm.removeItem(atPath: settings)
        XCTAssertEqual(ClaudeSettings.editTarget(settings), settings)
        try fm.removeItem(atPath: home + "/claude")
        XCTAssertEqual(ClaudeSettings.editTarget(settings), settings, "no folder yet")
    }

    func testInsertsIntoInlineAndEmptyContainers() throws {
        let plan = try ClaudeSetup.plan(Data(#"{"hooks":{"PreToolUse":[{"hooks":[{"command":"mine"}]}]},"env":{}}"#.utf8), mode: .popup, home: "/u")
        let edited = String(decoding: plan.edited, as: UTF8.self)
        XCTAssertTrue(edited.hasPrefix(#"{"hooks":{"PreToolUse":[{"hooks":[{"command":"mine"}]}, {"#), edited)
        XCTAssertTrue(edited.hasSuffix(#""env":{}}"#), edited)
        XCTAssertEqual(ClaudeSetup.currentMode(plan.edited), .popup)
        XCTAssertThrowsError(try ClaudeSetup.plan(Data(#"{"hooks":[]}"#.utf8), mode: .popup, home: "/u"))
        XCTAssertThrowsError(try ClaudeSetup.plan(Data("[]".utf8), mode: .popup, home: "/u"))
    }

    func testSetupWithoutATargetIsClaude() throws {
        XCTAssertEqual(try ClaudeSetup.mode(CommandArgs()), .sandbox)
        XCTAssertEqual(try ClaudeSetup.mode(CommandArgs(login: "setup", ["--mode", "popup"])), .popup)
        XCTAssertEqual(try ClaudeSetup.mode(CommandArgs(login: "setup", ["claude"])), .sandbox)
        XCTAssertThrowsError(try ClaudeSetup.mode(CommandArgs(login: "setup", ["cursor"])))
        XCTAssertThrowsError(try ClaudeSetup.mode(CommandArgs(login: "setup", ["--mode", "loud"])))
    }

    func testSandboxOnWorksTheFirstTime() throws {
        let out = try SandboxCLI.run(["on"], support: home, home: home, settings: settings, isUser: { true })
        XCTAssertTrue(out.contains("+ env CLAUDE_CODE_SHELL_PREFIX"), out)
        assertDoctorAgrees(.sandbox)
        _ = try SandboxCLI.run(["off"], support: home, home: home, settings: settings, isUser: { true })
        XCTAssertEqual(ClaudeSetup.currentMode(fm.contents(atPath: settings)), .popup)
        _ = try SandboxCLI.run(["on"], support: home, home: home, settings: settings, isUser: { true })
        assertDoctorAgrees(.sandbox)
    }
}

final class ClaudeCodeModeItemTests: XCTestCase {
    func testTitles() {
        let sandbox = ClaudeCodeModeItem.row(.sandbox, codeFolders: ["workspace", "src/a"])
        XCTAssertEqual([sandbox.title, sandbox.subtitle], ["Claude Code: Sandbox", "~/workspace, ~/src/a"])
        XCTAssertEqual(ClaudeCodeModeItem.row(.popup, codeFolders: ["workspace"]).title, "Claude Code: Popup Only")
        let off = ClaudeCodeModeItem.row(.off, codeFolders: ["workspace"])
        XCTAssertEqual([off.title, off.subtitle], ["Claude Code: Not Guarded", "Run keyling setup claude"])
        XCTAssertEqual(ClaudeSetup.currentMode(nil), .off)
        XCTAssertEqual(ClaudeSetup.currentMode(Data(#"{"env":{"KEYLING_SHELL_PREFIX_OFF":"/u/keyling-shell"}}"#.utf8)), .off)
    }
}
