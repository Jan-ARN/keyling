# Watch checks

How Watch spots stealer and worm behaviour, and where it is blind. The overview is in
[Watch](../watch.md).

<p align="center">
  <img src="../assets/diagrams/watch-detail.svg" alt="Where Watch looks and what it does with a finding. Running programs and their arguments, polled every 2 s, feed the keychain, cookie, installer and secret scanner checks. On-screen windows, checked with the Accessibility API, feed the fake password check. FSEvents on LaunchAgents and LaunchDaemons, shell startup files every 10 s and the crontab every 5 min feed the autostart check. Dev-tool hooks, Homebrew and the safety switches (SIP, Gatekeeper, FileVault, Developer Mode) are checked too. A finding goes to the Watch page, turns the menu bar icon red and posts a notification. That was me keeps it quiet next time; Ask Claude gets a second opinion with no tools." width="100%">
</p>

## Checks

- **Fake password windows.** Every 2 s Keyling lists on-screen windows. If the owner is a script
  runner, `osascript`, a program started from a terminal, or code Apple did not sign or notarize,
  it looks for a password field via the Accessibility API. It also flags `osascript` with
  `hidden answer` and `dscl ... -authonly`, which stealers use to test a typed password.
- **Keychain grabs.** `security` dumping, exporting, unlocking or reading a browser's "Safe
  Storage" key or other sensitive items, and copy tools that name a keychain file. Commands you
  typed in a terminal are only logged.
- **Browser cookie theft.** A program whose arguments name a browser's cookie or password store,
  unless it is the browser itself (checked by signature).
- **Autostart entries.** LaunchAgents and LaunchDaemons (FSEvents), shell startup files (every
  10 s) and the crontab (every 5 min).
- **Dev-tool hooks.** Claude Code hooks, plugins and MCP servers, editor tasks and extensions,
  `~/.gitconfig`, command lines in `~/.ssh/config`, new `authorized_keys`, and the same files in
  each repo in the code folders, plus each repo's git config keys that make git run a program
  (fsmonitor, pager, editor, filters, hooksPath, `!` aliases), as git itself reads them: with
  includes and `config.worktree`. Remotes and branch tracking stay quiet. Each hook and MCP server
  command is also pinned to the program it starts and, for an interpreter, its script: the path
  found on a fixed PATH and the file's SHA-256. The same command running a changed file alerts.
  Toolchains are not pinned: node, npx, npm, python, uv, uvx, bun, bunx and deno named bare, and
  any file in Homebrew's Cellar, fnm, `~/.nvm`, `~/.cache` or `~/.bun`. Which of those runs depends
  on the caller's PATH, and updating one changes nothing you run. Claude Code skills and commands,
  at home and in each repo: a new skill, and in a skill
  what can run (`` !`cmd` `` lines, ` ```! ` blocks, `allowed-tools`, `hooks`, scripts it ships).
  Edits to a skill's text stay quiet. New skills alert once per checkout, not once each. A repo's
  skill stays quiet when every file in it is as committed in HEAD and the commit that last changed
  it is on the remote's default branch (`origin/HEAD`): it came with a clone or pull. Known worm
  loader files and token-monitor LaunchAgents get a specific warning.
- **Supply-chain places.** A new GitHub Actions workflow in a repo alerts and an edited one is
  info, unless it came with a clone or pull (same test as skills). A new worktree or clone brings
  its workflows, skills, MCP configs and editor tasks from git: one the remote's default branch
  has counts as known, an edit of it shows only what the committed one lacks, and an edited
  workflow is info. Claude Code settings and worm loader files alert in a clone too. Each installed Claude Code
  plugin (`~/.claude/plugins/installed_plugins.json`) is recorded by version, a hash of its hook
  and MCP declarations and a hash of its scripts and skills: an update that changes only scripts is
  info, new hooks or MCP servers alert, and a change without a new version alerts as an edit in
  place. Browser extensions in Chrome, Brave, Vivaldi, Arc, Edge, Chromium, Opera and Firefox profiles: a new
  extension alerts, an update is info (browsers update extensions on their own every week). The scripts in a `core.hooksPath` folder (global or per
  repo) are pinned by hash, so an edited hook alerts. MCP servers that `npx`, `uvx`, `bunx` or
  `pnpx` start without an exact version get one info note each. Installs from before these checks
  learn them silently.
- **npm and AI-agent worms.** What install-script worms start, by their arguments in the same
  process scan: Shai-Hulud 2.0's Bun loader (`setup_bun.js`, `bun_environment.js`) or a Bun
  download from inside a package install; a secret scanner (trufflehog, gitleaks, ...) that no
  terminal started; a GitHub Actions runner starting or registering (`Runner.Listener`,
  `config.sh --url --token`); and an AI coding agent (claude, gemini, q, codex, ...) started with
  its permission checks off (`--dangerously-skip-permissions`, `--yolo`, `--trust-all-tools`, ...)
  by something other than a terminal, as s1ngularity's postinstall did. Inside a package install
  these break through paused banners. Keyling's own Ask Claude is skipped. An npm auth token
  written out in `~/.npmrc` (not `${VAR}`) is noted once as info, and `keyling scan` lists its
  line; the token itself is never shown.
- **Installers and Homebrew.** A download piped into a shell from a host other than Homebrew's,
  new taps, and tools in Homebrew's bin folder that stop pointing into the Cellar.
- **Safety switches.** SIP, Gatekeeper, FileVault and Developer Mode moving to the unsafe side.
- **Decoy secrets (opt-in).** Fake files that nothing normal reads, each armed with an access time
  in 2001. APFS updates the access time on a read when it is older than the modification time, so
  a poll of `lstat` every second sees any read; Keyling never opens a decoy itself. The reader is
  the process that still has the file open, or one whose arguments name the decoy or its app
  folder. Keyling alerts and pauses nothing: most readers are gone within milliseconds, and a
  wrong guess would stop an innocent tool. Its own key scan excludes the decoys, and reads in the
  first two minutes after planting only re-arm them.
- **Also:** secret scanners (trufflehog, gitleaks, ...). Every check except decoys is on by
  default and can be switched off. Keys saved in plain text are no longer scanned daily: run
  `keyling scan` when you want to know.

## Privacy

Notifications say only what kind of thing happened. The event log (last 500, 0600) redacts token
prefixes and never stores a password typed into `security` or `dscl`. The baseline keeps hashes of
startup-file lines, not their text.

## Ask Claude

Runs Claude Code on findings you pick, with no tools, MCP servers, hooks or saved transcript, in
an empty folder, with key-like strings blanked and the log fenced. A crafted log can mislead the
verdict but cannot make it run anything.

## Blind spots

Decoys: a clone (`ditto`, `cp -c`, Finder's Duplicate) doesn't read the file, so only a command
that names the decoy is caught; a stealer that clones a whole folder of its own choosing is not.
The read has happened by the time Keyling looks, and a short-lived reader may be gone; then the
alert names only the file. The decoy paths are in this public repo, so a stealer written with
Keyling in mind can skip them.

No Endpoint Security entitlement, so processes are polled; a command that lives a few
milliseconds can slip through. Arguments only: a stealer that opens files from its own code, or
calls the Keychain API directly, is not seen. `curl ... | sudo bash` is not caught. Keyling runs as
you and can be killed.
