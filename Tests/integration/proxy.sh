#!/bin/bash
# End-to-end check of the gh proxy with the DEBUG build: fake token, temporary support folder,
# a local plain-HTTP upstream, the real gh binary. Touches no keychain, raises no Touch ID.
#   Tests/integration/proxy.sh
# Needs gh, python3 and clang (Xcode's) on PATH.
# GH_REAL: the gh binary to pin (default the first gh on PATH that is not a script, like Keyling's
# gh wrapper, with symlinks resolved).
# KEYLING_IT_TMP (formerly DEVLOGIN_IT_TMP): where the temporary folder goes (default /tmp; socket paths must stay short).
set -uo pipefail
cd "$(dirname "$0")/../.."

if [[ -z ${GH_REAL:-} ]]; then
    for candidate in $(type -aP gh); do
        if [[ $(head -c2 "$candidate") != '#!' ]]; then GH_REAL=$(realpath "$candidate"); break; fi
    done
fi
[[ -x ${GH_REAL:-} ]] || { echo "no gh binary found; install gh or set GH_REAL"; exit 1; }
# Sandboxes can't nest: inside Keyling's own sandbox SwiftPM must not start one.
swift build $([[ ${KEYLING_SANDBOX:-} == 1 ]] && echo --disable-sandbox) >/dev/null || exit 1
T=$(mktemp -d "${KEYLING_IT_TMP:-${DEVLOGIN_IT_TMP:-/tmp}}/keyling-it.XXXX")
# A copy, so a rebuild during the run can't leave the CLI and the agent as different builds.
cp .build/debug/keyling "$T/keyling"
BIN=$T/keyling
S=$T/s
mkdir -p "$S" "$T/bin"
chmod 700 "$S"
touch "$S/prompts.log" "$S/notifications.log"

