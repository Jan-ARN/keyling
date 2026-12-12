# Set up

After install, connect Keyling to the tools it guards. `keyling doctor` tells you which steps are
still missing. `~/.local/bin` must be on your `PATH`.

## Claude Code

Add this to `~/.claude/settings.json` (use full paths: hooks run with a fixed `PATH`):

```json
{
  "env": { "CLAUDE_CODE_SHELL_PREFIX": "/Users/<you>/.local/bin/keyling-shell" },
  "hooks": {
    "PreToolUse": [
      { "matcher": "Bash|Write|Edit|MultiEdit|NotebookEdit",
        "hooks": [{ "type": "command", "command": "~/.local/bin/keyling delete-guard" }] }
    ],
    "PostToolUse": [
      { "matcher": "Bash",
        "hooks": [{ "type": "command", "command": "~/.local/bin/keyling sandbox-hint", "timeout": 5 }] }
    ],
    "UserPromptSubmit": [
      { "hooks": [{ "type": "command", "command": "~/.local/bin/keyling prompt-check" }] }
    ]
  }
}
```

- `CLAUDE_CODE_SHELL_PREFIX` sandboxes every Bash command.
- `delete-guard` asks you before a delete.
- `sandbox-hint` tells the agent when an "Operation not permitted" came from Keyling.
- `prompt-check` stops prompts that contain a key.

Once the sandbox runs, an agent can't change this file. Edit it yourself, outside Claude Code.

**Popup only.** Leave out the `env` line and `keyling-shell` is off: no sandbox, git works as
usual, and `delete-guard` still asks before every delete it can see (`rm`, `find -delete`,
`git clean`, `reset --hard`, scripts that delete). It can't stop a delete hidden in a program it
doesn't recognise; the sandbox can.

## gh

Run once, in Terminal:

```sh
scripts/setup-proxy.sh <your GitHub login>
```

It installs Keyling, moves your gh token into Keyling (one Touch ID), offers to delete gh's old
copy and lists what to check by hand. From then on `gh` is a small wrapper and never holds the
token. `keyling check-touch-id` confirms the background agent can show Touch ID, which merges and
releases need.

## Firefox fill

Allow Keyling in System Settings > Privacy & Security > Accessibility.

## Check

```sh
keyling doctor     # every part of the setup, never prompts
keyling status     # short form: agent, keychain, what is unlocked
```
