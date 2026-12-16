import Foundation

/// Claude Code's PostToolUse hook: the sandbox's refusals reach the agent as a bare "Operation not
/// permitted", which looks like a broken disk and invites retries. This names Keyling as the cause.
enum SandboxHint {
    static let command = "sandbox-hint"

    static let text = """
        Keyling's sandbox caused the "Operation not permitted" above. It refuses deletes and renames in the home folder, \
        reads of secret files and some programs inside Bash calls. Do not retry it or work around it. A plain `rm` with the \
        real paths gets the user a popup; git that changes checked-out files must be a plain git call. If git stopped half-way, \
        tell the user before doing anything else. "unable to unlink old" means git wanted to change a file that controls \
        Claude's safety checks and kept the old one: name it to the user, who can approve it when you run the same git \
        command again, or run it in their own terminal (after a checkout or switch, `git checkout -- <file>`). \
        "could not write config file" means git wanted to change a repo's config (`git config`, `remote add`, an \
        upstream, `branch -m`), which only the user may: ask them to run that command in their own terminal. After \
        `git push -u` the push itself went through, only the upstream is missing: keep using `git push origin <branch>`. \
        `git clone` and `git init` work when they are the whole Bash call, without `-c` or `--template`.
        """ + AgentRules.hint

    static func context(for data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["tool_name"] as? String == "Bash" else { return nil }
        let response = object["tool_response"]
        let output: String
        if let text = response as? String {
            output = text
        } else if let fields = response as? [String: Any] {
            output = ["stdout", "stderr", "output"].compactMap { fields[$0] as? String }.joined(separator: "\n")
        } else {
            return nil
        }
        guard output.contains("Operation not permitted") || output.contains("unable to unlink"),
              !output.contains("keyling rules") else { return nil }
        return text
    }

    static func main() -> Int32 {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let context = context(for: data) else { return 0 }
        let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PostToolUse", "additionalContext": context]]
        if let json = try? JSONSerialization.data(withJSONObject: output) {
            FileHandle.standardOutput.write(json)
        }
        return 0
    }
}
