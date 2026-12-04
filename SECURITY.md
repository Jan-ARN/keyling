# Keyling threat model

Keyling runs as you, on your Mac. It cannot stop malware that runs as you from *using* what you
have unlocked. It works hard to stop that malware from *taking* it, and it tells you when
something behaves like a stealer.

## What it protects

- **Your files.** No agent shell command deletes or renames anything in your home folder without
  your OK.
- **Your secrets.** API tokens and test passwords stay sealed in the Secure Enclave and the
  keychain. Programs get a stand-in; the real token is added per request by Keyling.
- **Your setup.** Agents cannot change their own settings, hooks, shell startup files,
  LaunchAgents or Keyling itself.
- **Your attention.** Signs of stealers and worms show up as alerts instead of going unseen.

## Who it protects against

| Threat | What it typically tries | What Keyling does |
|---|---|---|
| A prompt-injected or careless AI agent | delete a folder, read `~/.ssh` or a `.env`, push to a repo, change its own hooks | sandbox, delete guard, secret-file rules, gh policy |
| A malicious package or worm | steal tokens, create public repos, add hooks and autostart entries | stand-in tokens, write policy, Watch |
| An infostealer | fake password dialog, keychain dump, cookie theft | Watch alerts, Touch ID on every secret |
| Someone with your GitHub account | swap a release build | signed release tags, a signature on every download |

## The layers

1. **Sandbox.** Every Bash call from Claude Code runs under `sandbox-exec`. Every child inherits
   it and nothing inside can lift it. Details: [sandbox profile](docs/security/sandbox-profile.md).
2. **Delete guard.** A hook previews each delete and asks you in plain words. Approving needs
   Touch ID and gives a one-time pass for exactly those paths.
3. **Secret files.** The sandbox refuses to read private keys, cloud credentials and `.env` files.
4. **Prompt check.** A hook stops a prompt that contains a key before it reaches the model.
5. **Sealed secrets and the proxy.** Tokens are sealed to a Secure Enclave key that needs your
   fingerprint. The program gets a random stand-in; Keyling checks who is calling and what is
   asked, then adds the real token. Details: [secrets and proxy](docs/security/secrets-and-proxy.md).
6. **Watch.** The menu bar app looks for what stealers and worms do. It warns; it never blocks.
   Details: [Watch checks](docs/security/watch-checks.md).
7. **Signed updates.** A release is offered only when its tag is signed by the maintainer's key,
   which is compiled into the app. Details: [updates](docs/security/updates.md).

## What gh may do

Reads pass. Common writes pass: issues, comments, labels, pull requests, reviews, reruns. Merging,
approving, workflow dispatch and releases ask for Touch ID each time. Repo settings, deploy keys,
contents and refs, public repos, secrets, runners and webhooks are always refused. The full list:
[GitHub policy](docs/security/secrets-and-proxy.md#github-policy).

## Unlock window and prompts

- One Touch ID opens a window for one secret. It closes after 15 idle minutes (configurable),
  after 8 hours in any case, and on screen lock, sleep, logout or `keyling lock`. Some secrets use
  a longer window (one Touch ID per 8 h) or none at all; see the
  [tiers](docs/security/secrets-and-proxy.md#tiers).
- Only the Keyling agent shows prompts. Parallel callers share one prompt, prompts are at least
  10 s apart, and after 3 denials in a row Keyling stops asking for a while (30 s, doubling up to
  5 min).
- Each prompt is one line: what it unlocks, for how long, and who asks, for example
  `use GitHub for 15 min · asked by Claude Code · gh pr view`. Control, line-break and bidi
  characters are stripped. Claude Code is named by its code signature; other callers are named
  only when Apple or a Developer ID signed them, otherwise they read `"name" (unverified)`.
- `KEYLING_NO_PROMPT=1` never prompts: a locked call fails fast.
- Every change to a secret (remove, replace, window, expiry, repin, policy rule) needs Touch ID.

## Where your data lives

- **Secrets and logins** stay in your login keychain, sealed to this Mac's Secure Enclave.
- **Settings, allowlists and logs** live in `~/Library/Application Support/DevLogin` and
  `~/Library/Logs/DevLogin`. The support folder is 0700 and the logs 0600. Logs never hold a
  token, header or body.
- **What leaves your Mac:** the requests the proxy forwards, the Discord alerts you switch on,
  update checks against GitHub, and, only when you click **Ask Claude**, the findings you picked
  (with key-like strings blanked) go to Claude.
- Keyling has no telemetry and no server of its own.

## What Keyling does not stop

- **Use while unlocked.** Any program running as you can use an open window through
  `keyling exec`. Notifications and the activity log are how you notice.
- **Root or a kernel exploit.** The hardened runtime and Developer Mode staying off keep
  same-user debuggers out of Keyling's memory; root or a kernel exploit gets past that.
- **Code you run yourself.** Repo files stay writable, so code an agent writes (a git hook, a
  `package.json` script, a Makefile) can run outside the sandbox later when you run it.
- **Claude Code's own Read, Grep and Glob tools and MCP servers.** They run outside the sandbox.
  Close them with `permissions.deny` rules in Claude Code's settings.
- **The network.** A file an allowed tool reads can still be sent anywhere.
- **Fills that leak to same-user code.** A fill keeps a password out of the agent's transcript.
  The simulator pasteboard, the adb server and a web page's own field can still be read by a
  program that goes looking.
- **Programs that get the token in their environment** (secrets not behind the proxy).
- **Pinned interpreters.** Pinning `node` trusts any JavaScript that node runs, including npm
  dependencies.
- **Broad tokens.** A classic GitHub token reads every repo it can see. Use a fine-grained token.
- **Comments that trigger automation.** Allowed comments can start workflows or bots.
- **A determined attacker on Watch.** Watch polls every 2 s, sees arguments, not file opens, and
  can be killed or fooled by renamed tools. It catches off-the-shelf stealers and worms, not a
  targeted attack.
- **Same-user denial of service.** Malware can delete Keyling's files or kill it. That breaks
  things but leaks nothing. Rate limits (prompt backoff, alert counts) can be reset this way.
- **The window before a release is signed.** Between CI uploading a build and the maintainer
  signing it, someone with the maintainer's GitHub account could swap it. Building locally from
  the signed tag avoids that window.
- **A build script in a release** runs with your rights, like any `./build.sh install`.

## Old names

Keyling was called DevLogin. Everything that stores or binds data kept the old name on purpose:
the bundle id `io.github.jan-arn.keyling`, the keychain services `dev-login` and
`dev-login-secret`, `~/Library/Application Support/DevLogin`, `~/Library/Logs/DevLogin` and the
`DEVLOGIN_*` variables. Changing them would drop keychain access and permissions.

## Testing

`swift test` covers the request parser, policies, the GraphQL scanner, the prompt broker, sessions
(real fork and exec), peer identity and argument rules. `Tests/integration/proxy.sh` runs the
debug build against a fake upstream with the real gh. The debug-only seams (`DEVLOGIN_DEBUG_*`)
are compiled out of release builds.
