@testable import Keyling
import XCTest

/// `keyling setup claude` in a fake home: never the real ~/.claude/settings.json.
final class ClaudeSetupTests: XCTestCase {
    private var home = ""
    /// Not under `.claude`: Keyling's guard asks before writes to any `.claude/settings.json`.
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
        try fm.createSymbolicLink(atPath: home + "/.local/bin/keyling", withDestinationPath: binary)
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
        XCTAssertNil(Doctor.oldSandboxCheck(object), "old sandbox", file: file, line: line)
    }

    func testANewFileGetsBothHooksAndASecondRunChangesNothing() throws {
        XCTAssertEqual(try setup(.on).count, 2)
        assertDoctorAgrees(.on)
        let first = text
        XCTAssertEqual(try setup(.on), [], "idempotent")
        XCTAssertEqual(text, first)
        XCTAssertTrue(first.contains("Read|Grep|Glob"), first)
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
        _ = try setup(.on)
        assertDoctorAgrees(.on)
        let sandbox = text
        for kept in [#""model": "opus","#, #""FOO": "1.50""#, #"{ "matcher": "Bash", "hooks": [{ "type": "command", "command": "~/bin/my-hook" }] },"#,
                     #""Stop": []"#, #""z": 1.0e3"#] {
            XCTAssertTrue(sandbox.contains(kept), kept + "\n" + sandbox)
        }
        XCTAssertTrue(sandbox.contains("\n        \"UserPromptSubmit\": ["), "the file's own 4-space indentation:\n" + sandbox)
        _ = try setup(.off)
        assertDoctorAgrees(.off)
        XCTAssertEqual(text, original, "off takes out exactly what on put in")
    }

    func testSwitchingModes() throws {
        _ = try setup(.on)
        _ = try setup(.off)
        assertDoctorAgrees(.off)
        XCTAssertEqual(text, "{}\n")
        _ = try setup(.on)
        assertDoctorAgrees(.on)
    }

    /// What older versions wrote for sandbox mode goes, in either mode.
    func testTakesOutTheOldShellSandbox() throws {
        try fm.createDirectory(atPath: home + "/claude", withIntermediateDirectories: true)
        try #"""
        {"env":{"CLAUDE_CODE_SHELL_PREFIX":"/u/.local/bin/keyling-shell","KEYLING_SHELL_PREFIX_OFF":"/u/.local/bin/keyling-shell"},
         "hooks":{"PreToolUse":[{"matcher":"Write|Edit","hooks":[{"type":"command","command":"keyling delete-guard"}]}],
          "PostToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"~/.local/bin/keyling sandbox-hint"}]}],
          "SessionStart":[{"hooks":[{"type":"command","command":"~/.local/bin/keyling rules --brief"}]}]}}
        """#.write(toFile: settings, atomically: false, encoding: .utf8)
        let changes = try setup(.on)
        XCTAssertTrue(changes.contains { $0.hasPrefix("- env CLAUDE_CODE_SHELL_PREFIX") }, "\(changes)")
        XCTAssertTrue(changes.contains { $0.hasPrefix("- env KEYLING_SHELL_PREFIX_OFF") }, "\(changes)")
        XCTAssertTrue(changes.contains("- PreToolUse (Write|Edit): keyling delete-guard"), "\(changes)")
        XCTAssertTrue(changes.contains { $0.contains("sandbox-hint") }, "\(changes)")
        XCTAssertTrue(changes.contains { $0.contains("rules --brief") }, "\(changes)")
        assertDoctorAgrees(.on)
        XCTAssertFalse(text.contains("keyling-shell"))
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
        let changes = try setup(.on)
        XCTAssertTrue(changes.contains("- PreToolUse (\(matcher)): ~/.local/bin/devlogin delete-guard"), "\(changes)")
        XCTAssertTrue(changes.contains("- UserPromptSubmit: /old/build/keyling prompt-check"), "\(changes)")
        assertDoctorAgrees(.on)
        XCTAssertEqual(try setup(.on), [])
    }

    func testKeepsAnotherShellPrefixAndRefusesLinksAndAMissingInstall() throws {
        try fm.createDirectory(atPath: home + "/claude", withIntermediateDirectories: true)
        try #"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"/usr/local/bin/other"}}"#.write(toFile: settings, atomically: false, encoding: .utf8)
        XCTAssertEqual(try setup(.on).count, 2)
        XCTAssertTrue(text.contains("/usr/local/bin/other"))

        try fm.removeItem(atPath: settings)
        try fm.createSymbolicLink(atPath: settings, withDestinationPath: home + "/elsewhere.json")
        XCTAssertThrowsError(try setup(.on))
        try fm.removeItem(atPath: settings)

        try fm.removeItem(atPath: home + "/.local/bin/keyling")
        XCTAssertThrowsError(try setup(.on)) { XCTAssertTrue("\($0)".contains("build.sh install"), "\($0)") }
        XCTAssertEqual(try setup(.off), [])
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
        try ClaudeSetup.write(ClaudeSetup.prepare(settings: target, home: home, mode: .on), settings: target)
        XCTAssertEqual(Uninstall.kind(settings), .link, "the link stays")
        XCTAssertEqual(ClaudeSetup.currentMode(fm.contents(atPath: settings)), .on)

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
        let plan = try ClaudeSetup.plan(Data(#"{"hooks":{"PreToolUse":[{"hooks":[{"command":"mine"}]}]},"env":{}}"#.utf8), mode: .on, home: "/u")
        let edited = String(decoding: plan.edited, as: UTF8.self)
        XCTAssertTrue(edited.hasPrefix(#"{"hooks":{"PreToolUse":[{"hooks":[{"command":"mine"}]}, {"#), edited)
        XCTAssertTrue(edited.hasSuffix(#""env":{}}"#), edited)
        XCTAssertEqual(ClaudeSetup.currentMode(plan.edited), .on)
        XCTAssertThrowsError(try ClaudeSetup.plan(Data(#"{"hooks":[]}"#.utf8), mode: .on, home: "/u"))
        XCTAssertThrowsError(try ClaudeSetup.plan(Data("[]".utf8), mode: .on, home: "/u"))
    }

    func testSetupWithoutATargetIsClaude() throws {
        XCTAssertEqual(try ClaudeSetup.mode(CommandArgs()), .on)
        XCTAssertEqual(try ClaudeSetup.mode(CommandArgs(login: "setup", ["--mode", "popup"])), .on, "the old modes mean on")
        XCTAssertEqual(try ClaudeSetup.mode(CommandArgs(login: "setup", ["--mode", "sandbox"])), .on)
        XCTAssertEqual(try ClaudeSetup.mode(CommandArgs(login: "setup", ["claude", "--mode", "off"])), .off)
        XCTAssertThrowsError(try ClaudeSetup.mode(CommandArgs(login: "setup", ["cursor"])))
        XCTAssertThrowsError(try ClaudeSetup.mode(CommandArgs(login: "setup", ["--mode", "loud"])))
    }
}

final class ClaudeCodeModeItemTests: XCTestCase {
    func testTitles() {
        let on = ClaudeCodeModeItem.row(.on, codeFolders: ["workspace", "src/a"])
        XCTAssertEqual([on.title, on.subtitle], ["Claude Code: Guarded", "~/workspace, ~/src/a"])
        let off = ClaudeCodeModeItem.row(.off, codeFolders: ["workspace"])
        XCTAssertEqual([off.title, off.subtitle], ["Claude Code: Not Guarded", "Run keyling setup claude"])
        XCTAssertEqual(ClaudeSetup.currentMode(nil), .off)
        XCTAssertEqual(ClaudeSetup.currentMode(Data(#"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"/u/keyling-shell"}}"#.utf8)), .off)
    }
}
