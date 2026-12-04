# Keyling security model

Keyling keeps test-account passwords and terminal tokens away from the programs and agents
that use them. It runs as Jan, on Jan's Mac. It cannot stop malware that runs as Jan from
*using* what Jan has unlocked. It tries hard to stop that malware from *taking* it.

Keyling was called DevLogin. Everything that stores or binds data kept the old name on purpose:
the bundle id `io.github.jan-arn.keyling` (keychain access, designated requirement, permissions),
the keychain services `dev-login` and `dev-login-secret`, `~/Library/Application Support/DevLogin`
with its sockets, `~/Library/Logs/DevLogin`, and the `DEVLOGIN_*` variables.
`~/.local/bin/devlogin` still links to the `keyling` binary.

## How gh works now

- The GitHub token is sealed to a Secure Enclave key that needs Jan's fingerprint
  (`.biometryCurrentSet`). The policy is the AES-GCM associated data: the program, its cdhash,
  the mode, expiry, renew link and extra rules. Changing any of it without Touch ID breaks
  decryption.
- `gh` (the `~/.local/bin/gh` wrapper) runs `keyling exec gh -- …`. In proxy mode gh never gets
  the token. It gets a random 32-byte capability in `GH_TOKEN`, and its config
  (`~/Library/Application Support/DevLogin/gh/config.yml`) sends every API request as plain HTTP
  over `gh.sock` (gh's `http_unix_socket` setting).
- The Keyling agent answers on `gh.sock`. For every connection it checks:
  1. the kernel's audit token: pid and pidversion;
  2. a live session for that pid, opened by `keyling exec` just before it exec'd gh, with
     exactly one exec since (kqueue `NOTE_EXEC`/`NOTE_EXIT`);
  3. the running code's cdhash, which must match the gh binary Jan trusted;
  4. `CS_VALID` set and `CS_DEBUGGED` clear;
  5. the capability, compared in constant time.
- The agent then parses the request strictly (see `HTTPHead.swift`) and applies the policy.
  Only then does it check the unlock window and, if needed, ask for Touch ID. It sends the request
  to GitHub over TLS with the system trust store and adds `Authorization: token <real>`. Redirects
  are not followed, and `Set-Cookie` is stripped from responses.
- One line per request goes to `proxy.log` (0600): time, pid, caller class, method, path without
  the query, status, rule. Headers, query values and bodies are never logged.

### Policy (`GitHubPolicy.swift`)

- **Reads** (GET/HEAD on api.github.com) pass.
- **Writes** pass only on an allowlist: issues, comments, labels, assignees, PRs, reviews,
  requested reviewers, update-branch, reactions, repo labels, and Actions rerun and cancel.
  Anything else returns `403 blocked by Keyling: write <METHOD> <path> not allowed`.
- **New private repos** on Jan's own account pass (`gh repo create NAME --private`): GraphQL
  `createRepository` alone with `visibility: PRIVATE` and no owner or team, or REST
  `POST /user/repos` with `"private": true`, both re-encoded before the check.
- **Step-up** (one Touch ID for that request): merging a PR, workflow dispatch, and creating,
  editing or uploading a release. Claude Code may not create, edit or upload releases at all.
- **GraphQL**: the body must be one JSON object. It is re-encoded before it is forwarded, so no
  duplicate keys or parser tricks get through. Every operation is lexed and parsed: aliases are
  resolved, and named and inline fragments are expanded. Subscriptions are refused. A mutation
  field passes only if gh 2.97 itself sends it for those commands. The list was read from the
  gh binary: `createIssue`, `updateIssue`, `closeIssue`, `reopenIssue`, `addComment`,
  `updateIssueComment`, `deleteIssueComment`, `createPullRequest`, `updatePullRequest`,
  `closePullRequest`, `reopenPullRequest`, `markPullRequestReadyForReview`,
  `convertPullRequestToDraft`, `addPullRequestReview`, `requestReviews`,
  `requestReviewsByLogin`, `addLabelsToLabelable`, `removeLabelsFromLabelable`,
  `replaceActorsForAssignable`, `updatePullRequestBranch` and `disablePullRequestAutoMerge`.
  `mergePullRequest` and `enablePullRequestAutoMerge` need step-up. Anything the scanner cannot
  read is refused.
- **Step-up names one target.** A GraphQL merge, auto-merge or review must be the only mutation
  in its request (one operation, one field, no fragments, `input: $variable`), so one
  fingerprint approves one PR, and the prompt names the mutation and the PR node id.
- **Approvals need step-up.** A review with any event other than `COMMENT` or `REQUEST_CHANGES`
  (REST `…/reviews`, `…/reviews/{n}/events`, GraphQL `addPullRequestReview`) asks for Touch ID,
  because an approval can satisfy branch protection for someone else's PR. Review bodies are
  re-encoded before the check, so GitHub reads the event that was checked.
- **Branch delete after a merge.** `gh pr merge --delete-branch` works: a merge confirmed with
  Touch ID lets the same gh process delete one `refs/heads/…` branch within 2 minutes. Other
  ref writes stay hard-denied. Branch and label names may carry `%2F` in their last segment
  only.
- **Hard-deny**: never reachable, not even through an extra rule.
  - Any method: OAuth authorizations and applications, `admin`, `enterprises`, Actions runners
    and their registration tokens, webhooks, and deploy keys.
  - Writes:
    - user keys and emails;
    - creating repos in an org, forks and from templates (and any non-private one);
    - repo settings, visibility and deletion;
    - transfer;
    - contents, git refs and objects, merges and branches;
    - rulesets and `repository_dispatch`;
    - Actions permissions, secrets and variables;
    - environments, collaborators, org members and invitations;
    - gists, Pages, Codespaces and imports.
- **Other hosts**: `objects.githubusercontent.com`, `release-assets.githubusercontent.com`,
  `codeload.github.com`, and the hosts Actions logs and artifacts redirect to
  (`pipelines.actions.githubusercontent.com`, `results-receiver.actions.githubusercontent.com`,
  `productionresultssa<N>.blob.core.windows.net`, `pipelinesghubeus<N>.actions.githubusercontent.com`,
  matched as whole names) are GET/HEAD only and get no token. Every other host gets `421`.
- `/repositories/{id}/…` and `/organizations/{id}/…` are matched as `/repos/…` and `/orgs/…`.
- `keyling policy allow '<METHOD /path/with/*>'` adds one write rule to the sealed policy.
  It needs Touch ID. A rule that a hard deny covers is refused before the prompt.

## Other profiles: PostHog, Discord, myapi, web-app

The same proxy serves four more profiles. Each one is a sealed record with `mode: proxy`, a
profile name, a Touch ID tier and a fixed upstream host. The upstream comes from the sealed
record (or is fixed by the profile, as for Discord), never from the request's `Host`. A
request's `Host` must name this Mac literally (`localhost`, `127.0.0.1`, `[::1]`, any port);
anything else is refused, which also stops DNS rebinding. Cookies, `Origin` and `Referer` from
the client never go upstream. `keyling exec a,b -- …` gives one program a session per secret
(at most one per profile, all pinned to the same program), each with its own capability.

| profile | listens on | client sends | Keyling adds | tier |
|---|---|---|---|---|
| `posthog` | `posthog.sock` | `Bearer <capability>` (`KEYLING_POSTHOG`) | `Bearer <key>` | B |
| `discord` | `discord.sock` | `Bearer <capability>` (`KEYLING_DISCORD`) | the webhook id and token in the path | C |
| `myapi` | 127.0.0.1:<port> | `Bearer <capability>` (`MYAPI_API_KEY`) | `Bearer <key>` | A prod, B dev |
| `web-app` | 127.0.0.1:<port> | `Bearer keyling` (a constant) | the stored `Bearer …` | B |

### Tiers

- **A**: the gh window: idle time (15 min), at most 8 h, closes on screen lock, sleep, logout.
  myapi prod asks for Touch ID again for every DELETE. gh is unchanged: its deletes of comments,
  labels and reactions stay plain writes.
- **B**: one Touch ID per 8 h. Survives screen lock; closes on sleep, logout and `keyling lock`.
- **C**: no Touch ID. The Secure Enclave key has no fingerprint rule, so what protects the value
  is the keychain item (created by Keyling; other apps get a keychain prompt), this Mac's Secure
  Enclave, and the session check: only a program started by `keyling exec` with the pinned
  cdhash can use it, and it never sees the value. Changing or removing a tier C record still
  asks for Touch ID.
  One exception: Keyling's agent and app open the Discord record chosen in Settings > Alerts
  themselves, with no session, to post their own alerts (see "Discord alerts" below).

### PostHog (`PostHogPolicy.swift`)

Upstream `eu.posthog.com` (or `us.posthog.com`). Only `GET`/`HEAD` under
`/api/projects/<first project>/conversations/tickets/`, and `POST /api/projects/<listed>/query/`
whose re-encoded body has `query.kind == "HogQLQuery"`. Everything else is refused. The default
project is 1001; a second project can be queried too (`--projects 1001,1002`).

### Discord (`DiscordPolicy.swift`)

One record holds a webhook per event, read from stdin as JSON and kept as `id/token` only. The
client POSTs `/hook/<event>`; Keyling sends it to `discord.com/api/webhooks/{id}/{token}`. Only
POST, one JSON object up to 64 KB, `?wait=true` as the only query. GET, PATCH, DELETE and
`/messages/…` are refused. `proxy.log` shows `/hook/<event>`, never the webhook path.

### TCP listener and peer check (`TCPProxy.swift`)

For clients that can't use a Unix socket (the myapi CLI, webpack's proxy). Each TCP record has a
port on 127.0.0.1 only, sealed at add time (40000–48999, below macOS's ephemeral ports). The
agent listens on it from the record's first session, before the program starts, so nothing else
can take the port then. A connection is served only when, for one of that record's live
sessions:

1. `getpeername` gives a 127.0.0.1 peer and its port P;
2. that session's own pid holds a TCP socket from 127.0.0.1:P to the listener's port
   (`PROC_PIDLISTFDS`, `PROC_PIDFDSOCKETINFO`);
3. the running code of that pid has the pinned cdhash, is valid and not debugged;
4. its unique id and pidversion (`PROC_PIDUNIQIDENTIFIERINFO`) are the same before step 2 and
   after step 3, and the pidversion matches the session's first connection;
5. the session has seen exactly one exec.

The capability alone is never enough: a process outside the session gets `403` even with it.
The port is fixed per record, not per session, because the myapi CLI keys its API spec cache by
base URL; a new port per run would download the spec (about 1 MB) and leave a cache file behind
on every call.

### Unlock window and prompts

- One Touch ID opens a window per secret. Each request extends it. It closes after 15 idle
  minutes (configurable), after 8 hours in any case, on screen lock, sleep, logout, or
  `keyling lock`. That is tier A; tiers B and C are above.
- The agent's prompt broker is the only place prompts are allowed from.
  - Parallel callers share one prompt.
  - Prompts are at least 10 s apart.
  - After 3 denials in a row it stops asking: 30 s at first, doubling up to 5 min. An approval
    resets this.
  - Each prompt is one line: what it unlocks or approves in plain words, for how long, and who
    asks, e.g. `use GitHub for 15 min · asked by Claude Code · gh pr view` or
    `merge pull request a/b#12 · asked by Terminal (zsh)`. Apple documents no line breaks in
    `localizedReason`, and macOS adds the app name itself.
  - Prompt text is stripped of control, line-break and bidi characters and capped at
    about 200 characters. What is approved gets most of that, the caller and the time have their own
    caps, and extra context (the gh command, the old gh in a repin) is cut first. Claude Code is named by its code signature, not by its process name. Other
    callers are shown by name only when Apple or an Apple-issued developer identity signed them;
    anything else reads `“name” (unverified)`.
- `KEYLING_NO_PROMPT=1` or `DEVLOGIN_NO_PROMPT=1` (background jobs) never prompts. A locked call fails fast with
  `… is locked; run keyling unlock gh`.
- `gh --version`, `help`, `completion` and `-h` run with no session and never prompt.
- Step-up prompts are always raised by the agent, so merge, dispatch and release writes depend on
  the windowless agent being able to show Touch ID. If it can't, those writes are refused.
- Until Jan has confirmed that the installed, windowless agent can show Touch ID
  (`keyling check-touch-id`, then `touch …/DevLogin/lazy-unlock`), the CLI asks for Touch ID
  before it execs gh, through the same broker. In that mode the CLI decrypts the token and hands
  it to the agent once per unlock; gh itself still never holds it. With lazy unlock on, the
  agent asks on the first request that needs the token and the CLI never touches it.

### Changes need Touch ID

All of these need Touch ID:

- `secret remove`;
- `secret add` over an existing id;
- `secret expires`;
- `secret renew-url`;
- `secret window`;
- `repin`;
- `policy allow`.

The renew link must be `https://github.com/…`. It is only ever printed, never opened. Each record
is identified by a digest of all its bytes, and the agent caches plaintext per (id, digest).
Lookups are pinned to the login keychain, so a keychain prepended to the search list cannot
shadow a record.

## What this stops

- **Reading the token out of gh**: `ps -E`, `KERN_PROCARGS2`, a core dump of gh, `--jq '$ENV…'`,
  `auth token`, `auth status --show-token`, aliases and extensions. gh only ever holds the
  capability.
- **Using a stolen capability.** Another process, curl, or gh started outside `keyling exec`
  has no session for its pid. It is refused.
- **Swapping the gh binary** (Homebrew's folders are writable by Jan). This covers before exec,
  during the Touch ID wait, and after exec. The kernel reports the cdhash of the code that is
  actually running, on every connection.
- **Code planted through the environment or config** (`GH_CONFIG_DIR`, `GIT_CONFIG_*`, pager,
  editor, browser, fake git on PATH, aliases). It can run, but it only sees the capability, and
  its own pid has no session.
- **Worm writes**: creating public repos, pushing contents or refs, workflow files, runners, gists,
  collaborators, visibility changes.
- **Prompt fatigue and spoofing**: coalesced, spaced and backed-off prompts, and sanitized
  text.
- **Swapping in an attacker token, deleting secrets quietly, phishing renew links.**
- **Fill paths**:
  - `xcrun` and `adb` run from fixed paths with only `PATH=/usr/bin:/bin` and `HOME`. A remote
    adb (`--device host:port`) is refused. The running adb must be signed by Google (Developer
    ID, team EQHXZ8M8AV), checked by pid before it gets the password, so a swapped adb file
    gets nothing.
  - Web fill types only into a Firefox signed by Mozilla, only on one of the login's servers (or a subdomain), and checks
    focus, field and host again right before typing.
  - The iOS pasteboard is cleared after 30 s.
- **Posing as the agent.** agent.sock accepts only this exact build: Jan's signature *and* the
  build's own cdhash. `build.sh` relocks the signing keychain when it exits.

## What this does not stop

- **Use while unlocked.** Any process running as Jan can run `keyling exec gh -- api …` while
  the window is open. It can read every repo the token can read and make the allowed writes.
  The unlock and new-caller notifications and `proxy.log` are how Jan would notice. Muting
  "Secrets unlocked or used" on Watch's bell (or switching notifications off) silences the first
  two; `proxy.log` and the Watch log still record every use.
- **The caller class is a guardrail, not a wall.** Malware started outside Claude Code's process
  tree counts as "human".
- **Broad reads.** A classic `repo` token reads all of Jan's private repos. A fine-grained token
  per owner is the later fix.
- **Same-user denial of service.** Malware can delete keychain items, sockets or the config
  folder. That breaks gh but leaks nothing.
- **Deleting the cooldown file resets the backoff.** The agent writes the cooldown the moment
  it starts and refuses `shutdown` while it runs; a restart picks it up again and notifies Jan.
  But same-user code can delete `cooldown-until` and kill the agent, and that reset is
  silent.
- **A repin Jan approves for a swapped gh** gives that binary what `gh api` already allows, and
  it then runs in Jan's terminal on every `gh`. The automatic "trust and unlock" prompt is only
  offered for a Homebrew-shaped upgrade (`/opt/homebrew/Cellar/gh/<other version>/bin/gh`);
  anything else needs an explicit `keyling repin`, whose prompt shows the full path. The Cellar
  is writable by Jan, so same-user malware can still stage a fake "upgrade" there.
- **Agent memory.** While a window is open the agent holds the token. The hardened runtime (no
  `get-task-allow`) and Developer Mode staying off protect it. Root or a kernel exploit
  defeats it.
- **Paths outside the proxy fail closed.** These include `gh auth git-credential`, https git
  through gh, attestation verification and Codespaces. git over ssh is unchanged.
- **Comments can trigger automation.** Allowed comments can start `issue_comment` workflows or
  bots in repos that react to them.
- **The step-up prompt shows a PR node id** (`PR_kw…`) for GraphQL merges, not the repo and
  number.
- **Fill paths leak to same-user code by design.** They keep passwords out of an agent's
  transcript, not away from a process that goes looking:
  - an iOS fill puts the password on the simulator pasteboard, which any process can read
    (`xcrun simctl pbpaste`) until it is cleared after 30 s;
  - an Android fill goes through the adb server on localhost:5037; a process that kills the
    server and listens there itself receives the typed text;
  - after a web fill, the page (or an agent driving Firefox) can read the field's value.
  Asking Touch ID per password fill would close the first two for agents, but every agent login
  would need Jan's finger; that is Jan's call.
- **Env-mode secrets** (anything not proxied) are still readable from that program's
  environment.
- **Pinning node vouches for any JavaScript that node runs.** The PostHog, Discord and web-app
  records pin a node binary, so code loaded into that process (an npm dependency of my-bot or
  of webpack) can use the session like the program can. NODE_OPTIONS and the other `NODE_*`
  variables (not NODE_ENV) are dropped so nothing is loaded through the environment. An fnm
  upgrade changes the node binary; `keyling repin <id> --exec <new node>` trusts the new one.
  There is no automatic repin for node.
- **web-app has no capability.** Any page the dev server serves to `http://localhost:<port>`
  can use the API with the stored token while the dev server runs; that is the point of it.
- **Tier C is not behind Touch ID.** Same-user code that can open a session for the pinned
  program (run `keyling exec discord -- …`) can post to the webhooks, though it can't read them.
- **Two execs in a row too fast** (before the agent drains its kqueue) count as one. The cdhash
  check per connection still holds, so only the trusted gh binary is ever served.


## Unlock button and Ask Claude (`AppUI.swift`, `WatchClaude.swift`)

- **Unlock** in the vault strip, on Home and in ⌘K runs `keyling unlock <id>`'s own code in the
  app's process: the pin check, the prompt broker (spacing, backoff) and Touch ID. The prompt
  reads "asked by Keyling (Unlock button)". There is no socket op, URL scheme or CLI flag for it.
  A click is still a way in for accessibility automation (Appium, computer-use) running outside
  the shell sandbox: it can press the button, but Touch ID is still asked, under that name.
- **Ask Claude** on the Watch page runs Claude Code with Sonnet over the findings Jan clicked,
  never on its own. Watch's text comes partly from the programs it saw, so it is treated as an
  attacker's text:
  - `claude -p --safe-mode --tools "" --strict-mcp-config --mcp-config '{"mcpServers":{}}'
    --settings '{"disableAllHooks":true}' --setting-sources "" --no-session-persistence
    --disable-slash-commands`: no tools, no MCP servers, no hooks or plugins (claude-mem never
    sees the log), no CLAUDE.md, no saved transcript. `--bare` is not used: it ignores the
    subscription login.
  - It runs in a new empty temp folder with only `HOME`, `USER`, `LOGNAME`, `PATH=/usr/bin:/bin`
    and `LANG`. The binary comes from fixed paths (`~/.local/bin/claude`, Homebrew), not `PATH`.
  - Token-looking strings and long key-like runs are blanked first, the text is capped at 12,000
    characters, sent on stdin, and fenced in tags with a random name the log can't close.
  - One run at a time, killed after 60 s. The reply shows as plain text; a verdict counts only if
    the first line is exactly one of the three labels. The box says Claude can be misled.
  - A crafted log can still make Claude give a wrong verdict. It can't make it run anything.
- **Notifications** say only what kind of thing happened, never a program name, path or
  argument from the log. Fake password windows and keychain grabs show even when notifications
  are switched off or paused.

## Delete guard (`ShellSandbox.swift`, `DeleteGuard.swift`)

Added after a cleanup loop built its `rm -rf` path from a zsh variable that came out empty and
deleted `~/workspace`. Two parts: the kernel blocks, the hook asks.

- **`keyling-shell` blocks.** Set as `CLAUDE_CODE_SHELL_PREFIX`, it receives every shell string
  Claude Code runs for Bash calls and hooks and runs it under `sandbox-exec`. In
  the home folder, `/Applications` and `/Volumes` nothing may be unlinked or renamed, whatever
  program does it (rm, mv, python, perl, a script, `sed -i`). Exceptions: rebuildable folders
  (`node_modules`, `target`, `build`, `DerivedData`, caches, …), temp and swap files, files tools
  replace by renaming (`package-lock.json`, `Cargo.lock`, `project.pbxproj`, …), Capacitor's
  sync output, cargo's half-built `target…` folders, SQLite journals, and git's own `.git/`
  bookkeeping except objects, packs, refs and logs (submodules included).
- **Plain git commands.** A Bash call made only of git commands (`&&` or `;`, optional `cd` or
  `-C`, no forcing flags, no pipes or `$`) where one rewrites the tree (`checkout`, `switch`,
  `pull`, `merge`, `rebase`, `stash`, …) may unlink in its repo, except: untracked and ignored
  files (build folders aside), uncommitted changes (`git stash` may take those: it saves them
  first), submodules, and every folder above them. So whatever runs under that allowance, git
  can restore what it removed. The exceptions are listed rather than the tracked files: a
  profile with thousands of rules crashes `sandbox-exec`. No allowance for a repo at home or
  directly in a top-level folder. Discards (`git restore`, `checkout -- <path>`,
  `reset --hard`) ask Jan for the changed files they would overwrite.
  Fails closed: a missing or bad pass gives the strict profile, a broken profile runs nothing.
- **It also closes the ways out:** no writes to Claude Code settings (any
  `.claude/settings*.json`, hooks, plugins), Keyling's binary and app, shell rc files,
  `~/.gitconfig`, LaunchAgents, `~/.ssh`, git hooks, Keyling's support folder itself (no
  renaming it); no `osascript`, `open`, LaunchServices,
  Apple events, `launchctl`, `crontab`, `at`, `shortcuts`, `automator`, `sudo`, `screen`, `tmux`;
  no ssh to this Mac. The sandbox is inherited by every child process and cannot be lifted
  from inside.
- **Hooks run outside it.** A shell string that exactly matches a hook command in
  `~/.claude/settings.json` runs unsandboxed (Jan's notify hook needs `osascript`). That file
  and `~/.claude/hooks` are write-protected, and Bash calls always arrive wrapped in Claude
  Code's `eval`, so they never match. Hooks run with `zsh -f`, a fixed `PATH` and no variables
  that load code (`ZDOTDIR`, `DYLD_*`, `NODE_OPTIONS`, …). The bin folders on `PATH`
  (`~/.local/bin`, `~/.bun/bin`, `~/.cargo/bin`, fnm, `/opt/homebrew`, `/usr/local`) are
  write-protected, so nothing dropped there runs later in a hook or Jan's terminal. MCP servers
  are started by Claude Code directly, outside the sandbox; `~/.claude.json`, where they are
  configured, is write-protected.
- **Inside the sandbox** `KEYLING_SANDBOX=1` is set (`build.sh` then passes `--disable-sandbox`,
  since sandboxes don't nest) and git's automatic gc is off (it can't delete loose objects in
  there and would only add packs).
- **`keyling delete-guard` asks.** A PreToolUse hook on Bash, Write, Edit, MultiEdit and
  NotebookEdit. For a delete it runs
  the command once in a stricter sandbox (no writes, network or signals) with `rm` and friends
  replaced by stubs that record their expanded operands, so `rm -rf "$p"` shows the real path.
  Targets the sandbox would allow anyway pass silently. For the rest Jan gets a popup in plain
  words: what would go, size, file count, projects with work that exists only on this Mac, and
  a warning for the whole disk, home, a top-level folder or the folder Claude works in. No
  command is shown. "Don't Delete" is the default button and the answer after 110 s; approving
  needs Touch ID or the password.
- **One-time pass.** On approval the hook writes a random token to `delete-passes/` (readable
  and writable only outside the sandbox, valid 2 minutes) with the exact command and the
  approved paths, and returns `updatedInput` with `: KEYLING_DELETE_PASS=<token>;` in front.
  `keyling-shell` deletes the pass on first use and honours it only if the `eval` payload is
  exactly that marker plus that command; only the listed paths are opened. A script whose
  deletes the preview can't list gets no popup and no pass: it runs, and the sandbox refuses
  whatever it tries to delete in home. Plain `rm` with real paths is the way to ask.
- **The hook's own git calls** (to count unsaved work) run sandboxed, with `core.fsmonitor`
  and `core.hooksPath` switched off, because the agent can write the repo's `.git/config`.
- **Write and Edit** of a protected file need the same popup and Touch ID.
- **Limits.** Truncating or overwriting a file is not a delete and is not blocked. An MCP tool
  that deletes or moves in home is not covered: MCP servers run outside the sandbox. In-place
  rewrites that rename over the file (`sed -i`, `perl -pi`, `patch`, `mv` over a file) fail;
  Claude's Edit tool and formatters that write in place work. `xcrun simctl spawn` runs a
  program through CoreSimulator, outside the sandbox. Repo files stay writable, so code Claude
  writes can run later outside the sandbox when Jan runs it himself (`.git/config`
  `core.hooksPath`, `package.json` scripts, a Makefile); blocking `.git/config` alone would break
  `git push -u` and close only one of those doors.
  A user can still switch the prefix off in a terminal outside Claude; managed settings
  (`/Library/Application Support/ClaudeCode/managed-settings.json`, root-owned) make that
  harder. Inside the sandbox nothing can start a sandbox of its own or run a setuid
  program: `swift build` needs `--disable-sandbox`, Keyling's own preview tests and Xcode's
  script sandboxing fail, and `ps` is refused (`pgrep` works). Every decision is appended to
  `delete-guard.log`.

## Secret files (`SecretReads.swift`, `ShellSandbox.swift`)

Agents could `cat` a key or a `.env` through Bash. Now the same `keyling-shell` sandbox refuses
to read secret files (`file-read-data`, plus hard links and clones of them). Existence checks on
a file (`test -e`, `stat`) still work, so tools fail loudly with "Operation not permitted"
instead of treating the file as missing; listing a denied folder fails.

- **Denied**: `~/.ssh` except `config*`, `known_hosts*`, `*.pub`, `allowed_signers`,
  `authorized_keys` and the `agent/` sockets (so git over ssh and 1Password commit signing keep
  working); also `id_*`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.ppk` in its subfolders.
  `~/.aws`, `~/.config/gh` (Keyling's gh uses its own `GH_CONFIG_DIR` in the support folder, so
  the gate does not need it), `~/.netrc`, `~/.git-credentials`, `~/.config/git/credentials`,
  `~/.docker/config.json`, `~/.kube/config`, `~/.gnupg/private-keys-v1.d` and `secring.gpg`,
  `~/.config/op/config`, `~/.local/share/atuin/key`, `~/.claude-mem`, and `.env` / `.env.*`
  anywhere under `~/workspace` except
  `.env.example`, `.env.sample` and `.env.template`. Matching ignores case, as APFS does.
- **Kept readable on purpose**: `~/.npmrc` (it holds `min-release-age=7`; denying it would
  switch the npm cooldown off without a word), `~/.android/adbkey` (emulator testing).
- **Hooks** get the same rules except `~/.claude-mem`: claude-mem's hooks and the worker they
  start read it. A Bash call is told apart by Claude Code's `eval` wrapper; anything else counts
  as a hook, so a change in that wrapper reopens only `~/.claude-mem`. claude-mem's MCP search
  (outside the sandbox) reaches its contents anyway.
- **Committed `.env` files** (such as `.env.development`) are
  denied too. They are not secret, but `npm start`, `vite build` and git (when it must re-read
  them) fail on them until they are added as exceptions.
- **Exceptions.** Settings > Secret files lists what is protected and the files agents may read
  anyway (a dev `.env` with fake data). Adding one needs Touch ID and happens only in the app:
  there is no CLI, socket, URL or hook path. Each shows its path and when it was added, can be
  limited to 1 hour or 1 day, and is removed without Touch ID. They live in
  `secret-read-exceptions.json` in the support folder, which the sandbox write-protects; the
  folder itself can't be renamed from inside, so it can't be swapped for an edited copy. The
  stored path is the real one: the sandbox matches where a symlink leads, and a worktree's
  `.env` is a link to the main checkout's. A broken file means no exceptions. An exception can't
  be `/`, home or a folder above the support folder, and never opens `delete-passes`.
- **The delete-guard preview** applies the same rules, so a command can't smuggle a secret into
  the popup as a path.
- **Does not stop**:
  - Claude Code's own Read, Grep and Glob tools: they read in the Claude process, not through
    Bash. Close those with `permissions.deny` rules in `~/.claude/settings.json`.
  - The keychain. `~/Library/Keychains` is not denied: Security.framework reads the keychain
    files inside the calling process, so a denial would break `security`, git's credential
    helper and Keyling's own CLI. `security find-generic-password` asks securityd for the
    secret and still works wherever the item's access list allows it.
  - MCP servers, which run outside the sandbox, and `xcrun simctl spawn`.
  - The network: a file read by an allowed tool can still be sent anywhere.
  - Secrets committed to git: `git show HEAD:.env` reads the object store, not the file.
  - Files outside the list, `~/.zsh_history` and atuin's history among them.
    `~/.config/web-app/*.env` hold only domains; the token is in Keyling.

## Rules and Discord alerts (`AgentRules.swift`, `StuckAlerts.swift`, `DiscordAlerts.swift`)

- **`keyling rules`** prints what Keyling blocks for agents and the allowed way, from the same
  lists the sandbox, secret-file rules and delete guard use. It reads no keychain item and starts
  no agent. Proxy refusals, needs-user and policy errors and delete-guard messages end with
  `(see: keyling rules)`.
- **Stuck events.** The agent notes when a caller under Claude Code (by signature) waits on Jan; dev
  servers and Jan's own terminal never count. Events are: a proxy request refused because a
  secret is locked, a Touch ID prompt (CLI or proxy), and the delete guard's popup (the hook tells
  the agent over `agent.sock`; nothing else creates one, and there is no CLI for it). An event ends
  when the secret's window opens, the prompt is approved, or Jan touched the Mac while it was up
  (he answered). Unanswered, it stays open up to 30 minutes, and the agent stays running meanwhile.
- **Posting.** When Settings > Alerts is on, an event has waited the set minutes (default 2) and
  Jan is away (screen locked, or no keyboard or mouse input for as long), the agent opens the
  chosen tier C Discord record itself and posts one fixed-wording message: the Mac's name, the
  repo folder name and the caller's name (letters, digits and a few marks only), and what it
  waits for. At most one every 5 minutes and 10 an hour; events that arrive meanwhile go out
  together. `"allowed_mentions": {"parse": []}` goes with every post, so nobody is pinged.
- **`keyling notify "<message>"`** sends an agent's own words, through the agent, never directly.
  The agent cleans them: one line, links, mentions and key-shaped strings (the prompt-check
  patterns, capabilities, any long letter-and-digit run) removed, Discord formatting escaped, at
  most 200 characters, prefixed with the Mac, repo folder and caller. 3 per hour per caller (a
  Claude Code session counts as one), 10 per hour in all. To Discord only while Jan is away,
  otherwise a Mac notification.
- **Settings** live in `discord-alerts.json` in the support folder, written only by the app and
  write-protected by the sandbox, so an agent can't switch alerts on, change the wait or point
  them at another of Jan's webhooks. Adding a webhook in the app asks for Touch ID and seals it as
  a tier C Discord record pinned to Keyling's own binary; it is never used through a session.
- **Limits.** The agent keeps what it sent in the last hour in `discord-alerts-sent.json`. The
  agent may run inside the sandbox (the CLI starts it), so that file can't be write-protected:
  deleting it resets the counts. Like the Touch ID cooldown, a brake, not a wall. What an agent
  can do with it: send up to 10 short, link-free messages an hour to Jan's own channel. It can't
  read the webhook, choose the channel, or make Keyling post anything but its fixed alerts.
  Text that survives the cleaning (a secret spelled out in words, or split into short pieces)
  still reaches the channel: notify can leak a little, never a lot, and only to Jan.

## Disk space (`DiskSpace.swift`)

A page that shows what takes space and removes what Jan picks. Built after an agent's cleanup
deleted ~/workspace, so removing is Jan's alone:

- **App only.** No CLI command, socket call or hook can remove anything; each removal is a
  click, a confirm sheet that lists what goes, then Touch ID.
- **Checked again at the click.** `mayRemove` refuses an empty path, `/`, home, ~/workspace,
  any top-level folder in home, main checkouts and their parents, links, and anything that is
  not what its removal is for: build folders by name and still ignored by git, caches only at
  their known places, Claude temp folders only as `/private/tmp/claude-<uid>/-<project>/<uuid>`.
- **Worktrees** come from git's records in each main checkout. Both sides (`.git` file and
  `gitdir`) must point at each other, and a nested repository (other than a submodule of the
  same checkout) refuses it. Verdicts: kept when locked, mid-rebase or used by a running
  process (libproc); "check" when it has uncommitted, new, or ignored files that aren't build
  output (plan docs in `.git/info/exclude`); otherwise safe. Removing deletes its build
  folders, moves the rest to the Trash and prunes; the branch and commits stay.
- **Finished worktrees** are safe ones whose branch was pushed and is merged as of the last
  fetch: upstream `[gone]` (squash merges) or the tip is in origin's main branch. An unpushed
  branch never counts, since a new one is also "in" main. "Remove N finished worktrees" takes
  them with one Touch ID through the same path and gate. At most once a week, the running app
  posts a notification when some exist (last date in `disk-space-nudge.json`); it never removes.
- **Simulators** are removed only by `/usr/bin/xcrun simctl delete <udid>` or
  `simctl runtime delete <id>`, with a fixed argv and the id checked against an uppercase-UUID
  regex; a device's row must be exactly `CoreSimulator/Devices/<udid>`. Right before removing,
  simctl is asked again: the device must still be shut down, the runtime deletable and used by no
  device. Booted devices and runtimes in use are kept; one used in the last 14 days needs a look.
- **Xcode device support**: entries one level below `iOS DeviceSupport` are deleted, except the
  newest per major iOS version (recomputed at the click) and names whose version can't be read.
- **Android**: an AVD is never removed (Jan's only Android device), only its `snapshots` folder
  (`~/.android/avd/<name>.avd/snapshots`), and not while the emulator runs: a live qemu process,
  or a `*.lock` holding the pid of a live emulator (stale locks stay after a crash).
- **Deleted for good** only build folders, caches, simulators, device support and AVD snapshots.
  Everything that can hold work goes to the Trash. AVDs, the SDK, Xcode archives, toolchains and
  the Trash are shown only.
- **git runs hardened** (`SafeGit`): reads in the no-write sandbox with fsmonitor, hooks and the
  untracked cache off; prune with those off. Sizes never follow links.

## Watch

The app, which stays in the menu bar, also watches for what password stealers and worms
typically do, and warns Jan. Alerts turn the menu bar icon red and send a notification. The
Security screen in the app lists them, shows the activity log (gh requests, secret uses, fills),
the safety switches, the protected secrets and the allowlist. Each check can be turned off; the
menu bar menu says so.

- **Fake password windows.** Every 2 s one `CGWindowList` call lists on-screen windows and their
  owners. If the owner is `osascript`, Script Editor, System Events, a script interpreter, a
  program started from a terminal outside an app bundle, or code that Apple did not sign or
  check (unsigned, ad-hoc, development certificate), Keyling opens its windows with the
  Accessibility API. A password field (`AXSecureTextField`) in one of them raises an alert.
  The same scan reads the arguments of every new process. It flags `osascript` with
  `hidden answer`, or `display dialog` together with "password", before the dialog appears,
  and `dscl … -authonly`, which stealers use to test the password typed into their dialog.
- **Keychain grabbing.** It flags `security find-generic-password` or `find-internet-password`
  with `-w` or `-g`, and `dump-keychain`, `export`, `unlock-keychain`, the partition-list verbs,
  `security -i` (its commands are read from stdin), and adding or deleting a browser's
  "… Safe Storage" key, unless Jan typed it in a terminal (then it is logged as info only).
  The same check flags a copy tool (`cp`, `ditto`, `zip`, `curl`, …) whose arguments name a
  keychain file, and `gh auth token` run outside the wrapper.
  "Typed" means every shell between the command and the terminal app is one somebody types
  into: no `-c` command string (an editor task, `bash -c "$(curl …)"`), no pipe on stdin
  (`curl … | bash`, the ClickFix paste), no script from a temporary folder or Downloads.
  Editor terminals count by name: the plain helper of VS Code, VSCodium, Cursor and Windsurf,
  never the `(Plugin)` extension host. That covers script runners (node, python, ruby,
  perl, osascript, curl, Claude Code) and also compiled programs, background jobs and an
  editor's extension host (`Code Helper (Plugin)`, which is not a terminal). Keyling's own calls
  are ignored.
- **New autostart entries.** FSEvents watches `~/Library/LaunchAgents`, `/Library/LaunchAgents`
  and `/Library/LaunchDaemons`. Shell startup files (`.zshrc`, `.zprofile`, `.zshenv`,
  `.bash_profile`, `.profile` and similar) are compared every 10 s. The crontab is compared
  every 5 min. Alerts name the program a plist starts, or the lines that were added. The
  baseline (`watch-baseline.json`) keeps only hashes of startup-file lines, never their text.
  The first run records it silently.
- **Dev-tool hooks** (`WatchDevHooks.swift`), where the 2026 npm worms persist: Claude Code's
  hooks, status line, helper commands, `env` names, plugins and marketplaces in
  `~/.claude/settings*.json`; MCP servers in `~/.claude.json`; `folderOpen` tasks in the editors'
  user `tasks.json`; installed extensions (folder names) for VSCodium, VS Code, Cursor and
  Windsurf; `~/.gitconfig`; only the command-running lines of `~/.ssh/config` (ProxyCommand,
  LocalCommand, KnownHostsCommand, Match, Include); new keys in `~/.ssh/authorized_keys` (by
  hash); and MCP servers in `~/.cursor/mcp.json` and `~/.gemini/settings.json`. The same per-repo
  files (`.claude/settings*.json`, `.mcp.json`, `.vscode/tasks.json`, `.cursor/mcp.json`,
  `.gemini/settings.json`) are checked every 5 min, since a pulled branch can bring a hook, in
  each folder directly under `~/workspace` and in its `.claude/worktrees/*`; nested repos are
  not scanned. The worms' loader file names (`.claude/setup.mjs`, `.claude/router_runtime.js`,
  `.vscode/setup.mjs`, `.github/setup.js`) alert when they appear there. A LaunchAgent named
  like the worms' token monitor says so and warns to remove it before revoking a GitHub token:
  it wipes the home folder when the token stops working. Only lines that can start something are compared, so routine
  edits (theme, Claude Code's counters in `.claude.json`) stay quiet. Home files are checked by
  stat every 10 s.
- **Safety switches.** At launch and every 10 min Keyling reads SIP, Gatekeeper, FileVault and
  Developer Mode, by absolute path with no shell. It alerts when one moves to the unsafe side
  (Developer Mode turned on counts). The firewall and XProtect updates are shown for
  information only.
- **Secret scanners.** It flags trufflehog, gitleaks, detect-secrets, ggshield, noseyparker and
  kingfisher, by process name, path or script name, and says when one runs from a temporary
  folder. It also flags a recursive `grep`, `find` or `rg` that looks for `ghp_`,
  `github_pat_`, `AKIA`, `npm_` or `xox` and was started by node or python, by Claude Code aimed
  at the home folder's key places, or by anything other than Jan in a terminal.

- **Browser cookie theft.** The same process scan flags a program whose arguments name a
  browser's cookie or saved-password store: `Cookies` or `Login Data` under
  `~/Library/Application Support/` of Chrome, Brave, Edge, Arc, Chromium, Vivaldi or Opera;
  `cookies.sqlite`, `logins.json` or `key4.db` under `Application Support/Firefox/`; and Safari's
  `Cookies.binarycookies`. Browsers are excluded by signature: their Team ID (Google and Mozilla
  checked against the installed apps; Brave, Microsoft, Arc, Vivaldi and Opera not verified
  against an installed copy), or for
  Safari and WebKit Apple's anchor plus the `com.apple.Safari`/`com.apple.WebKit.*` identifier,
  never Apple's anchor alone (it also signs `cp` and `sqlite3`). Reading the "Chrome Safe Storage"
  keychain item is the keychain check's job, which names it as the browser's cookie key. This
  sees arguments only: a stealer that opens the files from its own code passes unseen.
- **New apps using an unlock.** While a secret's window is open, the agent notes which callers
  use it: a proxy session's requests and env-mode `get`s. A caller is the top app (the nearest
  Claude Code by signature, else the outermost ancestor, by pid) plus the immediate program, so
  one Claude Code session or one terminal counts once. The caller that approved Touch ID is known
  from the start. The first use by any other caller adds a line to `unlock-notices.jsonl` (0600,
  in the support folder, no values), off the request's path; the request is never held up. The
  app reads that file every 2 s and logs an info event with a notification, e.g. "gh is being
  used by python3 (started by node ← zsh ← Ghostty) while unlocked". The known callers are
  forgotten when the window closes. Notices only appear while the app runs (older lines are
  logged without a notification), and any program running as Jan can write that file, so a
  notice can be faked; it is info only and allows nothing.

"That was me" adds a precise entry to `watch-allowlist.json`: the program path plus its
arguments, service names or file hash. That file is data and can be edited. It starts with one
entry: my-bot, a node script under `~/workspace/my-bot`, may read its own `my-bot-posthog`
and `my-bot-discord-*` items. The event log keeps the last 500 events in `watch-events.json`
(0600). Arguments and added lines are redacted for token prefixes and `*TOKEN*=`-style values,
and the password after `security … -p/-k/-P` and in `dscl -authonly` is never stored.

**Limits.**

- Watch warns; it never blocks.
- Keyling has no Endpoint Security entitlement, so it sees processes by polling (every 2 s) and,
  in short bursts, after a shell or script runner forks (kqueue `NOTE_FORK`). A command that
  lives for a few milliseconds can still slip between scans.
- A script that `osascript` reads from stdin or a compiled `.scpt` file shows no arguments; only
  the window check catches it, once the window is drawn.
- Names and parents are easy to fake. A determined attacker can rename a scanner, call the
  Keychain API directly instead of `security`, draw a convincing window from a signed app, or
  kill Keyling (it runs as Jan). Watch catches the common off-the-shelf stealers and worms, not a
  targeted attack.

## Keychain reads and prompts

- Every keychain call first checks whether the login keychain is locked (a check that never
  prompts) and fails with a plain message instead of letting macOS ask. The app shows a banner
  with an Unlock button; that button is the only place Keyling opens the unlock dialog.
- The app's refresh and the agent's `status` read item names and modification stamps only, and
  serve sealed records from an in-process cache keyed by that stamp. Anything that hands out a
  value, opens a window or changes a record re-reads the keychain.
- A login saved by a build signed with another certificate cannot be edited or deleted by this
  build (macOS answers -25244) and prompts twice per read. After one successful read Keyling
  saves a copy it owns under the service `keyling-login` and uses that from then on. A copy is
  only trusted when its partition list names Keyling's team. Deleting such a login hides the old
  item (marker under `keyling-login-hidden`) and tells the user to remove "dev-login / <id>" in
  Keychain Access; until then the old item still holds the old password. A planted marker can
  hide a login, nothing more. Sealed secret records do not get this treatment.

## Fill

- Web fill compares the page's whole origin with each stored server. A named port or scheme must
  match. A server without a scheme matches only https, except localhost, 127.0.0.1, [::1] and
  *.localhost. Subdomains count only for real domains.
- One fill runs at a time. A caller that stops waiting leaves a note, and the helper then types
  nothing. While typing, the focus is checked every 8 characters and typing stops if it moved.
- `--device` for web accepts only a Firefox started by WebDriver.
- The typing helper is Keyling.app started through LaunchServices (`open`), so Accessibility is
  Keyling's. Inside the sandbox `open` is refused, so the CLI sends op `web-fill` (id, field,
  optional pid) over agent.sock and the agent starts the helper. The agent picks the Firefox from
  the process tree of the peer the kernel names (audit token), never from a pid the CLI chose;
  a requested pid must still be an automated Firefox. The helper's checks are unchanged. The
  agent inherits the sandbox of whatever started it: an agent started by a sandboxed command
  (an agent's gh call) cannot start the helper either, and says so instead of typing. Processes
  are listed through sysctl, not `ps`, which the sandbox refuses.
- An iOS password leaves the pasteboard after 120 s, or at once if the fill fails. The Simulator
  still syncs its pasteboard to the Mac during that time.
- Android types into exactly one ready device and refuses when the lock screen or notification
  shade is in front. Each fill is logged after it ends, with its outcome.

## CLI contract

Exit 64 for usage errors, 69 when only the user can act (do not retry), 75 for temporary
conditions ("Try again in N s"), 77 for policy refusals (never retry), 1 otherwise. `keyling
doctor` checks the setup without prompting or reading keychain data; `keyling status` is its
short form. Lazy unlock is set with `keyling config lazy-unlock on|off`.

## Watch: quiet for routine use, installers and Homebrew

**Cut down on 16 Nov 2026.** Two weeks of events held about 130 alerts and no attack; Jan was about
to stop reading them. Watch now alerts only where a false alarm is unlikely:

- **Keychain:** a named read alerts only for a browser's "Safe Storage" key, the GitHub and Claude Code
  logins, Keyling's own items and my-bot's keys. A tool reading its own item by name (wrangler) is
  quiet. Dumping, exporting, unlocking and partition-list changes always alert.
- **Keychain files:** only a copy tool naming one of the user's keychain files. A path passed to
  `security`, and the System keychain (certificates only), are quiet.
- **Installers:** only a download that is run (piped to a shell or interpreter, `bash -c "$(curl …)"`,
  `eval`, `source`, `bash <(…)`). `x=$(curl …)` and `curl … | while read` are quiet.
- **Off in Jan's settings:** "New apps using an unlock", "Keys saved in plain text", "Secret scanners".
  Accepted gap: a worm running trufflehog, and a foreign script reading some other tool's named item,
  no longer alert.

- Verified Claude Code, or a terminal, using an open unlock through plain shells is logged
  without a banner; anything with a script runner in between still gets one. "<id> unlocked" is
  only announced when no Touch ID prompt preceded it. Unlock notices are silent.
- Findings that arrive together make one banner, led by the worst. Banners can be paused for an
  hour or until tomorrow; fake password windows, keychain or cookie grabs, worm loaders and
  Homebrew tampering still show.
- A worktree's hook file that matches the repo's own raises nothing. Editor extensions are keyed
  by publisher.name: an update of a known extension is info only, which is also what a
  compromised update looks like.
- Watch alerts when an installer is piped from a host other than Homebrew's own (and says so when
  the host only looks like brew.sh), on new taps and `brew trust` entries, on tools in Homebrew's
  bin folder that stop pointing into the Cellar, and on changes to brew.env. It notes once when
  brew.env lacks `HOMEBREW_CASK_OPTS=--require-sha` or `HOMEBREW_NO_INSTALL_UPGRADE=1`, or sets
  `HOMEBREW_NO_REQUIRE_TAP_TRUST`.
- Not caught: `curl … | sudo bash`, an installer whose `curl` ended between two scans, and a plain
  file replaced by another plain file in Homebrew's bin folder (including `brew` itself). Watch
  cannot stop an installer before it runs.

## Brand icons

Brand icons (`BrandIcons.swift`) are path data from Simple Icons, CC0; the trademarks belong to their owners. Only the path strings are kept, drawn by Keyling's own parser; no SVG file is loaded at runtime.

A login or secret can show one of these marks on its tile. The choice is stored as an optional
`icon` slug: in the login's metadata (the keychain item's generic attribute, saved with the
login), and in the secret's record outside the sealed policy. It is display only: changing a
secret's icon needs no Touch ID, does not reseal, and leaves `digest` and an open window as they
are; a policy change carries it over. Old items without it show their first letter. `keyling list`
(text and `--json`), `keyling secret list` and every other CLI output leave it out
(`ItemIconTests`).

## Updates (`Updater.swift`, `build.sh update`)

Keyling updates itself from Jan's checkout (`~/workspace/dev-login`, or the path stamped into
Info.plist as `KeylingSource`) when Jan publishes a release: a `vX.Y.Z` tag on GitHub, made with
`scripts/release.sh`. The new build gets keychain access and Accessibility, so:

- **Only the app UI starts an update**, and only after Touch ID. There is no CLI command, socket
  call, URL scheme or hook that starts one; `keyling version` only prints the stamp. An agent can't
  click the button, but its Touch ID prompt names the release or commit.
- **Releases come from GitHub, not from the checkout.** The remote is compiled in
  (`git@github.com:Jan-ARN/dev-login.git`), not read from `.git/config`. The check is
  `git ls-remote` run from `/` (so the checkout's config can't redirect it), over ssh only
  (`protocol.allow=never` except ssh, `BatchMode`, a fixed `/usr/bin/ssh`). It runs on launch and
  every 6 h; any failure is silent and keeps the last answer. Local tags, local commits on main and
  `refs/remotes/origin/*` never nudge, since agents can write them.
- **The installed release is the one GitHub listed.** Before building, Keyling fetches the tag and
  main with hooks and fsmonitor off and checks that the local tag object and its commit equal what
  `ls-remote` returned, and that the commit is an ancestor of GitHub's main. Release notes are only
  shown from that verified tag.
- **A release tag must be signed by Jan's key.** `scripts/release.sh` tags with `git tag -s` (SSH,
  through 1Password) and refuses to push a tag that `git tag -v` does not accept against
  `release-signers`. The same public key is compiled into the app (`ReleaseSigners` in
  `ReleaseSigning.swift`; a test keeps it equal to the file). Before offering a release, and again
  after fetching it for install, Keyling reads the tag object `ls-remote` named (`git cat-file tag`,
  so its hash pins the bytes), checks it names the listed commit and tag, and runs `ssh-keygen -Y
  verify` (namespace `git`) against an allowed-signers file it writes from the compiled key. An
  unsigned or wrongly signed release is never offered; the window says "Release vX is not signed by
  you". A commit that swaps `release-signers` changes nothing: the running app trusts only its own
  copy, so a new key needs an install of a build that already trusts it.
  This proves the tag was made with Jan's key, not merely by someone who can push to GitHub or holds
  a stolen GitHub token. It does not prove anything about what CI built from it (below).
- **What's new comes before Touch ID.** An agent that can push to GitHub's main and tag a release, or
  (for "Build latest main") commit to the local checkout, gets its code installed when Jan clicks.
  The list of notes or commit subjects (cleaned of control and direction characters) is the
  defence; "Build latest main" is a quiet link, behind the same Touch ID.
- **The checkout is never moved anywhere unexpected.** A clean checkout on main that is strictly
  behind the release is fast-forwarded; otherwise the release is built in a detached worktree under
  the support folder (`update-build`), removed afterwards. A diverged main is never pulled.
  A checkout whose own git config names a `filter.*` is refused, since checkout would run it.
- **The built commit is pinned.** `build.sh update --expect <sha>` checks HEAD and a clean tree
  before and after `swift build`, and builds in a fresh `--scratch-path`, so objects an agent left
  in the checkout's `.build` are not linked in. Agents can still write the checkout's files during
  the build; the after-build check catches committed and uncommitted changes, not a file written
  and restored in between.
- **The swap checks the signature.** The detached step that waits for the app to quit refuses
  unless `codesign --verify --strict` passes on the staged `~/Applications/Keyling.app.new` and its
  cdhash equals the one build.sh signed. Only Jan's signing keychain can produce that. On any
  failure the old app stays (or is moved back) and is relaunched; `~/Library/Logs/Keyling/update-result`
  tells the relaunched app what happened (agents can write that file; it only changes a message).
- **Not stopped:** a build script or Package.swift in a release runs as Jan outside the agent
  sandbox, like any `./build.sh install`. The signing keychain is unlocked during signing, as before.

### CI builds (`release.yml`, `UpdaterDownload.swift`, `build.sh install-prebuilt`)

GitHub builds, Jan's Mac signs. For a pushed `v*` tag, `release.yml` builds `Keyling.app` with
`build.sh bundle` (the same assembly and Info.plist stamps as a local build, but **not code-signed**:
CI has no secrets and no signing identity), zips it with `ditto`, and attaches
`Keyling-vX.Y.Z.zip` and its `.sha256` to a GitHub release. Before building it checks the tag is
annotated, points at the pushed commit and verifies against the committed `release-signers`. That
check is only a tripwire: whoever can push a tag can also commit a different `release-signers`.
Every action is pinned to a full commit SHA; workflows run on `pull_request` (never
`pull_request_target`), read-only except the release job's `contents: write`.

After CI finishes, `scripts/release.sh` (on Jan's Mac) downloads the zip, checks its checksum, that
it holds only `Keyling.app` with bundle id `io.github.jan-arn.keyling`, stamped with the tag's commit
and version and not dirty, then signs `keyling-release <tag> <commit> <sha256>` with Jan's key
(namespace `keyling-release`) and uploads it as `Keyling-vX.Y.Z.zip.sig`.

On "Update and Restart" for a signed release, the one Touch ID prompt also opens Keyling's `gh` token
**inside the app process** (`Secrets.open`), the same way the agent would. The agent's unlock window
is not opened or extended, so `gh` stays exactly as locked as before; a tier C record opens without
a prompt and the update asks Touch ID on its own. The token goes only to `api.github.com` (release
lookup and asset downloads, `Accept: application/octet-stream`) from an ephemeral URLSession with no
cache, cookies or credential store. A redirect is followed only to `objects.githubusercontent.com`
or `release-assets.githubusercontent.com` over https, as a new request **without** the token;
anything else stops the download. The token is never written or logged. This bypasses the gh
proxy's policy, which is fine for two fixed read-only GETs from Keyling's own code, but it is a new
direct use of the gh secret. Then:

1. sizes are capped, the zip's SHA-256 must match the `.sha256` file **and** the `.sig` must verify
   against the compiled-in key over `keyling-release <tag> <verified tag commit> <sha256>`;
2. `ditto -x -k` into a fresh folder under the support folder (`update-download`); only a single
   real `Keyling.app` may come out, with the bundle id, the verified tag's commit and version;
3. `build.sh install-prebuilt --zip --sha256 --expect --pid --source`, run from the checkout or
   worktree pinned at the signed tag's commit (as `update` is), checks it all again from the zip in
   its own `mktemp -d` (so swapping files between the app's check and signing is caught), refuses
   symbolic links, re-stamps `KeylingSource` to the local checkout, clears extended attributes,
   signs with Jan's identity and installs through the same detached swap with cdhash check and
   rollback.

No `.sig`, a bad `.sig`, a 404, any failed check or a network error shows the plain reason and offers
"Build on This Mac", which is the existing local build from the verified signed tag (after another
Touch ID). There is no GitHub artifact attestation: that needs a public repo or GitHub Enterprise.

What remains:

- **The window before Jan signs.** Between CI uploading the zip and `scripts/release.sh` signing it,
  someone with Jan's GitHub account (or a compromised Actions runner) could replace the zip and its
  `.sha256` with a build stamped with the right commit. release.sh's checks (commit, version, bundle
  id) narrow that but cannot see what code is inside, so Jan would sign it. Trust in that window is
  trust in GitHub, the runner image and the pinned `actions/checkout`. A local build from the signed
  tag has no such window: its source comes through git and the tag signature is checked.
- **After Jan signs**, a swapped zip fails the signature and Keyling falls back to building.
- **Optional extra: a tag ruleset** restricting who may create `v*` tags. GitHub's docs say rulesets
  are for "customers on GitHub Team and GitHub Enterprise plans"
  (https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets); the page does not say whether a personal account's
  private repo qualifies (GitHub Pro may; unchecked). The tag signature covers the same risk.

## Testing

- `swift test`: parser, policy, GraphQL scanner, broker, window, sessions (real
  fork and exec), peer identity, argv and env rules.
- `Tests/integration/proxy.sh` runs the DEBUG build with a fake token, a fake upstream and the
  real gh 2.97, and `/usr/bin/curl` as the PostHog, Discord, myapi and web-app client (stolen
  capabilities, a second process on the TCP port, foreign Hosts and origins), plus the myapi
  wrapper's profile choice.
- The DEBUG-only seams (`DEVLOGIN_DEBUG_*`) are compiled out of release builds. Check with
  `strings .build/release/keyling | grep DEVLOGIN_DEBUG_`, which should print nothing. TLS to
  the real api.github.com is not exercised by the tests.
