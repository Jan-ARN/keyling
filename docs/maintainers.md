# For maintainers

Only for whoever publishes Keyling releases. Users never need this.

## Cutting a release

```sh
scripts/release.sh 1.4.0
```

Run it on a clean `main` that matches GitHub's. It tags `v1.4.0` with your SSH signing key,
opens the editor for the notes shown under "What's new", and pushes the tag after you confirm.
`release.yml` then builds `Keyling.app` unsigned (CI has no secrets) and attaches the zip and its
`.sha256`. The script waits, checks that the zip holds only Keyling built from the tag's commit,
and signs `tag + commit + checksum` with the same key. If the wait runs out:
`scripts/release.sh sign 1.4.0`.

## Notarized DMG

For people who don't build Keyling themselves. After `scripts/release.sh` has signed the download:

```sh
KEYLING_SIGN_IDENTITY=<Developer ID SHA-1> scripts/release.sh dmg 1.4.0
```

It checks the CI zip the same way, signs the app inside with your Developer ID Application
identity (hardened runtime, secure timestamp), notarizes and staples it, wraps it in a DMG,
signs, notarizes and staples that, checks both with `spctl` and `stapler validate`, and attaches
`Keyling-v1.4.0.dmg` to the release. The updater only looks at the zip and ignores the DMG.
`./build.sh dmg` does the same from a clean local checkout, into `build/`.

Pass the identity on the command line as above. Don't put a Developer ID in `~/.zshrc`: the
updater signs your own Keyling with whatever is there, and changing it moves keychain items,
Accessibility and the login item to a new signature ([Set up](setup.md#changing-the-signing-identity)).

Once:

1. In Xcode > Settings > Accounts, select your paid team (not "Personal Team"), Manage
   Certificates > + > **Developer ID Application**. Or create it at
   developer.apple.com > Certificates. Only the Account Holder can.
   `security find-identity -v -p codesigning` then lists it; take its SHA-1.
2. Xcode puts its key in the login keychain. That works as it is. Don't point
   `KEYLING_SIGN_KEYCHAIN` at the login keychain: the scripts lock that keychain when they finish.
3. Store notarization credentials under the profile name the scripts use
   (`KEYLING_NOTARY_PROFILE` picks another), with an app-specific password from account.apple.com:

   ```sh
   xcrun notarytool store-credentials keyling-notary --apple-id <apple id> --team-id <team id>
   ```

   or with an App Store Connect API key (`--key <AuthKey.p8> --key-id <id> --issuer <uuid>`).
   It asks for the secret itself and keeps it in the keychain.

## The signing key

The public key lives in `release-signers` and is compiled into the app (`ReleaseSigning.swift`, a
test keeps both equal). A new key reaches users only through a release signed with the old one.
The repository the updater checks and the bundle id are compiled into `BuildIdentity.swift`.

## CI

`ci.yml` builds and tests every pull request and push to `main`. `release.yml` checks the tag is
annotated and verifies it against the committed `release-signers` before building; that is a
tripwire only, since whoever can push a tag can also change that file. Every action is pinned to
a full commit SHA, workflows never use `pull_request_target`, and only the release job may write.
