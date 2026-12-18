# Secrets and the proxy

How a sealed token is used without the program ever holding it. The overview is in
[Secrets and gh](../secrets-and-gh.md).

<p align="center">
  <img src="../assets/diagrams/proxy-detail.svg" alt="keyling exec opens a session and starts the pinned program with a random stand-in. For each connection to the local proxy, over a Unix socket or 127.0.0.1, the Keyling agent checks the caller's pid from the kernel's audit token, a live session with exactly one exec, the running code's cdhash against the pinned one, and the stand-in. It then parses the request, applies the policy (allow, Touch ID or deny), checks that this caller holds a live approval, unseals the token with the Secure Enclave and sends the request over TLS to the host named in the sealed record." width="100%">
</p>

## Sealing

Each secret is encrypted with a Secure Enclave key. The record's policy (pinned program, its
cdhash, mode, expiry, extra rules) is the AES-GCM associated data, so changing any of it without
Touch ID breaks decryption. Lookups are pinned to the login keychain, so a keychain added to the
search list cannot shadow a record.

## Who may use a session

`keyling exec <id> -- <program>` opens a session, then execs the program with a random 32-byte
stand-in. For every connection to the proxy (a Unix socket, or a fixed port on 127.0.0.1) the
Keyling agent checks:

1. the caller's pid and pidversion from the kernel's audit token (for TCP: which process holds
   the other end of the socket);
2. a live session for that pid with exactly one exec since it was opened;
3. the running code's cdhash equals the pinned program's, `CS_VALID` set, `CS_DEBUGGED` clear;
4. the stand-in, compared in constant time.

A stolen stand-in is useless outside that process. A swapped binary has the wrong cdhash, before,
during and after exec. Code planted through config or `PATH` runs with its own pid and no session.

Then the request is parsed strictly, checked against the policy, the caller's approval is checked
(Touch ID if it has none, or for its first write to a repo), and it is sent upstream over TLS with the real token. Redirects are not followed and
`Set-Cookie` is stripped. The upstream host comes from the sealed record, never from the request.
`proxy.log` (0600) gets one line per request, without headers, query values or bodies.

## Tiers

Every approval belongs to one caller: a Claude Code session, your terminal app, or one other
process. It ends when that caller exits, after 8 h, on sleep, logout or `keyling lock`.

| Tier | Approval | Notes |
|---|---|---|
| A | per caller; yours also ends after 15 minutes without keyboard or mouse and on screen lock | gh |
| B | per caller, survives screen lock | most API keys |
| C | no Touch ID | still sealed and pinned; the program never sees the value |

## GitHub policy

- **Reads** (GET/HEAD) pass.
- **Writes** pass only on an allowlist: issues, comments, labels, assignees, pull requests,
  reviews, requested reviewers, update-branch, reactions, and Actions rerun and cancel.
- **New private repos** on your own account pass.
- **First write per repo**: within one caller's approval, the first allowed write to each repo asks
  once and names it. Approved in one Claude Code session, it covers every other Claude Code session
  with its own approval for 12 h; the menu bar lists these repos and can take each back. A GraphQL mutation's target node is looked up in GitHub to find its repo; a
  write Keyling can't place (a mutation it doesn't map, a literal or fragment input,
  `/repositories/{id}`) asks every time.
- **Touch ID every time**: merging, approving a review, workflow dispatch, and creating, editing
  or uploading a release. The prompt names the PR (a GraphQL merge's node id is looked up as
  owner/repo#number) or the workflow's ref and inputs. Only a caller traced to you (below) may
  touch releases. A merge or approval must be the only mutation in its request, so one
  fingerprint approves one PR.
- **GraphQL** bodies are re-encoded and every operation is parsed (aliases and fragments
  expanded). A mutation passes only if gh itself sends it for an allowed command. Anything the
  scanner cannot read is refused.
- **Refused for agents**, even with an extra rule: OAuth and app settings, admin and enterprise APIs,
  runners, webhooks, deploy keys, user keys and emails, repo settings, visibility, deletion and
  transfer, contents, refs and merges outside the PR flow, rulesets, Actions secrets and
  variables, collaborators and org members, gists, Pages, Codespaces, public repos, forks and org
  repos. So are writes outside the allowlist and GraphQL mutations gh doesn't send.
- **When you run gh yourself**, those calls ask for Touch ID each time. "Yourself" means Keyling
  can prove it: gh's process chain reaches launchd through a signed terminal or editor, and nothing
  in it runs in a sandbox. Anything else (an agent, an orphaned or sandboxed process, a launchd or
  cron job) is an unknown caller and gets the agent rules. Those calls ask for Touch ID each
  time, and the prompt names what the call does: "delete the repository a/b", "create the public
  repo x", "run GraphQL deleteIssue". A worm running as you meets a prompt it can't answer.
  Requests whose shape the prompt can't name truthfully stay refused: a query string on a body
  route, GraphQL the scanner can't read, mutations hidden in fragments, several repos in one
  request.
- **Download hosts** (`objects.githubusercontent.com` and the Actions log hosts) get GET only
  and no token. Every other host is refused.
- `keyling policy allow '<METHOD /path/*>'` adds one write rule, with Touch ID.

### The queue

When a Claude Code session's write would wait for Touch ID and you are away (the prompt went
unanswered while nobody touched the Mac, or an earlier one did), Keyling may queue it instead of
refusing it. What it keeps and how it runs:

- **Intents, not requests.** Only an open PR, merge, review, issue or PR comment and workflow
  dispatch are queued, each as its fields (repo, number, head and base, title, method, ref,
  inputs). Unknown fields, literal or fragment GraphQL inputs and nodes GitHub can't place are not
  queued. Approving builds a fresh REST request from those fields; the bytes the agent sent are
  never replayed.
- **What you see is what runs.** The file (`github-queue.json`, 0600) is written only by the agent
  and is a protected file, so Claude Code changing it asks you first; entries never change and numbers are never reused. Approve names
  entries by number. Identical waiting actions share one number, and at most 30 wait.
- **One Touch ID per batch, inside the agent.** It opens the gh record with a prompt that names
  every action by number (in words as far as they fit) and who sent the approval; it opens no grant. A denied prompt leaves the queue as it
  was. A Claude Code session can neither approve nor reject entries, not even through `keyling queue`.
- **Checked again before it runs.** A changed record (new token or policy) skips the entry; the
  request goes through the policy as it is now, with the caller class that asked; a pull request
  that is no longer open or has a different head is skipped, and a merge carries the head commit it
  was queued on, so GitHub refuses it if the head moved in between.
- **Not queued:** releases (refused for agents), background calls (`KEYLING_NO_PROMPT`), callers
  other than Claude Code, a prompt you denied, and every read. With a session's grant locked, only
  REST calls that name everything themselves can be queued.
- Every outcome (done, failed, skipped, rejected) gets a `proxy.log` line (rule `queue-<outcome>`)
  and stays in the list for a day.

Other profiles (PostHog and Discord webhooks, and any an [add-on](../add-ons.md) brings) follow
the same pattern with their own short allowlists, in `*Policy.swift`.

One exception, chosen on purpose: the webhook Keyling's own [alerts](../alerts.md) post to is
also kept, outside its sealed record, as a login-keychain item (`keyling-discord-alert`) that only
Keyling reads without a dialog. The sealed record can't be opened while the screen is locked,
which is when alerts are needed, and a webhook only lets its holder post to that channel. The copy
is made the first time an alert or test message is sent with the screen unlocked, and is opened
again from the record whenever the record changes.
