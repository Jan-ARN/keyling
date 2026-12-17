# Sandbox

Your agent keeps building, testing and committing. What it can't do is delete your files, read
your keys, or loosen its own rules. Every Bash command Claude Code runs goes through
`keyling-shell` under macOS's `sandbox-exec`, and nothing inside can lift it. To turn it on, see
[Set up](setup.md).

`keyling rules` prints, in plain words, what is blocked and the allowed way for each. Each Claude
Code session starts with the few of them agents trip on most (`keyling rules --brief`, a
SessionStart hook). A bare `Operation not permitted` in a Bash call comes from the sandbox.

<p align="center">
  <img src="assets/diagrams/sandbox-simple.svg" alt="What the sandbox does with Claude Code's Bash calls: builds, tests, git and gh run as usual. Deletes in your home folder and git discards ask you first. Reading keys and .env files, changing agent settings and hooks, and running osascript, launchctl or sudo are refused." width="100%">
</p>

## Deletes ask you first

Nothing in your code folders (`~/workspace` unless you pick others), `/Applications` or `/Volumes`
is deleted or renamed without a pass from Keyling. Rebuildable folders (`node_modules`, `build`,
caches) and temp files are the exception. Elsewhere in your home folder the sandbox lets deletes
through, but the delete guard below still asks before one that loses work, as in popup-only mode.
Caches such as `~/Library/Caches` go without asking.

When an agent runs `rm` (or `git clean`, `find -delete`, a discard), the delete guard previews it. If git can restore every file, or the
agent made them in this session, the pass goes out silently. Otherwise it shows which Claude Code
session asks, what would go, its size, and any work that exists only on this Mac: a repo root, a
top-level folder, uncommitted or unpushed work, or more than 500 files. **Don't Delete** is the default and the answer after
110 s. Approving needs Touch ID and lets exactly that command delete exactly those paths, once.

A tool that regenerates a folder of its own (`src/generated`): run `keyling sandbox allow
src/generated` in your terminal, and deletes in folders of that name go free. `keyling sandbox
off` switches back to popup-only; `keyling sandbox on` back again.

<p align="center">
  <img src="assets/screens/delete-guard.png" alt="The delete guard asks before Claude deletes a worktree folder of 3.3 GB that holds unsaved changes" width="420">
</p>

A plain `mv` in the code folders goes through when it stays in its repo; a file it replaces, or
one it moves out of the repo, counts as a delete. Popup-only mode leaves moves alone.

A delete the preview can't list (paths in variables or globs, after a step that writes files) is
refused before it runs in sandbox mode and asks in popup-only mode. A script that deletes files
itself (`python`, `node`) runs: in the code folders the sandbox refuses the delete, and popup-only
mode tells you afterwards. The `sandbox-hint` hook tells the agent to run a plain `rm` with real
paths in its own call instead, or to ask you.

Plain git commands (`checkout`, `pull`, `rebase`, `stash`, ...) may change tracked files in their
repo, and other programs may follow them with `&&` (`git pull && npm install`). Discards that lose
uncommitted work (`git restore`, `checkout .`, `checkout -f`, `reset --hard`, `git rm`, `stash
drop`) ask you first, in either mode. So does a checkout, switch, merge,
rebase, cherry-pick or pull that would change a write-protected file such as `.mcp.json`: the popup
names each file and any MCP server or hook it would newly start.

## Secret files stay closed

SSH private keys, AWS, Docker and Kubernetes logins, gh's config and `.env` files in your code folders
can't be read. To let agents read one file anyway (a dev `.env` with fake data), add an exception
in Settings > Secret files, with Touch ID.

<p align="center">
  <img src="assets/screens/secret-files.png" alt="Settings > Secret files: the list of guarded files, the code folders, and one .env file agents may read anyway" width="480">
</p>

## Agents can't loosen the rules

Claude Code's settings and hooks, a repo's `.mcp.json`, Keyling itself, shell startup files,
`~/.gitconfig`, LaunchAgents and `~/.ssh` are write-protected in Bash, and can't be deleted there
without your approval either. When Claude Code's Write or Edit tools
try to change one of these files, the delete guard asks you first. `osascript`, `open`, `launchctl`, `crontab`,
`sudo` and `tmux` are refused.

## Prompt check

A prompt that contains a key (GitHub, AWS, Anthropic, OpenAI, Slack, npm, private keys, ...) is
stopped before it reaches the model. Put the key in Keyling and name it instead.

## Details

The full list of what the sandbox allows and refuses, and its limits:
[sandbox profile](security/sandbox-profile.md).
