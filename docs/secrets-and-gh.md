# Secrets and gh

Your tokens stay in Keyling. The programs that use them, and any agent driving those programs,
only ever hold a random stand-in.

## How it feels

You run `gh pr view` as usual. The first time, Touch ID asks
`use GitHub for 15 min · asked by Claude Code · gh pr view`. After that, gh works until the window
closes (15 idle minutes, 8 hours at most, or when the screen locks). Merging, approving, workflow
dispatch and releases ask again each time.

## What happens behind it

`keyling exec` starts the program with a stand-in. The program talks to Keyling's local proxy,
which:

1. checks the caller is exactly the program it started, by code signature,
2. checks the request against the secret's policy,
3. asks for Touch ID if the secret is locked,
4. sends the request on with the real token.

The stand-in copied out of gh's environment is useless anywhere else. For gh, reads and everyday writes
pass, and dangerous calls (repo settings, deploy keys, pushing code, public repos) are always
refused. The full list: [GitHub policy](security/secrets-and-proxy.md#github-policy).

## Other tokens

PostHog keys and Discord webhooks use the same proxy. Some secrets use a longer window (one Touch
ID per 8 h) or none at all (still sealed, still never shown to the program).

## Commands

```sh
keyling secret add <id> --exec <path> --env <VAR>       # token on stdin
keyling secret add <id> --profile <name> --exec <path>  # behind the proxy
keyling secret list | remove <id>
keyling exec <id> -- <args...>                          # run the pinned program
keyling unlock <id>  |  keyling lock [<id>]
keyling repin <id>                                      # trust a program after an update
```

Every change to a secret needs Touch ID.

## Keys left in plain text

`keyling scan` finds keys saved in plain text (Claude Code chats, shell history, Downloads,
`.env`-like files) and shows where, never the key. `--redact` blanks them in Claude Code's history.
