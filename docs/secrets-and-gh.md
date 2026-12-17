# Secrets and gh

Your tokens stay in Keyling. The programs that use them, and any agent driving those programs,
only ever hold a random stand-in.

<p align="center">
  <img src="assets/diagrams/proxy-simple.svg" alt="gh holds only a stand-in token. Keyling's proxy checks each request against the policy: gh pr view passes while gh is unlocked and gets the real token added, gh pr merge asks for Touch ID every time, gh repo delete is refused when Claude Code started it. The real token stays sealed by the Secure Enclave." width="100%">
</p>

## How it feels

You run `gh pr view` as usual. The first time, Touch ID asks
`use GitHub for 15 min · asked by you in ghostty · gh pr view`. After that, your gh works while
you are at the Mac, until 15 minutes without keyboard or mouse or the screen locks. A Claude Code
session asks once for itself, and its approval lasts until the session ends (8 hours at most),
screen lock included. The first write to each repo asks once more, naming the repo, and then
covers every Claude Code session for 12 hours. Merging, approving and workflow dispatch ask again each time, and the prompt names the pull request, or the
workflow's ref and inputs. Releases ask each time too when you run gh from your terminal; agents
and anything Keyling can't trace to your terminal can't touch them at all.

<p align="center">
  <img src="assets/screens/secret-gh.png" alt="The gh secret in Keyling: unlocked, its approval time, and a warning that the token expires in 5 days" width="100%">
</p>

PostHog keys and Discord webhooks use the same proxy. Some secrets ask once per caller for up to
8 h, or not at all; they are still sealed and never shown to the program. Approvals, prompts and
their limits: [SECURITY.md](../SECURITY.md#approvals-and-prompts).

### Keyling's own Touch ID panel

Settings > Appearance > **Use Keyling's own Touch ID panel** (off by default) shows Touch ID in
Keyling's look: the sensor sits in the keyhole, with the action and who asks on their own lines,
split from the same text the macOS sheet shows. It is used only for confirmations you start in
Keyling's window while Keyling is in front. macOS draws its sensor only into a window that has
focus, and an app in the background can't reliably take focus, so everything else keeps the macOS
sheet: agents, the terminal, the proxy, unlocking a secret, and Keyling in the background. The
panel checks it really is in front before it asks, and falls back to the sheet if not. If it loses
focus or is covered while waiting, it cancels: you try again, nothing is approved. The macOS sheet
remains the UI macOS itself vouches for; the panel only changes how the question looks.

## While you are away

When an agent's gh call needs your Touch ID (its first write to a repo, a merge, an approval, a
workflow dispatch) and nobody answers, the actions that can wait go into a queue instead of
failing: opening a pull request, merging, reviewing, commenting and dispatching a workflow. The
agent is told `Queued by Keyling for the user's approval as #3 (merge pull request a/b#12)` and
keeps working. Releases never queue: agents can't touch them at all.

The menu bar shows how many wait ("2 queued"). The menu and the Home page of the Keyling window
list each in plain words: what, which repo and pull request, the Claude Code session that asked,
and when. Approve or reject each, or approve all of them; one Touch ID runs the batch, and the
prompt names every action again by number, and in words as far as they fit. Before each runs, Keyling checks the policy and the gh secret
again and skips a pull request that was closed or got new commits since. Results stay in the list
for a day; waiting entries expire after 24 hours. `keyling queue` does the same from a terminal.

Only actions Keyling can name completely are queued. Anything else (a label, a GraphQL call it
can't place, a background call with `KEYLING_NO_PROMPT`) is refused as before, and so is every
read: while gh is locked for a session, most gh commands stop at their first read.

## What happens behind it

`keyling exec` starts the program with a stand-in. The program talks to Keyling's local proxy,
which:

1. checks the caller is exactly the program it started, by code signature,
2. checks the request against the secret's policy,
3. asks for Touch ID if the secret is locked,
4. sends the request on with the real token.

A stand-in copied out of gh's environment is useless anywhere else.

For gh, reads and everyday writes pass. Dangerous calls (deleting a repo, repo settings, deploy
and SSH keys, pushing code through the API, public repos) are refused unless Keyling can trace gh
to you: its process chain reaches a signed terminal or editor and nothing in it runs in a sandbox.
Then the same calls ask for Touch ID instead, and the prompt names what
the call does, for example "delete the repository a/b". Calls whose effect the prompt can't name
stay refused. How each step works, and the full gh policy:
[secrets and proxy](security/secrets-and-proxy.md).

## Commands

```sh
keyling secret add <id> --exec <path> --env <VAR>       # token on stdin
keyling secret add <id> --profile <name> --exec <path>  # behind the proxy
keyling secret list | remove <id>
keyling exec <id> -- <args...>                          # run the pinned program
keyling unlock <id>  |  keyling lock [<id>]
keyling repin <id>                                      # trust a program after an update
keyling queue [approve|reject <number>…]                # what agents left for you while away
```

Every change to a secret needs Touch ID.

## The gh token

Give gh a fine-grained token ([new token](https://github.com/settings/personal-access-tokens/new)),
not a classic one, limited to the repositories agents work on, with these repository permissions
and nothing else:

- Contents, Issues, Pull requests, Actions: read and write
- Commit statuses, Metadata: read

No Administration, Workflows, Secrets or account permissions. Keyling's policy refuses those calls
for agents anyway; a token without them can't make them, even outside Keyling.

## Keys left in plain text

`keyling scan` finds keys saved in plain text (Claude Code chats, shell history, Downloads,
`.env`-like files) and shows where, never the key. `--redact` blanks them in Claude Code's history.
