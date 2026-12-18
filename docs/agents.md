# For agents

When Keyling refuses something, an agent should find out why and use the allowed way, not guess or
work around it.

- `keyling rules` (or `--json`) lists everything Keyling blocks for agents and the allowed way for
  each. It is built from the same lists the delete guard and the proxy use, so it can't drift.
- Every Keyling refusal ends with `(see: keyling rules)`.
- "Keyling blocked this" from a Bash, Write, Edit or Read call means the user said no or didn't
  answer a popup. Don't retry it or do it another way: tell the user what and why, and wait.
- `keyling status` shows whether gh and other secrets are unlocked.
- `Queued by Keyling ... as #3` means a gh action waits for the user's approval. Keep working;
  don't retry it.
- `keyling notify "<message>"` tells you what the agent waits for. See [Alerts](alerts.md).
- Exit codes: 69 means only the user can act and 77 is a policy refusal (never retry), 75 means
  try again later, 64 is a usage error.

## Suggested section for your agent instructions

```markdown
## When Keyling blocks something

- Run `keyling rules`. It lists everything Keyling blocks for agents and the allowed way for each.
  Every refusal ends with "(see: keyling rules)".
- Use the allowed way it names, once. Never look for another way around a block.
- If only the user can unblock you (gh locked, a Touch ID prompt, a delete to approve), say so,
  then run `keyling notify "<what you wait for, one sentence>"` once. No links or secrets.
- Then wait. `keyling status` shows when gh is unlocked again; retry once after that.
```

## Suggested line for a global CLAUDE.md

```markdown
When Keyling blocks something ("blocked by Keyling", "Keyling blocked this", or "see: keyling rules"), run `keyling rules` and use the allowed way it names; if only the user can unblock it, run `keyling notify "<why>"` once and wait.
```
