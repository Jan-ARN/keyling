import XCTest
@testable import Keyling

final class SandboxHintTests: XCTestCase {
    private func hook(_ response: Any, tool: String = "Bash") -> Data {
        try! JSONSerialization.data(withJSONObject: ["tool_name": tool, "tool_response": response])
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
                                                               "error": "Exit code 1\nrm: src/a.ts: Operation not permitted"])
        let context = try XCTUnwrap(SandboxHint.context(for: data))
        XCTAssertEqual(context.event, "PostToolUseFailure")
        XCTAssertTrue(context.text.contains("keyling sandbox allow"))
    }
}
