import SwiftUI

/// What Keyling does and what to do when something says "locked". Static text only.
struct HelpView: View {
    var body: some View {
        DetailPage {
            DetailHeader(detail: "Dev secrets behind Touch ID, handed to pinned programs") {
                FieldArt(.keyhole, state: .locked)
                    .frame(width: Theme.headerTile, height: Theme.headerTile)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.headerTile * 0.29, style: .continuous))
                    .accessibilityHidden(true)
            } title: {
                Text("Help")
            } chips: {
                Chip(text: "Touch ID", symbol: "touchid")
                Chip(text: "Secure Enclave", symbol: "cpu")
                Chip(text: "local proxy", symbol: "arrow.left.arrow.right")
            }
            FormSection("What Keyling does", symbol: "sparkles") {
                RowText("""
                Keyling keeps tokens (gh, PostHog, Discord, …) sealed with this Mac's Secure Enclave. \
                Each one belongs to one pinned program. Most never reach the program at all: it gets a stand-in, \
                talks to Keyling's local proxy, and Keyling adds the real credential to each request it allows.
                """)
                RowDivider()
                RowText("""
                Logins are test accounts. Agents fill them into simulators, Android and Firefox with `keyling fill` \
                and never see the password.
                """)
            }
            FormSection("Common commands", symbol: "terminal") {
                HelpCommand("keyling doctor", "Checks the setup; never prompts (keyling status: the short form)")
                HelpCommand("keyling list", "Stored logins, never passwords")
                HelpCommand("keyling unlock gh", "Approve this terminal or session now (Touch ID)")
                HelpCommand("keyling lock", "End every approval")
                HelpCommand("keyling exec <id> -- <args…>", "Run the pinned program with its secret")
                HelpCommand("keyling repin gh", "Trust gh again after an update (Touch ID)")
                HelpCommand("keyling secret list", "Stored secrets")
                HelpCommand("keyling secret window <id> <minutes>", "How long your own approval lasts without typing (Touch ID)")
                HelpCommand("keyling secret expires <id> <90d|YYYY-MM-DD|none>", "Change the expiry (Touch ID)")
                HelpCommand("keyling secret environment <id> <prod|dev>", "prod or dev rules for one secret (Touch ID)")
                HelpCommand("keyling policy allow '<METHOD /path/*>'", "Allow one more write (Touch ID)", last: true)
            }
            FormSection("Fill", symbol: "keyboard") {
                RowText("""
                `keyling fill <id> email|password --target ios|android|web` puts a login into the focused field. \
                Android types it with adb, iOS puts it on the simulator pasteboard for 30 seconds, web types into \
                the Firefox started by the Firefox MCP, and only on a page of the login's server.
                """)
                RowDivider()
                HelpTerm("Not for agents", "Logins you mark so, and prod logins by default, are refused to agents. Fill those yourself.")
                RowDivider()
                HelpTerm("Web fill", "Needs the Accessibility permission for Keyling (System Settings › Privacy & Security › Accessibility).")
            }
            FormSection("Watch", symbol: "checkmark.shield") {
                RowText("""
                Watch looks for what password stealers do: fake password windows, keychain grabbing, new \
                autostart entries and Claude Code hooks, secret scanners, cookie theft, keys saved in plain text, \
                and macOS safety switches turned off, and warns you.
                """)
                RowDivider()
                HelpTerm("Something you did", "Mark it as you. The allowlist keeps exactly that quiet.")
                RowDivider()
                HelpTerm("Prompt check", "Add `keyling prompt-check` as a UserPromptSubmit hook in ~/.claude/settings.json and Claude Code refuses prompts that contain a key.")
            }
            FormSection("Approvals and tiers", symbol: "timer") {
                RowText("""
                One Touch ID approves one secret for one **caller**: a Claude Code session, you at one terminal app, \
                or one other program. Nobody else can use that approval; each other caller gets its own prompt that names it.
                """)
                RowDivider()
                HelpTerm("Tier A", "A Claude Code session keeps it until the session ends, also while you are away; another program while it runs. You at your terminal keep it while you use the Mac: 15 minutes without typing or clicking unless you pick another, and screen lock ends it. 8 hours is the most; sleep, logout and Lock end every approval. gh.")
                RowDivider()
                HelpTerm("Tier B", "One Touch ID per caller and 8 hours. Survives screen lock; ends on sleep, logout and Lock. PostHog.")
                RowDivider()
                HelpTerm("Tier C", "No Touch ID. Still sealed, and only a `keyling exec` session of the pinned program can use it. Discord webhooks.")
                RowDivider()
                HelpTerm("First write to a repo", "Reads are free. The first write to each GitHub repo asks once, naming the repo. For Claude Code the answer covers every session for 12 h; the menu bar can take it back.")
                RowDivider()
                HelpTerm("Step-up", "Some requests ask for Touch ID every time, even when approved: merging a PR or dispatching a workflow.")
            }
            FormSection("When gh says it is locked", symbol: "lock.fill") {
                HelpTerm("“Needs the user: gh is locked”", "This caller has no approval and the call wasn't allowed to ask. Run `keyling unlock gh`, then try again. Agents get exit code 69 and are told not to retry.")
                RowDivider()
                HelpTerm("“waiting for Touch ID…”", "You are being asked right now. Parallel calls share the one prompt.")
                RowDivider()
                HelpTerm("“Try again in 30 s: … not asking again”", "Three denials in a row pause prompts: 30 s at first, longer after that. An approval resets it.")
                RowDivider()
                HelpTerm("“gh was updated … keyling repin gh”", "Only you can trust the new binary.")
                RowDivider()
                HelpTerm("“blocked by Keyling: Refused by policy: write … not allowed”", "The proxy refuses that write. Look at Recent requests on the secret's page for the rule; allow one endpoint with `keyling policy allow` if you really want it.")
            }
            FormSection("The real Touch ID prompt", symbol: "touchid",
                        footer: "Details: SECURITY.md, “Approvals and prompts”.") {
                RowText("""
                The real prompt is one line: what it unlocks or approves, for how long, and who asks. For example \
                `use GitHub for Claude Code session in ~/workspace/app until it ends · asked by Claude Code · GET /user`. macOS names Keyling as the app asking, \
                and the cancel button reads **Deny**.
                """)
                RowDivider()
                HelpTerm("Asks you to type or paste a token", "Not Keyling. Its prompts take a fingerprint, nothing else; a typed password never unlocks a secret. Tokens go in only when you add one yourself.")
                RowDivider()
                HelpTerm("Names nothing, or something you didn't do", "Deny it. Then check Watch for who asked.")
                RowDivider()
                HelpTerm("Says “(unverified)” next to the caller", "The program asking isn't signed by Apple or a known developer. Deny unless you just started it.")
            }
        }
    }
}

private struct HelpCommand: View {
    let command: String
    let meaning: String
    var last = false

    init(_ command: String, _ meaning: String, last: Bool = false) {
        self.command = command
        self.meaning = meaning
        self.last = last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CommandRow(command: command)
            Text(meaning)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, -6)
                .padding(.bottom, 10)
            if !last { RowDivider() }
        }
    }
}

private struct HelpTerm: View {
    let term: String
    let text: String

    init(_ term: String, _ text: String) {
        self.term = term
        self.text = text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(term).font(.callout.weight(.semibold)).foregroundStyle(Theme.accent)
            Text(.init(text))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
