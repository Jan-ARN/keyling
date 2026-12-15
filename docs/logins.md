# Logins

Let an agent log in to the app you are testing without it ever seeing the password. A login is a
test account (email, password, dev or prod, optional role and servers) kept in your keychain.

<p align="center">
  <img src="assets/diagrams/logins-simple.svg" alt="The agent runs keyling fill with the name of a test login. Keyling reads the password from the login keychain and puts it into the app under test: on the iOS Simulator pasteboard, into an Android device through adb, or into a Firefox started by WebDriver. The agent gets back only ok." width="100%">
</p>

```sh
keyling add <id> --email <email> [--env dev|prod] [--role R] [--server S] [--no-agent]
                                       # password on stdin
keyling list [--json]                  # never shows passwords
keyling fill <id> email|password --target ios|android|web [--device <id>]
keyling clear                          # wipe the simulator pasteboard
keyling remove <id>
```

The agent runs `keyling fill demo password --target android` and gets back "ok", never the value.
Logins marked `--no-agent`, and prod logins unless you allow them in the app, are refused to
agents.

## Where it types

<p align="center">
  <img src="assets/diagrams/logins-detail.svg" alt="How keyling fill works. It first refuses a login that is not enabled for agents: prod logins and --no-agent logins are off by default. iOS: the value goes on the simulator pasteboard, and a password is cleared after 120 s. Android: Keyling picks exactly one ready device, checks that adb is signed by Google and that an app has focus, and types the value through adb's stdin. Firefox: the Keyling app itself reads the keychain, checks that Firefox was started by WebDriver, that the page is on one of the login's servers and that the focused field is the right kind, then types the value as keystrokes. Every fill writes one line to the activity log, never the value." width="100%">
</p>

- **iOS Simulator:** the value goes on the simulator pasteboard; tap Paste, then
  `keyling clear`. A password is cleared after 120 s anyway.
- **Android:** typed with `adb` into exactly one ready device. Refused when the lock screen or the
  notification shade is in front, or when adb is not signed by Google.
- **Firefox:** typed into a Firefox started by WebDriver, only when the page is on one of the
  login's servers and the focused field is the right kind. Needs the Accessibility permission.

A fill keeps the password out of the agent's transcript. A program that goes looking can still
read the simulator pasteboard until it is cleared, or a page's own field.
