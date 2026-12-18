import XCTest
@testable import Keyling

/// `DeleteGuard.decide` with the preview handed in, so these run where sandbox-exec can't nest
/// (CI, or inside another sandbox).
final class DeleteDecisionTests: XCTestCase {
    private var root: String!
    private var home: String!
    private var app: String { home + "/workspace/app" }

    override func setUpWithError() throws {
        let tmp = realpath(NSTemporaryDirectory(), nil).map { defer { free($0) }; return String(cString: $0) }!
        root = tmp + "/delete-decision-\(UUID().uuidString)"
        home = root + "/home"
        for dir in ["/workspace/app/.git", "/workspace/app/src", "/Documents/x"] {
            try FileManager.default.createDirectory(atPath: home + dir, withIntermediateDirectories: true)
        }
        try "x".write(toFile: app + "/src/a.rs", atomically: false, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    private struct Outcome {
        var decision: DeleteGuard.Decision
        var asked: DeleteGuard.Ask?
    }

    private func decide(_ command: String, cwd: String? = nil, preview: DeleteGuard.Preview, approve: Bool = false) -> Outcome {
        let data = try! JSONSerialization.data(withJSONObject: [
            "tool_name": "Bash", "tool_input": ["command": command], "cwd": cwd ?? app,
        ])
        var outcome = Outcome(decision: DeleteGuard.Decision(code: -1))
        outcome.decision = DeleteGuard.decide(data, environment: ["PATH": "/usr/bin:/bin", "SHELL": "/bin/zsh", "HOME": home!],
                                              home: home, support: root + "/support",
                                              confirm: { ask in
                                                  outcome.asked = ask
                                                  if !approve { throw CLIError("no") }
                                              },
                                              previewing: { _, _ in preview })
        return outcome
    }

    /// The preview refuses every write, so `touch m && rm …` never reaches its rm there.
    /// A folder holding only .git, its tracked files missing (a clone stopped before checkout),
    /// has no unsaved work: it once read "0 files · 1 project · 1 with unsaved changes".
    func testARepoWithItsFilesMissingHasNoUnsavedWork() throws {
        XCTAssertFalse(DeleteGuard.hasUnsavedWork(porcelain: ""))
        XCTAssertFalse(DeleteGuard.hasUnsavedWork(porcelain: " D README.md\n D src/main.swift"))
        XCTAssertFalse(DeleteGuard.hasUnsavedWork(porcelain: "D  README.md\nD  src/main.swift"))
        XCTAssertTrue(DeleteGuard.hasUnsavedWork(porcelain: " D README.md\n M src/main.swift"))
        XCTAssertTrue(DeleteGuard.hasUnsavedWork(porcelain: "?? notes.txt"))
        XCTAssertTrue(DeleteGuard.hasUnsavedWork(porcelain: "AD staged-then-removed.txt"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyling-empty-clone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func git(_ args: String...) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
        }
        try git("init", "-q")
        try "hello\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try git("add", "README.md")
        try git("commit", "-q", "-m", "first")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("README.md"))
        // As a clone that stopped before checkout leaves it: a commit, no index, no files.
        try FileManager.default.removeItem(at: dir.appendingPathComponent(".git/index"))
        let facts = DeleteGuard.facts(for: dir.path, home: "/nonexistent", cwd: "/", deadline: Date().addingTimeInterval(5))
        XCTAssertEqual(facts.files, 0)
        XCTAssertEqual(facts.repos, 1)
        XCTAssertEqual(facts.dirtyRepos, 0)
    }

    func testAFailedStepBeforeTheDeleteStillShowsWhatItDeletes() {
        let outcome = decide("touch m && rm -rf ~/Documents/x", preview: DeleteGuard.Preview())
        XCTAssertEqual(outcome.asked?.items.first?.path, "~/Documents/x")
        XCTAssertEqual(outcome.decision.code, 2)
    }

    func testADeleteThePreviewCouldNotListAsksWithTheCommand() {
        let unlisted = decide(#"touch m && rm -rf "$DIR""#, preview: DeleteGuard.Preview())
        XCTAssertTrue(unlisted.asked?.body.contains(#"rm -rf "$DIR""#) == true)
        XCTAssertEqual(unlisted.decision.code, 2)
        XCTAssertTrue(unlisted.decision.message.contains("alone in its own Bash call"))
        XCTAssertEqual(decide(#"touch m && rm -rf "$DIR""#, preview: DeleteGuard.Preview(), approve: true).decision.code, 0)
        var reached = DeleteGuard.Preview()
        reached.reached = true
        XCTAssertEqual(decide(#"rm -rf "$DIR""#, preview: reached).decision.code, 0, "it ran and found nothing")
        XCTAssertEqual(decide("git checkout main", preview: reached).decision.code, 0)
        var stopped = reached
        stopped.finished = false
        XCTAssertNotNil(decide(#"find . -name "*.o" -delete"#, preview: stopped).asked, "a stopped preview lists nothing for sure")
    }

    func testABuildBeforeDeletingItsOutputStaysFree() {
        let outcome = decide("cargo build && rm -rf target/debug/x", preview: DeleteGuard.Preview())
        XCTAssertNil(outcome.asked)
        XCTAssertEqual(outcome.decision.code, 0)
    }

    private func reached(_ paths: String...) -> DeleteGuard.Preview {
        var preview = DeleteGuard.Preview(targets: paths.map { DeleteGuard.Target(tool: "rm", path: $0) })
        preview.reached = true
        return preview
    }

    func testAProjectNamedLikeABuildFolderAsks() throws {
        for name in ["dist", "build"] {
            try FileManager.default.createDirectory(atPath: home + "/workspace/" + name, withIntermediateDirectories: true)
            XCTAssertNotNil(decide("rm -rf ../" + name, preview: reached(home + "/workspace/" + name)).asked, name)
        }
        try FileManager.default.createDirectory(atPath: app + "/dist", withIntermediateDirectories: true)
        XCTAssertNil(decide("rm -rf dist", preview: reached(app + "/dist")).asked)
    }


    func testALeadingCdIsNotAnotherStep() throws {
        try "old".write(toFile: home + "/Documents/x/a", atomically: false, encoding: .utf8)
        let alone = decide("cd ~/Documents && rm -rf x", preview: reached(home + "/Documents/x"))
        XCTAssertFalse(try XCTUnwrap(alone.asked).body.contains("also runs other steps"))
        let chained = decide("cd ~/Documents && rm -rf x && curl -s example.com", preview: reached(home + "/Documents/x"))
        XCTAssertTrue(try XCTUnwrap(chained.asked).body.contains("also runs other steps"))
    }

    func testDiscardsCountAsDeletes() {
        for command in ["git checkout .", "git checkout -f main", "git checkout main -- src", "git switch --discard-changes main",
                        "git switch -f main", "git rm -f src/a.rs", "git -C app rm x", "git stash drop", "git stash -q clear",
                        "git --no-pager reset --hard"] {
            XCTAssertTrue(DeleteGuard.looksLikeDelete(command), command)
        }
        for command in ["git log --grep clean", "git branch -d clean-up", "git switch -c x", "git stash list"] {
            XCTAssertFalse(DeleteGuard.looksLikeDelete(command), command)
        }
    }

    /// The preview's stubs, run without sandbox-exec (it can't nest here) in a throwaway repo.
    private func stubPreview(_ command: String) throws -> (targets: [String], reached: Bool) {
        let bin = URL(fileURLWithPath: root + "/bin"), log = root + "/log"
        try DeleteGuard.writeStubs(to: bin)
        try? FileManager.default.removeItem(atPath: log)
        try? FileManager.default.removeItem(atPath: log + ".reached")
        FileManager.default.createFile(atPath: log, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-f", "-c", command]
        p.currentDirectoryURL = URL(fileURLWithPath: app)
        p.environment = ["PATH": bin.path + ":/usr/bin:/bin", "KEYLING_REAL_PATH": "/usr/bin:/bin", "KEYLING_DELETE_LOG": log, "HOME": home]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        let targets = DeleteGuard.parseLog(try Data(contentsOf: URL(fileURLWithPath: log))).map(\.path)
        return (targets.map { String($0.dropFirst(app.count + 1)) }, FileManager.default.fileExists(atPath: log + ".reached"))
    }

    private func git(_ args: String...) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", app, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try! p.run()
        p.waitUntilExit()
    }

    func testThePreviewListsWhatADiscardLoses() throws {
        try FileManager.default.removeItem(atPath: app + "/.git")
        try "b".write(toFile: app + "/src/b.rs", atomically: false, encoding: .utf8)
        git("init", "-q", "-b", "main")
        git("add", "-A")
        git("commit", "-qm", "one")
        try "changed".write(toFile: app + "/src/a.rs", atomically: false, encoding: .utf8)
        for command in ["git checkout .", "git checkout -f main", "git switch --discard-changes main", "git checkout main src",
                        "git checkout -- src/a.rs", "git reset --hard"] {
            XCTAssertEqual(try stubPreview(command).targets, ["src/a.rs"], command)
        }
        XCTAssertEqual(try stubPreview("git rm -rf src").targets.sorted(), ["src/a.rs", "src/b.rs"], "restorable ones go silently later")
        XCTAssertEqual(try stubPreview("git rm --cached src/a.rs").targets, [])
        let branch = try stubPreview("git checkout -b fix main")
        XCTAssertEqual(branch.targets, [])
        XCTAssertTrue(branch.reached, "it ran and lost nothing")
        XCTAssertEqual(try stubPreview("git stash drop").targets, [], "nothing stashed")
        git("stash", "-q")
        XCTAssertEqual(try stubPreview("git stash -q drop").targets, [".git/refs/stash"])
        XCTAssertEqual(try stubPreview("false && rm -rf src").reached, false)
    }

    func testDroppingAStashAsks() {
        let outcome = decide("git stash drop", preview: reached(app + "/.git/refs/stash"))
        XCTAssertEqual(outcome.asked?.items.first?.warning?.contains("git stash saved"), true)
    }

    private func moved(_ source: String, to landing: String) -> DeleteGuard.Preview {
        var preview = DeleteGuard.Preview(targets: [DeleteGuard.Target(tool: "mv", path: source, movedTo: landing)])
        preview.reached = true
        return preview
    }

    /// A move keeps the content, so only moving a protected path away, or into /dev/null, asks.
    func testOnlyAMoveOfAProtectedPathAsks() throws {
        XCTAssertNil(decide("mv src/a.rs src/b.rs", preview: moved(app + "/src/a.rs", to: app + "/src/b.rs")).asked)
        XCTAssertNil(decide("mv src/a.rs ~/Documents/", preview: moved(app + "/src/a.rs", to: home + "/Documents/a.rs")).asked)
        XCTAssertNotNil(decide("mv ../app /tmp/app", preview: moved(app, to: "/tmp/app")).asked)
        XCTAssertNotNil(decide("mv ~/Documents/x /tmp/x", preview: moved(home + "/Documents/x", to: "/tmp/x")).asked)
        XCTAssertNotNil(decide("mv src/a.rs /dev/null", preview: moved(app + "/src/a.rs", to: "/dev/null")).asked)
    }

    func testThePreviewListsWhereAMoveLands() throws {
        try FileManager.default.createDirectory(atPath: app + "/out", withIntermediateDirectories: true)
        let bin = URL(fileURLWithPath: root + "/bin"), log = root + "/log"
        try DeleteGuard.writeStubs(to: bin)
        FileManager.default.createFile(atPath: log, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [bin.path + "/mv", "-f", "src/a.rs", "src/", "out"]
        p.currentDirectoryURL = URL(fileURLWithPath: app)
        p.environment = ["KEYLING_DELETE_LOG": log]
        try p.run()
        p.waitUntilExit()
        let targets = DeleteGuard.parseLog(try Data(contentsOf: URL(fileURLWithPath: log)))
        XCTAssertEqual(targets, [DeleteGuard.Target(tool: "mv", path: app + "/src/a.rs", movedTo: app + "/out/a.rs"),
                                 DeleteGuard.Target(tool: "mv", path: app + "/src", movedTo: app + "/out/src")])
        XCTAssertEqual(DeleteGuard.literalDeleteTargets("mkdir -p new && mv src/a.rs new/", cwd: app, home: home),
                       [DeleteGuard.Target(tool: "mv", path: app + "/src/a.rs", movedTo: app + "/new/a.rs")])
        XCTAssertTrue(FileManager.default.fileExists(atPath: app + "/src/a.rs"), "the stub moves nothing")
    }

    func testLiteralDeleteTargets() {
        let targets = { (command: String) in DeleteGuard.literalDeleteTargets(command, cwd: self.app, home: self.home)?.map(\.path) }
        XCTAssertEqual(targets("touch m && rm -rf ~/Documents/x"), [home + "/Documents/x"])
        XCTAssertEqual(targets("cd src && rm -f -- a.rs -b"), [app + "/src/a.rs", app + "/src/-b"])
        XCTAssertEqual(targets("make 2>&1 | tail -3 && rmdir ../y"), [home + "/workspace/y"])
        XCTAssertEqual(targets("npm test"), [])
        XCTAssertEqual(targets("git commit -m rm && git push"), [], "git deletes only through its own commands")
        for command in [#"rm -rf "$DIR""#, "rm *.o", "touch m && git clean -fdx", "make && find . -delete", "sudo rm x",
                        "make > log && rm x", "rm $(cat list)", "xargs rm < list"] {
            XCTAssertNil(targets(command), command)
        }
    }
}
