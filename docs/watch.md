# Watch

Keyling stays in the menu bar and watches for what password stealers and worms typically do.
A finding turns the menu bar icon red and sends a notification. Watch warns; it never blocks.

## What it looks for

- **Fake password windows:** a password field in a window drawn by a script, `osascript` or
  unsigned code, and the commands stealers use to show such a dialog or test the password typed
  into it.
- **Keychain grabs:** `security` dumping, exporting or reading sensitive items, and copies of
  keychain files.
- **New autostart entries:** LaunchAgents and LaunchDaemons, shell startup files, the crontab.
- **Dev-tool hooks:** new Claude Code hooks, plugins and MCP servers, editor tasks and extensions,
  `~/.gitconfig`, command lines in `~/.ssh/config`, in your home folder and in each repo under
  `~/workspace`. The 2026 npm worms persist there.
- **Browser cookie theft:** a program that names a browser's cookie or password store.
- **Homebrew tampering:** installers piped from hosts other than Homebrew's, new taps, tools in
  Homebrew's bin folder that stop pointing into the Cellar.
- **Safety switches:** SIP, Gatekeeper, FileVault or Developer Mode moving to the unsafe side.
- **Secret scanners, keys saved in plain text, new apps using an unlock.**

Each check can be switched off; the menu bar menu says when one is.

## The Watch page

- Lists findings and the activity log (gh requests, secret uses, fills).
- **That was me** adds an exact allowlist entry, so the same thing stays quiet next time.
- **Ask Claude** sends the findings you picked to Claude Code (Sonnet) for a second opinion. It
  runs with no tools, no MCP servers, no hooks and no saved transcript, in an empty folder, with
  key-like strings blanked. A crafted log can still mislead it; it can't make it run anything.
- Banners can be paused for an hour or until tomorrow. Fake password windows, keychain or cookie
  grabs, worm loaders and Homebrew tampering still show.

Notifications say only what kind of thing happened, never a program name, path or argument from
the log.

## Limits

Keyling sees processes by polling every 2 s, so a very short command can slip through. A
determined attacker can rename tools, draw a convincing window from a signed app, or kill
Keyling. Watch catches common off-the-shelf stealers and worms, not a targeted attack. Details:
[SECURITY.md, Watch](../SECURITY.md#watch).
