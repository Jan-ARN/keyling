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

### Unlock window and prompts

- One Touch ID opens a window per secret. Each request extends it. It closes after 15 idle
  minutes (configurable), after 8 hours in any case, on screen lock, sleep, logout, or
  `keyling lock`.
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
- `DEVLOGIN_NO_PROMPT=1` (background jobs) never prompts. A locked call fails fast with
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
  - Web fill types only into a Firefox signed by Mozilla, only on the login's server, and checks
    focus, field and host again right before typing.
  - The iOS pasteboard is cleared after 30 s.
- **Posing as the agent.** agent.sock accepts only this exact build: Jan's signature *and* the
  build's own cdhash. `build.sh` relocks the signing keychain when it exits.

## What this does not stop

- **Use while unlocked.** Any process running as Jan can run `keyling exec gh -- api …` while
  the window is open. It can read every repo the token can read and make the allowed writes.
  The per-unlock notification and `proxy.log` are how Jan would notice.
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
- **Two execs in a row too fast** (before the agent drains its kqueue) count as one. The cdhash
  check per connection still holds, so only the trusted gh binary is ever served.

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
  `hidden answer`, or `display dialog` together with "password", before the dialog appears.
- **Keychain grabbing.** It flags `security find-generic-password` or `find-internet-password`
  with `-w` or `-g`, and `dump-keychain`, `export` and `unlock-keychain`, when node, python,
  ruby, perl, osascript, curl or Claude Code is among its parents. When Jan types the command in
  a terminal, it is logged as info only. Keyling's own calls are ignored.
- **New autostart entries.** FSEvents watches `~/Library/LaunchAgents`, `/Library/LaunchAgents`
  and `/Library/LaunchDaemons`. Shell startup files (`.zshrc`, `.zprofile`, `.zshenv`,
  `.bash_profile`, `.profile` and similar) are compared every 10 s. The crontab is compared
  every 5 min. Alerts name the program a plist starts, or the lines that were added. The
  baseline (`watch-baseline.json`) keeps only hashes of startup-file lines, never their text.
  The first run records it silently.
- **Safety switches.** At launch and every 10 min Keyling reads SIP, Gatekeeper, FileVault and
  Developer Mode, by absolute path with no shell. It alerts when one moves to the unsafe side
  (Developer Mode turned on counts). The firewall and XProtect updates are shown for
  information only.
- **Secret scanners.** It flags trufflehog, gitleaks, detect-secrets, ggshield, noseyparker and
  kingfisher, by process name, path or script name, and says when one runs from a temporary
  folder. It also flags a recursive `grep`, `find` or `rg` that looks for `ghp_`,
  `github_pat_`, `AKIA`, `npm_` or `xox` and was started by node or python.

"That was me" adds a precise entry to `watch-allowlist.json`: the program path plus its
arguments, service names or file hash. That file is data and can be edited. It starts with one
entry: my-bot, a node script under `~/workspace/my-bot`, may read its own `my-bot-posthog`
and `my-bot-discord-*` items. The event log keeps the last 500 events in `watch-events.json`
(0600). Arguments and added lines are redacted for token prefixes and `*TOKEN*=`-style values.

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

## Testing

- `swift test`: parser, policy, GraphQL scanner, broker, window, sessions (real
  fork and exec), peer identity, argv and env rules.
- `Tests/integration/proxy.sh` runs the DEBUG build with a fake token, a fake upstream and the
  real gh 2.97.
- The DEBUG-only seams (`DEVLOGIN_DEBUG_*`) are compiled out of release builds. Check with
  `strings .build/release/keyling | grep DEVLOGIN_DEBUG_`, which should print nothing. TLS to
  the real api.github.com is not exercised by the tests.
