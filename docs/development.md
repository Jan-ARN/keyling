# Development

Keyling is one Swift package: the module `Keyling` in `Sources/Keyling` (in folders by area:
`Proxy`, `Watch`, `Sandbox`, `Secrets`, `Fill`, `Alerts`, `Updates`, `UI`), its tests in
`Tests/KeylingTests`, and the product and binary `keyling`. Some stored names keep the old
DevLogin name on purpose (see [Old names](#old-names)).
New here? Start with [CONTRIBUTING.md](../CONTRIBUTING.md).

## Build

```sh
swift build                       # debug build; no signing identity needed
./build.sh                        # build/Keyling.app, signed, not installed
./build.sh install                # build, sign, install in ~/Applications, link the CLI
./build.sh bundle                 # build/Keyling.app, not signed (what CI runs)
```

`update` and `install-prebuilt` are run by the app's updater. Don't call them by hand.

## Test

```sh
swift build --build-tests
scripts/test.sh [--filter <Suite>]   # what CI runs; extra arguments go to swift test
scripts/test.sh --all                # also the sandbox, Touch ID and adb tests; your own terminal only
Tests/integration/proxy.sh           # gh proxy end to end, fake token and upstream
```

`scripts/test.sh` skips what a CI runner can't do: the `DeleteGuard` and `ShellSandbox` suites
(they nest sandboxes or need the real home folder) and tests that need Touch ID or read real
machine state, like the installed adb. Inside Keyling's own sandbox (an agent's Bash call) it adds
`--disable-sandbox` by itself, because sandboxes can't nest.
CI still compiles the generated profile (`SandboxProfileTests`). Before you change the sandbox,
run `scripts/test.sh --all` on your Mac: it runs every suite, and refuses to start inside
Keyling's sandbox.

`swift test` covers the request parser, policies, the GraphQL scanner, the prompt broker, sessions
(real fork and exec), peer identity and argument rules. `Tests/integration/proxy.sh` runs the
debug build against a fake upstream with the real gh; it needs gh, python3 and clang. Set
`GH_REAL` to pick another gh binary.

## Render checks

Render tests draw app pages into PNGs. Without `KEYLING_RENDER=1` they are skipped. With it, set
`KEYLING_RENDER_DIR` to the output folder; the page tests also need the fake-data seams. Run them
with `swift test`, not `scripts/test.sh`, whose skip list drops `DeleteGuardRenderTests`:

```sh
KEYLING_RENDER=1 KEYLING_RENDER_DIR=/tmp/k \
KEYLING_DEBUG_FAKE_TOKEN=1 KEYLING_DEBUG_SUPPORT_DIR=/tmp/k/support \
swift test --skip-build --filter RenderPagesTests
```

`KEYLING_RENDER_ONLY=<page>` draws one page. The `KEYLING_DEBUG_*` seams exist only in debug
builds. Releases and CI: [For maintainers](maintainers.md).

Profiles, tools and Watch rules for your own private APIs belong in an add-on, not here:
[Add-ons](add-ons.md).

Brand icons are path data from Simple Icons (CC0); the trademarks belong to their owners.

## Old names

Keyling was called DevLogin. Some stored names still say so: the keychain services `dev-login`
and `dev-login-secret`. Settings, sockets and the gh config are in
`~/Library/Application Support/Keyling`; the first run of any Keyling process renames the old
`DevLogin` folder to it in one step (if it can't, it keeps using the old one). Logs are in
`~/Library/Logs/Keyling`; the first run moves secrets.log over from `~/Library/Logs/DevLogin`.
The variables are `KEYLING_*`; the old `DEVLOGIN_*` names are still read.
