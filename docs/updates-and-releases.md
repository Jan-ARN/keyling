# Updates and releases

## Updating

Keyling checks GitHub for a new release on launch and every 6 hours. Menu bar >
**Check for Updates…** checks now. When one is out, the menu shows "Update Keyling…" with a dot.
The update window lists what's new; **Update and Restart** asks for Touch ID, installs the release
and restarts Keyling. If anything fails, the old Keyling stays.

Only the app starts an update. There is no CLI command, socket call or hook for it.
`keyling version` shows the installed release, commit and where it was built from.

## Publishing a release

```sh
scripts/release.sh 1.4.0
```

Run it on a clean `main` that matches GitHub's. It tags `v1.4.0` signed with your SSH key (through
1Password), opens the editor for the notes shown under "What's new", and pushes the tag after you
confirm. GitHub Actions then builds the app. The script waits, checks the download and signs it.
If the wait runs out: `scripts/release.sh sign 1.4.0`.

## How an update is checked

```mermaid
flowchart TD
    T["release.sh: signed tag v1.4.0"] --> CI["GitHub Actions builds Keyling.app (not signed)"]
    CI --> Z["Zip and checksum on the GitHub release"]
    Z --> S["release.sh checks the zip and signs its checksum"]
    S --> O{"Keyling: tag signed by your key?"}
    O -->|"no"| N["Not offered"]
    O -->|"yes"| U["Update and Restart (Touch ID)"]
    U --> V{"Zip signature and checks OK?"}
    V -->|"yes"| I["Code-sign locally, swap in, restart"]
    V -->|"no, missing, or network error"| B["Build on This Mac from the signed tag"]
    B --> I
```

- **The tag must be signed by your key.** The public key is compiled into the app, so a commit
  that changes `release-signers` changes nothing for the running app. An unsigned release is never
  offered.
- **CI builds, your Mac signs.** CI has no secrets. It checks the tag, runs `./build.sh bundle`
  and attaches `Keyling-vX.Y.Z.zip` and its `.sha256`. `release.sh` checks the zip holds only
  Keyling, built from the tag's commit, then signs `tag + commit + checksum` with your key.
- **The app checks again.** It downloads the zip, checks the checksum and your signature, unpacks
  it, and `build.sh install-prebuilt` checks it all again, signs it with your development identity
  and swaps it in. The swap verifies the signature and keeps or restores the old app on any failure.
- **Fallback.** A zip with no signature or a bad one, a failed check or a network error shows the
  reason and offers **Build on This Mac**: a local build from the verified signed tag, after another Touch ID.

What remains: between CI uploading the zip and you signing it, someone with your GitHub account
could swap it. A local build has no such window. Details:
[SECURITY.md, Updates](../SECURITY.md#updates-updaterswift-buildsh-update).
