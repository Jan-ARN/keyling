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

## The signing key

The public key lives in `release-signers` and is compiled into the app (`ReleaseSigning.swift`, a
test keeps both equal). A new key reaches users only through a release signed with the old one.
The repository the updater checks is compiled into `Updater.swift` and `UpdaterDownload.swift`.

## CI

`ci.yml` builds and tests every pull request and push to `main`. `release.yml` checks the tag is
annotated and verifies it against the committed `release-signers` before building; that is a
tripwire only, since whoever can push a tag can also change that file. Every action is pinned to
a full commit SHA, workflows never use `pull_request_target`, and only the release job may write.
