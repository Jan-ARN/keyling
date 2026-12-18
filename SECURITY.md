# Security

Keyling runs as you, on your Mac. It cannot stop malware that runs as you from *using* what you
have unlocked. It works hard to stop that malware from *taking* it, and it tells you when
something behaves like a stealer.

## Reporting a vulnerability

Please report security problems privately through GitHub: the repository's **Security** tab >
**Report a vulnerability**. Don't open a public issue for them. Include what you found, how to
reproduce it and which version (`keyling version`) you ran.

## Who it protects against

| Threat | What it typically tries | What Keyling does |
|---|---|---|
| A prompt-injected or careless AI agent | delete a folder, read `~/.ssh` or a `.env`, push to a repo, change its own hooks | sandbox, delete guard, secret-file rules, gh policy |
| A malicious package or worm | steal tokens, create public repos, add hooks and autostart entries | stand-in tokens, write policy, Watch |
| An infostealer | fake password dialog, keychain dump, cookie theft | Watch alerts, Touch ID on sealed secrets |
| Someone with your GitHub account | swap a release build | signed release tags, a signature on every download |

## The layers

1. **Sandbox.** In sandbox mode (the default), every Bash call from Claude Code runs under
   `sandbox-exec`. Every child inherits it and nothing inside can lift it.
   [Sandbox profile](docs/security/sandbox-profile.md)
2. **Delete guard.** A hook previews each delete and asks you in plain words, unless git can
   restore the files or the agent made them. Approving needs Touch ID and gives a one-time pass
   for exactly those paths.
3. **Secret files.** The sandbox refuses to read private keys, AWS credentials and `.env` files in
   your code folders.
4. **Prompt check.** A hook stops a prompt that contains a key before it reaches the model.
5. **Sealed secrets and the proxy.** Tokens are sealed to a Secure Enclave key that needs your
   fingerprint. The program gets a random stand-in; Keyling checks who is calling and what is
   asked, then adds the real token. [Secrets and proxy](docs/security/secrets-and-proxy.md)
6. **Watch.** The menu bar app looks for what stealers and worms do. It warns; it never blocks.
   [Watch checks](docs/security/watch-checks.md)
7. **Signed updates.** A release is offered only when its tag is signed by the maintainer's key,
   which is compiled into the app. [Update trust chain](docs/security/updates.md)

Agents cannot change their own settings, hooks, MCP configs, shell startup files, LaunchAgents or
Keyling itself from Bash. When Claude Code's Write or Edit tools try, the delete guard asks you first.

## What gh may do

