---
name: keyling-login
description: Log into an app under test (iOS Simulator, Android emulator or device, or a web app in the Firefox MCP browser) with a test login saved in Keyling, without ever seeing the password. Use whenever testing an app hits a login screen, or when a test needs a specific role, environment or a second account (multi-account login).
---

# keyling-login

The user keeps test logins in the Keyling Mac app (stored in their login keychain). The `keyling`
CLI fills them into the app under test. You never see or handle the password.

## 1. Pick a login

```bash
keyling list --json
```

Each entry has `id`, `name`, `email`, `environment` (dev or prod), `role`, `servers` (a list),
`platform` (`both`, `web` or `mobile`), `description` and `agentAllowed`.

- Choose by `environment` and `role`. When the task names neither, use a dev login.
- Skip logins whose `platform` doesn't match: a `web` login can't be used with `--target ios` or
  `android`, a `mobile` login can't be used with `--target web`.
- Multi-account tests (two users chatting, an admin and a member): pick two different ids and log
  each one in its own simulator, device or browser page.
- `agentAllowed: false` (prod logins by default): `fill` refuses. Ask the user to log in themselves
  or to enable the login for agents in the app. Never try to get around this.
- No fitting login: tell the user what is missing (environment, role, platform) and ask them to add
  one in the app.
- Never ask the user for a password in chat, and never try to read one (`security`, Keychain Access,
  the pasteboard, the page's fields).

## 2. Fill the login form

Fill `email` and `password` separately. `--device` takes a simulator UDID, an adb serial or (web) a
Firefox pid. You need it only when more than one is running.

### Android (emulator or device over adb)

`adb shell input text` types into the focused field.

1. Tap the email field, then run `keyling fill <id> email --target android`.
2. Tap the password field, then run `keyling fill <id> password --target android`.
3. Take a screenshot to confirm. `ok` only means adb ran: if nothing had focus, the text went nowhere.

Devices must be local: `emulator-N`, a USB serial, or `127.0.0.1:<port>`. A remote `host:port` is
refused.

### Web (Firefox MCP)

Keyling types into the Firefox that the Firefox MCP started, never into the user's own Firefox.

1. Click the email field with `click_by_uid`, then run `keyling fill <id> email --target web`.
2. Click the password field, then run `keyling fill <id> password --target web`.
3. `ok` can carry a warning (the field reports fewer characters, or it held text before). Take a
   snapshot before you submit, and follow the warning if there is one.
4. Submit the form and confirm with a snapshot or screenshot.

`fill --target web` refuses unless the login has a server, the page is on one of its `servers`, and
the focused element is a password field (for `password`) or a text field (for `email`). A server with
a port (`localhost:3000`) needs that port; one without `http://` matches only https pages, except on
localhost and 127.0.0.1. Subdomains of real domains count. Keyling checks all of that again right
before and while it types, so don't click anything meanwhile.

Never read the filled value back (`evaluate_script`, input values, network bodies). Once it is typed,
the page has it; reading it would defeat the point.

Several MCP Firefoxes running: Keyling picks the one started under your own session. If it can't, it
lists each pid with its start time and profile folder; pass `--device <pid>` for the one started when
you first used the Firefox MCP. `get_firefox_info` shows no pid, but its `Profile:` line (when set)
matches the profile folder in that list. If you still can't tell, ask the user. Never pass the pid of
a Firefox that isn't in the list.

`keyling doctor --target web` shows what web fill sees (front app, page, focused element), never a
value. Use it when a fill refuses and you can't tell why.

### iOS Simulator: you fill the email, the user types the password

Keyling puts the email on the simulator pasteboard for you. **It never does that with a password for
an agent**, because any program on the Mac can read the pasteboard. The user types the password
themselves.

1. Tap the email field and wait about 1 s until it's focused.
2. Tap the focused field again so the edit menu is about to show, and only then run
   `keyling fill <id> email --target ios`.
3. Wait about 1.5 s, take a screenshot to find **Paste** in the edit menu, and tap it.
4. Run `keyling clear`. It wipes the simulator pasteboard and, if the Simulator synced it, the Mac
   clipboard.
5. Tap the password field, then ask the user plainly, in one message, and wait for their answer:
   "Please type the password for `<id>` into the password field in the Simulator and tell me when
   it's done. I won't see it." If the user may not be watching the chat, also run
   `keyling notify "Type the password for <id> in the Simulator"` once.
6. When they say it's done, tap the login button and confirm with a screenshot.

The user can instead run `keyling fill <id> password --target ios` in their own terminal and paste it.
Don't run that yourself: it is refused for agents.

Physical iPhones aren't supported.

## 3. When a fill fails

Never retry a fill in a loop: at most one more try, after fixing the cause.

- "Keyling does not put a password on the simulator pasteboard for an agent": expected on iOS. Ask the
  user to type the password (step 5 above).
- "another fill is still running" or "macOS is asking the user …": wait, or ask the user to answer the
  dialog. Do not start a second fill.
- "needs the Accessibility permission", "has no server", "is not enabled for agents", "unauthorized"
  (the Android USB debugging prompt): only the user can fix it. Say what the message said and ask.
- "the page is …", "only matches https" or "names port": you're on the wrong page, or the login's
  server needs another entry. Tell the user the exact page; they change the server in the Keyling app.
- "click the … field again", "not a password field" or "focus moved": click the right field, then fill
  once more.
- "only as a whole page": reload the page, click the field, then fill once more.
- "the focus left the field while typing … N of M characters", or Android's "may already hold all or
  part of": part of the value may be in a field. Take a snapshot or screenshot, clear that field, then
  fill once more.
- Android "lock screen", "no input focus" or "several Android devices": unlock the device, tap the
  field, or pass `--device`, then fill once more.
- "agent was started from inside the sandbox" (web): do not retry; ask the user.
- Any other refusal: run `keyling rules` and use the allowed way it names.
