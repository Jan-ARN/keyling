@testable import Keyling
import XCTest

final class ClaudeSettingsUninstallTests: XCTestCase {
    private func edited(_ text: String) -> String? {
        guard case .edited(let data)? = ClaudeSettings.removingKeyling(Data(text.utf8)) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func testRemovesOnlyKeylingAndKeepsEveryOtherByte() {
        let before = """
        {
          "model": "opus",
          "env": { "CLAUDE_CODE_SHELL_PREFIX": "/Users/x/.local/bin/keyling-shell", "FOO": "1.50" },
          "hooks": {
            "PreToolUse": [
              { "matcher": "Bash|Write|Edit|MultiEdit|NotebookEdit",
                "hooks": [{ "type": "command", "command": "~/.local/bin/keyling delete-guard" }] },
              { "matcher": "Bash",
                "hooks": [{ "type": "command", "command": "~/bin/my-hook" },
                          { "type": "command", "command": "\\"/Users/x/.local/bin/keyling\\" sandbox-hint" }] }
            ],
            "UserPromptSubmit": [
              { "hooks": [{ "type": "command", "command": "/Users/x/.local/bin/devlogin prompt-check" }] }
            ]
          },
          "permissions": { "allow": [], "deny": ["Read(~/.ssh/**)"] },
          "z": 1.0e3
        }
        """
        let after = """
        {
          "model": "opus",
          "env": { "FOO": "1.50" },
          "hooks": {
            "PreToolUse": [
              { "matcher": "Bash",
                "hooks": [{ "type": "command", "command": "~/bin/my-hook" }] }
            ]
          },
          "permissions": { "allow": [], "deny": ["Read(~/.ssh/**)"] },
          "z": 1.0e3
        }
        """
        XCTAssertEqual(edited(before), after)
    }

    func testDropsContainersKeylingFilledAloneButNotEmptyOnesItFound() {
        let before = #"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"/u/.local/bin/keyling-shell"},"hooks":{"PreToolUse":[{"hooks":[{"command":"keyling delete-guard"}]}]},"mcp":{},"list":[]}"#
        XCTAssertEqual(edited(before), #"{"mcp":{},"list":[]}"#)
        XCTAssertEqual(edited(#"{"hooks":{"Stop":[]},"env":{"CLAUDE_CODE_SHELL_PREFIX":"/a/keyling-shell"}}"#), #"{"hooks":{"Stop":[]}}"#)
    }

    func testLeavesLookalikesAlone() {
        let others = [
            #"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"/usr/local/bin/other-shell"}}"#,
            #"{"hooks":{"PreToolUse":[{"hooks":[{"command":"echo keyling delete-guard"}]}]}}"#,
            #"{"hooks":{"PreToolUse":[{"hooks":[{"command":"/x/keyling scan"}]}]}}"#,
            #"{"note":"keyling delete-guard","hooks":{}}"#,
        ]
        for text in others { XCTAssertEqual(ClaudeSettings.removingKeyling(Data(text.utf8)), .unchanged, text) }
        XCTAssertNil(ClaudeSettings.removingKeyling(Data("not json".utf8)))
        XCTAssertNil(ClaudeSettings.removingKeyling(Data("[1]".utf8)))
    }
}

final class UninstallPlanTests: XCTestCase {
    private var home = ""
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("keyling-uninstall-\(UUID().uuidString)").path
        try fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        // /var is a link to /private/var: the plan wants a home with no links in it, as main passes.
        home = try XCTUnwrap(Doctor.resolvedPath(base))
    }

    override func tearDownWithError() throws { try? fm.removeItem(atPath: home) }

    private func make(_ relative: String, _ text: String? = nil) throws {
        let path = home + "/" + relative
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if let text { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) } else {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
    }

    private func link(_ relative: String, to target: String) throws {
        try fm.createDirectory(atPath: (home + "/" + relative as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home + "/" + relative, withDestinationPath: target)
    }

    private func installed() throws {
        let binary = home + "/Applications/Keyling.app/Contents/MacOS/keyling"
        try make("Applications/Keyling.app/Contents/MacOS/keyling", "binary")
        for name in ["keyling", "keyling-shell", "devlogin"] { try link(".local/bin/" + name, to: binary) }
        try make(".local/bin/gh", "#!/bin/sh\n# gh through Keyling.\nexec \(binary) exec gh -- \"$@\"\n")
        try make(".claude/settings.json", #"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"\#(home)/.local/bin/keyling-shell"},"theme":"dark"}"#)
        try make("Library/Application Support/Keyling/gh/config.yml", "http_unix_socket: x")
        try make("Library/Application Support/Keyling/watch-settings.json", "{}")
        try make("Library/Logs/Keyling/secrets.log", "log")
        try make("Library/Caches/Keyling/pasteboard-sha256", "hash")
    }

    private let noSystem = Uninstall.System(unregisterLoginItem: { XCTFail("no login item in the plan") },
                                            deleteKeychainItems: { _ in XCTFail("no keychain without --purge") })

    func testDefaultKeepsDataAndRemovesTheRest() throws {
        try installed()
        let steps = try Uninstall.plan(home: home, purge: false, loginItemRegistered: false)
        XCTAssertEqual(steps.first, .claudeSettings(home + "/.claude/settings.json"), "settings go before the binary they name")
        XCTAssertFalse(steps.contains { if case .keychain = $0 { true } else { false } })
        let (lines, ok) = Uninstall.perform(steps, home: home, system: noSystem)
        XCTAssertTrue(ok, lines.joined(separator: "\n"))
        for gone in [".local/bin/keyling", ".local/bin/keyling-shell", ".local/bin/devlogin", ".local/bin/gh", "Applications/Keyling.app",
                     "Library/Application Support/Keyling/gh", "Library/Caches/Keyling"] {
            XCTAssertEqual(Uninstall.kind(home + "/" + gone), .missing, gone)
        }
        for kept in ["Library/Application Support/Keyling/watch-settings.json", "Library/Logs/Keyling/secrets.log"] {
            XCTAssertEqual(Uninstall.kind(home + "/" + kept), .file, kept)
        }
        XCTAssertEqual(try String(contentsOfFile: home + "/.claude/settings.json", encoding: .utf8), #"{"theme":"dark"}"#)
    }

    func testPurgeAlsoRemovesDataAndKeychainServices() throws {
        try installed()
        var services: [String] = []
        var unregistered = false
        let system = Uninstall.System(unregisterLoginItem: { unregistered = true },
                                      deleteKeychainItems: { services.append($0) })
        let steps = try Uninstall.plan(home: home, purge: true, loginItemRegistered: true)
        XCTAssertEqual(steps.first, .loginItem)
        XCTAssertTrue(Uninstall.perform(steps, home: home, system: system).ok)
        XCTAssertTrue(unregistered)
        XCTAssertEqual(services, ["dev-login", "keyling-login", "keyling-login-hidden", "dev-login-secret", "keyling-discord-alert"])
        for gone in ["Library/Application Support/Keyling", "Library/Logs/Keyling"] {
            XCTAssertEqual(Uninstall.kind(home + "/" + gone), .missing, gone)
        }
    }

    func testNeverDeletesThroughALinkThatLeadsElsewhere() throws {
        try make("elsewhere/precious.txt", "keep")
        try make("elsewhere/real-keyling", "someone else's")
        try link("Library/Application Support/Keyling", to: home + "/elsewhere")
        try link("Library/Caches", to: home + "/elsewhere")
        try link(".local/bin/keyling", to: home + "/elsewhere/real-keyling")
        try make(".local/bin/gh", "#!/bin/sh\nexport X=1\nexec /x/Keyling.app/Contents/MacOS/keyling exec gh -- \"$@\"\n")

        let steps = try Uninstall.plan(home: home, purge: true, loginItemRegistered: false)
        let removals = steps.filter { if case .skip = $0 { false } else if case .keychain = $0 { false } else { true } }
        XCTAssertEqual(removals, [], "only skips and keychain steps")
        XCTAssertTrue(steps.contains(.keychain(service: DiscordWebhookStore.service)), "the alert webhook goes too")
        XCTAssertTrue(steps.contains(.skip(home + "/.local/bin/keyling", "leads to \(home)/elsewhere/real-keyling, not Keyling")))
        _ = Uninstall.perform(steps, home: home, system: Uninstall.System(unregisterLoginItem: {}, deleteKeychainItems: { _ in }))
        XCTAssertEqual(try String(contentsOfFile: home + "/elsewhere/precious.txt", encoding: .utf8), "keep")
        XCTAssertEqual(Uninstall.kind(home + "/.local/bin/gh"), .file, "a wrapper with extra lines is the user's")
    }

    /// Not under `.claude`: Keyling's sandbox refuses writes to any `.claude/settings.json`.
    func testLinkedSettingsAreEditedWhereTheyLeadAndForeignBrokenOnesSkipped() throws {
        let settings = home + "/claude/settings.json", real = home + "/dotfiles/settings.json"
        func plan() throws -> [Uninstall.Step] {
            try Uninstall.plan(home: home, purge: false, loginItemRegistered: false, settings: settings)
        }
        try make("dotfiles/settings.json", #"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"/u/.local/bin/keyling-shell"},"theme":"dark"}"#)
        try link("claude/settings.json", to: real)
        let steps = try plan()
        XCTAssertEqual(steps, [.claudeSettings(real)])
        XCTAssertTrue(steps[0].text(home: home).contains("~/dotfiles/settings.json"), steps[0].text(home: home))
        XCTAssertTrue(Uninstall.perform(steps, home: home, system: noSystem).ok)
        XCTAssertEqual(try String(contentsOfFile: real, encoding: .utf8), #"{"theme":"dark"}"#)
        XCTAssertEqual(Uninstall.kind(settings), .link, "the link stays")
        XCTAssertEqual(try plan(), [], "a linked file without Keyling's entries needs no edit")

        try Data("theme = dark".utf8).write(to: URL(fileURLWithPath: real))
        XCTAssertEqual(try plan(), [.skip(settings, "not JSON and names nothing of Keyling's; left as it is")])
        try Data(#"{"env":{"CLAUDE_CODE_SHELL_PREFIX":"/u/.local/bin/keyling-shell""#.utf8).write(to: URL(fileURLWithPath: real))
        XCTAssertThrowsError(try plan(), "a broken file that names Keyling would point Bash at a removed binary once fixed") {
            XCTAssertEqual(($0 as? CLIError)?.kind, .needsUser)
        }
        try fm.removeItem(atPath: real)
        XCTAssertThrowsError(try plan(), "a link that leads nowhere")
    }

    func testALinkSwappedAfterThePlanIsLeftAlone() throws {
        try installed()
        let steps = try Uninstall.plan(home: home, purge: false, loginItemRegistered: false)
        try fm.removeItem(atPath: home + "/Applications/Keyling.app")
        try make("elsewhere/keep", "keep")
        try link("Applications/Keyling.app", to: home + "/elsewhere")
        let (lines, ok) = Uninstall.perform(steps, home: home, system: noSystem)
        XCTAssertFalse(ok)
        XCTAssertTrue(lines.contains { $0.hasPrefix("FAILED ~/Applications/Keyling.app") }, lines.joined(separator: "\n"))
        XCTAssertEqual(Uninstall.kind(home + "/elsewhere/keep"), .file)
    }

    func testAFailedSettingsEditStopsBeforeTheBinaryGoes() throws {
        try installed()
        let steps = try Uninstall.plan(home: home, purge: false, loginItemRegistered: false)
        try fm.removeItem(atPath: home + "/.claude/settings.json")
        try fm.createDirectory(atPath: home + "/.claude/settings.json", withIntermediateDirectories: true)
        let (_, ok) = Uninstall.perform(steps, home: home, system: noSystem)
        XCTAssertFalse(ok)
        XCTAssertEqual(Uninstall.kind(home + "/.local/bin/keyling-shell"), .link)
        XCTAssertEqual(Uninstall.kind(home + "/Applications/Keyling.app"), .folder)
    }

    func testGhWrapperShape() {
        XCTAssertTrue(Uninstall.isGhWrapper("#!/bin/sh\nexec /Users/x/Applications/Keyling.app/Contents/MacOS/keyling exec gh -- \"$@\"\n"))
        XCTAssertFalse(Uninstall.isGhWrapper("#!/bin/sh\nexec /opt/homebrew/bin/gh \"$@\"\n"))
        XCTAssertFalse(Uninstall.isGhWrapper("#!/bin/sh\nrm -rf ~\nexec /a/Keyling.app/Contents/MacOS/keyling exec gh -- \"$@\"\n"))
    }
}
