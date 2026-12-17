import Foundation

/// Claude Code's UserPromptSubmit hook: refuses a prompt that carries a key before it reaches the
/// model. (Whether Claude Code still writes a refused prompt to history.jsonl is not checked here;
/// the daily `keyling scan` finds it there if so.) Built-in patterns only (no trufflehog), so it adds
/// milliseconds. The key is never echoed back; the message names only its type.
///
/// Fails open: if the input can't be read, the prompt goes through. Blocking every prompt because
/// of a bug here would be worse than missing one key, and `keyling scan` still finds it later.
enum PromptGuard {
    static let command = "prompt-check"

    /// Shapes of real keys, strict enough that prose and code rarely match.
    static let patterns: [(name: String, regex: NSRegularExpression)] = [
        ("PostHog personal API key", #"phx_[A-Za-z0-9]{30,}"#),
        ("GitHub token", #"\bgh[pousr]_[A-Za-z0-9]{36,}"#),
        ("GitHub token", #"github_pat_[A-Za-z0-9_]{50,}"#),
        ("Anthropic API key", #"sk-ant-[A-Za-z0-9_\-]{30,}"#),
        ("OpenAI API key", #"\bsk-(?!ant-)(proj-)?[A-Za-z0-9_\-]{40,}"#),
        ("AWS access key", #"\b(AKIA|ASIA)[0-9A-Z]{16}\b"#),
        ("Slack token", #"\bxox[abprs]-[A-Za-z0-9\-]{20,}"#),
        ("Slack webhook", #"hooks\.slack\.com/services/T[A-Z0-9]+/B[A-Z0-9]+/[A-Za-z0-9]{20,}"#),
        ("Discord webhook", #"discord(app)?\.com/api/webhooks/[0-9]+/[A-Za-z0-9_\-]{40,}"#),
        ("npm token", #"\bnpm_[A-Za-z0-9]{36,}"#),
        ("Grafana token", #"\bglsa_[A-Za-z0-9_]{30,}"#),
        ("private key", #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#),
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    /// Test values and blanked copies aren't keys.
    static func looksFake(_ s: String) -> Bool {
        let upper = s.uppercased()
        if upper.contains("REDACTED") || upper.contains("EXAMPLE") || upper.contains("XXXXXXXX") { return true }
        if s.hasPrefix("-----BEGIN") { return false }
        return Set(s).count < 10 // phx_aaaaaaaa…, ghp_000000…
    }

    /// The kinds of key in `text`, in order, each once.
    static func keys(in text: String) -> [String] {
        var out: [String] = []
        let range = NSRange(text.startIndex..., in: text)
        for (name, regex) in patterns {
            for m in regex.matches(in: text, range: range) {
                guard let r = Range(m.range, in: text), !looksFake(String(text[r])) else { continue }
                if !out.contains(name) { out.append(name) }
                break
            }
        }
        return out
    }

    static func message(for kinds: [String]) -> String {
        let what = kinds.count == 1 ? "a \(kinds[0])" : "keys (\(kinds.joined(separator: ", ")))"
        return """
        Keyling stopped this prompt: it contains \(what). It was not sent to Claude.
        Put the key in Keyling (`keyling secret add …`) and name it instead. If it was real and pasted anywhere before, rotate it.
        """
    }

    /// Reads the hook's JSON from stdin. Exit 2 blocks the prompt and shows stderr to the user.
    static func main() -> Int32 {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let prompt = object["prompt"] as? String else { return 0 }
        let kinds = keys(in: prompt)
        guard !kinds.isEmpty else { return 0 }
        FileHandle.standardError.write(Data((message(for: kinds) + "\n").utf8))
        return 2
    }
}
