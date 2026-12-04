# Sandbox

Claude Code hands every Bash command to `keyling-shell` (its `CLAUDE_CODE_SHELL_PREFIX`), which
runs it under macOS's `sandbox-exec`. Every child process inherits the sandbox, and nothing inside
can lift it. Setup: [Set up](setup.md#claude-code).

`keyling rules` prints, in plain words, everything the sandbox blocks and the allowed way for
each. A bare `Operation not permitted` in a Bash call comes from the sandbox.

## Delete guard

Added after a cleanup loop built its `rm -rf` path from an empty variable and deleted
`~/workspace`. Two parts: the kernel blocks, the hook asks.

- **The sandbox blocks.** In the home folder, `/Applications` and `/Volumes` nothing may be
  deleted or renamed, by any program. Rebuildable folders (`node_modules`, `build`,
  `DerivedData`, caches), temp files and files tools replace by renaming (`package-lock.json`,
  `project.pbxproj`) are exceptions.
- **The hook asks.** Before a Bash, Write or Edit call, `keyling delete-guard` runs the command
  once in a stricter sandbox with `rm` and friends replaced by stubs, so `rm -rf "$p"` shows the
  real path. You get a popup in plain words: what would go, its size, and any work that exists
  only on this Mac. "Don't Delete" is the default and the answer after 110 s. Approving needs
  Touch ID or your password.
- **One-time pass.** An approval lets exactly that command delete exactly those paths, once,
  within 2 minutes.

```mermaid
flowchart TD
    A["Agent runs rm -rf $DIR"] --> B["delete-guard hook previews it"]
    B --> C{"Would the sandbox allow it anyway?"}
    C -->|"yes, e.g. node_modules"| R["Runs"]
    C -->|"no"| P["Popup: what goes, size, unsaved work"]
    P -->|"Don't Delete or 110 s"| X["Refused"]
    P -->|"Delete + Touch ID"| T["One-time pass for this command"]
    T --> S["keyling-shell opens only those paths"]
    S --> R
```

A script whose deletes the preview can't see gets no popup and no pass: it runs, and the sandbox
refuses whatever it tries to delete. Plain `rm` with real paths is the way to ask.

## Git

A Bash call made only of plain git commands (joined by `&&` or `;`, no pipes, no `$`, no forcing
flags) may change tracked files in its repo: `checkout`, `switch`, `pull`, `merge`, `rebase`,
`stash`. It still can't remove untracked or ignored files, uncommitted changes or submodules, so
git can always bring back what it removed. Discards (`git restore`, `checkout -- <path>`,
`reset --hard`) ask you for the changed files they would overwrite.

## Ways out, closed

Inside the sandbox an agent can't write Claude Code's settings and hooks, Keyling itself, shell
startup files, `~/.gitconfig`, LaunchAgents, `~/.ssh` or git hooks, and can't run `osascript`,
`open`, `launchctl`, `crontab`, `sudo`, `tmux` or ssh to this Mac.

## Secret files

The sandbox refuses to read secret files: `~/.ssh` private keys, `~/.aws`, `~/.config/gh`,
`~/.netrc`, git credentials, Docker and kube configs, GnuPG private keys, and `.env` / `.env.*`
under `~/workspace` (`.env.example`, `.env.sample` and `.env.template` stay readable). Checking that
a file exists still works, so tools fail loudly instead of treating it as missing.

**Exceptions.** Settings > Secret files lists what is protected and which files agents may read
anyway, such as a dev `.env` with fake data. Adding one needs Touch ID and is only possible in the
app. An exception can last for good, 1 hour or 1 day.

## Prompt check

`keyling prompt-check` is a `UserPromptSubmit` hook. It stops a prompt that contains a key
(GitHub, PostHog, Anthropic, OpenAI, AWS, Slack, Discord webhook, npm, Grafana, private keys)
before it reaches the model, and names only the kind of key. Put the key in Keyling and name it
instead.

## Not covered

Claude Code's own Read, Grep and Glob tools, MCP servers and `xcrun simctl spawn` run outside the
sandbox. Overwriting a file is not a delete. Details:
[SECURITY.md, Delete guard](../SECURITY.md#delete-guard-shellsandboxswift-deleteguardswift) and
[Secret files](../SECURITY.md#secret-files-secretreadsswift-shellsandboxswift).
