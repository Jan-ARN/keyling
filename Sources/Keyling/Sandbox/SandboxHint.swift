import Foundation

/// Claude Code's PostToolUse and PostToolUseFailure hook: the sandbox's refusals reach the agent as a bare "Operation not
/// permitted", which looks like a broken disk and invites retries. This names Keyling as the cause.
enum SandboxHint {
    static let command = "sandbox-hint"

    static let text = """
        Keyling's sandbox caused the "Operation not permitted" above. It refuses deletes and renames in the code folders \
        (unless git can restore the files or this session made them), reads of secret files and some programs inside Bash \
        calls. Do not retry it or work around it. To delete, run a plain `rm` (or `git clean`, `find -delete`) with the real \
        paths in its own Bash call, not inside a script, a variable or a chain: Keyling then sees the paths and lets it through, \
        or asks the user. Split a command that builds and deletes into separate calls. If a tool deletes its own generated \
        folder, ask the user to run `keyling sandbox allow <folder name>` in their terminal. To change a file, use the Edit tool \
        or write it in place: `sed -i` and tools that rename a new copy over a file are refused there. Git that changes checked-out files \
        must be a plain git call. If git stopped half-way, tell the user before doing anything else. "unable to unlink old" \
        means git wanted to change a file that controls Claude's safety checks and kept the old one: name it to the user, who \
        can approve it when you run the same git command again, or run it in their own terminal (after a checkout or switch, \
        `git checkout -- <file>`).
        """ + AgentRules.hint

    /// PostToolUse for a call that exited 0 (its output still shows the refusal), PostToolUseFailure for one that failed.
    static func context(for data: Data) -> (event: String, text: String)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["tool_name"] as? String == "Bash" else { return nil }
        let event = object["hook_event_name"] as? String ?? "PostToolUse"
        var output = [object["error"] as? String].compactMap { $0 }
        if let text = object["tool_response"] as? String {
            output.append(text)
        } else if let fields = object["tool_response"] as? [String: Any] {
            output += ["stdout", "stderr", "output"].compactMap { fields[$0] as? String }
        }
        let all = output.joined(separator: "\n")
        guard all.range(of: #"operation not permitted|\bEPERM\b|unable to unlink|permission to save the file"#, options: [.regularExpression, .caseInsensitive]) != nil,
              !all.contains("keyling rules") else { return nil }
        return (event, text)
    }

    static func main() -> Int32 {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let context = context(for: data) else { return 0 }
        let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": context.event, "additionalContext": context.text]]
        if let json = try? JSONSerialization.data(withJSONObject: output) {
            FileHandle.standardOutput.write(json)
        }
        return 0
    }
}
