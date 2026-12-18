import Foundation

/// `keyling rules`: what Keyling blocks for agents and the allowed way for each, built from the
/// same lists the sandbox, the delete guard and the proxy use, so it cannot drift from them.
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
        let sandbox = ShellSandbox.self
        let forcing = sandbox.forcingGitWords.sorted()
        let refusedNames = sandbox.refusedPrograms.map { URL(fileURLWithPath: $0).lastPathComponent }
        let refusedTools = refusedNames.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return [
            Rule(id: "deletes",
                 title: "Deleting or moving files in the code folders",
                 blocked: "Inside Claude Code's Bash calls nothing in the code folders (" + CodeFolders.load().map { "~/" + $0 }.joined(separator: ", ")
                     + "), /Applications or /Volumes may be deleted or renamed, by any program, except build and cache folders, "
                     + "temp files and git's own bookkeeping. Saves that rename a new copy over a file count as deletes; `sed -i` on an existing file goes through.",
                 allowed: "Run a plain `rm` (or `git clean`, `find -delete`) with the real paths in its own Bash call. Files git can restore "
                     + "and files made this session go through without asking; otherwise Keyling shows the user a popup, and if they approve "
                     + "with Touch ID that exact command runs once (the pass lasts \(Int(sandbox.passLifetime)) s). If nobody answers "
                     + "within \(Int(DeleteGuard.popupTimeout)) s the answer is no. After a refusal don't repeat the same command and don't "
                     + "delete another way: do it as below, or tell the user what and why, and wait.",
                 recognise: "\"Keyling blocked this command: it deletes files\", or \"Operation not permitted\" from rm, mv, perl -i or a script.",
                 details: ["Free to delete: folders named " + sandbox.rebuildableNames.joined(separator: ", "),
                           "Free to delete under ~: " + sandbox.rebuildableHomePaths.joined(separator: ", "),
                           "Never, even with approval: git objects, refs and logs.",
                           "Delete in a chain, script or variable: run the rm with the real paths alone in its own Bash call.",
                           "mv: a plain mv goes through when it stays in its repo; what it replaces or takes out of the repo counts as a delete.",
                           "perl -pi, swift format -i, --write tools that rename: use the Edit tool or write the file in place.",
                           "swift build / swift test: add --disable-sandbox (sandboxes can't nest).",
                           "xcodebuild: not possible inside the sandbox; ask the user to run it in their terminal.",
                           "A tool deletes a folder it generates: ask the user to run `keyling sandbox allow <folder name>`."]),
            Rule(id: "git",
                 title: "git commands that rewrite the working tree",
                 blocked: "A git command that changes checked-out files may only delete what git can restore, and only as a plain git call.",
                 allowed: "Make the Bash call git and read-only programs only: `git " + sandbox.gitWorkingTreeCommands.sorted().joined(separator: "|")
                     + " …`, chained with &&, || or ;, optionally after a `cd <dir>` or with `git -C <dir>`. Quoted messages like "
                     + "`-m \"fix(scope): x\"` are fine, so are `2>&1`, `>/dev/null` and pipes into read-only filters. Read-only programs: "
                     + sandbox.readOnlyPrograms.sorted().joined(separator: ", ") + ". Other programs may follow the last of "
                     + "those git commands, chained with && (`git pull && npm install`). No `git -c`, variables, $(), backticks, loops, "
                     + "globs, and no other programs before the git commands. The other git commands allowed in that call: "
                     + sandbox.gitTreeNeutralCommands.joined(separator: ", ") + ". Discards (`git restore`, `checkout .`, `checkout -f`, "
                     + "`switch --discard-changes`, `reset --hard`, `git rm`, `stash drop`) ask the user when they lose uncommitted work.",
                 recognise: "\"Keyling stopped this before it ran: git commands that change checked-out files…\", or "
                     + "\"Operation not permitted\" or \"unable to unlink\" from git checkout, pull, rebase, stash and the like.",
                 details: ["Refused in a plain git call (needs the user): " + forcing.joined(separator: " ")
                               + ", and anything starting with -f or --exec, except a checkout's or switch's -f and --discard-changes",
                           "Untracked and ignored files, uncommitted changes and submodules are kept unless the call saves them "
                               + "first: a `git commit` chained with && before the rewrite (after `git add -A`, new files too), or "
                               + "`git stash` (with -u or -a, untracked or ignored files too).",
                           "\"Untracked working tree files would be overwritten\": git itself refuses, often because an earlier "
                               + "attempt failed half-way. Delete those files with a plain `rm` in its own call, then run the git call again."]),
            Rule(id: "secret-files",
                 title: "Reading secret files",
                 blocked: "Bash calls may not read these files.",
                 allowed: "Do not read them another way. If a tool needs one (a dev .env with fake data), ask the user: they can allow "
                     + "that file in Keyling > Settings > Secret files, for 1 hour, 1 day or until removed. Use Keyling's sealed "
                     + "secrets for tokens (see sealed-secrets).",
                 recognise: "\"Operation not permitted\" when reading the file, although `ls` or `test -e` sees it.",
                 details: SecretReads.guarded(codeFolders: CodeFolders.load()).map { "\($0.title): \($0.place)" }),
            Rule(id: "protected-files",
                 title: "Changing Claude Code, shell and Keyling settings",
                 blocked: "Writes to files that switch protection off or run code later: "
                     + sandbox.protectedFiles.map { "~/" + $0 }.joined(separator: ", ") + ", and the folders "
                     + sandbox.protectedFolders.map { "~/" + $0 }.joined(separator: ", ") + ", git hooks and Keyling's own settings.",
                 allowed: "A Write or Edit of one of them shows the user a popup and needs their Touch ID. Otherwise tell the user the change and why.",
                 recognise: "\"Keyling blocked this: … controls Claude's safety checks\", or \"Operation not permitted\" when writing."),
            Rule(id: "escape-programs",
                 title: "Programs that run work outside the sandbox",
                 blocked: "These cannot run inside Bash calls: " + refusedTools.joined(separator: ", ")
                     + ". Also Apple events, LaunchServices and ssh to this Mac.",
                 allowed: "There is no way around this. Ask the user to do it themselves. `keyling fill … --target web` goes through "
                     + "the Keyling agent instead; if it says the agent was started from inside the sandbox, do not retry, ask the user.",
                 recognise: "\"Operation not permitted\" when starting the program.",
                 details: ["ps and top are setuid, so they cannot start inside the sandbox either: use `pgrep -fl <name>`."]),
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
            Rule(id: "browsers",
                 title: "Browsers for tests",
                 blocked: "Chrome and Firefox can't start inside the sandbox, also not with --headless.",
                 allowed: "In a script: `keyling browser chrome [--headless]` starts Chrome outside the sandbox and prints its "
                     + "DevTools endpoint; connect with Playwright's chromium.connectOverCDP(endpoint) or Puppeteer's "
                     + "connect({ browserWSEndpoint: endpoint }), and run `keyling browser stop` when done. Playwright's default "
                     + "headless Chromium runs as is. To look at a page yourself, use the Chrome DevTools or Firefox MCP tools.",
                 recognise: "\"spawn …/Google Chrome… EPERM\" or \"operation not permitted: …/firefox\"."),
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
    A raw "Operation not permitted" (EPERM) in a Bash call is Keyling's sandbox. The message cannot say more; match it to a rule above.
    `keyling status` shows what is unlocked. `keyling rules --json` gives this list for programs.
    """

    /// `keyling rules --brief`, the SessionStart hook in sandbox mode: the rules agents trip on most,
    /// told before the first refusal. Every session pays for it in context, so it stays short.
    static var brief: String {
        """
        Keyling guards this session (`keyling rules` has the full list). Get these right the first time:
        - git checkout/switch/pull/merge/rebase/stash: in a call of git commands and read-only programs \
        (ls, echo, grep, head, tail, wc; pipes into them are fine). Other programs only after the git commands, with && \
        (`git pull && npm install`). No loops, variables, $() or `git -c` in that call.
        - Delete or move with a plain `rm`/`mv <real paths>` in its own Bash call; files git can restore or made this session \
        go through, others ask the user. Never delete another way after a refusal.
        - Don't save by renaming over a file (perl -pi, swift format -i): use the Edit tool. `sed -i` works.
        - `swift build` and `swift test` need --disable-sandbox. xcodebuild can't run here: ask the user.
        - ps and top can't start: use `pgrep -fl <name>`.
        - Chrome and Firefox can't start here: scripts use `keyling browser chrome [--headless]` and connect over CDP.
        - gh "is locked" or "Needs the user": tell the user and wait. "queued for the user's approval as #N": not done yet; \
        carry on with other work and don't retry.
        - "Operation not permitted" is Keyling's sandbox, not a broken disk.

        """
    }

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
