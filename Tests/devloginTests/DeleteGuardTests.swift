import XCTest
@testable import devlogin

final class DeleteGuardTests: XCTestCase {
    private var root: URL!
    private var home: String!

    override func setUpWithError() throws {
        let tmp = realpath(NSTemporaryDirectory(), nil).map { defer { free($0) }; return String(cString: $0) }!
        root = URL(fileURLWithPath: tmp)
            .appendingPathComponent("delete-guard-\(UUID().uuidString)")
        home = root.appendingPathComponent("home").path
        let repo = root.appendingPathComponent("home/workspace/app")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "x".write(to: repo.appendingPathComponent("main.rs"), atomically: true, encoding: .utf8)
        try "y".write(to: root.appendingPathComponent("home/workspace/notes.md"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var environment: [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/zsh", "HOME": home]
    }

    private func input(_ command: String, cwd: String? = nil) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "tool_name": "Bash", "tool_input": ["command": command], "cwd": cwd ?? home + "/workspace/app",
        ])
    }

    func testRecognisesDeletes() {
        for command in ["rm -rf build", "rm file.txt", "/bin/rm -r x", "sudo rm -rf /", "find . -name '*.o' -delete",
                        "git clean -fdx", "git worktree remove --force ../wt", "rsync -a --delete a/ b/",
                        "ls | xargs rm", "echo hi; \\rm -f x", "rmdir empty", "python3 -c 'import shutil; shutil.rmtree(p)'",
                        "node -e \"fs.rmSync('x', {recursive: true})\"", "x=1 && (rm -rf \"$x\")"] {
            XCTAssertTrue(DeleteGuard.looksLikeDelete(command), command)
        }
    }

    func testLeavesOtherCommandsAlone() {
        for command in ["ls -la", "git status", "git rm --cached x", "npm run format", "cargo fmt", "grep -rn term src",
                        "echo confirm", "git log --format=%H", "firmware --check"] {
            XCTAssertFalse(DeleteGuard.looksLikeDelete(command), command)
        }
    }

    func testNotABashCallPasses() {
        let data = try! JSONSerialization.data(withJSONObject: ["tool_name": "Read", "tool_input": ["file_path": "/x"]])
        let result = DeleteGuard.decide(data, environment: environment, home: home) { _ in XCTFail("asked") }
        XCTAssertEqual(result.code, 0)
    }

    /// The command that deleted ~/workspace on 2026-12-02: zsh does not split `$x`, so `$2` is
    /// empty and the target is the whole folder. The preview must name it, and delete nothing.
    func testPreviewResolvesTheEmptyVariableAndDeletesNothing() {
        let command = #"x="app pitlane"; set -- $x; p=$2; [[ $p = /* ]] || p=\#(home!)/workspace/$p; rm -rf "$p""#
        var asked: String?
        let result = DeleteGuard.decide(input(command), environment: environment, home: home) { reason in
            asked = reason
            throw CLIError("denied in test")
        }
        XCTAssertEqual(result.code, 2)
        XCTAssertTrue(asked?.contains("⚠ ~/workspace (") == true, asked ?? "")
        XCTAssertTrue(result.message.contains("1 git repo"), result.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home + "/workspace/app/main.rs"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home + "/workspace/notes.md"))
    }

    func testApprovalLetsTheCommandRun() {
        let result = DeleteGuard.decide(input("rm -rf " + home + "/workspace/notes.md"), environment: environment, home: home) { _ in }
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home + "/workspace/notes.md"), "the guard itself never deletes")
    }

    func testAbsoluteRmAndFindDeleteAreRecorded() {
        let command = "/bin/rm -f notes.md; find " + home + "/workspace/app -name '*.rs' -delete"
        let preview = DeleteGuard.preview(command: command, cwd: home + "/workspace", shell: "/bin/zsh", environment: environment)
        XCTAssertEqual(Set(preview.targets.map(\.path)), [home + "/workspace/notes.md", home + "/workspace/app/main.rs"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: home + "/workspace/app/main.rs"))
    }

    func testEmptyArgumentIsFlagged() {
        let preview = DeleteGuard.preview(command: #"rm -rf """#, cwd: home, shell: "/bin/zsh", environment: environment)
        XCTAssertEqual(preview.targets, [DeleteGuard.Target(tool: "rm", path: "")])
        XCTAssertEqual(DeleteGuard.warning(for: "", home: home, cwd: home), "empty path: a variable in the command came out empty")
    }

    func testPreviewCannotWriteOrReachTheNetwork() {
        let marker = home + "/workspace/written"
        let command = "echo x > " + marker + "; /usr/bin/curl -s -m 2 https://example.com > /dev/null && touch " + marker + "2; rm -f x"
        _ = DeleteGuard.preview(command: command, cwd: home, shell: "/bin/zsh", environment: environment)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker + "2"))
    }

    func testWarnings() {
        XCTAssertEqual(DeleteGuard.warning(for: "/", home: home, cwd: "/tmp"), "the whole disk")
        XCTAssertEqual(DeleteGuard.warning(for: home, home: home, cwd: "/tmp"), "your whole home folder")
        XCTAssertNotNil(DeleteGuard.warning(for: home + "/workspace", home: home, cwd: "/tmp"))
        XCTAssertNotNil(DeleteGuard.warning(for: home + "/workspace/app", home: home, cwd: home + "/workspace/app/src"))
        XCTAssertNil(DeleteGuard.warning(for: home + "/workspace/app/build", home: home, cwd: home + "/workspace/app"))
    }
}
