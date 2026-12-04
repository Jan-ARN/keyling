<p align="center">
  <img src="docs/assets/banner.svg" alt="Keyling: the guard between your AI agents and your Mac" width="100%">
</p>

Keyling is a macOS app and a `keyling` command that keep AI coding agents like Claude Code away
from what they shouldn't touch. Test-account passwords and API tokens stay sealed behind Touch ID,
every shell command an agent runs is sandboxed, and the app watches for what password stealers and
worms do. Agents still get their work done, without ever seeing a password or token.

## What you can do

- **Log in to apps under test** in the iOS Simulator, on Android and in Firefox. The agent runs
  `keyling fill` and never sees the password. [Logins](docs/logins.md)
- **Keep gh and API tokens behind Touch ID.** gh and API tools (PostHog, Discord, …) get a
  stand-in, and Keyling's local proxy adds the real token to each request it allows. [Secrets and gh](docs/secrets-and-gh.md)
- **Sandbox every agent shell.** Nothing in your home folder is deleted without your OK, secret
  files can't be read, and the ways out of the sandbox are closed. [Sandbox](docs/sandbox.md)
- **Stop keys in prompts** before they reach the model. [Prompt check](docs/sandbox.md#prompt-check)
- **Watch the Mac** for fake password windows, keychain grabs, new autostart entries and
  Claude Code hooks, and ask Claude about a finding. [Watch](docs/watch.md)
- **Get a Discord message** when an agent waits on you while you're away. [Alerts](docs/alerts.md)
- **Ship a mobile app** from the Tools pages: Android and iOS releases, an Ad Hoc build to your
  iPhone and version bumps (all set up for one project in the code, not yet a setting), plus disk
  clean-up. [Tools](docs/tools.md)
- **Update from the app.** Releases are signed and checked before they install; the release repo
  and signer are set in the code. [Updates and releases](docs/updates-and-releases.md)

## Install

You need macOS 26, Xcode, and an Apple Development signing identity. Keyling signs itself with it,
so keychain grants survive rebuilds. Set `DEVLOGIN_SIGN_IDENTITY` to your identity's SHA-1 and
`DEVLOGIN_SIGN_KEYCHAIN` to its keychain (default `~/Library/Keychains/signing.keychain-db`);
`build.sh` signs with those.

1. Double-click `Install Keyling.command` in Finder, or run `./build.sh install` in a terminal.
   It builds the app, installs it in `~/Applications` and links `keyling` and `keyling-shell`
   into `~/.local/bin`. macOS asks for the signing keychain password, then to use the key: choose
   **Always Allow**.
2. Connect it to Claude Code and gh: [Set up](docs/setup.md).
3. Run `keyling doctor`. It checks the setup and never asks for Touch ID.

After that, updates come from the app: menu bar > **Check for Updates…**.

## How it works

Your agent's shell commands, logins and API calls go through Keyling. Everyday work passes, a
password is typed in for the agent without it seeing it, and anything risky waits for you or is
stopped.

<p align="center">
  <img src="docs/assets/how-simple.svg" alt="Your AI agent on the left, Keyling as a gate in the middle, your Mac on the right. Logging into a test app and using GitHub pass through; deleting a folder asks you first; reading your SSH key is blocked." width="100%">
</p>

<details>
<summary>Technical view</summary>

<p align="center">
  <img src="docs/assets/how-technical.svg" alt="Claude Code runs every Bash call through keyling-shell under sandbox-exec, and hooks guard deletes and prompts. Inside the sandbox, CLIs hold only a stand-in and the keyling CLI talks to the Keyling agent over agent.sock. The agent unlocks secrets from the Keychain with Touch ID and its proxy adds the real token on the way to GitHub, PostHog and Discord. keyling fill types logins into the Simulator, Android and Firefox." width="100%">
</p>

- `keyling-shell` runs each Bash command under macOS's `sandbox-exec`. Every child process
  inherits the sandbox, and nothing inside can lift it.
- Claude Code hooks ask you before a delete and refuse prompts that contain a key.
- The **agent** is Keyling running in the background. It holds the unlocked secrets, raises the
  Touch ID prompts, and serves only programs you pinned (by code signature) that `keyling exec`
  started.
- Programs get a random stand-in, never the real token. The agent's local proxy checks each request
  against a policy and adds the real token on the way out.

</details>

The full threat model, including what Keyling does **not** stop: [SECURITY.md](SECURITY.md).
All docs: [docs/](docs/README.md).

<p align="center">
  <img src="docs/assets/footer.svg" alt="" width="100%">
</p>
