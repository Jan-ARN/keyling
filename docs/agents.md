# Keyling for agents

Keyling sits between coding agents (Claude Code) and Jan's Mac: a sandbox around every Bash call,
a delete guard, a proxy that adds tokens per request, and Touch ID for anything that matters. When
it refuses something, the agent should find out why and what the allowed way is, not guess.

## Discovery

- `keyling rules` prints, in plain words, what Keyling blocks for agents and the allowed way for
  each: deletes, git working-tree commands, secret files, protected settings files, programs that
  escape the sandbox, gh, releases, sealed tokens, and `keyling notify`. It is built from the same
  lists the sandbox uses, so it can't drift. `keyling rules --json` is the same for programs.
- Every Keyling refusal ends with `(see: keyling rules)`: proxy answers (`blocked by Keyling: …`),
  CLI errors that need Jan or are refused by policy, and the delete guard's messages.
- A raw `Operation not permitted` in a Bash call comes from the sandbox and cannot carry the hint.
  `keyling rules` says which actions produce it.
- `keyling status` shows whether gh and the other secrets are unlocked.

## Telling Jan

- `keyling notify "<message>"`: the agent says what it waits for. While Jan is away (screen
  locked, or no input for the minutes set in Settings > Alerts) it goes to his Discord; otherwise
  it shows as a Mac notification. At most 200 characters, 3 per hour per agent, 10 per hour in all.
  Links, mentions and key-like strings are removed.
- Keyling also posts by itself when an agent has waited that long on Jan: a locked secret (gh), an
  unanswered Touch ID prompt, or an unanswered delete popup. One message per event, at most one
  every 5 minutes and 10 an hour; events that come in meanwhile go out together.

## Set up (Jan)

1. In Discord, make a private channel only you can read, then Channel settings > Integrations >
   Webhooks > New Webhook, and copy its URL.
2. Keyling > Settings > Alerts > Add a webhook…, paste it, confirm with Touch ID. It is sealed like
   every Discord secret (tier C, so posting never waits for a fingerprint).
3. Switch on "Tell me on Discord when an agent is stuck", pick the wait, press Send test message.

## Proposed addition to the dev-login skill

Add as a new section at the end of `~/.claude/skills/dev-login/SKILL.md`, and add
"or anything else Keyling blocks (Operation not permitted, see: keyling rules)" to its description:

```markdown
## 4. When Keyling blocks something

- Run `keyling rules` (or `keyling rules --json`). It lists everything Keyling blocks for agents
  and the allowed way for each. Every Keyling refusal ends with "(see: keyling rules)"; a bare
  "Operation not permitted" in a Bash call is Keyling's sandbox too.
- Use the allowed way it names, once. Never look for another way around a block.
- If only Jan can unblock you (gh locked, a Touch ID prompt, a delete to approve), say so in the
  chat, then run `keyling notify "<what you wait for and why, one sentence>"`. It reaches Jan's
  Discord while he is away, else his Mac. Do not paste links, paths beyond the repo name, or
  anything secret; Keyling strips them anyway. Send it once per blocker, not in a loop: a few
  per hour are allowed and "Try again in N s" means the limit is reached.
- Then wait. `keyling status` shows when gh is unlocked again; try the blocked call once more after that.
```

## Proposed line for the global CLAUDE.md

```markdown
When Keyling blocks something ("blocked by Keyling", "see: keyling rules", or "Operation not permitted" in Bash), run `keyling rules` and use the allowed way it names; if only Jan can unblock it, run `keyling notify "<why>"` once and wait.
```
