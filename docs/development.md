# Development

Keyling is one Swift package. The product and binary are `keyling`; the module is still called
`devlogin`, and stored names keep the old DevLogin name on purpose (see [Old names](#old-names)).

## Build

```sh
swift build                       # debug build
./build.sh                        # build/Keyling.app, signed, not installed
./build.sh install                # build, sign, install in ~/Applications, link the CLI
./build.sh bundle                 # build/Keyling.app, not signed (what CI runs)
```

`update` and `install-prebuilt` are run by the app's updater. Don't call them by hand.

## Test

```sh
swift build --build-tests
swift test --skip-build [--filter <Suite>]
Tests/integration/proxy.sh        # gh proxy end to end, fake token and upstream
```

Inside Keyling's own sandbox (an agent's Bash call), add `--disable-sandbox`: sandboxes can't
nest. There the `DeleteGuard` and `ShellSandbox` suites fail, as expected. CI skips
the same suites plus tests that need Touch ID or adb.

`swift test` covers the request parser, policies, the GraphQL scanner, the prompt broker, sessions
(real fork and exec), peer identity and argument rules. `Tests/integration/proxy.sh` runs the
debug build against a fake upstream with the real gh.

## Render checks

Render tests draw app pages into PNGs. They run only with `KEYLING_RENDER=1` and `KEYLING_RENDER_DIR` set and need the
fake-data seams:

```sh
KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k \
DEVLOGIN_DEBUG_FAKE_TOKEN=1 DEVLOGIN_DEBUG_SUPPORT_DIR=/tmp/k/support \
swift test --skip-build --filter RenderPagesTests
```

`KEYLING_RENDER_ONLY=<page>` draws one page. The `DEVLOGIN_DEBUG_*` seams exist only in debug
builds. Releases and CI: [For maintainers](maintainers.md).

Profiles, tools and Watch rules for your own private APIs belong in an add-on, not here:
[Add-ons](add-ons.md).

Brand icons are path data from Simple Icons (CC0); the trademarks belong to their owners.

## Old names

Keyling was called DevLogin. Some stored names still say so: the keychain services `dev-login`
and `dev-login-secret`, `~/Library/Application Support/DevLogin`, `~/Library/Logs/DevLogin` and
the `DEVLOGIN_*` variables. Update logs already use the new name, `~/Library/Logs/Keyling`.
