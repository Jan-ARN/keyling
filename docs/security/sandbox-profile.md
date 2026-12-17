# Sandbox profile

What `keyling-shell` allows and refuses for every Bash call Claude Code makes. The overview is in
[Sandbox](../sandbox.md).

<p align="center">
  <img src="../assets/diagrams/sandbox-detail.svg" alt="Claude Code runs each Bash call through keyling-shell under sandbox-exec, and every child inherits the sandbox. Before the call, the delete-guard hook previews its deletes and asks you. On approval with Touch ID it writes a one-time pass, valid 2 minutes, for exactly that command and those paths. With a valid pass the call may delete those paths; without one it runs in the strict profile. The strict profile refuses deletes in the home folder, /Applications and /Volumes outside rebuildable folders and temp files, reads of secret files, writes to agent settings, hooks, shell startup files and Keyling, and ways out such as osascript, launchctl and sudo." width="100%">
</p>

## Deletes

- In the code folders (`~/workspace` unless you pick others), `/Applications` and `/Volumes`
  nothing may be unlinked or renamed, by any program (`rm`, `mv`, python, `perl -i`). Elsewhere in
  home, only safety files, the folders above them and the folders above the code folders are kept.
- Exceptions: rebuildable folders below a project (`node_modules`, `build`, `DerivedData`, caches),
  folder names you free with `keyling sandbox allow`, temp files, files tools replace by renaming
  (`package-lock.json`, `project.pbxproj`), SQLite journals and git's own bookkeeping (not
  objects, refs or logs). A code folder's direct children are projects, whatever their name.
- Known gap: a refused `rm -rf <repo>` still takes git's bookkeeping files (`HEAD`, `index`,
  `config`), which git replaces by renaming; objects and refs stay, so the history can be recovered.
- A Bash call made of plain git commands that rewrite the tree (`checkout`, `pull`, `rebase`,
  `stash`, ...) and read-only programs (`ls`, `echo`, `grep`, `head`, ...; also as pipe filters) may
  unlink tracked files in its repo, never untracked or ignored files, uncommitted changes or
  submodules, unless the call saves them first (`git stash`, `-u`, `-a`; a `git commit` chained with
  `&&`, after `git add -A` new files too). Other programs may follow the last of those git commands
  with `&&` and share that allowance; before them, or with `git -c`, the hook refuses the call.
  Discards that lose uncommitted work (`git restore`, `checkout .`, `checkout -f`, `switch
  --discard-changes`, `reset --hard`, `git rm`, `stash drop`) ask first.
- A plain `mv` in the code folders gets a pass like a delete: without asking when it stays in its
  repo; what it replaces or takes out of the repo is judged like a delete.
- The delete guard hook previews a command with `rm` and friends replaced by stubs and writes a
  one-time pass valid 2 minutes for exactly that command and those paths: without asking when git
  can restore every target or this session made it, else after your approval (Touch ID). Repo
  roots, top-level folders, uncommitted or old untracked work and deletes of more than 500 files
  ask. `sed -i` on an existing file, an unforced `git worktree remove` and a Claude Code worktree
  with nothing uncommitted get a pass without asking. Outside the code folders the hook asks as in
  popup-only mode, and folder names from `keyling sandbox allow` count only in the code folders.
- The preview refuses every write, so a step before the delete may fail there: plain `rm` paths are
  then read from the command itself (`cargo build && rm -rf target/x` works). A delete it can't list
  that way (variables, globs, `$()`) is refused by the hook before it runs.
- Refused, with no pass: scripts that delete (`node`, `python`, `npm run clean`), `perl -i` and
  tools that save by renaming a new copy over a file (`swift format -i`). `scripts/sandbox-workflows.sh` runs these and the
  everyday workflows that pass. A missing or bad pass means the strict profile. A broken profile runs nothing.

## Ways out

