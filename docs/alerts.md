# Alerts

When an agent is stuck on something only you can answer, Keyling tells you: on Discord while you
are away, as a Mac notification otherwise. What an agent should do when blocked is in
[For agents](agents.md).

## Stuck alerts

The agent notes when a Claude Code caller waits on you: a locked secret (gh), an unanswered Touch
ID prompt, or an unanswered delete popup. If it is still waiting after the set minutes (default
2) and you are away (screen locked, or no input for that long), Keyling posts one short message
with the Mac's name, the repo folder, the caller and what it waits for.

```mermaid
flowchart LR
    E["Agent waits on you: locked gh, Touch ID, delete popup"] --> W{"Still waiting after N min?"}
    W -->|"answered"| D["Nothing sent"]
    W -->|"yes"| AW{"Are you away?"}
    AW -->|"not yet"| K["Keeps waiting, up to 30 min"]
    K --> AW
    AW -->|"yes"| L{"Under the rate limit?"}
    L -->|"no"| Q["Sent with the next message"]
    L -->|"yes"| P["Post to your Discord channel"]
```

At most one message every 5 minutes and 10 an hour. Nobody is pinged.

## keyling notify

```sh
keyling notify "Waiting for gh unlock to open the PR for #42"
```

An agent's own message, sent through the agent. Links, mentions and key-like strings are removed,
it is cut to 200 characters, and it goes to Discord only while you are away. At most 3 an hour
per Claude Code session and 10 an hour in all.

## keyling rules

`keyling rules` prints what Keyling blocks for agents and the allowed way for each: deletes, git
commands, secret files, protected settings, programs that escape the sandbox, gh, releases, sealed
tokens and `keyling notify`. It is built from the same lists the sandbox uses, so it can't drift.
`keyling rules --json` is the same for programs. Every Keyling refusal ends with
`(see: keyling rules)`.

## Set up Discord

1. In Discord, make a private channel only you can read. Channel settings > Integrations >
   Webhooks > New Webhook, copy its URL.
2. Keyling > Settings > Alerts > **Add a webhook…**, paste it, confirm with Touch ID. It is sealed
   as a tier C secret, so posting never waits for a fingerprint.
3. Switch on "Tell me on Discord when an agent is stuck", pick the wait, press **Send test message**.

The settings file is written only by the app, so an agent can't switch alerts on or point them at
another webhook. Details: [SECURITY.md, Rules and Discord alerts](../SECURITY.md#rules-and-discord-alerts-agentrulesswift-stuckalertsswift-discordalertsswift).
