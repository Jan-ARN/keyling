import XCTest
@testable import Keyling

final class SandboxHintTests: XCTestCase {
    private func hook(_ response: Any, tool: String = "Bash", command: String = "rm a.ts") -> Data {
        try! JSONSerialization.data(withJSONObject: ["tool_name": tool, "tool_input": ["command": command], "tool_response": response])
    }

    func testNamesKeylingOnlyForItsRefusals() {
        XCTAssertNotNil(SandboxHint.context(for: hook(["stdout": "", "stderr": "rm: a.ts: Operation not permitted"])))
        XCTAssertNotNil(SandboxHint.context(for: hook("error: unable to unlink old 'src/a.ts': Operation not permitted")))
        XCTAssertNil(SandboxHint.context(for: hook(["stdout": "ok", "stderr": ""])))
        XCTAssertNil(SandboxHint.context(for: hook(["stderr": "Keyling stopped this … (see: keyling rules)"])), "already explained")
        XCTAssertNil(SandboxHint.context(for: hook("Operation not permitted", tool: "Read")))
        XCTAssertNotNil(SandboxHint.context(for: hook(["stdout": "Error: EPERM: operation not permitted, rmdir 'src'"])))
        XCTAssertNotNil(SandboxHint.context(for: hook("error: You don’t have permission to save the file “a.swift” in the folder “src”.")), "Foundation's atomic save")
    }

    /// A Bash call that exits nonzero reaches PostToolUseFailure, with the output in `error`.
    func testAFailedCallGetsTheHintToo() throws {
        let data = try JSONSerialization.data(withJSONObject: ["tool_name": "Bash", "hook_event_name": "PostToolUseFailure",
                                                               "tool_input": ["command": "echo x > a && rm a"],
                                                               "error": "Exit code 1\nrm: a: Operation not permitted"])
        let context = try XCTUnwrap(SandboxHint.context(for: data))
        XCTAssertEqual(context.event, "PostToolUseFailure")
        XCTAssertEqual(context.text, SandboxHint.Case.deleteTheGuardCantSee.text)
    }

    func testEachRefusalGetsItsOwnInstruction() {
        let eperm = "Operation not permitted"
        let cases: [(String, String, SandboxHint.Case)] = [
            ("mkdir -p out && rm -rf out", "rm: out: " + eperm, .deleteTheGuardCantSee),
            ("D=src; rm -rf $D", "rm: src: " + eperm, .deleteTheGuardCantSee),
            ("python3 -c 'import shutil; shutil.rmtree(\"x\")'", "PermissionError: [Errno 1] " + eperm, .deleteTheGuardCantSee),
            ("perl -pi -e s/a/b/ src/a.rs", "failed to rename work file: " + eperm, .renameSave),
            ("swift format -i src/a.swift", "You don’t have permission to save the file “a.swift”", .renameSave),
            ("npx prettier --write src", "EPERM: operation not permitted, rename", .renameSave),
            ("mv src/.a.swp src/a.rs", "mv: rename src/.a.swp to src/a.rs: " + eperm, .renameSave),
            ("swift build", "sandbox-exec: sandbox_apply: " + eperm, .swiftBuild),
            ("swift test --filter X", "sandbox_apply: " + eperm, .swiftBuild),
            ("xcodebuild -scheme App build", "error: The directory x does not contain an Xcode project, workspace or package.", .xcodebuild),
            ("npm run build", "Error: EPERM: operation not permitted, rmdir 'dist/gen'", .toolDeletesItsFolder),
            ("git checkout main", "error: unable to unlink old 'a.ts': " + eperm, .git),
            ("git stash", "fatal: Could not reset index file: " + eperm, .git),
            ("cat ~/.ssh/id_ed25519", "cat: " + eperm, .other),
        ]
        for (command, output, expected) in cases {
            XCTAssertEqual(SandboxHint.classify(command: command, output: output), expected, command)
            XCTAssertEqual(SandboxHint.context(for: hook(output, command: command))?.text, expected.text, command)
        }
    }

    /// One instruction each, and never "don't retry" next to "run it this way".
    func testTheTextsAreShortAndDontContradictThemselves() {
        for c in SandboxHint.Case.allCases {
            XCTAssertLessThan(c.text.count, c == .git ? 600 : 300, "\(c)")
            XCTAssertFalse(c.text.localizedCaseInsensitiveContains("do not retry"), "\(c)")
            XCTAssertFalse(c.text.contains("sed -i"), "sed -i gets a pass now")
        }
    }
}
