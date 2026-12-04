# Secrets and gh

A secret is a token (gh, PostHog, Discord webhooks, other API keys) sealed with a key in this
Mac's Secure Enclave. Each secret belongs to one pinned program, checked by its code signature.

## The proxy

Most programs never get the real token. `keyling exec` starts the program with a random stand-in
instead. The program talks to the Keyling agent on a local socket or port, and the agent:

1. checks the caller is the exact program that `keyling exec` started, with the pinned signature,
2. checks the request against the secret's policy,
3. asks for Touch ID if the secret is locked,
4. sends the request upstream with the real token.

```mermaid
sequenceDiagram
    participant A as Agent
    participant GH as gh (wrapper)
    participant G as Keyling agent
    participant API as api.github.com
    A->>GH: gh pr view 12
    GH->>G: request with the stand-in
    G->>G: right program? allowed by policy?
    G->>G: locked? then Touch ID
    G->>API: same request with the real token
    API-->>G: response
    G-->>GH: response
```

For gh, reads pass, common writes (issues, comments, PRs, reviews, labels) pass, and dangerous
ones (repo settings, deploy keys, workflow files, public repos) are always refused. Merging,
approving, workflow dispatch and releases ask for Touch ID every time, and Claude Code may not
create or edit releases at all.
`keyling policy allow '<METHOD /path/*>'` adds one more write rule (Touch ID).

## Windows and tiers

One Touch ID opens a **window** for one secret. While it is open, requests go through.

| Tier | How long | Used for |
|---|---|---|
| A | 15 idle minutes (configurable), 8 h at most, closes on screen lock | gh, one company API's prod keys |
| B | one Touch ID per 8 h, survives screen lock | PostHog, that API's dev keys and its web UI |
| C | no Touch ID, still sealed and pinned | Discord webhooks |

Prompts name what they unlock and who asks, for example
`use GitHub for 15 min · asked by Claude Code · gh pr view`. Parallel calls share one prompt.
After three denials Keyling stops asking for a while.

## Commands

```sh
keyling secret add <id> --exec <path> --env <VAR>       # token on stdin
keyling secret add <id> --profile <name> --exec <path>         # a built-in API policy
keyling secret list | remove <id>
keyling exec <id>[,<id>…] -- <args…>                     # run the pinned program
keyling unlock <id>  |  keyling lock [<id>]
keyling repin <id>                                       # trust a program after an update
keyling config lazy-unlock on|off
```

Every change to a secret (remove, replace, window, expiry, repin, policy) needs Touch ID.

## Keys in plain text

`keyling scan` looks for keys saved in plain text (Claude Code's chats, shell history, Downloads,
`.env`-like files) and shows where, never the key. `--redact` blanks them in Claude Code's history.

`--profile` takes `posthog`, `discord`, or one of two profiles for a custom API, whose
hosts are fixed in the code (not yet a setting). gh uses the built-in `github` profile. The full gh
policy and every profile:
[SECURITY.md](../SECURITY.md#how-gh-works-now).
