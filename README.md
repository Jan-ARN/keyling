<p align="center">
  <img src="docs/assets/banner.svg" alt="Keyling: agent guardrails, a secrets vault and a stealer watch for your Mac" width="100%">
</p>

Keyling is a macOS menu bar app and a `keyling` command. It lets AI coding agents like Claude Code
work on your Mac without handing them your files, keys and tokens.

An agent runs shell commands with your rights. A bad prompt or a poisoned package can make it
delete a folder, read your SSH key or misuse your GitHub token. Keyling lets builds, tests, git
and gh run as usual, and stops or asks you about the risky parts.

<p align="center">
  <img src="docs/assets/how-simple.svg" alt="Your AI agent holds only a stand-in. Keyling checks each request: gh pr view gets the real token added, gh pr merge needs Touch ID, gh repo delete is refused. Real tokens stay sealed by the Secure Enclave." width="100%">
</p>

## Features

- **Sandbox and delete guard.** Agent shell commands run in a macOS sandbox. Nothing in your home
  folder is deleted without your OK, secret files can't be read, and agents can't change their own
  settings. [Sandbox](docs/sandbox.md)
- **Secrets behind Touch ID.** Programs like gh get a stand-in token. Keyling's proxy adds the
  real token to each request the policy allows. [Secrets and gh](docs/secrets-and-gh.md)
- **Test logins.** Agents log in to apps in the iOS Simulator, on Android and in Firefox without
  seeing the password. [Logins](docs/logins.md)
- **Watch.** The menu bar icon turns red when something on your Mac acts like an infostealer or a
  worm. [Watch](docs/watch.md)
- **Alerts.** A Discord message when an agent waits on you while you are away.
  [Alerts](docs/alerts.md)

<p align="center">
  <img src="docs/assets/screens/home.png" alt="Keyling's main window: two secrets are open and lock on their own, Watch is quiet" width="56%">
  <img src="docs/assets/screens/delete-guard.png" alt="The delete guard asks before Claude deletes a folder that holds unsaved work" width="40%">
</p>

## Install

You need macOS 26, Xcode and an Apple Development signing identity. Keyling signs itself with it.

```sh
export KEYLING_SIGN_IDENTITY=<SHA-1 of the identity>   # put this in ~/.zshrc too
./build.sh install                                     # or double-click "Install Keyling.command"
keyling doctor
```

Then connect it to Claude Code and gh: [Set up](docs/setup.md). Later updates come from the app,
from signed releases only: [Updates](docs/updates-and-releases.md).

## Docs

- [All docs](docs/README.md)
- [SECURITY.md](SECURITY.md): what Keyling protects against, what it does not, and how to report
  a problem
- [Add-ons](docs/add-ons.md): your own API rules and tools, without changing Keyling's code

<details>
<summary>How it fits together</summary>

<p align="center">
  <img src="docs/assets/how-technical.svg" alt="Claude Code runs every Bash call in keyling-shell under sandbox-exec. keyling exec starts the pinned gh with a stand-in. The local proxy checks the caller, applies the API policy (allow, Touch ID or deny), unseals the token and sends the request with the real token. Beside it, Watch warns about stealer behaviour and the updater installs only signed releases." width="100%">
</p>

</details>

## License

[MIT](LICENSE)

<p align="center">
  <img src="docs/assets/footer.svg" alt="" width="100%">
</p>
