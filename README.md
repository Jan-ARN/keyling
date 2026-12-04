# Keyling

Keeps test-account passwords and terminal tokens behind Touch ID, for Jan's Mac. How it protects
them: [SECURITY.md](SECURITY.md).

## Install

Double-click `Install Keyling.command` in Finder. It builds Keyling from this folder, installs it in
~/Applications and links the `keyling` command into ~/.local/bin. macOS asks for the signing
keychain password, then to use the key: choose Always Allow. The window stays open with the result.

From a terminal the same is `./build.sh install`.

## Update

Keyling checks GitHub for a new release on launch and every 6 hours (menu bar > Check for
Updates… checks now). When one is out, the menu shows "Update Keyling…" with a dot. The update
window lists what's new; "Update and Restart" asks for Touch ID, builds the release, installs it
and restarts Keyling. If anything fails, the old Keyling stays.

`keyling --version` shows the installed release, commit and where it was built from.

## Release

`scripts/release.sh X.Y.Z` on a clean main that matches GitHub's: it tags `vX.Y.Z` signed with
your SSH key, opens the editor for the notes Keyling shows under "What's new", and pushes the tag
after you confirm. GitHub Actions then builds the app; the script waits, checks the download and
signs it, so Keyling installs it without building. If the wait runs out:
`scripts/release.sh sign X.Y.Z`. Keyling only offers releases signed by the key in `release-signers`.
