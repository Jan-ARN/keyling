<p align="center">
  <img src="docs/assets/banner.svg" alt="Keyling: agent guardrails, guarded tokens and a stealer watch for your Mac" width="100%">
</p>

<p align="center">
  <a href="https://github.com/Jan-ARN/keyling/actions/workflows/ci.yml"><img src="https://github.com/Jan-ARN/keyling/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-26-black" alt="macOS 26">
  <img src="https://img.shields.io/badge/Swift-no%20dependencies-orange" alt="Swift, no dependencies">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
</p>

**Keyling lets Claude Code work on your Mac without handing it your files, keys and tokens.** It
is a macOS menu bar app and a `keyling` command.

It is not a password manager. It holds a few developer tokens and test logins, never shows them,
and decides which program may use them for what, with your Touch ID for the risky parts.

<p align="center">
  <img src="docs/assets/diagrams/overview.svg" alt="Keyling sits between Claude Code and your Mac. Every Bash call runs in a macOS sandbox, and deletes in your home folder ask you first. gh and API clients hold only a stand-in token; Keyling's local proxy checks the caller and the request, asks for Touch ID when needed and adds the real token, which stays sealed by the Secure Enclave. Test logins are filled into the app under test without the agent seeing the password. Beside this, Watch warns when something acts like an infostealer or a worm." width="100%">
</p>

## Why

An agent runs shell commands with your rights. A bad prompt or a poisoned package can make it
delete a folder, read your SSH key or misuse your GitHub token. A prompt for every command does
not help: after the tenth one, nobody reads them. Keyling lets builds, tests, git and gh run as
usual, refuses the dangerous parts, and asks you only about the few that need a human.

## Features

| | |
|---|---|
| **Sandbox and delete guard.** In the default mode, every Bash call from Claude Code runs in a macOS sandbox. Nothing in your code folders (`~/workspace` unless you pick others) is deleted without your OK, except rebuildable folders (`node_modules`, `build`, caches) and files git can restore or the agent just made. A lighter popup-only mode asks before deletes without the sandbox. Keys, AWS credentials and `.env` files in your code folders can't be read, and the agent can't change its own settings. [Sandbox](docs/sandbox.md) | <img src="docs/assets/screens/delete-guard.png" alt="The delete guard asks before Claude deletes a worktree folder of 3.3 GB that holds unsaved changes" width="320"> |
| **Secrets behind Touch ID.** gh and API clients get a random stand-in. Keyling's proxy adds the real token only to requests the policy allows. Merges ask for Touch ID each time. Deleting a repo or making it public is refused for agents, and asks for Touch ID when you run gh from your terminal. While you are away, an agent's pull requests, merges and comments wait in a queue for your OK. [Secrets and gh](docs/secrets-and-gh.md) | <img src="docs/assets/screens/secret-gh.png" alt="The gh secret in Keyling: unlocked with 13:15 left, its unlock window, and a warning that the token expires in 5 days" width="320"> |
| **Test logins.** Agents log in to apps on Android and in Firefox without seeing the password. In the iOS Simulator they fill the email and you type the password. [Logins](docs/logins.md) | <img src="docs/assets/diagrams/logins-simple.svg" alt="The agent runs keyling fill with the name of a test login. Keyling reads the password from the login keychain and puts it into the app under test: into an Android device through adb or into a Firefox started by WebDriver. On the iOS Simulator the agent fills only the email; the user types the password. The agent gets back only ok." width="320"> |
| **Watch.** The menu bar icon turns red when something acts like an infostealer or a worm: fake password prompts, keychain grabs, cookie theft, planted hooks. [Watch](docs/watch.md) | <img src="docs/assets/screens/watch.png" alt="The Watch page with one warning: an unsigned program read a browser's password key from the keychain" width="320"> |
| **Alerts.** A Discord message when an agent waits on you while you are away. [Alerts](docs/alerts.md) | <img src="docs/assets/screens/alerts.png" alt="Settings, Alerts: Discord alerts switched on after 2 minutes, with a webhook and a Send test message button" width="320"> |
| **Signed updates.** The app installs only releases whose tag is signed by the maintainer's key, which is compiled into the app. [Updates](docs/updates-and-releases.md) | <img src="docs/assets/screens/update.png" alt="The update window: Keyling v1.3.0 is available, with what's new and an Update and Restart button" width="320"> |

## What it stops, and what it doesn't

Stops:

- `rm -rf ~/workspace/project` in a Bash call from Claude Code, unless you approve it with Touch ID
- a Bash call reading `~/.ssh`, `~/.aws`, gh's config or a `.env` file in your code folders (default `~/workspace`)
- a stolen gh stand-in token: it works only inside the exact gh process Keyling started
- an agent deleting a repo, making one public or adding SSH keys through the GitHub API
- an agent changing its own hooks and settings, LaunchAgents or shell startup files without your
  OK

Doesn't stop:

- malware that runs as you from using a secret while it is unlocked
- root or a kernel exploit
- code an agent writes that you run later yourself (a git hook, a `package.json` script)
- Claude Code's own Read, Grep and Glob tools, and MCP servers from `~/.claude.json` or a plugin,
  which run outside the sandbox

The full threat model: [SECURITY.md](SECURITY.md).

## Install

You need macOS 26, Xcode (built and tested with Xcode 27.2) with its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`) and an Apple Development signing identity. Keyling signs itself with it.

```sh
export KEYLING_SIGN_IDENTITY=<SHA-1 of the identity>   # put this in ~/.zshrc too
./build.sh install                                     # or double-click "Install Keyling.command"
keyling setup claude                                   # guard Claude Code (sandbox mode); needs ~/.local/bin on PATH
keyling doctor                                         # lists the missing setup steps
```

The modes, and connecting gh: [Set up](docs/setup.md). Later updates come from the app.
To remove it, run `keyling uninstall` in Terminal; it keeps your stored secrets and settings unless you add `--purge`.

## More

<p align="center">
  <img src="docs/assets/screens/home.png" alt="Keyling's main window: two secrets are open and lock on their own, Watch is quiet" width="70%">
</p>

- [All docs](docs/README.md): sandbox, secrets, logins, Watch, alerts, updates
- [SECURITY.md](SECURITY.md): the threat model, and how to report a problem
- [For agents](docs/agents.md): what an agent should do when Keyling blocks it
- [Add-ons](docs/add-ons.md): your own API rules and tools, without changing Keyling's code
- [Development](docs/development.md): build, test and render checks
- [Contributing](CONTRIBUTING.md): build and test without a signing certificate, pull request rules
- [Attack coverage](docs/security/coverage.md) and the weekly [`threat-update`](skills/threat-update/SKILL.md)
  Claude Code skill that checks new attacks against it. Install the skill with
  `ln -s "$PWD/skills/threat-update" ~/.claude/skills/` and run `/threat-update`. Watch alerts once
  on the new skill. Choose That was me.

Keyling is one Swift package with no third-party dependencies. CI builds and tests every pull
request.

## License

[MIT](LICENSE), by Jan Arnemann.

<p align="center">
  <img src="docs/assets/footer.svg" alt="" width="100%">
</p>
