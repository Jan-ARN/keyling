# Sandbox profile

What `keyling-shell` allows and refuses for every Bash call Claude Code makes.

## Deletes

- In the home folder, `/Applications` and `/Volumes` nothing may be unlinked or renamed, by any
  program (`rm`, `mv`, python, `sed -i`).
- Exceptions: rebuildable folders (`node_modules`, `build`, `DerivedData`, caches), temp files,
  files tools replace by renaming (`package-lock.json`, `project.pbxproj`), SQLite journals and
  git's own bookkeeping (not objects, refs or logs).
- A Bash call made only of plain git commands that rewrite the tree (`checkout`, `pull`, `rebase`,
  `stash`, ...) may unlink tracked files in its repo, never untracked or ignored files,
  uncommitted changes or submodules. Discards (`git restore`, `reset --hard`) ask first.
- The delete guard hook previews a command with `rm` and friends replaced by stubs, asks you, and
  on approval (Touch ID) writes a one-time pass valid 2 minutes for exactly that command and those
  paths. A missing or bad pass means the strict profile. A broken profile runs nothing.

## Ways out

The sandbox refuses writes to Claude Code settings and hooks, `~/.claude.json`, Keyling itself,
shell startup files, `~/.gitconfig`, LaunchAgents, `~/.ssh`, git hooks, the bin folders on `PATH`
and Keyling's support folder. It refuses `osascript`, `open`, Apple events, `launchctl`,
`crontab`, `at`, `sudo`, `screen`, `tmux` and ssh to this Mac.

Hooks that exactly match a command in your Claude Code settings run outside the sandbox, with
`zsh -f`, a fixed `PATH` and no code-loading variables (`DYLD_*`, `NODE_OPTIONS`, ...).

## Secret files

Reading is refused for `~/.ssh` private keys (config, `known_hosts`, public keys and agent
sockets stay readable), `~/.aws`, `~/.config/gh`, `~/.netrc`, git credentials, Docker and kube
configs, GnuPG private keys, and `.env` / `.env.*` in the code folders (`~/workspace` by default; except `.example`,
`.sample`, `.template`). Matching ignores case. Existence checks still work, so tools fail loudly.

Exceptions are added only in the app, with Touch ID, for good, 1 hour or 1 day. The code folders
live in the support folder, which the sandbox can't write; removing one needs Touch ID, and a
missing or broken list falls back to `~/workspace`.

## Limits

- Overwriting a file is not a delete.
- MCP servers from `~/.claude.json` or an installed plugin run outside the sandbox: Firefox and
  the simulators cannot start inside one. A repo's `.mcp.json` servers stay inside.
- `xcrun simctl spawn` runs outside the sandbox.
- The keychain is not a file read: `security find-generic-password` still works where an item's
  access list allows it.
- Secrets committed to git are readable through the object store.
- Inside the sandbox nothing can start its own sandbox: `swift build` needs `--disable-sandbox`.
