# Logins

A login is a test account: email, password, environment (dev or prod), and optionally a role,
description, servers and platform. Keyling keeps it in the login keychain. Agents use it with
`keyling fill`, which puts the value into the app's focused field. The password never shows up in
the agent's output or transcript.

## Commands

```sh
keyling list [--json]                      # stored logins, never passwords
keyling add <id> --email <email> [--name N] [--env dev|prod] [--role R]
             [--description D] [--server S[,S2…]] [--platform both|web|mobile] [--no-agent]
                                           # password on stdin
keyling fill <id> email|password --target ios|android|web [--device <udid|serial|pid>]
keyling clear [--device <udid>]            # wipe the simulator pasteboard
keyling remove <id>
```

Logins marked `--no-agent` are refused to agents, and so are prod logins unless you allow them in
the app. Fill those yourself.

## How a fill works

```mermaid
sequenceDiagram
    participant A as Agent (Claude Code)
    participant K as keyling fill
    participant KC as Login keychain
    participant T as Simulator or Android
    A->>K: keyling fill demo password --target android
    K->>K: allowed for agents? right platform?
    K->>KC: read the password
    K->>T: type it into the focused field (adb) or put it on the pasteboard
    K-->>A: ok, never the value
```

For `--target web` the CLI asks the Keyling agent, which starts Keyling's own typing helper. The
helper reads the login itself, so the password never passes through the agent's shell.

- **iOS Simulator:** the value goes on the simulator pasteboard. Tap the field, tap Paste, then
  run `keyling clear`. A password is cleared after 120 s in any case.
- **Android:** typed with `adb` into exactly one ready device. Keyling refuses when the lock
  screen or the notification shade is in front, and when the adb program is not signed by Google.
- **Firefox:** typed into the Firefox that the Firefox MCP started, only when the page is on one
  of the login's servers and the focused field is the right kind. Keyling checks again right
  before typing and stops if the focus moves. Needs the Accessibility permission.

## Limits

A fill keeps the password out of the agent's transcript. It does not hide it from a program that
goes looking: the simulator pasteboard is readable until it is cleared, and a page can read its
own field. Details: [SECURITY.md, Fill](../SECURITY.md#fill).
