import Foundation

/// `keyling rules`: what Keyling blocks for agents and the allowed way for each, built from the
/// same lists the delete guard and the proxy use, so it cannot drift from them.
enum AgentRules {
    static let command = "rules"
    /// Appended to Keyling's refusals so an agent finds this list.
    static let hint = " (see: keyling rules)"

    static func withHint(_ message: String) -> String {
        message.contains("keyling rules") ? message : message.trimmingCharacters(in: .whitespacesAndNewlines) + hint
    }

    struct Rule: Equatable {
        var id: String
        var title: String
        var blocked: String
        var allowed: String
        /// How the refusal looks, so an agent can tell which rule it hit.
        var recognise: String
        var details: [String] = []
    }

    static var all: [Rule] {
        let folders = CodeFolders.load().map { "~/" + $0 }.joined(separator: ", ")
        return [
            Rule(id: "deletes",
                 title: "Deleting what the user protects",
                 blocked: "Deleting or moving away a project folder in the code folders (" + folders + "), its git history, the code "
                     + "folders or the home folder, or anything on the user's protected list (`keyling protect list`). Everything else "
                     + "is deleted without asking.",
                 allowed: "Keyling shows the user a popup; if they approve with Touch ID, the command runs. If nobody answers within "
                     + "\(Int(DeleteGuard.popupTimeout)) s the answer is no. After a refusal don't repeat it and don't delete another "
                     + "way: tell the user what and why, and wait.",
                 recognise: "\"Keyling blocked this command: it deletes something the user protects\".",
                 details: ["A delete Keyling can't list (paths in a variable it can't expand) asks with the command shown: run the "
                               + "delete with the real paths alone in its own Bash call.",
                           "A script's own deletes run, and the user gets a notification."]),
            Rule(id: "git",
                 title: "git discarding uncommitted work",
                 blocked: "In a project in the code folders, a git command that throws away uncommitted changes (`git restore`, "
                     + "`checkout -- <file>`, `checkout -f`, `reset --hard`, `clean`, `stash drop`, `git rm`) asks the user, unless "
                     + "git or this session can restore what it loses.",
                 allowed: "Commit or stash first, or wait for the user's approval.",
                 recognise: "\"Keyling blocked this command: it deletes something the user protects\" from a git command."),
            Rule(id: "secret-files",
                 title: "Reading secret files",
                 blocked: "Reading these through Read, Grep, Glob or a Bash call that names them asks the user.",
                 allowed: "Do not read them another way. If a tool needs one (a dev .env with fake data), ask the user: they can allow "
                     + "that file in Keyling > Settings > Secret files. Use Keyling's sealed secrets for tokens (see sealed-secrets).",
                 recognise: "\"Keyling blocked this: it would read …, a secret file,\".",
                 details: SecretReads.guarded(codeFolders: CodeFolders.load()).map { "\($0.title): \($0.place)" }),
            Rule(id: "protected-files",
                 title: "Changing protected files",
                 blocked: "Changing what the user protects against change (`keyling protect list`), and files that switch Keyling's "
                     + "checks off or run code later: " + Protection.protectedFiles.map { "~/" + $0 }.joined(separator: ", ")
                     + ", the folders " + Protection.protectedFolders.map { "~/" + $0 }.joined(separator: ", ")
                     + ", git hooks, MCP configs and Keyling's own settings.",
                 allowed: "A Write, Edit or Bash call that changes one shows the user a popup and needs their Touch ID. Otherwise "
                     + "tell the user the change and why. Only the user changes the protected list.",
                 recognise: "\"Keyling blocked this: it would change …, which the user protects,\"."),
            Rule(id: "github",
                 title: "GitHub (gh)",
                 blocked: "gh never holds the token. Writes outside everyday issue, PR, label, review and Actions rerun work are refused. "
                     + "Each Claude Code session needs its own Touch ID once, and the first write to each repo asks once more (for all sessions, 12 h).",
                 allowed: "\"gh is locked\" or \"blocked by Keyling: Needs the user\": stop, tell the user GitHub is locked, and wait. "
                     + "Your next gh call that may ask (no KEYLING_NO_PROMPT) asks the user for Touch ID; a `keyling unlock` the user runs in "
                     + "their own terminal does not unlock it for you. \"the user is away\": nobody answered "
                     + "Touch ID and Keyling has told the user; do not poll, continue other work or stop. \"waiting for Touch ID\": "
                     + "wait, and start no parallel gh calls. Merging a PR and dispatching a workflow ask the user for Touch ID. Never run "
                     + "`keyling repin`, `secret` or `policy` yourself; tell the user the command. "
                     + "\"\(ProxyQueued.prefix) for the user's approval as #N\": while the user is away, opening a PR, merging, reviewing, "
                     + "commenting and dispatching a workflow wait in a queue the user approves later. It has not happened yet: keep working "
                     + "on what doesn't depend on it, don't retry, poll or do it another way, and tell the user it is queued as #N.",
                 recognise: "\"blocked by Keyling: Needs the user | Refused by policy | Try again in N s: …\"; exit 69, 77 or 75. "
                     + "\"\(ProxyQueued.prefix) …\" after \"gh:\", \"GraphQL:\" or \"HTTP 423:\" (gh exits 1): queued, not refused."),
            Rule(id: "releases",
                 title: "Releases and store uploads",
                 blocked: "Agents may not create, edit or upload GitHub releases, and never archive, upload or submit an app build.",
                 allowed: "The user does these themselves. Prepare everything else and tell them.",
                 recognise: "\"blocked by Keyling: releases are not for agents\"."),
            Rule(id: "sealed-secrets",
                 title: "Tokens and API keys",
                 blocked: "Agents never see a token. Reading one (`gh auth token`, `printenv`, `security`, the keychain, Keyling's sockets) "
                     + "is refused or shows only a stand-in.",
                 allowed: "Run the program through Keyling: `keyling exec <id> -- <program>` (`keyling secret list` shows the ids). The "
                     + "program gets the token in its variable, or talks to a local socket and Keyling adds the token per request.",
                 recognise: "\"Refused by policy: … may not read the environment\" or \"refusing to print the token\"."),
            Rule(id: "notify",
                 title: "Telling the user you are blocked",
                 blocked: "You cannot post to Discord or any webhook yourself.",
                 allowed: "`keyling notify \"<what you wait for>\"`. While the user is away it goes to their Discord, otherwise it shows on the Mac. "
                     + "At most \(AlertText.maxMessage) characters, \(AlertLedger.notifyPerCallerPerHour) per hour from one agent, "
                     + "\(AlertLedger.notifyPerHour) per hour in all. Links, mentions and key-like strings are removed. Keyling also "
                     + "tells the user by itself when an agent waits on them (gh locked, Touch ID, a delete) for a few minutes.",
                 recognise: "\"Try again in N s: too many messages\" (exit 75)."),
        ]
    }

