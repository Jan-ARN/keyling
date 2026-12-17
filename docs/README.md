# Keyling docs

Keyling puts guardrails around AI coding agents, guards your developer tokens behind Touch ID, and
watches your Mac for what stealers and worms do. Start with the [main README](../README.md).

<p align="center">
  <img src="assets/diagrams/overview.svg" alt="Keyling sits between Claude Code and your Mac. Every Bash call runs in a macOS sandbox, and deletes in your home folder ask you first. gh and API clients hold only a stand-in token; Keyling's local proxy checks the caller and the request, asks for Touch ID when needed and adds the real token, which stays sealed by the Secure Enclave. Test logins are filled into the app under test without the agent seeing the password. Beside this, Watch warns when something acts like an infostealer or a worm." width="100%">
</p>

## How each part works

Each picture links to its page. The page has the short version; the security page has the detail.

| | |
|---|---|
| [<img src="assets/diagrams/sandbox-simple.svg" alt="Sandbox overview: builds, tests, git and gh run as usual, deletes ask you first, reading keys and changing agent settings are refused." width="380">](sandbox.md) | [<img src="assets/diagrams/proxy-simple.svg" alt="Secrets overview: gh holds only a stand-in, and Keyling's proxy allows, asks for Touch ID or refuses each request before it adds the real token." width="380">](secrets-and-gh.md) |
| **[Sandbox](sandbox.md)** · [profile in detail](security/sandbox-profile.md) | **[Secrets and gh](secrets-and-gh.md)** · [proxy in detail](security/secrets-and-proxy.md) |
| [<img src="assets/diagrams/watch-simple.svg" alt="Watch overview: Keyling looks for what stealers and worms do and turns the menu bar icon red when it sees one." width="380">](watch.md) | [<img src="assets/diagrams/logins-simple.svg" alt="Logins overview: the agent runs keyling fill and Keyling types the password into the app under test; the agent never sees it." width="380">](logins.md) |
| **[Watch](watch.md)** · [checks in detail](security/watch-checks.md) | **[Logins](logins.md)** · [fill in detail](logins.md#where-it-types) |

## Using Keyling

| Page | What it covers |
|---|---|
| [Set up](setup.md) | Install, Claude Code, gh, the doctor |
| [Sandbox](sandbox.md) | What agents can and can't do, the delete guard, secret files, prompt check |
| [Secrets and gh](secrets-and-gh.md) | Tokens behind Touch ID, stand-ins, approvals per caller, what gh may do |
| [Logins](logins.md) | Test accounts and `keyling fill` |
| [Watch](watch.md) | What the app watches for and what to do with an alert |
| [Alerts](alerts.md) | Discord alerts and `keyling notify` |
| [For agents](agents.md) | What an agent should do when Keyling blocks it |
| [Updates](updates-and-releases.md) | How updates reach you and what is checked |

## Security

[SECURITY.md](../SECURITY.md) is the threat model and says how to report a problem.

| Page | What it covers |
|---|---|
| [Sandbox profile](security/sandbox-profile.md) | Every rule `keyling-shell` applies, and its limits |
| [Secrets and the proxy](security/secrets-and-proxy.md) | Sealing, caller checks, tiers, the full GitHub policy |
| [Watch checks](security/watch-checks.md) | How each check works, privacy, blind spots |
| [Update trust chain](security/updates.md) | Why an update can be trusted, step by step |
| [Attack coverage](security/coverage.md) | 2025-26 attacks on developers, where they attack, and which check covers each |

## Working on Keyling

[Development](development.md), [Add-ons](add-ons.md) and [For maintainers](maintainers.md).
