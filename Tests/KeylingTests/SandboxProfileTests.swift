import XCTest
@testable import Keyling

/// Runs in CI, unlike the ShellSandbox suite: no nested sandbox, no real home folder.
final class SandboxProfileTests: XCTestCase {
    private let home = "/Users/someone", support = "/Users/someone/Library/Application Support/Keyling"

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