The sandbox refuses writes to Claude Code settings and hooks, `~/.claude.json`, Keyling itself,
shell startup files, `~/.gitconfig`, LaunchAgents, `~/.ssh`, git hooks (also in submodules and
`.husky/`), repo MCP configs (`.mcp.json`, `.cursor/mcp.json`, `.gemini/settings.json`), the bin
folders on `PATH`, `/opt/homebrew`, `/usr/local`, and Keyling's settings, delete passes and
update-build folder. These rules ignore case, like APFS. Repo configs and git hooks count only
below the home folder: a test's fake home in the temp folder is free. It refuses `osascript`, `open`, Apple
events, `launchctl`, `crontab`, `at`, `batch`, `shortcuts`, `automator`, `sudo`, `su`, `login`,
`sfltool`, `screen`, `tmux`, ssh to this Mac, the Docker and Podman sockets (Docker Desktop,
Colima, OrbStack) and the sockets of tmux servers, so a tmux started outside, or a copy of tmux,
gets nothing. launchd itself refuses jobs and `setenv` from a sandboxed process, whatever the
program is called. When a plain git checkout, switch, merge, rebase, cherry-pick or pull
would change one of these files in its repo (diffed against the target commit as it is now), the
delete guard asks you, and its one-time pass lets that command write exactly those files.
These files and the folders holding them (`.claude`, `.husky`, `.git/hooks`, ...) can't be deleted
or renamed either, not even by git or inside `.git/`, unless a delete or git pass you approved
names them. A git call that wanted to change one fails with `unable to unlink old` and leaves the
old file. Inside rebuildable folders repo configs (a package's `.husky/`) aren't protected.

Hooks that exactly match a command in your Claude Code settings run outside the sandbox, with
`zsh -f`, a fixed `PATH` and no code-loading variables (`DYLD_*`, `NODE_OPTIONS`, ...).

## Secret files

Reading is refused for:

- `~/.ssh` private keys (config, `known_hosts`, public keys and agent sockets stay readable)
- `~/.aws`, `~/.config/gh`, `~/.netrc`, git credentials
- `~/.docker/config.json`, `~/.kube/config`, GnuPG private keys
- the 1Password CLI config, the atuin sync key and `~/.claude-mem` (its own hooks may still read it)
- `.env` and `.env.*` in the code folders (`~/workspace` by default), except `.example`, `.sample`
  and `.template`

Matching ignores case. Existence checks still work, so tools fail loudly.

Exceptions are added only in the app, with Touch ID, for good, 1 hour or 1 day. The code folders
live in the support folder, which the sandbox can't write; removing one needs Touch ID, and a
missing or broken list falls back to `~/workspace`.

## Limits

- Overwriting a file is not a delete.
- Claude Code's own Read, Grep and Glob tools run outside the sandbox. Close them with
  `permissions.deny` rules in Claude Code's settings.
- MCP servers from `~/.claude.json` or an installed plugin run outside the sandbox: Firefox and
  the simulators cannot start inside one. A repo's `.mcp.json` servers stay inside.
- `xcrun simctl spawn`, and an app the agent built, installed and launched in a simulator, run
  outside the sandbox. Refusing them would mean refusing CoreSimulator, and with it every
  simulator destination of `xcodebuild`.
- A repo's `.git/config` stays writable (`push -u`, `remote add` and `branch -m` write it), and a
  config line there can make your own git run a program later. Watch alerts when one appears.
- The package caches (npm, uv, pnpm, yarn, bun) and `~/.nvm` stay writable: `npx` and `uvx` run
  packages from there, also for MCP servers outside the sandbox.
- Other terminals' remote control (zellij, kitty, WezTerm, iTerm2) is not covered. Docker over TCP (`DOCKER_HOST=tcp://…`) is not either.
- The keychain is not a file read: `security find-generic-password` still works where an item's
  access list allows it.
- Secrets committed to git are readable through the object store.
- Inside the sandbox nothing can start its own sandbox: `swift build` needs `--disable-sandbox`.

More limits that apply to all of Keyling: [SECURITY.md](../../SECURITY.md#what-keyling-does-not-stop).
