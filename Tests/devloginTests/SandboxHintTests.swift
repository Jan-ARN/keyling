import XCTest
@testable import devlogin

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
    }
}
