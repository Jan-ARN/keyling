<p align="center">
  <img src="docs/assets/banner.svg" alt="Keyling: the guard between your AI agents and your Mac" width="100%">
</p>

Keyling is a macOS app and a `keyling` command that sit between coding agents (Claude Code) and
Jan's Mac. Test-account passwords and terminal tokens stay sealed behind Touch ID, every Bash call
an agent makes runs in a sandbox, and the app watches for what password stealers and worms do.
Agents get their work done without ever seeing a password or token.

## What you can do

- **Log in to apps under test** in the iOS Simulator, on Android and in Firefox. The agent runs
  `keyling fill` and never sees the password. [Logins](docs/logins.md)
- **Keep gh and API tokens behind Touch ID.** gh, PostHog, Discord and myapi get a stand-in, and
  Keyling's local proxy adds the real token to each request it allows. [Secrets and gh](docs/secrets-and-gh.md)
- **Sandbox every agent shell.** Nothing in your home folder is deleted without your OK, secret
  files can't be read, and the ways out of the sandbox are closed. [Sandbox](docs/sandbox.md)
- **Stop keys in prompts** before they reach the model. [Prompt check](docs/sandbox.md#prompt-check)
- **Watch the Mac** for fake password windows, keychain grabs, new autostart entries and
  Claude Code hooks, and ask Claude about a finding. [Watch](docs/watch.md)
- **Get a Discord message** when an agent waits on you while you're away. [Alerts](docs/alerts.md)
- **Ship my-app** from the Tools pages: Android and iOS releases, an Ad Hoc build to your
  iPhone, version bumps, and disk clean-up. [Tools](docs/tools.md)
- **Update from the app.** Releases are signed with your key and checked before they install.
  [Updates and releases](docs/updates-and-releases.md)

## Install

You need macOS 26, Xcode, and an Apple Development signing identity in
`~/Library/Keychains/signing.keychain-db`. Keyling signs itself with it, so keychain grants survive
rebuilds. `build.sh` pins Jan's identity; set `DEVLOGIN_SIGN_IDENTITY` and
`DEVLOGIN_SIGN_KEYCHAIN` to use another.

1. Double-click `Install Keyling.command` in Finder, or run `./build.sh install` in a terminal.
   It builds the app, installs it in `~/Applications` and links `keyling` and `keyling-shell`
   into `~/.local/bin`. macOS asks for the signing keychain password, then to use the key: choose
   **Always Allow**.
2. Connect it to Claude Code and gh: [Set up](docs/setup.md).
3. Run `keyling doctor`. It checks the setup and never asks for Touch ID.

After that, updates come from the app: menu bar > **Check for Updates…**.

## How it works

```mermaid
flowchart LR
    CC["Claude Code"] -->|"every Bash call"| SH["keyling-shell (sandbox)"]
    CC -->|"hooks"| HK["delete guard, prompt check"]
    SH --> CLI["keyling CLI, gh wrapper"]
    CLI <-->|"agent.sock"| AG["Keyling agent"]
    HK --> AG
    AG <-->|"Touch ID"| KC["Keychain and Secure Enclave"]
    AG -->|"adds the token"| API["GitHub, PostHog, myapi, Discord"]
    CLI -->|"keyling fill"| APPS["Simulator, Android, Firefox"]
    APP["Keyling.app (menu bar, Watch)"] --- AG
```

- Claude Code runs each Bash command through `keyling-shell`, which starts it under macOS's
  `sandbox-exec`. Every child process inherits the sandbox, and nothing inside can lift it.
- Claude Code hooks ask you before a delete and refuse prompts that contain a key.
- The **agent** is Keyling running in the background. It holds the unlocked secrets and raises
  the Touch ID prompts. It serves only the programs you pinned (by code signature), and only when
  `keyling exec` started them.
- Programs never hold a real token. They get a random stand-in and talk to the agent's local
  proxy, which checks each request against a policy and adds the real token on the way out.

The full threat model, including what Keyling does **not** stop: [SECURITY.md](SECURITY.md).
All docs: [docs/](docs/README.md).

<p align="center">
  <img src="docs/assets/footer.svg" alt="" width="100%">
</p>
<p align="center"><sub>Keyling, formerly DevLogin. Built for one Mac: Jan's.</sub></p>