python3 -I Tests/integration/fake_upstream.py "$T/upstream.log" "$T/port" &
UPSTREAM=$!
cleanup() {
    "$BIN" __stop-agent >/dev/null 2>&1
    # The agent refuses to stop during a Touch ID cooldown; the harness's own agent goes anyway.
    pkill -f "^$BIN __agent" 2>/dev/null
    kill "$UPSTREAM" 2>/dev/null
    wait "$UPSTREAM" 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT
for _ in $(seq 50); do [[ -s $T/port ]] && break; sleep 0.1; done

export KEYLING_DEBUG_FAKE_TOKEN=REALFAKE KEYLING_DEBUG_SUPPORT_DIR=$S
export KEYLING_DEBUG_UPSTREAM=http://127.0.0.1:$(cat "$T/port")
unset GH_TOKEN GITHUB_TOKEN KEYLING_NO_PROMPT DEVLOGIN_NO_PROMPT
# This script stands in for Claude Code, so every caller below it is one Claude Code session
# whatever really started it (Claude Code, a terminal, a CI runner).
export KEYLING_DEBUG_CLAUDE_PID=$$

fails=0
pass() { echo "ok    $1"; }
fail() { echo "FAIL  $1${2:+: $2}"; fails=$((fails + 1)); }
expect() { # name, command output, pattern
    if grep -qE -- "$3" <<<"$2"; then pass "$1"; else fail "$1" "$(head -c 300 <<<"$2")"; fi
}
prompts() { wc -l <"$S/prompts.log" | tr -d ' '; }

echo REALFAKE | "$BIN" secret add gh --exec "$GH_REAL" --env GH_TOKEN >/dev/null || { echo "secret add failed"; exit 1; }
"$BIN" secret setup-gh --user tester >/dev/null
"$BIN" unlock gh >/dev/null || { echo "unlock failed"; exit 1; }
export DL_SOCK=$S/gh.sock

out=$("$BIN" exec gh -- api user 2>&1)
expect "gh api user reaches upstream" "$out" '"login": ?"tester"'
expect "the harness is a Claude Code caller wherever it runs" "$(tail -1 "$S/proxy.log")" ' claude-code '
expect "upstream got the real token" "$(tail -1 "$T/upstream.log")" '"Authorization": "token REALFAKE"'

"$BIN" exec gh -- api slow >/dev/null 2>&1 &
SLOW=$!
sleep 0.8
GHPID=$(pgrep -f "$GH_REAL api slow" | head -1)
# ps is setuid, so Keyling's own sandbox refuses it when an agent runs this; CI has no sandbox.
ENV_OF_GH=$(ps -wwE -o command= -p "$GHPID" 2>"$T/ps.err")
if grep -q "not permitted" "$T/ps.err"; then
    echo "skip  gh's environment holds only the capability (ps not permitted here)"
else
    expect "gh's environment holds only the capability" "$ENV_OF_GH" 'GH_TOKEN=klcap_[0-9a-f]{64}'
fi
if grep -q REALFAKE <<<"$ENV_OF_GH"; then fail "real token absent from gh's environment"; else pass "real token absent from gh's environment"; fi
CAP=$(grep -oE 'GH_TOKEN=klcap_[0-9a-f]{64}' <<<"$ENV_OF_GH" | head -1 | cut -d= -f2)
wait "$SLOW"

out=$("$BIN" exec gh -- api x --jq '$ENV.GH_TOKEN' 2>&1)
expect "--jq \$ENV refused" "$out" 'may not read the environment'
out=$("$BIN" exec gh -- auth status --show-token 2>&1)
expect "auth status --show-token refused" "$out" 'refusing to print the token'
out=$("$BIN" exec gh -- api --hostname evil.example.com user 2>&1)
expect "--hostname refused" "$out" 'hostname is off'

out=$(/usr/bin/curl -s --unix-socket "$S/gh.sock" -H "Authorization: token $CAP" http://api.github.com/user 2>&1)
expect "curl with a stolen capability is refused" "$out" 'no gh session'
out=$(GH_CONFIG_DIR=$S/gh GH_TOKEN=$CAP "$GH_REAL" api user 2>&1)
expect "a second gh with a stolen capability is refused" "$out" 'no gh session'

# From Claude Code these are refused outright; run by hand they need Touch ID, which this
# background call may not ask for.
out=$(KEYLING_NO_PROMPT=1 "$BIN" exec gh -- api graphql -f query='mutation { createCommitOnBranch(input: {}) { clientMutationId } }' 2>&1)
expect "GraphQL createCommitOnBranch refused with its rule" "$out" 'mutation createCommitOnBranch not allowed|graphql-mutation:createCommitOnBranch needs Touch ID'
out=$(KEYLING_NO_PROMPT=1 "$BIN" exec gh -- api -X PUT repos/a/b/contents/x -f message=x 2>&1)
expect "contents write refused" "$out" 'never allowed|hard-deny:/repos/\*/\*/contents needs Touch ID'

# One approval per caller (this Claude Code session): reads are free, the first write to each
# repo asks once, merges ask every time. GraphQL nodes "N:owner/repo" are in that repo (fake_upstream.py).
p0=$(prompts)
"$BIN" exec gh -- api -X POST repos/a/b/issues/1/comments -f body=x >/dev/null 2>&1
"$BIN" exec gh -- api -X POST repos/a/b/issues/1/comments -f body=y >/dev/null 2>&1
"$BIN" exec gh -- api repos/c/d/pulls >/dev/null 2>&1
expect "first write to a repo asks once, reads never" "$(( $(prompts) - p0 ))" '^1$'
expect "…naming the repo" "$(tail -1 "$S/prompts.log")" '^write to a/b for 12 h in every Claude Code session'
p0=$(prompts)
"$BIN" exec gh -- api -X POST repos/c/d/issues/1/comments -f body=x >/dev/null 2>&1
expect "a write to another repo asks again" "$(( $(prompts) - p0 ))" '^1$'
p0=$(prompts)
writers=()
for n in 1 2 3; do "$BIN" exec gh -- api -X POST repos/Par/Allel/issues/1/comments -f body=$n >/dev/null 2>&1 & writers+=($!); done
wait "${writers[@]}"
expect "parallel first writes to one repo share one prompt" "$(( $(prompts) - p0 ))" '^1$'
p0=$(prompts)
"$BIN" exec gh -- api -X POST repos/par/allel/issues/1/comments -f body=x >/dev/null 2>&1
expect "…and the repo's name is compared without case" "$(( $(prompts) - p0 ))" '^0$'
comment='mutation($input: AddCommentInput!) { addComment(input: $input) { clientMutationId } }'
p0=$(prompts)
"$BIN" exec gh -- api graphql -f query="$comment" -f 'input[subjectId]=N:a/b' -f 'input[body]=x' >/dev/null 2>&1
expect "GraphQL write to a repo already written: no prompt" "$(( $(prompts) - p0 ))" '^0$'
"$BIN" exec gh -- api graphql -f query="$comment" -f 'input[subjectId]=N:e/f' -f 'input[body]=x' >/dev/null 2>&1
out=$("$BIN" exec gh -- api graphql -f query="$comment" -f 'input[subjectId]=N:e/f' -f 'input[body]=x' 2>&1)
expect "GraphQL write to a new repo asks once" "$(( $(prompts) - p0 ))" '^1$'
expect "…and is served" "$out" '"data"'
p0=$(prompts)
for _ in 1 2; do "$BIN" exec gh -- api graphql -f query="$comment" -f 'input[subjectId]=X' -f 'input[body]=x' >/dev/null 2>&1; done
expect "a node GitHub doesn't place asks every time" "$(( $(prompts) - p0 ))" '^2$'
p0=$(prompts)
for _ in 1 2; do "$BIN" exec gh -- api -X PUT repos/a/b/pulls/1/merge >/dev/null 2>&1; done
expect "merges ask every time, also in a repo already written" "$(( $(prompts) - p0 ))" '^2$'
out=$(KEYLING_NO_PROMPT=1 "$BIN" exec gh -- api -X POST repos/g/h/issues/1/comments -f body=x 2>&1)
expect "a first write in the background is refused, not asked" "$out" 'first-write needs Touch ID, and this call may not ask'

# A fake gh, built here, for what gh itself can't do.
clang -O0 -o "$T/bin/gh" Tests/integration/fake_gh.c 2>/dev/null || { fail "build fake gh"; exit 1; }
echo REALFAKE | "$BIN" secret add fake --exec "$T/bin/gh" --env GH_TOKEN >/dev/null
"$BIN" unlock fake >/dev/null
out=$("$BIN" exec fake -- once api.github.com /user 2>&1)
expect "fake gh in its own session works" "$out" '200'
out=$("$BIN" exec fake -- once evil.example.com /user 2>&1)
expect "unknown host gets 421" "$out" '421'
out=$("$BIN" exec fake -- exec api.github.com /user 2>&1)
expect "connect, then exec: second request refused" "$(sed -n 2p <<<"$out")" '403'
expect "connect, then exec: first request served" "$(sed -n 1p <<<"$out")" '200'

# Another caller (an orphan: nothing above it is this Claude Code session) gets its own prompt.
p0=$(prompts)
( (sleep 0.3; exec "$BIN" exec fake -- once api.github.com /user >"$T/orphan.out" 2>&1) & )
for _ in $(seq 100); do [[ -s $T/orphan.out ]] && break; sleep 0.1; done
expect "another caller doesn't ride this session's approval" "$(( $(prompts) - p0 ))" '^1$'
expect "…its prompt names it, not this session" "$(tail -1 "$S/prompts.log")" '^use GitHub for gh \(no parent\) until it ends'
expect "…and it is served after it" "$(cat "$T/orphan.out")" '200'

p0=$(prompts)
"$BIN" exec fake -- wait api.github.com /user >"$T/wait.out" 2>&1 &
WAITER=$!
sleep 0.4
"$BIN" lock >/dev/null
wait "$WAITER"
expect "after keyling lock the next request asks again" "$(( $(prompts) - p0 ))" '^1$'
"$BIN" lock >/dev/null
start=$(date +%s)
out=$(KEYLING_NO_PROMPT=1 "$BIN" exec fake -- once api.github.com /user 2>&1)
expect "KEYLING_NO_PROMPT=1 fails fast when locked" "$out" 'is locked'
(( $(date +%s) - start <= 2 )) && pass "…within 2 s" || fail "…within 2 s"

"$BIN" unlock fake >/dev/null
codesign -f -s - --identifier evil.re-signed "$T/bin/gh" 2>/dev/null
out=$(KEYLING_NO_PROMPT=1 "$BIN" exec fake -- once api.github.com /user 2>&1)
expect "re-signed binary in place: quiet refusal, no repin hint" "$out" 'not a Homebrew upgrade'
out=$(KEYLING_DEBUG_SKIP_STATIC_PIN=1 "$BIN" exec fake -- once api.github.com /user 2>&1)
expect "re-signed binary: agent refuses by cdhash" "$out" '403'
expect "…logged as cdhash" "$(tail -1 "$S/proxy.log")" 'cdhash'

# A gh upgrade: the pinned path is a symlink into a stand-in Cellar, like /opt/homebrew/bin/gh.
export KEYLING_DEBUG_CELLAR=$T/Cellar
mkdir -p "$T/Cellar/gh/1.0/bin" "$T/Cellar/gh/2.0/bin" "$T/link" "$T/elsewhere/Cellar/gh/3.0/bin"
clang -O0 -o "$T/Cellar/gh/1.0/bin/gh" Tests/integration/fake_gh.c 2>/dev/null
ln -s "$T/Cellar/gh/1.0/bin/gh" "$T/link/gh"
echo REALFAKE | "$BIN" secret add up --exec "$T/link/gh" --env GH_TOKEN >/dev/null
"$BIN" unlock up >/dev/null
cp "$T/Cellar/gh/1.0/bin/gh" "$T/Cellar/gh/2.0/bin/gh"
codesign -f -s - --identifier upgraded "$T/Cellar/gh/2.0/bin/gh" 2>/dev/null
ln -sfn "$T/Cellar/gh/2.0/bin/gh" "$T/link/gh"
prompts_before=$(wc -l <"$S/prompts.log")
notes_before=$(wc -l <"$S/notifications.log")
pids=()
for i in 1 2 3 4 5 6; do "$BIN" exec up -- once api.github.com /user >"$T/par.$i" 2>&1 & pids+=($!); done
wait "${pids[@]}"
ok=$(cat "$T"/par.* | grep -c '^HTTP/1.1 200')
[[ $ok -eq 6 ]] && pass "parallel calls after an upgrade all succeed" || fail "parallel calls after an upgrade all succeed" "$ok of 6: $(head -c 300 "$T/par.1")"
prompts=$(tail -n +$((prompts_before + 1)) "$S/prompts.log")
[[ $(grep -c . <<<"$prompts") -eq 1 && $prompts == trust* ]] && pass "…with one trust-and-unlock prompt" \
    || fail "…with one trust-and-unlock prompt" "$prompts"
# A banner only when nothing asked; the Discord unlock below shows one does arrive.
notes=$(( $(wc -l <"$S/notifications.log") - notes_before ))
[[ $notes -eq 0 ]] && pass "…and no banner after that prompt" || fail "…and no banner after that prompt" "$notes"
out=$(KEYLING_NO_PROMPT=1 "$BIN" exec up -- once api.github.com /user 2>&1)
expect "background call after the upgrade is served" "$out" '^HTTP/1.1 200'
codesign -f -s - --identifier swapped "$T/Cellar/gh/2.0/bin/gh" 2>/dev/null
out=$("$BIN" exec up -- once api.github.com /user 2>&1)
expect "same version swapped in place: no automatic repin" "$out" 'not a Homebrew upgrade'
out=$(KEYLING_NO_PROMPT=1 "$BIN" exec up -- once api.github.com /user 2>&1)
expect "…and background callers aren't told to repin it" "$out" 'not a Homebrew upgrade'
cp "$T/Cellar/gh/1.0/bin/gh" "$T/elsewhere/Cellar/gh/3.0/bin/gh"
codesign -f -s - --identifier elsewhere "$T/elsewhere/Cellar/gh/3.0/bin/gh" 2>/dev/null
ln -sfn "$T/elsewhere/Cellar/gh/3.0/bin/gh" "$T/link/gh"
out=$("$BIN" exec up -- once api.github.com /user 2>&1)
expect "a Cellar folder elsewhere: no automatic repin" "$out" 'not a Homebrew upgrade'
unset KEYLING_DEBUG_CELLAR

# PostHog: curl stands in for a program, with the capability from its environment.
PHKEY=phx_REALFAKEposthog000000000000
echo "$PHKEY" | "$BIN" secret add posthog --profile posthog --exec /usr/bin/curl --projects 1001,1002 >/dev/null \
    || fail "posthog secret add"
ph() { # method, path, [body], [host]
    "$BIN" exec posthog -- -s -o /dev/null -w '%{http_code}' --unix-socket "$S/posthog.sock" -X "$1" \
        --variable %KEYLING_POSTHOG --expand-header 'Authorization: Bearer {{KEYLING_POSTHOG}}' \
        -H 'Content-Type: application/json' ${3:+--data "$3"} "http://${4:-localhost}$2" 2>&1
}
expect "posthog: tickets read" "$(ph GET /api/projects/1001/conversations/tickets/)" '^200$'
expect "…upstream got the real key as Bearer" "$(tail -1 "$T/upstream.log")" "\"Authorization\": \"Bearer $PHKEY\""
expect "…and the record's host" "$(tail -1 "$T/upstream.log")" '"Host": "eu.posthog.com"'
expect "posthog: HogQL query" "$(ph POST /api/projects/1001/query/ '{"query":{"kind":"HogQLQuery","query":"SELECT 1"}}')" '^200$'
expect "posthog: second project query" "$(ph POST /api/projects/1002/query/ '{"query":{"kind":"HogQLQuery","query":"SELECT 1"}}')" '^200$'
expect "posthog: other query kinds refused" "$(ph POST /api/projects/1001/query/ '{"query":{"kind":"EventsQuery"}}')" '^403$'
expect "posthog: other project refused" "$(ph GET /api/projects/1/conversations/tickets/)" '^403$'
expect "posthog: recordings refused" "$(ph GET /api/projects/1001/session_recordings/)" '^403$'
expect "posthog: a Host that is not loopback refused" "$(ph GET /api/projects/1001/conversations/tickets/ '' us.posthog.com)" '^400$'
out=$(/usr/bin/curl -s --unix-socket "$S/posthog.sock" -H "Authorization: Bearer klcap_x" http://localhost/api/projects/1001/conversations/tickets/ 2>&1)
expect "posthog: curl outside a session refused" "$out" 'no posthog session'
"$BIN" lock >/dev/null
expect "posthog: locked in the background answers 403 locked, the program still starts" \
    "$(KEYLING_NO_PROMPT=1 ph GET /api/projects/1001/conversations/tickets/)" '^403$'
if grep -q "$PHKEY" "$S/proxy.log"; then fail "posthog key absent from proxy.log"; else pass "posthog key absent from proxy.log"; fi

# Discord: named webhooks in one record, tier C (no prompt), the secret only ever in the upstream path.
HOOKTOKEN=REALFAKEhook0000000000000000000000
printf '{"prOpened":"https://discord.com/api/webhooks/123456789012345678/%s","agentDone":"https://discord.com/api/webhooks/223456789012345678/%s"}' \
    "$HOOKTOKEN" "$HOOKTOKEN" | "$BIN" secret add discord --profile discord --exec /usr/bin/curl >/dev/null || fail "discord secret add"
dc() { # method, path
    KEYLING_NO_PROMPT=1 KEYLING_DEBUG_PROMPT=deny "$BIN" exec discord -- -s -o /dev/null -w '%{http_code}' --unix-socket "$S/discord.sock" \
        -X "$1" --variable %KEYLING_DISCORD --expand-header 'Authorization: Bearer {{KEYLING_DISCORD}}' \
        -H 'Content-Type: application/json' --data '{"content":"hi"}' "http://localhost$2" 2>&1
}
"$BIN" unlock discord >/dev/null
expect "discord: an unlock nothing asked for posts a banner" "$(tail -1 "$S/notifications.log")" 'discord unlocked'
"$BIN" lock >/dev/null
expect "discord: post with no prompt, even locked and in the background" "$(dc POST '/hook/prOpened?wait=true')" '^200$'
expect "…upstream got the webhook path" "$(tail -1 "$T/upstream.log")" "\"path\": \"/api/webhooks/123456789012345678/$HOOKTOKEN\\?wait=true\""
expect "…at discord.com" "$(tail -1 "$T/upstream.log")" '"Host": "discord.com"'
if grep -q "Authorization" <<<"$(tail -1 "$T/upstream.log")"; then fail "…with no Authorization header"; else pass "…with no Authorization header"; fi
expect "…logged as the hook name" "$(tail -1 "$S/proxy.log")" '/hook/prOpened .*hook:prOpened'
expect "discord: GET refused" "$(dc GET /hook/prOpened)" '^403$'
expect "discord: messages refused" "$(dc PATCH /hook/prOpened/messages/1)" '^403$'
expect "discord: unknown event refused" "$(dc POST /hook/nope)" '^403$'
if grep -q "$HOOKTOKEN" "$S/proxy.log"; then fail "webhook token absent from proxy.log"; else pass "webhook token absent from proxy.log"; fi
if grep -q "$HOOKTOKEN" "$S"/records/*.json 2>/dev/null; then fail "webhook token sealed in the record"; else pass "webhook token sealed in the record"; fi

# The queue: while nobody is at the Mac (the harness's debug-away), an agent's gh action that can
# wait is queued instead of refused, and runs after one Touch ID for the batch.
"$BIN" unlock gh >/dev/null
touch "$S/debug-away"
p0=$(prompts)
out=$("$BIN" exec gh -- api -X POST repos/q/r/issues/3/comments -f body=hello 2>&1)
expect "away: a first write nobody answers is queued" "$out" "gh: Queued by Keyling for the user's approval as #1 \(comment on q/r#3\)"
expect "…after the one prompt that went unanswered" "$(( $(prompts) - p0 ))" '^1$'
out=$("$BIN" exec gh -- api -X POST repos/q/r/issues/3/comments -f body=hello 2>&1)
expect "…asked again: the same entry, no prompt" "$out" 'as #1 '
merge='mutation($input: MergePullRequestInput!) { mergePullRequest(input: $input) { clientMutationId } }'
out=$("$BIN" exec gh -- api graphql -f query="$merge" -f 'input[pullRequestId]=P:q/r#7' -f 'input[mergeMethod]=SQUASH' 2>&1)
expect "away: a GraphQL merge is queued, gh shows the message" "$out" "gh: Queued by Keyling for the user's approval as #2 \(merge pull request q/r#7 \(squash\)\)"
"$BIN" exec gh -- api graphql -f query="$merge" -f 'input[pullRequestId]=P:q/r#99' >/dev/null 2>&1
expect "…no prompt while away" "$(( $(prompts) - p0 ))" '^1$'
out=$("$BIN" exec gh -- api -X POST repos/q/r/labels -f name=x 2>&1)
expect "away: a write Keyling can't name as one action is refused as before" "$out" 'the user is away'
out=$(KEYLING_NO_PROMPT=1 "$BIN" exec gh -- api -X POST repos/q/r/issues/4/comments -f body=x 2>&1)
expect "away: a background call is not queued" "$out" 'blocked by Keyling'
expect "…the queue lists what waits" "$("$BIN" queue)" '#3  merge pull request q/r#99'
expect "…and the user was told on the Mac" "$(cat "$S/notifications.log")" 'GitHub action queued'
rm "$S/debug-away"
out=$("$BIN" queue reject 1 2>&1)
expect "an agent can't approve or reject the queue" "$out" 'only the user approves or rejects'
( (exec "$BIN" queue reject 1 >"$T/reject.out" 2>&1) & )
for _ in $(seq 50); do [[ -s $T/reject.out ]] && break; sleep 0.1; done
expect "…nor can a process Keyling can't trace to the user" "$(cat "$T/reject.out")" 'only the user rejects'
# Approved by an orphan (not this Claude Code session), standing in for the user's app.
p0=$(prompts)
( (sleep 0.3; exec "$BIN" queue approve 1 2 3 >"$T/approve.out" 2>&1) & )
for _ in $(seq 150); do grep -q '#3' "$T/approve.out" 2>/dev/null && break; sleep 0.1; done
out=$(cat "$T/approve.out")
expect "approving three asks once" "$(( $(prompts) - p0 ))" '^1$'
expect "…naming them" "$(tail -1 "$S/prompts.log")" '^approve 3 queued GitHub actions \(#1, #2, #3\): comment on q/r#3; merge pull request q/r#7'
expect "…the comment is sent" "$(grep '/repos/q/r/issues/3/comments' "$T/upstream.log" | tail -1)" 'hello'
expect "…the merge goes out as REST with the head it was queued on" "$(grep '/repos/q/r/pulls/7/merge' "$T/upstream.log" | tail -1)" 'merge_method.*squash.*sha.*abc123'
expect "…a closed pull request is skipped" "$out" 'skipped: the pull request is closed now'
expect "…and each outcome logged" "$(grep -c 'queue-' "$S/proxy.log")" '^3$'

# An unlock clears what an earlier absence left (the real Mac may be idle while this runs).
fresh_unlock() { "$BIN" lock >/dev/null; "$BIN" unlock gh >/dev/null; }
fresh_unlock
"$BIN" lock >/dev/null
p0=$(prompts)
out=$("$BIN" exec gh -- api graphql -f query="$comment" -f 'input[subjectId]=N:lo/ck' -f 'input[body]=x' 2>&1)
expect "locked: a first GraphQL write asks once" "$(( $(prompts) - p0 ))" '^1$'
expect "…the unlock names the write" "$(tail -1 "$S/prompts.log")" '^use GitHub and make this one GraphQL write'
expect "…and it is served" "$out" '"data"'
"$BIN" exec gh -- api graphql -f query="$comment" -f 'input[subjectId]=N:lo/ck' -f 'input[body]=y' >/dev/null 2>&1
expect "…a second write to that repo in the same grant asks nothing" "$(( $(prompts) - p0 ))" '^1$'

fresh_unlock
touch "$S/debug-away"
p0=$(prompts)
writers=()
for n in 1 2 3; do "$BIN" exec gh -- api -X POST repos/aw/ay/issues/1/comments -f body=$n >"$T/away.$n" 2>&1 & writers+=($!); done
wait "${writers[@]}"
expect "away: parallel first writes to one repo raise one prompt" "$(( $(prompts) - p0 ))" '^1$'
expect "…and every one of them is queued" "$(cat "$T"/away.* | grep -c 'Queued by Keyling')" '^3$'
rm "$S/debug-away"

fresh_unlock
touch "$S/debug-deny"
p0=$(prompts)
writers=()
for n in 1 2 3; do "$BIN" exec gh -- api -X POST repos/de/ny/issues/1/comments -f body=$n >"$T/deny.$n" 2>&1 & writers+=($!); done
wait "${writers[@]}"
rm "$S/debug-deny"
expect "a denied first write answers the parallel ones waiting for it" "$(( $(prompts) - p0 ))" '^1$'
expect "…each is refused with the denial" "$(cat "$T"/deny.* | grep -c 'Touch ID was denied')" '^3$'

if grep -qE "REALFAKE${CAP:+|$CAP}" "$S/proxy.log"; then fail "proxy.log holds no token or capability"; else pass "proxy.log holds no token${CAP:+ or capability}"; fi
[[ -n $CAP ]] || echo "skip  proxy.log holds no capability (the capability wasn't read: ps not permitted here)"
if grep -q "Set-Cookie" <<<"$("$BIN" exec gh -- api -i user 2>&1)"; then fail "Set-Cookie stripped"; else pass "Set-Cookie stripped"; fi

echo
[[ $fails -eq 0 ]] && echo "all passed" || echo "$fails failed"
exit $((fails > 0))
