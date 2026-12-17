---
name: keyling-gh
description: How to use gh (and other programs whose token Keyling holds) when Keyling guards the token. Use when gh says it is locked, is waiting for Touch ID, prints "blocked by Keyling", or says an action was queued for the user's approval, and before any gh write such as opening, merging or commenting on a pull request.
---

# keyling-gh

`gh` runs through Keyling (`~/.local/bin/gh` starts `keyling exec gh -- …`). gh never holds the real
GitHub token: it gets a stand-in, and Keyling adds the real token per request after checking the
request against a policy. Use `gh` normally. When Keyling refuses something, `keyling rules` lists
the allowed way.

## Approval

- Reads pass once your session is approved.
- Each Claude Code session asks the user for Touch ID once. That approval lasts until the session
  ends, 8 hours at most.
- The first write to each repo asks once more, naming the repo, and then covers every Claude Code
  session for 12 hours.
- Merging a PR, approving one and dispatching a workflow ask for Touch ID every time.
- Releases and store uploads are refused for agents. Prepare everything else and tell the user.
- `gh --version`, `gh help` and completion never prompt.

## What each message means

The first words say who acts. Exit 69, "Needs the user": only the user can act. Exit 75, "Try again in
N s": wait that long, then try once. Exit 77, "Refused by policy": never retry. Exit 64 is a usage error.

- **"waiting for Touch ID…"**: the user is being asked. Wait for it, and start no parallel gh calls
  to speed it up; they share the one prompt.
- **"Queued by Keyling for the user's approval as #N (…)"**: while the user is away, opening a PR,
  merging, reviewing, commenting and dispatching a workflow wait in Keyling's queue until the user
  approves them. gh still exits 1 and shows it after `HTTP 423:`, `gh:` or `GraphQL:` (a GraphQL
  error of type `KEYLING_QUEUED`), so recognise it by this text, not by the exit code. It has not
  happened yet: keep working on whatever doesn't depend on it. Don't retry, don't poll, don't do it
  another way, and don't run `keyling queue approve` or `reject` (only the user may). Say in your
  reply which action is queued and its number.
- **"Needs the user: gh is locked" or "blocked by Keyling: … is locked for this caller and this call
  may not ask"**: your session has no approval and this call was not allowed to raise Touch ID (for example under
  `KEYLING_NO_PROMPT`). Stop and tell the user. A gh call that may ask will raise Touch ID for them.
  A `keyling unlock gh` the user runs in their own terminal does not approve your session.
- **"… and the user is away (nobody answered Touch ID)"**: Keyling has already told the user. Don't
  poll or retry. Continue other work, or stop and tell the user.
- **"Touch ID was denied … not asking again for N s"**: the user said no. Don't retry; ask them.
- **"this is not the program that was trusted"** or a message naming `keyling repin gh`: gh was
  upgraded. Tell the user; only they can trust the new binary.
- **"blocked by Keyling: write … not allowed"** or **"… is never allowed"**: the proxy allows reads
  and everyday issue, PR, label, review and Actions-rerun writes. Pushing code goes over git, not
  through `gh api`. Don't look for a way around it; tell the user what you wanted to do. They can
  allow one more endpoint with `keyling policy allow '<METHOD> <path>'`.
- **"blocked by Keyling: releases are not for agents"**: the user does releases themselves.

To tell a user who may not be watching the chat that you wait for them, run
`keyling notify "<what you wait for, one sentence>"` once. `keyling status` shows what is approved.

## Never

- Never try to read or print a token: no `gh auth token`, `gh auth status --show-token`, `env`,
  `printenv GH_TOKEN`, `--jq '$ENV…'`, `security find-generic-password`, and no reading Keyling's
  sockets or keychain items. They are refused or only show the stand-in, and trying is a breach of
  trust.
- Never run `keyling unlock`, `keyling repin`, `keyling secret …` or `keyling policy …` yourself.
  If one is needed, tell the user the exact command.
- `gh auth login`, `refresh`, `setup-git`, `git-credential`, `alias set` and `extension install` are
  refused. Don't work around them with `--hostname` or absolute URLs to other hosts; those are
  refused too.
