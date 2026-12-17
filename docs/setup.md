# Set up

`keyling doctor` tells you which of these steps are still missing. It never asks for Touch ID.

## Install

You need macOS 26, Xcode (built and tested with Xcode 27.2) and an Apple Development signing identity. Keyling signs itself with it,
so keychain grants survive updates.

1. Find the identity's SHA-1 with `security find-identity -v -p codesigning`. Set
   `KEYLING_SIGN_IDENTITY` to it in `~/.zshrc`. The in-app updater builds in a login shell, so a
   variable exported in one terminal is not enough.
2. If the key lives in a keychain of its own, set `KEYLING_SIGN_KEYCHAIN` to it (default
   `~/Library/Keychains/signing.keychain-db`). Keyling locks it again after signing.
3. Double-click `Install Keyling.command`, or run `./build.sh install`. It installs the app in
   `~/Applications` and links `keyling` into `~/.local/bin`, which must be on your `PATH`. When
   macOS asks to use the key, choose **Always Allow**.

### Changing the signing identity

Keychain items Keyling saved, the Accessibility permission and the login item are bound to the
signature. After a build with another certificate (for example a Developer ID instead of Apple
Development), and more so with another team: reading a stored login or secret asks for the keychain
password, Keyling can't change or remove secrets the old build saved, Accessibility must be removed
and added again, and the login item turned off and on. Notifications carry over. So, before you
switch: check every login and secret value is in your password manager, and turn off Launch at
Login. After: re-add the secrets (delete the old `dev-login-secret` items in Keychain Access),
open each login once, allow Keyling in Accessibility again and turn Launch at Login back on.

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
    "PostToolUseFailure": [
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

**Popup only.** Run `keyling sandbox off` (or leave out the `env` line) and `keyling-shell` is off: no sandbox, git works as
usual, and `delete-guard` still asks before a delete whose files its preview can list (`rm`,
`find -delete`, `git clean`, `reset --hard`). It doesn't ask when git can restore every file
(tracked and unchanged), when the files are new and untracked (made in the last 24 hours, while
Claude Code runs), or for anything under `.claude/worktrees/`. A delete it can't list, such as a
script that deletes, runs: it is logged as `allowed-unknown` in `delete-guard.log`, with at most
one notification a minute. It can't stop a delete hidden in a program it doesn't recognise; the
sandbox can.

To tell your agent what to do when Keyling blocks it, see [For agents](agents.md).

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

## Uninstall

`keyling uninstall` lists what it removes and asks first: the app, the links in `~/.local/bin`,
the gh wrapper, the login item and Keyling's entries in `~/.claude/settings.json`. Stored logins,
secrets, settings and logs stay unless you add `--purge`.