Reads pass. Common writes pass: issues, comments, labels, pull requests, reviews, reruns. Merging,
approving, workflow dispatch and releases ask for Touch ID each time; only you, at a terminal,
may make releases. Repo settings, deploy keys,
contents and refs, public repos, secrets, runners and webhooks are refused for agents and for any
caller Keyling can't trace to your terminal. When you run gh from your terminal, the same calls ask for Touch ID and name what they do ("delete the repository
a/b"). The full list:
[GitHub policy](docs/security/secrets-and-proxy.md#github-policy).

## Approvals and prompts

- One Touch ID approves one secret for one caller. A Claude Code session is its `claude` process
  (pid and start time, so a reused pid gets nothing): its approval lasts until that process
  exits, 8 hours at most, sleep, logout or `keyling lock`. It survives screen lock, so an agent
  keeps working while you are away. Gh run from your own terminal lasts while you are at the Mac
  (15 minutes without keyboard or mouse ends it, configurable) and ends on screen lock. Every
  other caller gets its own prompt that names it. No caller uses another caller's secret approval.
- Within an approval, reads pass. The first write to each repo asks once and names the repo. For
  Claude Code that answer covers every Claude Code session holding its own approval, for 12 hours
  or until `keyling lock`; other callers ask for themselves. A write Keyling can't place in a repo
  (some GraphQL mutations, `/repositories/{id}` paths) asks every time. Merges, approvals, releases and workflow dispatch ask every time as before.
- Some secrets need no Touch ID at all; see the [tiers](docs/security/secrets-and-proxy.md#tiers).
- Only the Keyling agent shows prompts. Parallel callers share one prompt, prompts are at least
  10 s apart, and after 3 denials in a row Keyling stops asking for a while (30 s, doubling up to
  5 min).
- Each prompt is one line: what it unlocks, for how long, and who asks, for example
  `use GitHub for Claude Code session in ~/workspace/app until it ends · asked by Claude Code · gh pr view`. Control, line-break and bidi
  characters are stripped. Claude Code is named by its code signature; other callers are named
  only when Apple or a Developer ID signed them, otherwise they read `"name" (unverified)`.
- `KEYLING_NO_PROMPT=1` never prompts: a locked call fails fast.
- Every change to a secret (remove, replace, window, expiry, repin, policy rule) needs Touch ID,
  and ends every approval of every caller.

## Where your data lives

- **Secrets** stay in your login keychain, sealed to this Mac's Secure Enclave.
- **Logins** are items in your login keychain. They are not sealed to the Secure Enclave.
- **Settings, allowlists and the proxy log** live in `~/Library/Application Support/Keyling`
  (moved there from the old `DevLogin` folder on first run); the secret-use and update logs in
  `~/Library/Logs/Keyling`. Both folders are 0700; proxy.log and secrets.log are 0600.
  Logs never hold a token, header or body.
- **What leaves your Mac:** the requests the proxy forwards, the Discord alerts you switch on,
  update checks against GitHub, and, only when you click **Ask Claude**, the findings you picked
  (with key-like strings blanked) go to Claude.
- Keyling has no telemetry and no server of its own.

## What Keyling does not stop

- **Use under an approval.** Any program a caller starts (npm under a Claude Code session, a
  script in your terminal) can use that caller's approval through `keyling exec`. Notifications and the activity log are how you notice.
- **Root or a kernel exploit.** The hardened runtime and Developer Mode staying off keep
  same-user debuggers out of Keyling's memory; root or a kernel exploit gets past that.
- **Code you run yourself.** Repo files stay writable, so code an agent writes (a git hook, a
  `package.json` script, a Makefile) can run outside the sandbox later when you run it.
- **Claude Code's own Read, Grep and Glob tools, and MCP servers from `~/.claude.json` or a
  plugin.** They run outside the sandbox; a repo's `.mcp.json` servers stay inside.
  Close them with `permissions.deny` rules in Claude Code's settings.
- **The network.** A file an allowed tool reads can still be sent anywhere.
- **`keyling browser chrome`.** The Chrome it starts runs outside the sandbox. Anything that reaches
  its DevTools port on localhost can open `file://` URLs, so secret files are readable there, like
  through the Chrome and Firefox MCP tools.
- **Fills that leak to same-user code.** A fill keeps a password out of the agent's transcript.
  The simulator pasteboard, the adb server and a web page's own field can still be read by a
  program that goes looking.
- **Programs that get the token in their environment** (secrets not behind the proxy).
- **Pinned interpreters.** Pinning `node` trusts any JavaScript that node runs, including npm
  dependencies.
- **Broad tokens.** A classic GitHub token reads every repo it can see. Use a fine-grained token with
  [these permissions](docs/secrets-and-gh.md#the-gh-token).
- **Comments that trigger automation.** Allowed comments can start workflows or bots.
- **A determined attacker on Watch.** Watch polls every 2 s, sees arguments, not file opens, and
  can be killed or fooled by renamed tools. It catches off-the-shelf stealers and worms, not a
  targeted attack.
- **Same-user denial of service.** Malware can delete Keyling's files or kill it. That breaks
  things but leaks nothing. Rate limits (prompt backoff, alert counts) can be reset this way.
- **The window before a release is signed.** Between CI uploading a build and the maintainer
  signing it, someone with the maintainer's GitHub account or a compromised CI runner could swap
  it. Building locally from the signed tag avoids that window.
- **A build script in a release** runs with your rights, like any `./build.sh install`.
