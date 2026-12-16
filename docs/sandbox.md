# Sandbox

Your agent keeps building, testing and committing. What it can't do is delete your files, read
your keys, or loosen its own rules. Every Bash command Claude Code runs goes through
`keyling-shell` under macOS's `sandbox-exec`, and nothing inside can lift it. To turn it on, see
[Set up](setup.md).

`keyling rules` prints, in plain words, what is blocked and the allowed way for each. A bare
`Operation not permitted` in a Bash call comes from the sandbox.

<p align="center">
  <img src="assets/diagrams/sandbox-simple.svg" alt="What the sandbox does with Claude Code's Bash calls: builds, tests, git and gh run as usual. Deletes in your home folder and git discards ask you first. Reading keys and .env files, changing agent settings and hooks, and running osascript, launchctl or sudo are refused." width="100%">
</p>

## Deletes ask you first

Nothing in your home folder, `/Applications` or `/Volumes` is deleted or renamed without you.
Rebuildable folders (`node_modules`, `build`, caches) and temp files are the exception.

When an agent runs `rm`, the delete guard shows what would go, its size, and any work that exists
only on this Mac. **Don't Delete** is the default and the answer after 110 s. Approving needs
Touch ID and lets exactly that command delete exactly those paths, once. If more is chained to
the delete (`rm -rf x; …`), Claude Code's own permission prompt still asks about the whole
command.

<p align="center">
  <img src="assets/screens/delete-guard.png" alt="The delete guard asks before Claude deletes a worktree folder of 3.3 GB that holds unsaved changes" width="420">
</p>

A script whose deletes can't be previewed gets no popup: it runs, and the sandbox refuses the
delete. Plain `rm` with real paths is the way to ask.

Plain git commands (`checkout`, `pull`, `rebase`, `stash`, ...) may change tracked files in their
repo. Discards (`git restore`, `reset --hard`) ask you first. So does a checkout, switch, merge,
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
