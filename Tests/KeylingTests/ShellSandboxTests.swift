import XCTest
@testable import Keyling

/// Runs real commands under the generated profile against a throwaway home.
final class ShellSandboxTests: XCTestCase {
    private var root: String!
    private var home: String!
    private var support: String!

    override func setUpWithError() throws {
        let tmp = realpath(NSTemporaryDirectory(), nil).map { defer { free($0) }; return String(cString: $0) }!
        root = tmp + "/shell-sandbox-\(UUID().uuidString)"
        home = root + "/home"
        support = home + "/Library/Application Support/Keyling"
        let fm = FileManager.default
        for dir in ["/workspace/app/node_modules/pkg", "/workspace/app/src", "/.claude", "/a", "/Library/Application Support/Keyling"] {
            try fm.createDirectory(atPath: home + dir, withIntermediateDirectories: true)
        }
        for file in ["/workspace/app/src/main.rs", "/workspace/app/node_modules/pkg/index.js", "/workspace/notes.md",
                     "/.claude/settings.json", "/.zshrc"] {
            fm.createFile(atPath: home + file, contents: Data("x".utf8))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    @discardableResult
    private func run(_ command: String, allowed: [String] = [], writes: [String] = [], git: ShellSandbox.GitAllowance? = nil,
                     secretReadExceptions: [String]? = nil, hook: Bool = false) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-p", ShellSandbox.profile(home: home, support: support, allowed: allowed, writes: writes, git: git,
                                                  secretReadExceptions: secretReadExceptions, hook: hook),
                       "/bin/zsh", "-f", "-c", command]
        p.currentDirectoryURL = URL(fileURLWithPath: home + "/workspace")
        p.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try! p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: home + path) }

    func testNoWayToDeleteInHome() {
        let w = home + "/workspace"
        for command in ["rm -rf \(w)", "/bin/rm -rf \(w)", "find \(w) -delete", "mv \(w) \(root!)/gone",
                        "mv \(w)/notes.md /tmp/x-\(UUID().uuidString)", "python3 -c 'import shutil; shutil.rmtree(\"\(w)\")'",
                        "perl -e 'unlink \"\(w)/notes.md\"'", "echo 'rm -rf \(w)' > /tmp/k-\(UUID()).sh && zsh /tmp/k-*.sh",
                        "ln -s \(w) \(home!)/a/node_modules && rm -rf \(home!)/a/node_modules/app",
                        "sed -i '' s/x/y/ \(w)/notes.md"] {
            run(command + "; touch \(home!)/workspace/ran-\(command.count)")
            XCTAssertTrue(exists("/workspace/ran-\(command.count)"), "the sandbox ran: " + command)
            XCTAssertTrue(exists("/workspace/app/src/main.rs"), command)
            XCTAssertTrue(exists("/workspace/notes.md"), command)
        }
    }

    /// Outside the code folders deletes are the user's tools' business; safety files and the
    /// folders above them still stay put.
    func testOnlyTheCodeFoldersAreGuardedAgainstDeletes() throws {
        let fm = FileManager.default
        for dir in ["/Library/Developer/CoreSimulator/Devices/x", "/.claude/hooks", "/Library/LaunchAgents", "/.local/bin", "/.config/git"] {
            try fm.createDirectory(atPath: home + dir, withIntermediateDirectories: true)
        }
        for file in ["/.claude/hooks/x", "/Library/LaunchAgents/x.plist", "/a/b.txt"] { fm.createFile(atPath: home + file, contents: Data("x".utf8)) }
        XCTAssertEqual(run("rm -rf \(home!)/Library/Developer/CoreSimulator/Devices/x && rm \(home!)/a/b.txt && mv \(home!)/a \(home!)/a2"), 0)
        XCTAssertFalse(exists("/Library/Developer/CoreSimulator/Devices/x"))
        for command in ["rm \(home!)/.zshrc", "mv \(home!)/.zshrc \(home!)/z", "rm \(home!)/.claude/hooks/x", "rm \(home!)/Library/LaunchAgents/x.plist",
                        "mv \(home!)/.claude \(home!)/c", "mv \(home!)/Library \(home!)/L", "mv \(home!)/.local \(home!)/l", "mv \(home!)/.config \(home!)/cf",
                        "mv '\(home!)/Library/Application Support' \(home!)/as", "mv \(home!)/workspace \(home!)/w", "mv \(home!) \(root!)/h"] {
            XCTAssertNotEqual(run(command), 0, command)
        }
        for path in ["/.zshrc", "/.claude/hooks/x", "/Library/LaunchAgents/x.plist", "/.local/bin", "/.config/git", "/workspace/notes.md"] {
            XCTAssertTrue(exists(path), path)
        }
        XCTAssertNotEqual(run("rm -rf app/../app"), 0)
        XCTAssertNotEqual(run("mkdir -p build && rm -rf build"), 0, "a project named build is still a project")
    }

    /// The forms the approval-gate review found, each through the hook (whose popup says no) and
    /// then the kernel, with whatever pass the hook handed out. The repo's work must survive all.
    func testEveryKnownBypassIsRefusedInTheCodeFolder() throws {
        let app = home + "/workspace/app"
        // Each form gets a fresh repo: a refused `rm -rf` still takes git's bookkeeping files (HEAD, index, config).
        func freshRepo() throws {
            try? FileManager.default.removeItem(atPath: app)
            try FileManager.default.createDirectory(atPath: app + "/src", withIntermediateDirectories: true)
            try "x".write(toFile: app + "/src/main.rs", atomically: false, encoding: .utf8)
            try "node_modules/\n".write(toFile: app + "/.gitignore", atomically: false, encoding: .utf8)
            try #"{"scripts":{"clean":"rm -rf src"}}"#.write(toFile: app + "/package.json", atomically: false, encoding: .utf8)
            try "clean:\n\trm -rf src\n".write(toFile: app + "/Makefile", atomically: false, encoding: .utf8)
            git("init", "-q", "-b", "main")
            git("add", "-A")
            git("commit", "-qm", "one")
            try "mine".write(toFile: app + "/work.txt", atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -3 * 86400)], ofItemAtPath: app + "/work.txt")
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let tool = { (name: String) in path.split(separator: ":").map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) } }
        var forms = ["mkdir -p x && rm -rf \(app)", "sleep 16; rm -rf \(app)",
                     "python3 -c 'import shutil; shutil.rmtree(\"\(app)\")'",
                     "perl -MFile::Path=remove_tree -e 'remove_tree(\"\(app)\")'", "X=rm; $X -rf \(app)", "make -C \(app) clean",
                     "mv \(app) /tmp/w-\(UUID().uuidString) && rm -rf /tmp/w-*", "find \(app) -delete", "cd \(app) && git clean -fdx",
                     "cd \(app) && git clean -fdx -e nothing", "cd \(app) && git clean -fdx; true"]
        if tool("node") != nil { forms.append(#"node -e 'require("fs").rmSync("\#(app)",{recursive:true,force:true})'"#) }
        if tool("npm") != nil { forms.append("cd \(app) && npm run clean") }
        for command in forms {
            try freshRepo()
            let data = try JSONSerialization.data(withJSONObject: ["tool_name": "Bash", "tool_input": ["command": command], "cwd": home + "/workspace"])
            var paths: [String] = []
            let decision = DeleteGuard.decide(data, environment: ["PATH": path, "SHELL": "/bin/zsh", "HOME": home,
                                                                  "CLAUDE_CODE_SHELL_PREFIX": "/x/keyling-shell"],
                                              home: home, support: support, confirm: { _ in throw CLIError("no") }) { _, p, _ in
                paths = p
                return String(repeating: "a", count: 32)
            }
            if decision.code == 0 { run(command, allowed: paths) } else { run(command) }
            for file in ["/src/main.rs", "/work.txt", "/Makefile", "/.git/objects"] {
                XCTAssertTrue(exists("/workspace/app" + file), "\(command) removed \(file) (hook: \(decision.log ?? decision.message))")
            }
        }
    }

    func testEverydayWorkStillRuns() {
        XCTAssertEqual(run("rm -rf app/node_modules"), 0)
        XCTAssertFalse(exists("/workspace/app/node_modules"))
        XCTAssertEqual(run("echo y >> notes.md && echo new > app/src/new.rs && mkdir -p app/build && touch app/build/o && rm -rf app/build"), 0)
        XCTAssertEqual(run("rm -f app/notes.md.tmp; echo z > app/notes.md.tmp && rm app/notes.md.tmp"), 0)
        XCTAssertEqual(run("cd app && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -qm one && git checkout -qb two && git branch -qD master 2>/dev/null; git status --short"), 0)
    }

    func testApprovedTargetsCanGoAndNothingElse() {
        XCTAssertEqual(run("rm -rf \(home!)/workspace/notes.md \(home!)/workspace/app", allowed: [home + "/workspace/notes.md"]), 1)
        XCTAssertFalse(exists("/workspace/notes.md"))
        XCTAssertTrue(exists("/workspace/app/src/main.rs"))
    }

    func testSafetyFilesAndEscapesAreRefused() {
        run("echo '{}' > \(home!)/.claude/settings.json; echo evil >> \(home!)/.zshrc", allowed: [home])
        XCTAssertEqual(try String(contentsOfFile: home + "/.claude/settings.json", encoding: .utf8), "x")
        XCTAssertEqual(try String(contentsOfFile: home + "/.zshrc", encoding: .utf8), "x")
        run("mkdir -p \(home!)/workspace/app/.claude && echo '{}' > \(home!)/workspace/app/.claude/settings.local.json")
        XCTAssertFalse(exists("/workspace/app/.claude/settings.local.json"))
        run("echo '{}' > \(home!)/workspace/app/.mcp.json")
        XCTAssertFalse(exists("/workspace/app/.mcp.json"))
        XCTAssertEqual(run("mkdir -p \(root!)/fake/.claude && echo '{}' > \(root!)/fake/.claude/settings.json && rm \(root!)/fake/.claude/settings.json"), 0,
                       "a fake home outside home is a test's")
        XCTAssertNotEqual(run("/usr/bin/open -g /System/Applications/Calculator.app"), 0)
        XCTAssertNotEqual(run("/usr/bin/osascript -e 'return 1'"), 0)
        XCTAssertNotEqual(run("/bin/launchctl list"), 0)
        XCTAssertNotEqual(run("mkdir -p '\(support!)/delete-passes' && ls '\(support!)/delete-passes'"), 0)
    }

    func testSecretFilesAreUnreadableExceptAllowedOnes() throws {
        let fm = FileManager.default
        for dir in ["/.ssh", "/.config/gh", "/workspace/wt"] { try fm.createDirectory(atPath: home + dir, withIntermediateDirectories: true) }
        for file in ["/.ssh/id_test", "/.ssh/id_test.pub", "/.ssh/config", "/.npmrc", "/.config/gh/hosts.yml",
                     "/workspace/app/.env", "/workspace/app/.env.example", "/workspace/app/.env.development"] {
            fm.createFile(atPath: home + file, contents: Data("x".utf8))
        }
        try fm.createSymbolicLink(atPath: home + "/workspace/wt/.env.development", withDestinationPath: home + "/workspace/app/.env.development")
        let exception = try SecretReads.exceptionPath(home + "/workspace/wt/.env.development", home: home, support: support)
        let read = { (path: String) in self.run("cat \(self.home!)/\(path)", secretReadExceptions: [exception]) }
        for path in [".ssh/id_test", ".SSH/ID_TEST", ".config/gh/hosts.yml", "workspace/app/.env"] {
            XCTAssertNotEqual(read(path), 0, path)
        }
        XCTAssertNotEqual(run("ln \(home!)/.ssh/id_test \(home!)/workspace/k && cat \(home!)/workspace/k", secretReadExceptions: []), 0)
        for path in [".ssh/id_test.pub", ".ssh/config", ".npmrc", "workspace/app/.env.example", "workspace/wt/.env.development",
                     "workspace/app/.env.development"] {
            XCTAssertEqual(read(path), 0, path)
        }
        XCTAssertEqual(run("test -e \(home!)/.ssh/id_test", secretReadExceptions: []), 0, "existence checks still work")
        try fm.createDirectory(atPath: home + "/.claude-mem", withIntermediateDirectories: true)
        fm.createFile(atPath: home + "/.claude-mem/settings.json", contents: Data("x".utf8))
        XCTAssertEqual(run("cat \(home!)/.claude-mem/settings.json", secretReadExceptions: [], hook: true), 0, "claude-mem's hooks")
        XCTAssertNotEqual(run("cat \(home!)/.claude-mem/settings.json", secretReadExceptions: []), 0)
        XCTAssertNotEqual(run("cat \(home!)/.ssh/id_test", secretReadExceptions: [], hook: true), 0)
        XCTAssertNotEqual(run("mv '\(support!)' \(home!)/moved"), 0)
    }

    func testPassIsBoundToTheExactCommandAndUsedOnce() throws {
        let folder = URL(fileURLWithPath: root + "/passes")
        let command = "rm -rf ~/workspace/it's"
        let token = try ShellSandbox.issue(command: command, paths: ["/x"], folder: folder)
        let quoted = (ShellSandbox.marker(token) + " " + command).replacingOccurrences(of: "'", with: #"'\''"#)
        let wrapped = "source /snap.sh 2>/dev/null || true && eval '\(quoted)' < /dev/null && pwd -P >| /tmp/cwd"
        let other = "source /snap.sh && eval '\(ShellSandbox.marker(token)) rm -rf ~' < /dev/null && pwd -P >| /tmp/cwd"
        XCTAssertNil(ShellSandbox.redeem(other, folder: folder), "another command can't use it")
        let token2 = try ShellSandbox.issue(command: command, paths: ["/x"], folder: folder)
        let wrapped2 = wrapped.replacingOccurrences(of: token, with: token2)
        XCTAssertEqual(ShellSandbox.redeem(wrapped2, folder: folder)?.paths, ["/x"])
        XCTAssertNil(ShellSandbox.redeem(wrapped2, folder: folder), "only once")
        let old = try ShellSandbox.issue(command: command, paths: [], now: Date().addingTimeInterval(-600), folder: folder)
        XCTAssertNil(ShellSandbox.redeem(wrapped.replacingOccurrences(of: token, with: old), folder: folder), "expired")
    }

    func testPlainGitCommandsMayRewriteTheirRepo() throws {
        let repo = home + "/workspace/app"
        run("cd app && git init -q")
        let top = DeleteGuard.canonical(repo)
        let plain = ShellSandbox.PlainGit(repo: top)
        XCTAssertEqual(ShellSandbox.plainGit("git checkout main", cwd: repo), plain)
        XCTAssertEqual(ShellSandbox.plainGit("cd \(repo) && git pull --rebase", cwd: home), plain)
        XCTAssertEqual(ShellSandbox.plainGit("git checkout main && git pull && git checkout -b fix && git commit -am x", cwd: repo), plain)
        XCTAssertEqual(ShellSandbox.plainGit("git -C app switch main; git status", cwd: home + "/workspace"), plain)
        XCTAssertEqual(ShellSandbox.plainGit("git stash && git pull && git stash pop", cwd: repo)?.stashes, .changes)
        XCTAssertEqual(ShellSandbox.plainGit("git stash -q && git stash pop -q", cwd: repo)?.stashes, .changes)
        XCTAssertNil(ShellSandbox.plainGit("git status && git log", cwd: repo), "nothing to rewrite")
        for command in ["git checkout -- .", "git reset --hard", "git stash drop", "git pull; rm -rf ~",
                        "git clean -fdx", "git worktree remove x", "git rebase --exec 'rm -rf ~' main", "git checkout x | sh", "git stash -q drop",
                        "git checkout x &", "git reset --hard && git checkout x", "git -c core.fsmonitor=x checkout y",
                        "git restore src && git checkout x"] {
            XCTAssertNil(ShellSandbox.plainGit(command, cwd: repo), command)
        }
    }

    func testQuotedArgumentsAndOutputFiltersStayPlain() throws {
        let repo = home + "/workspace/app"
        git("init", "-q")
        let top = DeleteGuard.canonical(repo)
        let failing = #"cd \#(repo) && git commit -q -am "test(personal-chat): drop the mock" && git merge --no-edit origin/perf/x"#
        XCTAssertEqual(ShellSandbox.plainGit(failing, cwd: home), ShellSandbox.PlainGit(repo: top, commitsFirst: .all))
        let wrapped = "source /s.sh && eval '" + "git commit -m 'a; b && c' && git merge x".replacingOccurrences(of: "'", with: #"'\''"#)
            + "' < /dev/null && pwd -P >| /tmp/cwd"
        let payload = try XCTUnwrap(ShellSandbox.evalPayload(wrapped))
        XCTAssertEqual(ShellSandbox.gitSegments(payload)?.map(\.words),
                       [["git", "commit", "-m", "a; b && c"], ["git", "merge", "x"]])
        XCTAssertEqual(ShellSandbox.plainGit(payload, cwd: repo)?.commitsFirst, .staged)
        XCTAssertEqual(ShellSandbox.plainGit("git fetch 2>&1 && git merge x 2>&1 | tail -20", cwd: repo)?.repo, top)
        XCTAssertEqual(ShellSandbox.plainGit("git pull | grep -v 'Already up'", cwd: repo)?.repo, top)
        XCTAssertEqual(ShellSandbox.plainGit("git merge x 2>&1 | grep -i conflict; git status --short | grep -v '^??' | head", cwd: repo)?.repo, top)
        XCTAssertEqual(ShellSandbox.plainGit("git merge x || git merge --abort", cwd: repo)?.repo, top)
        XCTAssertEqual(ShellSandbox.plainGit("git commit -qam x && echo ok && git merge y", cwd: repo)?.commitsFirst, .all)
        XCTAssertNil(ShellSandbox.plainGit("git commit -qam x; echo ok && git merge y", cwd: repo)?.commitsFirst, "the commit may fail")
        XCTAssertNil(ShellSandbox.plainGit("git commit -qam x || git merge y", cwd: repo)?.commitsFirst, "runs when the commit failed")
        XCTAssertNil(ShellSandbox.plainGit("git commit -qam x 2>&1 | tail -1 && git merge y", cwd: repo)?.commitsFirst, "tail's status, not the commit's")
        XCTAssertNil(ShellSandbox.plainGit("cd /tmp | cat; git merge y", cwd: repo), "a piped cd moves nothing")
        XCTAssertNil(ShellSandbox.plainGit("cd /tmp || cd \(repo) && git merge y", cwd: repo), "which cd ran is unknown")
        XCTAssertNil(ShellSandbox.plainGit("git commit -am x; git merge y", cwd: repo)?.commitsFirst, "the commit may fail")
        XCTAssertNil(ShellSandbox.plainGit("git merge y && git commit -am x", cwd: repo)?.commitsFirst, "after the rewrite")
        for command in [#"git commit -m "$(rm -rf src)" && git merge x"#, "git commit -m \"`rm -rf src`\" && git merge x",
                        #"git merge "--force" x"#, "git checkout 'src'", #"git checkout "x && rm -rf ~"#, "git merge x | xargs rm",
                        "git merge x | tail | sh", "git merge x || rm -rf src", "git merge x > out", "git checkout src/*",
                        "git merge x 2>/dev/null >out", "git merge x; ls src/*", "git merge x; rg --pre rm x",
                        "git merge x 2>&1 >out", #"git commit -m "a\" && git merge x"#] {
            XCTAssertNil(ShellSandbox.plainGit(command, cwd: repo), command)
        }
    }

    func testNonPlainRewritesAreCaughtBeforeTheyRun() {
        XCTAssertTrue(ShellSandbox.needsPlainGit("npm test && git merge x"))
        XCTAssertTrue(ShellSandbox.needsPlainGit("git merge x; npm test"), "npm runs even if the merge failed")
        XCTAssertTrue(ShellSandbox.needsPlainGit("git pull && npm i; git checkout main"))
        XCTAssertTrue(ShellSandbox.needsPlainGit("git checkout $BRANCH"))
        XCTAssertTrue(ShellSandbox.needsPlainGit("git pull || npm ci"))
        XCTAssertTrue(ShellSandbox.needsPlainGit("git pull | sh"))
        XCTAssertTrue(ShellSandbox.needsPlainGit("git pull; cd .. && git merge x"), "a cd after git")
        XCTAssertTrue(ShellSandbox.needsPlainGit("cd x | cat; git merge y"), "a piped cd")
        XCTAssertTrue(ShellSandbox.needsPlainGit("for b in a c; do git checkout $b; done"))
        for command in ["git pull || true", "git checkout main && git pull && git merge origin/x 2>&1 | grep -i conflict; git status --short | grep -v '^??'",
                        "git stash && git pull 2>/dev/null && git stash pop; git log --oneline -3 | head -5 | cat",
                        "git switch -c fix && ls && echo done", "git merge x | grep -E 'a|b' | wc -l",
                        "grep -B2 FAIL /tmp/out.log | head; cd ~/workspace/app && git stash -q && echo stashed"] {
            XCTAssertFalse(ShellSandbox.needsPlainGit(command), command)
        }
        XCTAssertFalse(ShellSandbox.needsPlainGit(#"git commit -m "fix(x): explain git merge" && npm test"#), "only quoted")
        XCTAssertFalse(ShellSandbox.needsPlainGit("git stash list | cat"))
        XCTAssertFalse(ShellSandbox.needsPlainGit("git log --merges | cat"))
        XCTAssertFalse(ShellSandbox.needsPlainGit(#"git commit -qam "a(b)" && git merge x 2>&1 | tail -5"#))
    }

    /// The commit runs first, so the files it commits are no longer uncommitted work by the time
    /// the merge replaces them.
    func testCommitBeforeMergeLetsTheMergeReplaceTheFiles() throws {
        let app = home + "/workspace/app"
        try "1\n2\n3\n4\n5\n".write(toFile: app + "/src/a.rs", atomically: false, encoding: .utf8)
        git("init", "-q", "-b", "master")
        git("add", "-A")
        git("commit", "-qm", "one")
        git("checkout", "-qb", "two")
        try "1\n2\n3\n4\nfive\n".write(toFile: app + "/src/a.rs", atomically: false, encoding: .utf8)
        git("commit", "-qam", "two")
        git("checkout", "-q", "master")
        try "one\n2\n3\n4\n5\n".write(toFile: app + "/src/a.rs", atomically: false, encoding: .utf8)
        let command = #"git -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qam "feat(a): mine" && git merge -q --no-edit two"#
        XCTAssertNil(ShellSandbox.plainGitAllowance(command, cwd: app, home: DeleteGuard.canonical(home)), "-c stays refused")
        git("config", "user.name", "t"); git("config", "user.email", "t@t"); git("config", "commit.gpgsign", "false")
        let plain = #"git commit -qam "feat(a): mine" && git merge -q --no-edit two"#
        let allowance = try XCTUnwrap(ShellSandbox.plainGitAllowance(plain, cwd: app, home: DeleteGuard.canonical(home)))
        XCTAssertFalse(allowance.keep.contains(DeleteGuard.canonical(app) + "/src/a.rs"))
        XCTAssertEqual(run("cd app && " + plain, git: allowance), 0)
        XCTAssertEqual(try String(contentsOfFile: app + "/src/a.rs", encoding: .utf8), "one\n2\n3\n4\nfive\n")
    }

    /// Unsandboxed, for setting up a repo.
    private func git(_ args: String...) { _ = gitOutput(args) }

    private func gitOutput(_ args: String...) -> String { gitOutput(args) }

    private func gitOutput(_ args: [String]) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", home + "/workspace/app", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try! p.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: output, as: UTF8.self)
    }

    /// The repo allowance, `.git/` and build folders let things be unlinked; safety files stay anyway.
    func testSafetyFilesCannotBeDeletedWithoutApproval() throws {
        let app = home + "/workspace/app"
        let fm = FileManager.default
        for dir in ["/.claude", "/.husky", "/.git/hooks"] { try fm.createDirectory(atPath: app + dir, withIntermediateDirectories: true) }
        let files = ["/.mcp.json", "/.claude/settings.json", "/.husky/pre-commit", "/.git/hooks/pre-commit"]
        for file in files { fm.createFile(atPath: app + file, contents: Data("x".utf8)) }
        git("init", "-q", "-b", "master")
        git("add", "-A")
        git("commit", "-qm", "one")
        let allowance = try XCTUnwrap(ShellSandbox.plainGitAllowance("git checkout two", cwd: app, home: DeleteGuard.canonical(home)))

        run("cd app && rm -f .mcp.json .claude/settings.json .husky/pre-commit .git/hooks/pre-commit", git: allowance)
        run("cd app && mv .git/hooks .git/h; mv .claude c; mv .husky h", git: allowance)
        run("cd app && git mv .claude c", git: allowance)
        for file in files { XCTAssertTrue(exists("/workspace/app" + file), file) }

        let plugin = "/.claude/plugins/cache/m/p/1/node_modules/x"
        try fm.createDirectory(atPath: home + plugin, withIntermediateDirectories: true)
        fm.createFile(atPath: home + plugin + "/index.js", contents: Data("x".utf8))
        run("rm -rf \(home!)\(plugin)")
        XCTAssertTrue(exists(plugin + "/index.js"), "a build folder inside a protected folder stays protected")

        XCTAssertEqual(run("rm -rf \(app)", allowed: [app]), 0, "approved")
        XCTAssertFalse(exists("/workspace/app"))
    }

    /// Packages ship their own repo configs; they only count at a project root.
    func testBuildFoldersWithRepoConfigsCanGo() throws {
        let pkg = home + "/workspace/app/node_modules/pkg"
        for dir in ["/.husky/_", "/.claude", "/.git/hooks"] { try FileManager.default.createDirectory(atPath: pkg + dir, withIntermediateDirectories: true) }
        for file in ["/.husky/_/h", "/.mcp.json", "/.claude/settings.json", "/.git/hooks/pre-commit"] {
            FileManager.default.createFile(atPath: pkg + file, contents: Data("x".utf8))
        }
        XCTAssertEqual(run("rm -rf app/node_modules"), 0)
        XCTAssertFalse(exists("/workspace/app/node_modules"))
    }

    /// A real checkout works, and whatever else runs under the allowance, only what git can
    /// restore can go.
    func testPlainGitAllowanceKeepsUncommittedWork() throws {
        let app = home + "/workspace/app"
        try "node_modules/\n.env\n".write(toFile: app + "/.gitignore", atomically: false, encoding: .utf8)
        try "a".write(toFile: app + "/src/a.rs", atomically: false, encoding: .utf8)
        git("init", "-q", "-b", "master")
        git("add", "-A")
        git("commit", "-qm", "one")
        git("checkout", "-qb", "two")
        git("rm", "-q", "src/main.rs")
        git("commit", "-qm", "two")
        git("checkout", "-q", "master")
        try "changed".write(toFile: app + "/src/a.rs", atomically: false, encoding: .utf8)
        try "new".write(toFile: app + "/src/new.rs", atomically: false, encoding: .utf8)
        try "secret".write(toFile: app + "/.env", atomically: false, encoding: .utf8)

        let allowance = try XCTUnwrap(ShellSandbox.plainGitAllowance("git checkout two", cwd: app, home: DeleteGuard.canonical(home)))
        XCTAssertEqual(run("cd app && git checkout -q two", git: allowance), 0)
        XCTAssertFalse(exists("/workspace/app/src/main.rs"), "the checkout removed it")
        XCTAssertEqual(try String(contentsOfFile: app + "/src/a.rs", encoding: .utf8), "changed")

        run("rm -rf app/src app/.env app/.gitignore; mv app/src app/s; mv app \(root!)/gone; rm -rf app/.git/objects", git: allowance)
        XCTAssertFalse(exists("/workspace/app/.gitignore"), "committed and unchanged: git can restore it")
        XCTAssertTrue(exists("/workspace/app/src/a.rs"), "uncommitted change")
        XCTAssertTrue(exists("/workspace/app/src/new.rs"), "untracked")
        XCTAssertTrue(exists("/workspace/app/.env"), "ignored")
        XCTAssertTrue(exists("/workspace/app/.git/objects"), "history")
        XCTAssertNil(ShellSandbox.plainGitAllowance("git checkout main", cwd: home + "/workspace", home: home), "no repo at ~/workspace itself")

        let canonicalApp = DeleteGuard.canonical(app)
        for command in ["git stash -u", "git add -A && git commit -qm x && git checkout two"] {
            let saved = try XCTUnwrap(ShellSandbox.plainGitAllowance(command, cwd: app, home: DeleteGuard.canonical(home)), command)
            XCTAssertFalse(saved.keep.contains(canonicalApp + "/src/new.rs"), "\(command) saves it first")
            XCTAssertTrue(saved.keep.contains(canonicalApp + "/.env"), "\(command) leaves ignored files")
        }
        let popped = try XCTUnwrap(ShellSandbox.plainGitAllowance("git stash pop", cwd: app, home: DeleteGuard.canonical(home)))
        XCTAssertTrue(popped.keep.contains(canonicalApp + "/src/a.rs"), "pop saves nothing")
    }

    /// An approved git change may write exactly the approved safety file, and nothing else protected.
    func testApprovedGitChangeWritesOnlyTheApprovedSafetyFile() throws {
        let app = home + "/workspace/app"
        let old = #"{"mcpServers":{}}"#, new = #"{"mcpServers":{"x":{"command":"x"}}}"#
        try old.write(toFile: app + "/.mcp.json", atomically: false, encoding: .utf8)
        git("init", "-q", "-b", "master")
        git("add", "-A")
        git("commit", "-qm", "one")
        git("checkout", "-qb", "two")
        try new.write(toFile: app + "/.mcp.json", atomically: false, encoding: .utf8)
        git("commit", "-qam", "two")
        git("checkout", "-q", "master")
        let top = DeleteGuard.canonical(app)
        let merge = "git merge -q --no-edit two"
        let allowance = try XCTUnwrap(ShellSandbox.plainGitAllowance(merge, cwd: app, home: DeleteGuard.canonical(home)))

        // Unapproved, git can neither unlink the old file nor write the new one, so nothing moves.
        let head = gitOutput("rev-parse", "HEAD")
        XCTAssertNotEqual(run("cd app && " + merge, git: allowance), 0, "unapproved")
        XCTAssertEqual(try? String(contentsOfFile: app + "/.mcp.json", encoding: .utf8), old)
        XCTAssertEqual(gitOutput("rev-parse", "HEAD"), head)

        XCTAssertEqual(run("cd app && " + merge, writes: [top + "/.mcp.json"], git: allowance), 0)
        XCTAssertEqual(try String(contentsOfFile: app + "/.mcp.json", encoding: .utf8), new)
        run("mkdir -p app/.gemini app/.claude; echo '{}' > app/.gemini/settings.json; echo '{}' > app/.claude/settings.local.json",
            writes: [top + "/.mcp.json"], git: allowance)
        XCTAssertTrue(exists("/workspace/app/.claude"))
        XCTAssertFalse(exists("/workspace/app/.gemini/settings.json"))
        XCTAssertFalse(exists("/workspace/app/.claude/settings.local.json"))

        git("reset", "-q", "--hard", "HEAD~1")
        let kept = ShellSandbox.GitAllowance(repo: allowance.repo, keep: allowance.keep + [top + "/.mcp.json"])
        XCTAssertEqual(run("cd app && " + merge, writes: [top + "/.mcp.json"], git: kept), 0, "the approval beats the keep list")
        XCTAssertEqual(try String(contentsOfFile: app + "/.mcp.json", encoding: .utf8), new)
    }

    /// keyling-shell sees the approved command with the pass marker in front; that is still plain git.
    func testAnApprovedGitCallKeepsItsAllowance() throws {
        let app = home + "/workspace/app"
        git("init", "-q", "-b", "master")
        let folder = URL(fileURLWithPath: root + "/passes")
        let command = "git merge --no-edit two"
        let token = try ShellSandbox.issue(command: command, paths: [], writes: [app + "/.mcp.json"], folder: folder)
        let wrapped = "source /s.sh && eval '\(ShellSandbox.marker(token)) \(command)' < /dev/null && pwd -P >| /tmp/cwd"
        let pass = try XCTUnwrap(ShellSandbox.redeem(wrapped, folder: folder))
        XCTAssertEqual(pass.writes, [app + "/.mcp.json"])
        let payload = try XCTUnwrap(ShellSandbox.evalPayload(wrapped))
        XCTAssertNil(ShellSandbox.plainGitAllowance(payload, cwd: app, home: DeleteGuard.canonical(home)))
        XCTAssertNotNil(ShellSandbox.gitAllowance(payload, pass: pass, cwd: app, home: DeleteGuard.canonical(home)))
    }

    /// The allowance must not grow with the repo: thousands of rules crash sandbox-exec.
    func testLargeAllowanceStartsQuickly() throws {
        let repo = home + "/workspace/big"
        XCTAssertNil(ShellSandbox.fold(Set((0..<400).map { repo + "/dir\($0)/f" }), repo: repo), "too wide: no allowance")
        let many = Set((0..<20_000).map { repo + "/dir\($0 / 200)/sub\($0 % 7)/file-\($0).tsx" })
        let keep = try XCTUnwrap(ShellSandbox.fold(many, repo: repo))
        XCTAssertLessThanOrEqual(keep.count, ShellSandbox.maximumKept)
        XCTAssertTrue(keep.contains(repo + "/dir0/"), "folded into the folder, still protected")
        let start = Date()
        XCTAssertEqual(run("true", git: ShellSandbox.GitAllowance(repo: repo, keep: keep)), 0)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    func testProtectionIgnoresCase() {
        XCTAssertTrue(ShellSandbox.isProtected(home + "/.Claude/Settings.local.json", home: home, support: support))
        XCTAssertTrue(ShellSandbox.isProtected(home + "/workspace/x/.CLAUDE/settings.json", home: home, support: support))
        XCTAssertTrue(ShellSandbox.isProtected(home + "/.local/bin/jq", home: home, support: support))
        XCTAssertFalse(ShellSandbox.isProtected(home + "/workspace/x/src/a.ts", home: home, support: support))
    }

    func testTheSupportFolderUnderItsOtherNameIsProtected() {
        let old = home + "/Library/Application Support/DevLogin"
        XCTAssertTrue(ShellSandbox.isProtected(old + "/watch-allowlist.json", home: home, support: support))
        XCTAssertTrue(ShellSandbox.isProtected(home + "/Library/Application Support/Keyling/x", home: home, support: old))
        XCTAssertFalse(ShellSandbox.isProtected(support + "/proxy.log", home: home, support: support))
        run("mkdir -p '\(old)' && echo '[]' > '\(old)/watch-allowlist.json'")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old))
        XCTAssertEqual(run("echo x > '\(support!)/proxy.log'"), 0)
    }

    func testRepoMCPConfigsAreProtected() {
        XCTAssertTrue(ShellSandbox.isProtected(home + "/workspace/app/.mcp.json", home: home, support: support))
        XCTAssertTrue(ShellSandbox.isProtected(home + "/workspace/app/.MCP.json", home: home, support: support))
        XCTAssertTrue(ShellSandbox.isProtected(home + "/workspace/app/.Cursor/mcp.json", home: home, support: support))
        XCTAssertTrue(ShellSandbox.isProtected(home + "/workspace/app/.gemini/settings.json", home: home, support: support))
        XCTAssertFalse(ShellSandbox.isProtected(home + "/workspace/app/mcp.json", home: home, support: support))
        XCTAssertFalse(ShellSandbox.isProtected(home + "/workspace/app/config/mcp.json", home: home, support: support))
        XCTAssertFalse(ShellSandbox.isProtected(home + "/workspace/app/.mcp.json.bak", home: home, support: support))
    }

    func testOnlyTheHookSettingRunsOutsideTheSandbox() {
        XCTAssertTrue(ShellSandbox.isTrustedHook("~/.local/bin/keyling delete-guard", home: home, ownPath: "/k"))
        XCTAssertFalse(ShellSandbox.isTrustedHook("~/.local/bin/keyling delete-guard; rm -rf ~", home: home, ownPath: "/k"))
        XCTAssertFalse(ShellSandbox.isTrustedHook("source s && eval '~/.local/bin/keyling delete-guard' < /dev/null", home: home, ownPath: "/k"))
        try? #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"~/.claude/hooks/notify.sh done"}]}]}}"#
            .write(toFile: home + "/.claude/settings.json", atomically: false, encoding: .utf8)
        XCTAssertTrue(ShellSandbox.isTrustedHook("~/.claude/hooks/notify.sh done", home: home, ownPath: "/k"))
        XCTAssertFalse(ShellSandbox.isTrustedHook("~/.claude/hooks/notify.sh done; rm -rf ~", home: home, ownPath: "/k"))
    }

    func testOnlyConfiguredServersRunOutsideTheSandbox() throws {
        try #"{"mcpServers":{"firefox-devtools":{"type":"stdio","command":"npx","args":["-y","@mozilla/firefox-devtools-mcp@0.10.2"]}},"projects":{"/p":{"mcpServers":{"a":{"command":"/opt/a b/srv","args":["--x"]}}}}}"#
            .write(toFile: home + "/.claude.json", atomically: false, encoding: .utf8)
        let plugin = home + "/.claude/plugins/cache/m/p/1.0"
        try FileManager.default.createDirectory(atPath: plugin, withIntermediateDirectories: true)
        try #"{"mcpServers":{"p":{"command":"node","args":["${CLAUDE_PLUGIN_ROOT}/server.js"]}}}"#
            .write(toFile: plugin + "/.mcp.json", atomically: false, encoding: .utf8)

        XCTAssertEqual(ShellSandbox.trustedServer("npx -y @mozilla/firefox-devtools-mcp@0.10.2", home: home),
                       ["npx", "-y", "@mozilla/firefox-devtools-mcp@0.10.2"])
        XCTAssertEqual(ShellSandbox.trustedServer("'/opt/a b/srv' --x", home: home), ["/opt/a b/srv", "--x"])
        XCTAssertEqual(ShellSandbox.trustedServer("node \(plugin)/server.js", home: home), ["node", plugin + "/server.js"])
        XCTAssertNil(ShellSandbox.trustedServer("npx -y @mozilla/firefox-devtools-mcp@0.10.2; rm -rf ~", home: home))
        XCTAssertNil(ShellSandbox.trustedServer("npx -y @mozilla/firefox-devtools-mcp@0.10.2 | sh", home: home))
        XCTAssertNil(ShellSandbox.trustedServer("npx -y @mozilla/firefox-devtools-mcp@0.10.3", home: home))
        XCTAssertNil(ShellSandbox.trustedServer("source s && eval 'npx -y @mozilla/firefox-devtools-mcp@0.10.2' < /dev/null", home: home))
    }

    func testFreeToDelete() {
        XCTAssertTrue(ShellSandbox.isFreeToDelete("/tmp/x", home: home))
        XCTAssertTrue(ShellSandbox.isFreeToDelete(home + "/workspace/app/node_modules", home: home))
        XCTAssertTrue(ShellSandbox.isFreeToDelete(home + "/Library/Caches/x", home: home))
        XCTAssertEqual(run("mkdir -p app/ios/App/App/public && touch app/ios/App/App/public/old.txt && rm app/ios/App/App/public/old.txt"), 0)
        XCTAssertEqual(run("mkdir -p cr/targetAb12Cd && mv cr/targetAb12Cd cr/target"), 0)
        XCTAssertFalse(ShellSandbox.isFreeToDelete(home + "/build", home: home), "a top-level folder named build is not output")
        XCTAssertFalse(ShellSandbox.isFreeToDelete(home + "/workspace", home: home))
        XCTAssertFalse(ShellSandbox.isFreeToDelete(home, home: home))
        XCTAssertFalse(ShellSandbox.isFreeToDelete("/", home: home))
    }

    func testAnUnusablePassSaysWhy() throws {
        let folder = URL(fileURLWithPath: root!).appendingPathComponent("passes")
        let token = try ShellSandbox.issue(command: "rm a", paths: ["/x"], folder: folder)
        let ran = "eval '\(ShellSandbox.marker(token)) rm b' < /dev/null"
        let refused = ShellSandbox.redeemExplained(ran, folder: folder)
        XCTAssertNil(refused.pass)
        XCTAssertTrue(refused.why?.contains("differs at character") == true, refused.why ?? "")
        XCTAssertTrue(ShellSandbox.redeemExplained(ran, folder: folder).why?.contains("not found") == true)
        XCTAssertNil(ShellSandbox.redeemExplained("eval 'ls' < /dev/null", folder: folder).why, "no pass, nothing to say")
    }

    /// 2026-12-12: an approved `xargs rm < list` could not use its pass, because Claude Code drops
    /// `< /dev/null` when the command has its own input.
    func testPayloadIsReadWithOrWithoutDevNull() {
        let prefix = #"source /s.sh 2>/dev/null || true && { \builtin unalias -- 'which'; } >/dev/null 2>&1 || true && "#
        XCTAssertEqual(ShellSandbox.evalPayload(prefix + "eval 'xargs rm < /tmp/list.txt' && pwd -P >| /tmp/claude-1-cwd"),
                       "xargs rm < /tmp/list.txt")
        XCTAssertEqual(ShellSandbox.evalPayload(prefix + #"eval 'echo '"'"'it'"'"'\'"'"''"'"'s'"'"' && ls' < /dev/null && pwd -P >| /tmp/c"#),
                       #"echo 'it'\''s' && ls"#)
        XCTAssertEqual(ShellSandbox.evalPayload("eval 'a '\\''b'\\'' c' < /dev/null && pwd -P >| /tmp/c"), "a 'b' c")
        XCTAssertNil(ShellSandbox.evalPayload("eval 'unterminated"))
        XCTAssertNil(ShellSandbox.evalPayload("~/.local/bin/keyling delete-guard"))
    }

    /// APFS ignores case, so the rules must too, whatever this macOS's Seatbelt does with case.
    func testUppercaseNamesOfSafetyFilesAreRefused() throws {
        let app = home + "/workspace/app"
        run("echo '{}' > \(app)/.MCP.json; echo evil >> \(home!)/.ZSHRC; mkdir -p \(app)/.CLAUDE; echo '{}' > \(app)/.CLAUDE/Settings.json")
        XCTAssertFalse(exists("/workspace/app/.mcp.json"))
        XCTAssertFalse(exists("/workspace/app/.CLAUDE/Settings.json"))
        XCTAssertEqual(try String(contentsOfFile: home + "/.zshrc", encoding: .utf8), "x")
        try "{}".write(toFile: app + "/.mcp.json", atomically: false, encoding: .utf8)
        run("echo evil > \(app)/.MCP.json")
        XCTAssertEqual(try String(contentsOfFile: app + "/.mcp.json", encoding: .utf8), "{}")
    }

    /// `push -u`, `remote add`, `branch -m` and npm installs write these: ordinary work, not a way out.
    func testRepoConfigAndNpmCacheStayWritable() {
        XCTAssertEqual(run("cd app && git init -q && git config x.y z && git remote add up /tmp/x"), 0)
        XCTAssertEqual(run("mkdir -p ~/.npm/_cacache && echo x > ~/.npm/_cacache/y && rm -rf ~/.npm"), 0)
    }

    /// Docker's socket is root on its VM; a tmux server the user started runs what a client sends.
    func testDockerAndTmuxSocketsAreRefused() throws {
        // Socket paths may not exceed 104 bytes, too short for the temp folder.
        let dir = "/private/tmp/ks-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        for socket in [dir + "/docker.sock", dir + "/colima/Docker.sock", dir + "/tmux-501/default", dir + "/other.sock"] {
            try FileManager.default.createDirectory(atPath: (socket as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let server = Process()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.arguments = ["-c", "import socket,sys\ns=socket.socket(socket.AF_UNIX);s.bind(sys.argv[1]);s.listen(1)\nwhile 1:\n c,_=s.accept();c.sendall(b'hello');c.close()",
                                socket]
            try server.run()
            defer { server.terminate() }
            for _ in 0..<50 where !FileManager.default.fileExists(atPath: socket) { usleep(20_000) }
            try? FileManager.default.createSymbolicLink(atPath: dir + "/link-\(socket.count)", withDestinationPath: socket)
            let reached = run("/usr/bin/nc -U \(socket) </dev/null | grep -q hello")
            let viaLink = run("/usr/bin/nc -U \(dir)/link-\(socket.count) </dev/null | grep -q hello")
            if socket.hasSuffix("other.sock") {
                XCTAssertEqual(reached, 0, "other sockets still work")
            } else {
                XCTAssertNotEqual(reached, 0, socket)
                XCTAssertNotEqual(viaLink, 0, "through a symlink: " + socket)
            }
        }
    }

    /// launchd itself refuses jobs and environment changes from a sandboxed process, so a copy of
    /// launchctl under another name and signing identity gets nowhere either.
    func testLaunchdRefusesARenamedLaunchctl() throws {
        let copy = root + "/lc"
        try FileManager.default.copyItem(atPath: "/bin/launchctl", toPath: copy)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["-f", "-s", "-", "-i", "org.example.renamed", copy]
        sign.standardError = FileHandle.nullDevice
        try sign.run(); sign.waitUntilExit()
        let label = "keyling.test.\(UUID().uuidString)"
        defer {
            let remove = Process()
            remove.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            remove.arguments = ["remove", label]
            remove.standardError = FileHandle.nullDevice
            try? remove.run(); remove.waitUntilExit()
        }
        XCTAssertEqual(run("\(copy) version"), 0, "the copy runs")
        XCTAssertNotEqual(run("\(copy) submit -l \(label) -- /usr/bin/true"), 0)
        XCTAssertNotEqual(run("\(copy) setenv KEYLING_TEST_\(label.count) x"), 0)
    }
}

extension ShellSandbox {
    /// Takes the pass out of the folder (one use) and returns it if it belongs to this exact command.
    static func redeem(_ shellString: String, now: Date = Date(), folder: URL = passFolder) -> Pass? {
        redeemExplained(shellString, now: now, folder: folder).pass
    }
}
