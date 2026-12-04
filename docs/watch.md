# Watch

Keyling sits in the menu bar and looks for what infostealers and worms do. When it sees one, the
icon turns red and you get a notification. Watch warns; it never blocks.

## What it catches

- **Fake password prompts** drawn by a script or unsigned code, and the commands stealers use to
  test the password you typed.
- **Keychain grabs:** dumping or exporting the keychain, or reading a browser's cookie key.
- **Cookie and password theft** from browser profiles.
- **New autostart entries:** LaunchAgents, shell startup files, the crontab.
- **Hooks planted in dev tools:** Claude Code hooks and MCP servers, editor tasks and extensions,
  `~/.gitconfig`, `~/.ssh/config`. Recent npm worms hide here.
- **Suspicious installers:** a download piped into a shell from an unexpected host, and Homebrew
  tampering.
- **Safety switches** turned off: SIP, Gatekeeper, FileVault, or Developer Mode turned on.
- Optional: secret scanners, keys saved in plain text, new apps using an open unlock.

## When you get an alert

Open the Watch page. Each finding says what happened in plain words.

- **That was me** marks it as yours, so the same thing stays quiet next time.
- **Ask Claude** asks Claude Code for a second opinion on the findings you pick. It runs with no
  tools and no saved transcript, so a crafted log can mislead it but can't make it run anything.
- Banners can be paused for an hour or until tomorrow. The serious ones (fake prompts, keychain
  and cookie grabs, worm loaders) still show.

Notifications never show a program name, path or argument, only what kind of thing happened.

## Limits

Watch catches common off-the-shelf stealers and worms, not a targeted attack. A very short command
can slip between scans, and an attacker running as you can kill Keyling. How each check works:
[Watch checks](security/watch-checks.md).
