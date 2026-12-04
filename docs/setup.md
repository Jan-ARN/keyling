# Set up

`Install Keyling.command` (or `./build.sh install`) puts the app in `~/Applications` and links
`keyling`, `keyling-shell` and the old name `devlogin` into `~/.local/bin`. `~/.local/bin` must be
on your `PATH`. The steps below connect Keyling to the tools it guards. `keyling doctor` tells
you which ones are still missing.

## gh

Run `scripts/setup-proxy.sh <your GitHub login>` once, in Terminal. It:

1. checks that Developer Mode is off,
2. builds and installs Keyling,
3. writes gh's own config for the proxy (`keyling secret setup-gh`),
4. trusts the gh binary and moves the token to proxy mode (one Touch ID),
5. finds gh's old token outside Keyling and offers to delete it,
6. lists what to check by hand.

After that, `~/.local/bin/gh` is a small wrapper that runs `keyling exec gh -- "$@"`, and gh
never holds the token. To check that the background agent can show Touch ID (needed for merges,
workflow dispatch and releases), run `keyling check-touch-id`.

## Claude Code

In `~/.claude/settings.json`:

- **Sandbox:** set the environment variable `CLAUDE_CODE_SHELL_PREFIX` to the full path of
  `~/.local/bin/keyling-shell`. Claude Code then hands every Bash command and hook to it.
- **Delete guard:** add `~/.local/bin/keyling delete-guard` as a `PreToolUse` hook command for
  Bash, Write, Edit, MultiEdit and NotebookEdit.
- **Prompt check:** add `~/.local/bin/keyling prompt-check` as a `UserPromptSubmit` hook command.

Use the full path: hooks run with a fixed `PATH`.

For example:

```json
{
  "env": { "CLAUDE_CODE_SHELL_PREFIX": "/Users/<you>/.local/bin/keyling-shell" },
  "hooks": {
    "PreToolUse": [
      { "matcher": "Bash|Write|Edit|MultiEdit|NotebookEdit",
        "hooks": [{ "type": "command", "command": "~/.local/bin/keyling delete-guard" }] }
    ],
    "UserPromptSubmit": [
      { "hooks": [{ "type": "command", "command": "~/.local/bin/keyling prompt-check" }] }
    ]
  }
}
```

Once the sandbox runs, an agent can no longer change this file. Edit it yourself, outside
Claude Code.

## Web fill

Firefox fill types with the Accessibility permission. Allow Keyling in System Settings >
Privacy & Security > Accessibility.

## Check

```sh
keyling doctor     # every part of the setup, never prompts
keyling status     # the short form: agent, keychain, what is unlocked
```
