import XCTest
@testable import devlogin

final class DiskSpaceTests: XCTestCase {
    private var root: String!
    private var home: String!
    private var main: String!
    private var trash: String!

    override func setUpWithError() throws {
        let tmp = realpath(NSTemporaryDirectory(), nil).map { defer { free($0) }; return String(cString: $0) }!
        root = tmp + "/disk-space-\(UUID().uuidString)"
        home = root + "/home"
        main = home + "/workspace/app"
        trash = root + "/trash"
        try FileManager.default.createDirectory(atPath: main, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
        git(main, "init", "-q", "-b", "master")
        try "node_modules/\n".write(toFile: main + "/.gitignore", atomically: false, encoding: .utf8)
        try "fn main() {}\n".write(toFile: main + "/main.rs", atomically: false, encoding: .utf8)
        git(main, "add", "-A")
        git(main, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "one")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    @discardableResult
    private func git(_ dir: String, _ args: String...) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try! p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    private func addWorktree(_ name: String) -> String {
        let path = home + "/workspace/" + name
        git(main, "worktree", "add", "-q", "-b", name, path)
        return path
    }

    private func item(_ path: String) -> DiskSpace.Item {
        let record = DiskSpace.worktrees(of: main).first { $0.path == path }!
        return DiskSpace.worktreeItem(record, home: home, mainRepos: [main], processes: [])
    }

    private func move(_ url: URL) throws {
        try FileManager.default.moveItem(atPath: url.path, toPath: trash + "/" + UUID().uuidString)
    }

    // MARK: Gate

    /// The folders a cleanup must never take, whatever the scan said. 2026-12-02: an empty path
    /// made `rm -rf` take ~/workspace.
    func testGateRefusesTopLevelPaths() {
        for path in ["", "/", home!, home + "/workspace", home + "/Library", main!, home + "/workspace/"] {
            for removal in [DiskSpace.Removal.delete, .trash, .worktree(main: main, admin: main + "/.git/worktrees/x"),
                            .simulator(udid: "2C112FFC-FEB7-4805-BD0C-774D986482E6")] {
                let item = DiskSpace.Item(group: .caches, title: "x", place: "", path: path, verdict: .safe, reasons: [], removal: removal)
                XCTAssertNotNil(DiskSpace.mayRemove(item, home: home, mainRepos: [main]), "\(path) \(removal)")
            }
        }
    }

    func testGateRefusesLinksAndSourceFolders() throws {
        try FileManager.default.createDirectory(atPath: main + "/src", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home + "/workspace/app-link", withDestinationPath: main)
        let source = DiskSpace.Item(group: .buildOutput, title: "src", place: "", path: main + "/src", verdict: .safe, reasons: [], removal: .delete)
        XCTAssertEqual(DiskSpace.mayRemove(source, home: home, mainRepos: [main]), "it is not a build or cache folder")
        let link = DiskSpace.Item(group: .buildOutput, title: "x", place: "", path: home + "/workspace/app-link/node_modules", verdict: .safe, reasons: [], removal: .delete)
        XCTAssertNotNil(DiskSpace.mayRemove(link, home: home, mainRepos: [main]))
        let notClaude = DiskSpace.Item(group: .claudeTemp, title: "x", place: "", path: main + "/src", verdict: .safe, reasons: [], removal: .trash)
        XCTAssertNotNil(DiskSpace.mayRemove(notClaude, home: home, mainRepos: [main]))
    }

    // MARK: Worktrees

    func testCleanWorktreeIsSafe() throws {
        let wt = addWorktree("done")
        try FileManager.default.createDirectory(atPath: wt + "/node_modules/pkg", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: wt + "/.env", withDestinationPath: main + "/.env")
        try "x\n".write(toFile: main + "/.git/info/exclude", atomically: false, encoding: .utf8)
        let result = item(wt)
        XCTAssertEqual(result.verdict, .safe, result.reasons.joined(separator: " "))
        XCTAssertEqual(result.reasons.first, "Nothing in it is missing from git.")
    }

    func testUnsavedWorkNeedsALook() throws {
        let untracked = addWorktree("new-file")
        try "draft".write(toFile: untracked + "/notes.md", atomically: false, encoding: .utf8)
        XCTAssertEqual(item(untracked).verdict, .check)
        XCTAssertTrue(item(untracked).reasons.contains { $0.contains("“notes.md”") })

        let changed = addWorktree("changed")
        try "fn main() { changed() }\n".write(toFile: changed + "/main.rs", atomically: false, encoding: .utf8)
        XCTAssertEqual(item(changed).verdict, .check)

        // Personal plan docs are hidden through .git/info/exclude: git calls the tree clean.
        let plan = addWorktree("plan")
        try "PLAN.md\n".write(toFile: main + "/.git/info/exclude", atomically: false, encoding: .utf8)
        try "plan".write(toFile: plan + "/PLAN.md", atomically: false, encoding: .utf8)
        XCTAssertEqual(item(plan).verdict, .check)
        XCTAssertTrue(item(plan).reasons.contains { $0.contains("aren't build output: “PLAN.md”") }, item(plan).reasons.joined())
    }

    func testLockedOrBusyWorktreeIsKept() {
        let locked = addWorktree("locked")
        git(main, "worktree", "lock", locked)
        XCTAssertEqual(item(locked).verdict, .keep)

        let busy = addWorktree("busy")
        let record = DiskSpace.worktrees(of: main).first { $0.path == busy }!
        let process = DiskSpace.Process(pid: 1, name: "claude", cwd: busy + "/src")
        let result = DiskSpace.worktreeItem(record, home: home, mainRepos: [main], processes: [process])
        XCTAssertEqual(result.verdict, .keep)
        XCTAssertTrue(result.reasons.contains("In use right now by a Claude Code session."))
    }

    /// The agent can write git's records. One pointing at ~/workspace must not become a worktree to remove.
    func testForgedWorktreeRecordIsRefused() throws {
        let wt = addWorktree("forged")
        let admin = DiskSpace.worktrees(of: main).first { $0.path == wt }!.admin
        try (home + "/workspace/.git\n").write(toFile: admin + "/gitdir", atomically: false, encoding: .utf8)
        let record = DiskSpace.worktrees(of: main).first { $0.admin == admin }!
        XCTAssertEqual(record.path, home + "/workspace")
        let result = DiskSpace.worktreeItem(record, home: home, mainRepos: [main], processes: [])
        XCTAssertEqual(result.removal, .none)
        let forced = DiskSpace.Item(group: .worktrees, title: "x", place: "", path: home + "/workspace", verdict: .safe, reasons: [],
                                    removal: .worktree(main: main, admin: admin))
        XCTAssertNotNil(DiskSpace.mayRemove(forced, home: home, mainRepos: [main]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: main + "/main.rs"))
    }

    func testSubmoduleIsPartOfTheWorktreeButANestedRepoIsNot() throws {
        let wt = addWorktree("sub")
        try FileManager.default.createDirectory(atPath: wt + "/lib", withIntermediateDirectories: true)
        try "gitdir: \(main!)/.git/worktrees/sub/modules/lib\n".write(toFile: wt + "/lib/.git", atomically: false, encoding: .utf8)
        XCTAssertFalse(DiskSpace.containsNestedRepo(wt, main: main))
        try FileManager.default.createDirectory(atPath: wt + "/other/.git", withIntermediateDirectories: true)
        XCTAssertTrue(DiskSpace.containsNestedRepo(wt, main: main))
    }

    func testRepoConfigCannotRunAProgramDuringTheScan() throws {
        let wt = addWorktree("hostile")
        let marker = root + "/ran"
        try "[core]\n\tfsmonitor = touch \(marker)\n".write(toFile: main + "/.git/config", atomically: false, encoding: .utf8)
        _ = item(wt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
    }

    func testRemovingAWorktreeKeepsTheBranchAndTrashesTheRest() throws {
        let wt = addWorktree("finished")
        try FileManager.default.createDirectory(atPath: wt + "/node_modules/pkg", withIntermediateDirectories: true)
        try "x".write(toFile: wt + "/node_modules/pkg/index.js", atomically: false, encoding: .utf8)
        let outcome = DiskSpace.remove([item(wt)], home: home, trash: move)
        XCTAssertEqual(outcome.problems, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: wt))
        XCTAssertEqual(git(main, "rev-parse", "--verify", "-q", "refs/heads/finished"), 0, "the branch stays")
        XCTAssertTrue(DiskSpace.worktrees(of: main).isEmpty, "git forgot the worktree")
        let trashed = try FileManager.default.contentsOfDirectory(atPath: trash)
        XCTAssertEqual(trashed.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: trash + "/" + trashed[0] + "/node_modules"), "build folders are deleted, not trashed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash + "/" + trashed[0] + "/main.rs"))
    }

    // MARK: Build folders

    func testOnlyIgnoredBuildFoldersAreOffered() throws {
        try FileManager.default.createDirectory(atPath: main + "/node_modules/x", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: main + "/build", withIntermediateDirectories: true)
        try "tracked".write(toFile: main + "/build/keep.txt", atomically: false, encoding: .utf8)
        git(main, "add", "build/keep.txt")
        let found = DiskSpace.buildFolders(in: main, home: home, processes: [])
        XCTAssertEqual(found.map(\.title), ["node_modules"])
        let outcome = DiskSpace.remove(found, home: home, trash: move)
        XCTAssertEqual(outcome.problems, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: main + "/node_modules"))
        let tracked = DiskSpace.Item(group: .buildOutput, title: "build", place: "", path: main + "/build", verdict: .safe, reasons: [], removal: .delete)
        XCTAssertEqual(DiskSpace.remove([tracked], home: home, trash: move).problems, ["build: not removed, git doesn't ignore it."])
        XCTAssertTrue(FileManager.default.fileExists(atPath: main + "/build/keep.txt"))
    }

    func testSizeDoesNotFollowLinks() throws {
        let big = root + "/big"
        try FileManager.default.createDirectory(atPath: big, withIntermediateDirectories: true)
        try Data(count: 1_000_000).write(to: URL(fileURLWithPath: big + "/blob"))
        try FileManager.default.createSymbolicLink(atPath: main + "/linked", withDestinationPath: big)
        XCTAssertEqual(DiskSpace.size(main + "/linked"), 0)
        XCTAssertGreaterThan(DiskSpace.size(big), 900_000)
    }

    func testFindsMainRepos() {
        XCTAssertEqual(DiskSpace.mainRepos(home: home), [main])
        XCTAssertEqual(CodeFolders.projectName("-Users-me-workspace-my-app", folders: ["workspace"]), "my-app")
    }
}
