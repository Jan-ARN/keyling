import Foundation

/// Claude Code's PostToolUse and PostToolUseFailure hook: the sandbox's refusals reach the agent as a bare "Operation not
/// permitted", which looks like a broken disk and invites retries. This names Keyling as the cause.
enum SandboxHint {
    static let command = "sandbox-hint"

    /// What the refusal was, judged from the command and its output; each case has one instruction.
    enum Case: CaseIterable {
        case git, xcodebuild, swiftBuild, renameSave, deleteTheGuardCantSee, toolDeletesItsFolder, processList, browser, other

        var text: String {
            let lead = "Keyling's sandbox refused this. Don't repeat the same command; "
            let advice = switch self {
            case .git:
                "git stopped because the sandbox kept a file. If git stopped half-way, tell the user before doing anything else. "
                    + "Git that changes checked-out files must be a plain git call. \"unable to unlink old\" means git wanted to change "
                    + "a file that controls Claude's safety checks and kept the old one: name it to the user, who can approve it when you "
                    + "run the same git command again, or run it in their own terminal (after a checkout or switch, `git checkout -- <file>`)."
            case .xcodebuild:
                "xcodebuild is not possible inside the sandbox. Ask the user to run it in their terminal."
            case .swiftBuild:
                "add --disable-sandbox to swift build or swift test (sandboxes can't nest)."
            case .renameSave:
                "this tool saves by renaming a new copy over the file, which the sandbox refuses. Use the Edit tool or write the file in place."
            case .deleteTheGuardCantSee:
                "run the rm or mv with the real paths alone in its own Bash call. Keyling can't see paths inside a chain, script or "
                    + "variable; on its own it goes through or the user is asked."
            case .toolDeletesItsFolder:
                "a tool deleted a folder it generates. Ask the user to run `keyling sandbox allow <folder name>` in their terminal."
            case .processList:
                "ps and top are setuid, which the sandbox can't start. Use `pgrep -fl <name>` instead."
            case .browser:
                "Chrome and Firefox can't start here. In a script, connect over CDP to `keyling browser chrome [--headless]` "
                    + "(`keyling rules` shows how); to look at a page, use the Chrome DevTools or Firefox MCP tools."
            case .other:
                "the sandbox refuses deletes and renames in the code folders, reads of secret files and some programs. Do it the "
                    + "allowed way, or tell the user what you need."
            }
            return lead + advice + AgentRules.hint
        }
    }

    /// How a refused browser launch reads: node's "spawn <path> EPERM", or a shell's "Operation not permitted".
    static func isBrowserRefusal(_ output: String) -> Bool {
        let browser = "MacOS/(Google Chrome|Chromium|firefox|Firefox Nightly|Microsoft Edge|Brave Browser)"
        return output.range(of: browser + #"[^\n]*(EPERM|operation not permitted)|operation not permitted: [^\n]*"# + browser,
                            options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func classify(command: String, output: String) -> Case {
        let has = { (text: String, pattern: String) in
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if has(output, #"operation not permitted: (ps|top)\b"#) { return .processList }
        if has(output, "unable to unlink")
            || has(command, #"\bgit\s+(-C\s+\S+\s+)?(checkout|switch|merge|pull|rebase|cherry-pick|revert|am|stash)\b"#) { return .git }
        if has(command, #"\bxcodebuild\b"#) { return .xcodebuild }
        if has(command, #"\bswift\s+(build|test|run)\b"#) && !command.contains("--disable-sandbox") { return .swiftBuild }
        if DeleteGuard.matches([DeleteGuard.movePattern], command) { return .deleteTheGuardCantSee }
        if has(output, "permission to save the file|rename") || has(command, #"\bperl\b[^\n;&|]*\s-[A-Za-z]*i|\bswift[- ]format\b[^\n;&|]*\s-i\b|--write\b"#) {
            return .renameSave
        }
        if DeleteGuard.looksLikeDelete(command) || has(command, #"\$[A-Za-z_{(]"#) { return .deleteTheGuardCantSee }
        if has(output, #"\b(rmdir|unlink|rm|remove|failed to remove)\b"#) { return .toolDeletesItsFolder }
        return .other
    }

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
        if isBrowserRefusal(all) { return (event, Case.browser.text) }
        // The way programs print the error ("rm: a: Operation not permitted"), not code or docs that mention it.
        guard all.range(of: #"(: |\] )operation not permitted|unable to unlink|permission to save the file|does not contain an Xcode project"#,
                        options: [.regularExpression, .caseInsensitive]) != nil,
              !all.contains("keyling rules") else { return nil }
        let command = (object["tool_input"] as? [String: Any])?["command"] as? String ?? ""
        // A reader that succeeded printed a file that mentions the error; a refused read fails.
        if event == "PostToolUse", DeleteGuard.withoutLeadingCd(command)
            .range(of: #"^\s*(cat|sed\s+-n|head|tail|grep|rg|less|nl|bat|git\s+(show|diff|log))\b"#, options: .regularExpression) != nil { return nil }
        return (event, classify(command: command, output: all).text)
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
