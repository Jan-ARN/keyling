# Development

Keyling is one Swift package. The product and binary are `keyling`; the module is still called
`devlogin` (internal only, the tests import it by that name). Many stored names kept the old
DevLogin name on purpose, see the top of [SECURITY.md](../SECURITY.md).

## Build

```sh
swift build                       # debug build
./build.sh                        # build/Keyling.app, signed, not installed
./build.sh install                # build, sign, install in ~/Applications, link the CLI
./build.sh bundle                 # build/Keyling.app, not signed (what CI runs)
```

`update` and `install-prebuilt` are what the app's updater runs. Don't call them by hand.

## Test

```sh
swift build --build-tests
swift test --skip-build
swift test --skip-build --filter <Suite>
Tests/integration/proxy.sh        # gh proxy end to end, with a fake token and upstream
```

Inside Keyling's own sandbox (an agent's Bash call), add `--disable-sandbox` to `swift build` and
`swift test`: sandboxes can't nest. There, the `DeleteGuard`, `ShellSandbox` and `DiskSpace`
suites fail because they need to start a sandbox themselves or reach the real home folder. That is
expected. CI skips the same suites plus the few tests that need Touch ID or Google's adb.

## Render checks

Render tests draw app pages into PNGs for a look by eye. They are skipped unless
`KEYLING_RENDER_DIR` is set, and they need the fake-data seams so no real log is drawn:

```sh
KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k \
DEVLOGIN_DEBUG_FAKE_TOKEN=1 DEVLOGIN_DEBUG_SUPPORT_DIR=/tmp/k/support \
swift test --skip-build --filter RenderPagesTests
```

`KEYLING_RENDER_ONLY=<page>` draws a single page. The `DEVLOGIN_DEBUG_*` seams exist only in
debug builds.

## CI

`.github/workflows/ci.yml` builds and tests every pull request and push to `main` on GitHub's
Xcode 27 image. `release.yml` builds a release for each `vX.Y.Z` tag; see
[Updates and releases](updates-and-releases.md). Actions are pinned to full commit SHAs.
