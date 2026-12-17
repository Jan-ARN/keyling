import XCTest
@testable import Keyling

final class SandboxCLITests: XCTestCase {
    private var dir: String!

    override func setUpWithError() throws {
        dir = DeleteGuard.canonical(NSTemporaryDirectory()) + "/sandbox-cli-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func run(_ args: String..., user: Bool = true) throws -> String {
        try SandboxCLI.run(args, support: dir, settings: dir + "/settings.json", isUser: { user })
    }

    func testOnlyTheUserCanFreeAFolder() throws {
        XCTAssertThrowsError(try run("allow", "src/generated", user: false))
        XCTAssertEqual(SandboxCLI.loadAllowed(support: dir), [])
        _ = try run("allow", "src/generated/")
        XCTAssertEqual(SandboxCLI.loadAllowed(support: dir), ["src/generated"])
        XCTAssertTrue(try run("list").contains("src/generated"))
        _ = try run("remove", "src/generated", user: false)
        XCTAssertEqual(SandboxCLI.loadAllowed(support: dir), [], "guarding more needs nobody")
    }

    func testSafetyFoldersAndOddNamesCannotBeFreed() {
        for name in [".git", "x/.claude", "../x", "/abs", "a|b", "a*", "src/.Husky"] {
            XCTAssertThrowsError(try run("allow", name), name)
        }
    }

    /// The profile and the hook agree on what an allowed name frees: below a project, never the project.
    func testAnAllowedNameIsFreeOnlyInsideAProject() {
        let home = "/Users/x", allowed = ["src/generated"]
        XCTAssertTrue(ShellSandbox.isFreeToDelete(home + "/workspace/app/src/generated/a.ts", home: home, codeFolders: ["workspace"], allowedNames: allowed))
        XCTAssertFalse(ShellSandbox.isFreeToDelete(home + "/workspace/app/src/generatedx", home: home, codeFolders: ["workspace"], allowedNames: allowed))
        XCTAssertFalse(ShellSandbox.isFreeToDelete(home + "/workspace/build", home: home, codeFolders: ["workspace"]), "a project named build")
        XCTAssertTrue(ShellSandbox.isFreeToDelete(home + "/workspace/build/node_modules", home: home, codeFolders: ["workspace"]))
        XCTAssertTrue(ShellSandbox.isFreeToDelete(home + "/Library/Developer/CoreSimulator/Devices/x", home: home, codeFolders: ["workspace"]))
        XCTAssertFalse(ShellSandbox.isFreeToDelete(home + "/Documents", home: home, codeFolders: ["workspace"]), "the popup is all there is")
        XCTAssertTrue(ShellSandbox.isFreeToDelete(home + "/.npm", home: home, codeFolders: ["workspace"]))
        XCTAssertFalse(ShellSandbox.isFreeToDelete(home + "/Library/Mail/x", home: home), "popup-only guards all of home")
    }

    /// The switch renames the key, so every other byte of the user's settings stays.
    func testOffAndOnKeepTheRestOfTheSettings() throws {
        let original = """
            {
              "env": { "FOO": "1", "CLAUDE_CODE_SHELL_PREFIX": "/Users/x/.local/bin/keyling-shell" },
              "hooks": {}
            }

            """
        try original.write(toFile: dir + "/settings.json", atomically: false, encoding: .utf8)
        XCTAssertThrowsError(try run("off", user: false))
        _ = try run("off")
        let off = try String(contentsOfFile: dir + "/settings.json", encoding: .utf8)
        XCTAssertEqual(off, original.replacingOccurrences(of: "CLAUDE_CODE_SHELL_PREFIX", with: SandboxCLI.parkedKey))
        XCTAssertTrue(try run("off").contains("already off"))
        _ = try run("on")
        XCTAssertEqual(try String(contentsOfFile: dir + "/settings.json", encoding: .utf8), original)
    }

    /// Dotfiles: the link stays, the file it leads to changes, and the output names that file.
    func testALinkedSettingsFileIsSwitchedWhereItLeads() throws {
        let real = dir + "/dotfiles/claude.json", link = dir + "/linked.json"
        try FileManager.default.createDirectory(atPath: dir + "/dotfiles", withIntermediateDirectories: true)
        try #"{ "env": { "CLAUDE_CODE_SHELL_PREFIX": "/x/keyling-shell" } }"#.write(toFile: real, atomically: false, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        let out = try SandboxCLI.run(["off"], support: dir, home: dir, settings: link, isUser: { true })
        XCTAssertTrue(out.contains("~/dotfiles/claude.json"), out)
        XCTAssertEqual(Uninstall.kind(link), .link)
        XCTAssertTrue(try String(contentsOfFile: real, encoding: .utf8).contains(SandboxCLI.parkedKey))
        try FileManager.default.removeItem(atPath: real)
        XCTAssertThrowsError(try SandboxCLI.run(["on"], support: dir, home: dir, settings: link, isUser: { true }))
    }
}
