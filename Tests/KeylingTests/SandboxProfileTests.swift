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
                        ShellSandbox.profile(home: home, support: support, secretReadExceptions: [], hook: true)] {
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
        let fake = "/private/var/folders/ab/T/keyling-uninstall-1/.claude/settings.json"
        XCTAssertFalse(regexes.contains { $0.firstMatch(in: fake, range: NSRange(fake.startIndex..., in: fake)) != nil }, "a test's fake home")
    }

    /// Tests build fake homes in the temp folder; their `.claude/settings.json` configures nothing.
    func testSafetyFilesCountOnlyUnderHome() {
        for path in [home + "/.claude/settings.json", home + "/workspace/a/.claude/settings.local.json", home + "/workspace/a/.mcp.json",
                     home + "/workspace/a/.git/hooks/pre-push", home + "/x/.husky/pre-commit"] {
            XCTAssertTrue(ShellSandbox.isProtected(path, home: home, support: support), path)
        }
        for path in ["/private/var/folders/ab/T/fake-home/.claude/settings.json", "/private/tmp/claude-501/s/.mcp.json",
                     "/Users/someone2/.claude/settings.json", "/tmp/r/.git/hooks/pre-commit"] {
            XCTAssertFalse(ShellSandbox.isProtected(path, home: home, support: support), path)
        }
    }

    /// APFS takes `.git/objects/AB/CD…` for the lowercase object, so the history rules must too.
    func testGitHistoryRulesIgnoreCase() {
        for path in ["/r/.git/objects/AB/CDEF0123", "/r/.GIT/Objects/ab/cdef0123", "/r/.git/objects/pack/pack-ABCDEF.pack",
                     "/r/.git/modules/m/objects/Ab/cd"] {
            XCTAssertTrue(ShellSandbox.gitHistory.contains { path.range(of: SecretReads.caseless($0), options: .regularExpression) != nil }, path)
        }
    }

    /// Dotfiles: `~/.zshrc` or `~/.claude` linking into a repo. The kernel checks
    /// the path a write lands on, so the link's target must be protected too.
    func testSafetyFilesThatAreLinksProtectTheirTarget() throws {
        let root = DeleteGuard.canonical(NSTemporaryDirectory()) + "/links-\(UUID().uuidString)"
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        let home = root + "/home", dotfiles = root + "/dotfiles"
        let fm = FileManager.default
        try fm.createDirectory(atPath: home, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: dotfiles + "/claude/hooks", withIntermediateDirectories: true)
        fm.createFile(atPath: dotfiles + "/zshrc", contents: Data("x".utf8))
        fm.createFile(atPath: dotfiles + "/claude/settings.json", contents: Data("{}".utf8))
        try fm.createSymbolicLink(atPath: home + "/.zshrc", withDestinationPath: dotfiles + "/zshrc")
        try fm.createSymbolicLink(atPath: home + "/.claude", withDestinationPath: dotfiles + "/claude")
        let support = home + "/Library/Application Support/Keyling"
        // Not there yet: creating it goes through the linked folder too.
        for path in [dotfiles + "/zshrc", dotfiles + "/claude/hooks/pre.sh", dotfiles + "/claude/settings.json",
                     dotfiles + "/claude/settings.local.json", dotfiles + "/claude/plugins/x/hook.sh"] {
            XCTAssertTrue(ShellSandbox.isProtected(path, home: home, support: support), path)
            let rules = ShellSandbox.protectedWrites(home: home, support: support)
            XCTAssertTrue(rules.contains { rule in
                guard let r = rule.range(of: #"(?<=#").*(?="\)$)"#, options: .regularExpression) else { return false }
                return path.range(of: String(rule[r]), options: .regularExpression) != nil
            }, path)
        }
        XCTAssertFalse(ShellSandbox.isProtected(dotfiles + "/claude/other.json", home: home, support: support))
    }

    private func tempRepo() throws -> String {
        let repo = DeleteGuard.canonical(NSTemporaryDirectory()) + "/plain-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: repo + "/.git", withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: repo) }
        return repo
    }

    func testFlagsThatDontForceKeepGitPlain() throws {
        let repo = try tempRepo()
        for command in ["git switch -c fix origin/main", "git cherry-pick -x abc", "git --no-pager checkout main", "git -P -C . pull",
                        "git checkout -f main", "git switch --discard-changes main", "git stash -u"] {
            XCTAssertEqual(ShellSandbox.plainGit(command, cwd: repo)?.repo, repo, command)
        }
        XCTAssertNil(ShellSandbox.plainGit("git checkout -f -- src", cwd: repo))
        XCTAssertNil(ShellSandbox.plainGit("git --git-dir=x checkout main", cwd: repo))
    }

    /// Refused before it runs, so the sandbox doesn't stop git half-way.
    func testGitThatCanOnlyFailHalfWayIsRefusedFirst() {
        for command in ["git -c core.fsmonitor=x pull", "git --no-pager pull | sh", "npm test && git --no-pager merge x",
                        "git --work-tree=/tmp checkout main"] {
            XCTAssertTrue(ShellSandbox.needsPlainGit(command), command)
        }
        for command in ["git -c user.name=x commit -m y && npm test", "git --no-pager log | head", "git checkout -b fix && npm i",
                        "npm i && git switch -c fix"] {
            XCTAssertFalse(ShellSandbox.needsPlainGit(command), command)
        }
    }

    func testOtherProgramsMayFollowTheGitCommands() throws {
        let repo = try tempRepo()
        for command in ["git pull && npm install", "git stash && git pull && npm i 2>&1 | tail -3", "git checkout -b x && make",
                        "cd \(repo) && git pull --rebase && cd web && npm ci"] {
            XCTAssertFalse(ShellSandbox.needsPlainGit(command), command)
            XCTAssertEqual(ShellSandbox.plainGit(command, cwd: repo)?.repo, repo, command)
        }
        XCTAssertEqual(ShellSandbox.plainGit("git pull && npm install", cwd: repo)?.runsOtherPrograms, true)
        XCTAssertEqual(ShellSandbox.plainGit("git pull && git log | head", cwd: repo)?.runsOtherPrograms, false)
        for command in ["npm i && git pull", "git pull; npm i", "git pull || npm i", "git pull && npm i; git merge x"] {
            XCTAssertTrue(ShellSandbox.needsPlainGit(command), command)
            XCTAssertNil(ShellSandbox.plainGit(command, cwd: repo), command)
        }
    }

    func testWhatAStashSavesAndACommitCovers() throws {
        let repo = try tempRepo()
        let plain = { (command: String) in ShellSandbox.plainGit(command, cwd: repo) }
        XCTAssertEqual(plain("git stash")?.stashes, .changes)
        XCTAssertEqual(plain("git stash push -u -m wip")?.stashes, .untrackedToo)
        XCTAssertEqual(plain("git stash --all")?.stashes, .ignoredToo)
        XCTAssertNil(plain("git stash pop")?.stashes, "pop saves nothing")
        XCTAssertNil(plain("git stash apply && git checkout main")?.stashes)
        XCTAssertEqual(plain("git add -A && git commit -m x && git checkout main")?.commitsFirst, .allWithNewFiles)
        XCTAssertEqual(plain("git add . && git commit -m x && git checkout main")?.commitsFirst, .allWithNewFiles)
        XCTAssertEqual(plain("git add -u && git commit -m x && git checkout main")?.commitsFirst, .all)
        XCTAssertEqual(plain("git add src && git commit -m x && git checkout main")?.commitsFirst, .staged)
        XCTAssertEqual(plain("git add -A; git commit -m x && git checkout main")?.commitsFirst, nil, "the commit may have run alone")
        XCTAssertEqual(plain("git add -A && git status; git commit -m x && git checkout main")?.commitsFirst, nil)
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
