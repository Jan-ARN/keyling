import XCTest
@testable import Keyling

/// Runs in CI, unlike the ShellSandbox suite: no nested sandbox, no real home folder.
final class SandboxProfileTests: XCTestCase {
    private let home = "/Users/someone", support = "/Users/someone/Library/Application Support/Keyling"

    /// sandbox-exec refuses a profile it can't parse, and keyling-shell then runs nothing.
    func testTheFullProfileCompiles() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["KEYLING_SANDBOX"] == "1", "sandboxes can't nest")
        let git = ShellSandbox.GitAllowance(repo: home + "/workspace/app", keep: [home + "/workspace/app/new.rs", home + "/workspace/app/src/"])
        for profile in [ShellSandbox.profile(home: home, support: support, allowed: [home + "/x"], writes: [home + "/workspace/app/.mcp.json"],
                                             git: git, secretReadExceptions: [home + "/workspace/app/.env"]),
                        ShellSandbox.profile(home: home, support: support, secretReadExceptions: [], hook: true, protectsRepoConfig: false)] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            p.arguments = ["-p", profile, "/usr/bin/true"]
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
        }
    }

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

    func testOnlyAPlainCloneOrInitMayWriteRepoConfig() {
        for command in ["git clone https://x/y.git", "cd /tmp && git init -q n", "git clone -q --depth 1 https://x/y.git z"] {
            XCTAssertTrue(ShellSandbox.createsRepoPlainly(command), command)
        }
        for command in ["git init && git config core.hooksPath x", "git clone -c core.hooksPath=x https://x/y.git",
                        "git clone --config=core.fsmonitor=x u", "git clone -qc a=b u", "git init --template=/tmp/t", "git init --separate-git-dir=/tmp/x",
                        "git -c a=b init", "git remote add o u", "cd a && cd b && git init", "git init; echo > .git/config", ""] {
            XCTAssertFalse(ShellSandbox.createsRepoPlainly(command), command)
        }
    }
}
