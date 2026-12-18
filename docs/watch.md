# Watch

Keyling sits in the menu bar and looks for what infostealers and worms do. When it sees one, the
icon turns red and you get a notification. Watch warns; it never blocks or pauses anything.

<p align="center">
  <img src="assets/diagrams/watch-simple.svg" alt="Watch looks at running programs, on-screen windows, autostart entries, dev-tool hooks, Homebrew and the Mac's safety switches. When something acts like an infostealer or a worm, the menu bar icon turns red and a notification says what kind of thing happened. Watch never blocks anything." width="100%">
</p>

<p align="center">
  <img src="assets/screens/watch.png" alt="The Watch page with one warning: an unsigned program read a browser's password key from the keychain" width="100%">
</p>

## What it catches

Fake password prompts, keychain grabs, browser cookie and password theft, new autostart entries,
hooks and Claude Code skills planted in dev tools (where recent worms hide), what npm install
worms start, new GitHub workflows, changed Claude Code plugins, new browser extensions, suspicious installers and Homebrew
tampering, and safety switches like SIP or Gatekeeper turned off. It also looks for secret
scanners. All checks are on by default, and each can be switched off. Keys saved in plain text
are found on demand with `keyling scan` ([Secrets](secrets-and-gh.md#keys-left-in-plain-text)). How each check works:
[Watch checks](security/watch-checks.md).

## Files you watch

Files you mark **watch** in `keyling protect` or Settings > Protected ([Protection](protection.md))
are checked every 2 s. Keyling alerts when one changes, is deleted, or is opened by a program that
isn't yours. Opens by Finder, Spotlight, backups, editors and your terminal stay quiet; an opener
Keyling can't name is a note, not an alert. Opens are seen for files only; for a folder, Keyling
notices files added to it, taken out of it or renamed in it.

## Decoy secrets

Off by default. Turn on **Decoy secrets** under Watch > Checks and Keyling plants fakes where only
stealers and worms look:

- wallet folders for Exodus, Atomic, Electrum and the Solana CLI
- Vivaldi and Brave profiles with saved logins, cookies and MetaMask or Phantom wallet data
- a Firefox profile with saved logins; Firefox opens only the profiles it lists, so this one is
  planted even when Firefox is installed
- `~/.aws/credentials.old`, `~/.npmrc.bak`, `~/.config/gh/hosts.yml.bak`, `~/.kube/config.old`
- `~/.ssh/id_ed25519.old` and `~/.passwords.txt`

Each is skipped when the file exists or the app is installed, and the contents are random per Mac.
Worms read `~/.npmrc` and `~/.aws/credentials` by name, but npm and the AWS SDKs read those too,
so a decoy there would break them; they get a sibling name, which only a sweep of the whole folder
reads. Repos get no `.env` decoy: bun and dotenv load it, `git status` shows it, and it could be
committed.
When a program reads or copies one, Keyling alerts within about a second and names the program
when it is still running. **Stop it** ends it; **That was me** stops alerting for the same command.

Turning it off deletes the decoys that are still exactly as planted. So does installing the real
app the decoy pretends to belong to.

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
