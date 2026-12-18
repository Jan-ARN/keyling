# Set up

`keyling doctor` tells you which of these steps are still missing. It never asks for Touch ID.

## Install

You need macOS 26, Xcode (built and tested with Xcode 27.2) with its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`) and an Apple Development signing identity. Keyling signs itself with it,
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

Pick how Keyling guards Claude Code:

| Mode | What it protects | What it costs |
|---|---|---|
| **Sandbox** (recommended) | Every Bash call runs in a macOS sandbox. Deletes in your code folders (`~/workspace` unless you pick others) need a pass: silent when git can restore the files or the agent made them, a popup otherwise. Keys, `~/.ssh`, `~/.aws`, gh's config and `.env` files can't be read, and the agent can't change its own settings or hooks. Stops prompts that contain a key. | Some tools hit "Operation not permitted"; each session starts with the few rules agents trip on (`keyling rules --brief`), Keyling tells the agent the allowed way after a refusal, and you free a generated folder with `keyling sandbox allow <folder>`. Claude Code's Read, Grep and Glob tools run outside it. |
| **Popup only** | Asks before a delete it can preview (`rm`, `find -delete`, `git clean`, `reset --hard`), except files git can restore, new untracked files and a Claude Code worktree with nothing uncommitted. Stops prompts that contain a key. | A delete it can't preview, such as a script that deletes, runs and is only logged. Nothing stops reads of your keys. |
| **Off** | Nothing in Claude Code. gh, secrets, logins and Watch work as in the other modes. | Nothing stands between the agent and your files. |

Run in your own terminal, not in Claude Code:

```sh
keyling setup claude                 # sandbox; or --mode popup, --mode off
```

It lists what it adds to or removes from `~/.claude/settings.json` and asks first; the rest of the
file stays as it is. Restart open Claude Code sessions afterwards. `keyling sandbox off` and
`keyling sandbox on` switch between sandbox and popup only later. The menu bar menu shows the
current mode. Once the sandbox runs, an agent can't change this file.

To tell your agent what to do when Keyling blocks it, see [For agents](agents.md).

## gh

Run once, in Terminal:

```sh
scripts/setup-proxy.sh <your GitHub login>
```

It installs Keyling if this checkout's build isn't installed yet, moves your gh token into
Keyling (one Touch ID), offers to delete gh's old copy and lists what to check by hand. Use a
fine-grained token with the permissions in [The gh token](secrets-and-gh.md#the-gh-token). From then on `gh` is a small wrapper and never holds the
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

## Upgrading from DevLogin

Keyling was called DevLogin, and an existing install keeps working. Stored logins and secrets keep
their keychain services (`dev-login`, `dev-login-secret`), and items saved before the rename keep
their "Dev Login" labels in Keychain Access. The first run moves the `DevLogin` folders in
`~/Library/Application Support` and `~/Library/Logs` to `Keyling`. `DEVLOGIN_*` variables are still
read, and `./build.sh install` keeps an existing `~/.local/bin/devlogin` link up to date. An add-on
made for the old module moves its files from `Sources/devlogin/` and `Tests/devloginTests/` to
`Sources/Keyling/` and `Tests/KeylingTests/` and imports `Keyling`.
