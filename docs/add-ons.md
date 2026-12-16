# Add-ons

Keyling ships with general rules: gh, PostHog, Discord. Your own private APIs, release
tools and Watch exceptions belong in an add-on that you keep in a private repo and build on top of
Keyling. The public code doesn't change.

## Why compiled in

Proxy rules decide what an agent may send with your token, and Watch rules decide what doesn't
raise an alert. Agents can write files in your checkout and most of your home folder, so these
rules can't come from a config file. An add-on is compiled into your own signed build, like the
built-in rules.

## How it plugs in

An add-on is a folder of Swift files that you copy over `Sources/Keyling/` before building:

- **`AddOns.swift`** replaces the public, empty one. It lists what the add-on brings:
  - `profiles`: proxy profiles (`ProxyProfile`), with their policy, how `keyling exec` sets the
    program's environment (`execEnvironment`, `droppedEnvPrefixes`), prod and dev rules
    (`environmentNote`) and their `keyling secret add` help (`usage`)
  - `tools`: pages in the Tools space (`Tool`)
  - `homeCards`: cards on Home
  - `watchRules` and `guardedKeychainPrefixes`: Watch exceptions for your own programs, and
    keychain items Watch should guard
  - `brandIcons`: marks for secret and login tiles
  - `start()`: runs once when the app starts
- **Your own files**: policies, views and models, each in a file of its own. Use names that don't
  clash with Keyling's, so a Keyling update never conflicts with your add-on.
- **`BuildIdentity.swift` and `Info.plist`** (optional): replace both to install under another
  bundle id or to take updates from your own fork. A test keeps the two bundle ids equal. Updates
  are only offered for tags signed by the key in `ReleaseSigning.swift`; a fork that signs its own
  tags replaces that key and `release-signers` too.

Keyling's own files sit in folders by area (`Proxy/`, `Watch/`, `Sandbox/`, `Secrets/`, `Fill/`,
`Alerts/`, `Updates/`, `UI/`). `AddOns.swift`, `BuildIdentity.swift` and `ReleaseSigning.swift`
stay at the top of `Sources/Keyling/`, so copying the add-on over it replaces them. Swift refuses
two files of the same name in one module, so to replace any other Keyling file, copy it into its
own folder, not to the top.

Tests go in `Tests/KeylingTests/` the same way and start with `@testable import Keyling`. Before
the module was renamed these were `Sources/devlogin/`, `Tests/devloginTests/` and
`@testable import devlogin`; an add-on made for those moves its files and changes the import.

## Keeping it up to date

Keep the add-on in its own repo. To build, check out Keyling, copy the add-on over it and run
`./build.sh install`. If you use the in-app updater, keep a private fork of Keyling with the
add-on committed on top, and point `BuildIdentity.releaseRepo` at the fork. The add-on only adds
files and replaces `AddOns.swift`, `BuildIdentity.swift` and `Info.plist`, so merging a new
Keyling release doesn't conflict.
