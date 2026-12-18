# Protection

Your agent builds, tests, commits and deletes as usual. Keyling asks you only before the few
things you can't get back. A Claude Code hook, `keyling delete-guard`, looks at each Bash, Write,
Edit, Read, Grep and Glob call before it runs. To turn it on, see [Set up](setup.md).

It asks, with a popup and Touch ID, before an agent:

- deletes or moves away a project in your code folders (`~/workspace` unless you pick others), its
  `.git` history, a code folder itself, your home folder, or anything on your protected list
- lets git throw away uncommitted work in a project
- changes a protected file, such as Claude Code's or your shell's settings
- reads a secret file, such as an SSH key or a `.env` file

Everything else runs without asking, including deletes inside a project (`rm -rf src/old`, build
output) and anything outside your code folders that isn't on the list.

`keyling rules` prints the same rules for agents, with the allowed way for each.

## Deletes

The popup shows which Claude Code session asks, what would go, its size, and any work that exists
only on this Mac, such as uncommitted or unpushed work. **Don't Delete** is the
default and the answer after 110 s. Approving needs Touch ID and lets that command run once.

<p align="center">
  <img src="assets/screens/delete-guard.png" alt="The delete guard asks before Claude deletes a worktree folder of 3.3 GB that holds unsaved changes" width="420">
</p>

To find what a command deletes, Keyling runs it once in a preview that can't write, use the
network or signal other programs, with `rm`, `find`, `git`, `mv` and `sed` replaced by stand-ins
that only record their targets. A delete it can't list (paths in a variable it can't expand) asks
with the command shown. A script that deletes files itself (`python`, `node`) runs, and you get a
notification.

## Your protected list

```sh
keyling protect add ~/notes --delete       # or --change, --watch; no flag means all three
keyling protect list                       # also lists the projects in your code folders
keyling protect remove ~/notes             # asks for Touch ID
```

**Delete** asks before an agent deletes or moves it, anything in it, or a folder above it. **Change** asks before
an agent edits it or anything inside it. **Watch** alerts when the file changes, is deleted, or a
program that isn't yours opens it ([Watch](watch.md)). Settings > Protected in the app does the
same with three checkboxes. Protecting more saves at once; less, or removing, needs Touch ID.
Agents can't add or remove entries.

A new install protects `~/Documents` and `~/Desktop` against delete, and `~/.npmrc` and
`~/.bunfig.toml` against delete and change.

## git discards

In a project in your code folders, a git command that throws away uncommitted changes asks first:
`git restore`, `checkout -- <file>`, `checkout -f`, `reset --hard`, `clean`, `stash drop`,
`git rm`. It goes through without asking when git or this session can restore what it loses.

## Protected files

Some files switch Keyling's checks off or run code later in your own terminal. A Write or Edit of
one, or a Bash call that names one and runs anything but read-only programs (`cat`, `grep`, `ls`,
...), asks first:

- Claude Code's settings, hooks and plugins, `~/.claude.json` and `~/.claude/CLAUDE.md`
- shell startup files, `~/.gitconfig`, `~/.ssh` and LaunchAgents
- the bin folders on your `PATH`, `/opt/homebrew` and `/usr/local`
- git and husky hooks, and MCP configs (`.mcp.json`, Cursor, Gemini) in any repo
- Keyling itself and its settings

The full list is in [`Protection.swift`](../Sources/Keyling/Sandbox/Protection.swift).

## Secret files

Read, Grep and Glob of a secret file ask first, and so does a Bash call that names one:

- SSH private keys (`~/.ssh`, but not `config`, `known_hosts` or `.pub`)
- `~/.aws`, gh's config, `~/.netrc` and git credentials, Docker and Kubernetes logins
- GnuPG keys, the 1Password CLI config, the atuin key, claude-mem's memory
- `.env` files in your code folders, but not `.env.example`, `.sample` or `.template`

To let agents read one file anyway (a dev `.env` with fake data), add an exception in Settings >
Secret files, with Touch ID, for good, 1 hour or 1 day.

<p align="center">
  <img src="assets/screens/secret-files.png" alt="Settings > Secret files: the list of guarded files, the code folders, and one .env file agents may read anyway" width="480">
</p>

## Prompt check

A prompt that contains a key (GitHub, AWS, Anthropic, OpenAI, Slack, npm, private keys, ...) is
stopped before it reaches the model. Put the key in Keyling and name it instead.

## What it does not stop

The guard is a hook that reads the words of each call. It catches accidents and an agent doing
the usual thing. It is not a security boundary.

- **A program that opens files itself.** A script, a test or an npm install script can read a key
  or change a protected file without naming it in the command. Watch may notice afterwards.
- **A determined agent.** One that hides a path from the hook (built in a variable, encoded, in a
  script it writes first) gets past it for reads and changes.
- **Other ways in.** MCP servers, WebFetch and other tools than the six above are not checked, nor
  are agents other than Claude Code.
- **The network.** What an agent reads can still be sent anywhere.
- **Code you run later.** A git hook or `package.json` script the agent writes in a repo runs when
  you run it.
