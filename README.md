<p align="center">
  <img src="docs/assets/banner.svg" alt="Keyling: agent guardrails, a secrets vault and a stealer watch for your Mac" width="100%">
</p>

Keyling is a macOS menu bar app and a `keyling` command. It does three jobs at once:

1. **Guardrails for AI coding agents.** Every shell command Claude Code runs is sandboxed. Nothing
   in your home folder is deleted without your OK, secret files can't be read, prompts with a key
   in them are stopped, and agents can't change their own settings.
2. **A vault for your secrets.** API tokens and test passwords stay behind Touch ID. Programs get
   a stand-in; Keyling adds the real token to each request it allows. Agents log in to apps
   without ever seeing the password.
3. **A watch for stealers and worms.** Fake password prompts, keychain grabs, cookie theft, new
   autostart entries, hooks planted in your dev tools, keys left in plain text and suspicious
   installers raise an alert.

## What you get day to day

- **Agents keep working.** Builds, tests, git and gh work as usual; only risky actions wait for
  you. [Sandbox](docs/sandbox.md)
- **One Touch ID unlocks gh for a while.** Merges and releases ask again.
  [Secrets and gh](docs/secrets-and-gh.md)
- **Agents log in to test apps** in the iOS Simulator, on Android and in Firefox with
  `keyling fill`. [Logins](docs/logins.md)
- **A red menu bar icon** when something on your Mac acts like a stealer. [Watch](docs/watch.md)
- **A Discord message** when an agent waits on you while you're away. [Alerts](docs/alerts.md)
- **Extras:** a disk space page that cleans build folders, caches and old simulators.
  [Disk space](docs/tools.md)

<p align="center">
  <img src="docs/assets/how-simple.svg" alt="An AI agent or malware on the left, Keyling in the middle, your Mac on the right. Logging into a test app and using GitHub pass; deleting a folder asks you first; reading your SSH key is blocked; a fake password prompt raises a warning." width="100%">
</p>

## Is it safe?

Keyling runs as you and can't stop code running as you from using what you have unlocked. It
makes taking your secrets hard and makes misuse visible. What it stops and what it doesn't:
[SECURITY.md](SECURITY.md).

## Install

You need macOS 26, Xcode and an Apple Development signing identity. Keyling signs itself with it,
so keychain grants survive updates. Set `KEYLING_SIGN_IDENTITY` to the identity's SHA-1
(`security find-identity -v -p codesigning`) in `~/.zshrc`: the in-app updater builds in a login
shell, so a variable exported in one terminal only is not enough. If the key lives in a keychain
of its own, set `KEYLING_SIGN_KEYCHAIN` to it (default `~/Library/Keychains/signing.keychain-db`)
and Keyling locks it again after signing.

1. Double-click `Install Keyling.command`, or run `./build.sh install`. It installs the app in
   `~/Applications` and links `keyling` into `~/.local/bin`. When macOS asks to use the key,
   choose **Always Allow**.
2. Connect it to Claude Code and gh: [Set up](docs/setup.md).
3. Run `keyling doctor`. It checks the setup and never asks for Touch ID.

Updates then come from the app, from signed releases only: [Updates](docs/updates-and-releases.md).

<details>
<summary>How it fits together</summary>

<p align="center">
  <img src="docs/assets/how-technical.svg" alt="Claude Code runs every Bash call through keyling-shell under sandbox-exec, and hooks guard deletes and prompts. Inside the sandbox, CLIs hold only a stand-in and the keyling CLI talks to the Keyling agent over agent.sock. The agent unlocks secrets from the Keychain with Touch ID and its proxy adds the real token on the way to GitHub, PostHog and Discord. keyling fill types logins into the Simulator, Android and Firefox." width="100%">
</p>

</details>

All docs: [docs/](docs/README.md). To add rules for your own company's APIs or tools without
forking: [Add-ons](docs/add-ons.md).

## License

[MIT](LICENSE).

<p align="center">
  <img src="docs/assets/footer.svg" alt="" width="100%">
</p>
