# Updates

Keyling updates itself from signed releases of this repository. You never need to pull and
rebuild by hand.

## Day to day

Keyling looks for a new release on launch and every 6 hours. When one is out, the menu bar shows
**Update Keyling…** with a dot. The update window lists what's new. **Update and Restart** asks
for Touch ID, installs the release and restarts Keyling. Menu bar > **Check for Updates…** checks
right away. `keyling version` shows what is installed.

Only the app can start an update. An agent cannot, from the CLI or any other way.

Keyling lists releases over SSH (`git@github.com:`), so checking for updates needs an SSH key
that GitHub accepts.

## What is checked before anything installs

- **The release is signed by the maintainer's key.** That public key is built into your copy of
  Keyling, so a release tagged by anyone else, even someone with access to the GitHub repository,
  is never offered.
- **The download matches.** A ready-made build must match its checksum and carry the maintainer's
  signature, and the app inside must be built from exactly the signed release.
- **It is signed on your Mac.** Keyling code-signs the new app with the identity `build.sh`
  signs with before it swaps it in, so keychain access and permissions carry over.

## If a check fails

Nothing changes: your current Keyling keeps running. The window says what failed and offers
**Build on This Mac**, which builds the signed release from source after another Touch ID. If
the download cannot be reached (no network, or your gh token cannot see the repository), you get
the same choice.

How each step works and what risk remains: [update trust chain](security/updates.md).
