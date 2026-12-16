import XCTest
@testable import Keyling

/// Runs in CI, unlike the ShellSandbox suite: no nested sandbox, no real home folder.
final class SandboxProfileTests: XCTestCase {
    private let home = "/Users/someone", support = "/Users/someone/Library/Application Support/Keyling"

    /// Some macOS versions' Seatbelt compares paths case-sensitively; the rules mustn't rely on either.
    func testProtectedWriteRulesIgnoreCase() throws {
        let rules = ShellSandbox.protectedWrites(home: home, support: support)
        let regexes = try rules.map { rule -> NSRegularExpression in
            let pattern = try XCTUnwrap(rule.range(of: #"(?<=#").*(?="\)$)"#, options: .regularExpression).map { String(rule[$0]) }, rule)
            return try NSRegularExpression(pattern: pattern)
        }
        for path in [home + "/.ZSHRC", home + "/.Claude/Settings.json", home + "/Library/launchagents/x.plist", home + "/workspace/a/.MCP.json",
                     home + "/workspace/a/.Git/Hooks/pre-commit", support.uppercased() + "/delete-passes/t"] {
            XCTAssertTrue(regexes.contains { $0.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil }, path)
        }
        XCTAssertFalse(regexes.contains { $0.firstMatch(in: home + "/.zshrc.bak", range: NSRange(location: 0, length: (home + "/.zshrc.bak").utf16.count)) != nil })
    }

    func testRebaseRunningCommandsIsNotPlain() throws {
        let repo = NSTemporaryDirectory() + "rebase-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: repo + "/.git", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: repo) }
        XCTAssertNotNil(ShellSandbox.plainGit("git rebase main", cwd: repo))
        for command in ["git rebase -x make main", "git rebase -xmake main", "git rebase -ix make main", "git rebase --exec=make main",
                        "git rebase --exe make main", "git rebase --ex=make main"] {
            XCTAssertNil(ShellSandbox.plainGit(command, cwd: repo), command)
        }
    }
}
