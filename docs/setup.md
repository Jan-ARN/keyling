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

Run in your own terminal, not in Claude Code:

```sh
keyling setup claude                 # on; --mode off takes Keyling's hooks out again
```

`on` adds two hooks to `~/.claude/settings.json`: `keyling delete-guard` before each Bash, Write,
Edit, Read, Grep and Glob call, and a prompt check that stops prompts containing a key. What they
ask about: [Protection](protection.md). gh, secrets, logins and Watch work the same either way.

Setup lists what it adds or removes and asks first; the rest of the file stays as it is. Either
mode also takes out the shell sandbox of older Keyling versions (`keyling-shell`), and
`keyling doctor` flags it while it is still there. Restart open Claude Code sessions afterwards.
The menu bar menu shows whether Claude Code is guarded. An agent's change to this file asks you
first.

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
