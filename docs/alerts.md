# Alerts

Step away while an agent works, and Keyling tells you when it is stuck on something only you can
answer: on Discord while you are away, as a Mac notification otherwise.

## When it posts

An agent waits on you when gh is locked, a Touch ID prompt is open, or a delete popup is waiting.
If that lasts longer than the wait you set (default 2 minutes) and you are away (screen locked or
no input), Keyling posts one short message: the Mac's name, the repo folder, the caller and what it
waits for. At most one every 5 minutes and 10 an hour. Nobody is pinged.

When a Touch ID prompt to unlock gh goes unanswered and nobody touched the Mac, Keyling shows one
Mac notification, and for 30 minutes agents asking for gh are refused at once (told the user is
away, not to retry) instead of raising another prompt. Your own terminal still gets Touch ID. It
ends when you unlock gh or use the Mac again.

GitHub actions that can wait go into a queue instead ([Secrets and gh](secrets-and-gh.md#while-you-are-away)).
The first one of an absence shows a Mac notification at once, and Discord gets one message for the
whole absence, however many are queued.

## keyling notify

```sh
keyling notify "Waiting for gh unlock to open the PR for #42"
```

An agent's own message. Links, mentions and key-like strings are removed, it is cut to 200
characters, and it goes to Discord only while you are away. At most 3 an hour per agent session.

## Set up Discord

1. Make a private Discord channel only you can read. Channel settings > Integrations > Webhooks >
   New Webhook, copy its URL.
2. Keyling > Settings > Alerts > **Add a webhook...**, paste it, confirm with Touch ID.
3. Switch on "Tell me on Discord when an agent is stuck", pick the wait, press
   **Send test message**. That also keeps a copy of the webhook that Keyling can read while the
   screen is locked ([why](security/secrets-and-proxy.md)).

<p align="center">
  <img src="assets/screens/alerts.png" alt="Settings > Alerts: Discord alerts switched on after 2 minutes, with a webhook and a Send test message button" width="540">
</p>

Only the app can change these settings, so an agent can't switch alerts on or point them at
another webhook. An agent can send a few short messages an hour to your channel; it can't read the
webhook or choose the channel.
