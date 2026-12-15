# Watch

Keyling sits in the menu bar and looks for what infostealers and worms do. When it sees one, the
icon turns red and you get a notification. Watch warns; it never blocks.

<p align="center">
  <img src="assets/diagrams/watch-simple.svg" alt="Watch looks at running programs, on-screen windows, autostart entries, dev-tool hooks, Homebrew and the Mac's safety switches. When something acts like an infostealer or a worm, the menu bar icon turns red and a notification says what kind of thing happened. Watch never blocks anything." width="100%">
</p>

<p align="center">
  <img src="assets/screens/watch.png" alt="The Watch page with one warning: an unsigned program read a browser's password key from the keychain" width="100%">
</p>

## What it catches

Fake password prompts, keychain grabs, browser cookie and password theft, new autostart entries,
hooks planted in dev tools (where recent npm worms hide), suspicious installers and Homebrew
tampering, and safety switches like SIP or Gatekeeper turned off. It also looks for secret
scanners, keys saved in plain text and new apps using an open unlock. All checks are on by
default, and each can be switched off. How each check works:
[Watch checks](security/watch-checks.md).

## When you get an alert

Open the Watch page. Each finding says what happened in plain words.

- **That was me** marks it as yours, so the same thing stays quiet next time.
- **Ask Claude** asks Claude Code for a second opinion on the findings you pick. It runs with no
  tools and no saved transcript, so a crafted log can mislead it but can't make it run anything.
- Banners can be paused for an hour or until tomorrow. The serious ones (fake prompts, keychain
  and cookie grabs, worm loaders) still show.

Notifications never show a program name, path or argument, only what kind of thing happened.

Watch catches common off-the-shelf stealers and worms, not a targeted attack. Where it is
blind: [Watch checks](security/watch-checks.md#blind-spots).