    static let intro = "What Keyling blocks for agents, and the allowed way for each. Never look for a way around a block: use the allowed way, or tell the user and wait."

    static let footer = """
    Exit codes: 69 needs the user (do not retry), 75 try again later, 77 refused by policy (never retry), 64 usage.
        `keyling status` shows what is unlocked. `keyling rules --json` gives this list for programs.
    """

    static func text(_ rules: [Rule] = all) -> String {
        var out = intro + "\n"
        for rule in rules {
            out += "\n\(rule.title) [\(rule.id)]\n"
            out += "  Blocked: \(rule.blocked)\n"
            out += "  Allowed way: \(rule.allowed)\n"
            out += "  Looks like: \(rule.recognise)\n"
            for detail in rule.details { out += "  - \(detail)\n" }
        }
        return out + "\n" + footer + "\n"
    }

    static func json(_ rules: [Rule] = all) throws -> String {
        let object: [String: Any] = [
            "intro": intro,
            "rules": rules.map { ["id": $0.id, "title": $0.title, "blocked": $0.blocked, "allowed": $0.allowed,
                                  "recognise": $0.recognise, "details": $0.details] as [String: Any] },
            "exitCodes": ["64": "usage", "69": "needs the user; do not retry", "75": "try again later", "77": "refused by policy; never retry"],
            "sandboxDenial": "Operation not permitted",
        ]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}
