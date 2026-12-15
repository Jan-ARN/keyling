# Sandbox

Your agent keeps building, testing and committing. What it can't do is delete your files, read
your keys, or loosen its own rules. Every Bash command Claude Code runs goes through
`keyling-shell` under macOS's `sandbox-exec`, and nothing inside can lift it.

`keyling rules` prints, in plain words, what is blocked and the allowed way for each. A bare
`Operation not permitted` in a Bash call comes from the sandbox.

## Deletes ask you first

Nothing in your home folder, `/Applications` or `/Volumes` is deleted or renamed without you.
Rebuildable folders (`node_modules`, `build`, caches) and temp files are the exception.

When an agent runs `rm`, the delete guard previews it and shows a popup in plain words: what
would go, its size, and any work that exists only on this Mac. **Don't Delete** is the default
and the answer after 110 s. Approving needs Touch ID and lets exactly that command delete exactly
those paths, once.

A script whose deletes can't be previewed gets no popup: it runs, and the sandbox refuses the
delete. Plain `rm` with real paths is the way to ask.

## Git works

Plain git commands (`checkout`, `pull`, `rebase`, `stash`, ...) may change tracked files in their
repo. They still can't remove untracked files, uncommitted changes or submodules. Discards
(`git restore`, `reset --hard`) ask you first.

## Secret files stay closed

Private SSH keys, `~/.aws`, gh's config, `~/.netrc`, git credentials, Docker and kube configs,
GnuPG keys and `.env` files in your code folders (`~/workspace` unless you pick others in
Settings > Secret files) can't be read. To let agents read one file anyway
(a dev `.env` with fake data), add an exception in Settings > Secret files, with Touch ID.

## Agents can't loosen the rules

Claude Code's settings and hooks, Keyling itself, shell startup files, `~/.gitconfig`,
LaunchAgents and `~/.ssh` are write-protected. `osascript`, `open`, `launchctl`, `crontab`,
`sudo` and `tmux` are refused.

## Prompt check

A prompt that contains a key (GitHub, AWS, Anthropic, OpenAI, Slack, npm, private keys, ...) is
stopped before it reaches the model. Put the key in Keyling and name it instead.

## Not covered

Claude Code's own Read, Grep and Glob tools and MCP servers run outside the sandbox. Overwriting a
file is not a delete. Full details: [sandbox profile](security/sandbox-profile.md).
