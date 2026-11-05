#!/bin/bash
# End-to-end check of the gh proxy with the DEBUG build: fake token, temporary support folder,
# a local plain-HTTP upstream, the real gh binary. Touches no keychain, raises no Touch ID.
#   Tests/integration/proxy.sh
# DEVLOGIN_IT_TMP: where the temporary folder goes (default /tmp; socket paths must stay short).
set -uo pipefail
cd "$(dirname "$0")/../.."

GH_REAL=${GH_REAL:-/opt/homebrew/Cellar/gh/2.97.0/bin/gh}
swift build >/dev/null || exit 1
T=$(mktemp -d "${DEVLOGIN_IT_TMP:-/tmp}/dlit.XXXX")
# A copy, so a rebuild during the run can't leave the CLI and the agent as different builds.
cp .build/debug/keyling "$T/keyling"
BIN=$T/keyling
S=$T/s
mkdir -p "$S" "$T/bin"
chmod 700 "$S"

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

export DEVLOGIN_DEBUG_FAKE_TOKEN=REALFAKE DEVLOGIN_DEBUG_SUPPORT_DIR=$S
export DEVLOGIN_DEBUG_UPSTREAM=http://127.0.0.1:$(cat "$T/port")
unset GH_TOKEN GITHUB_TOKEN DEVLOGIN_NO_PROMPT

fails=0
pass() { echo "ok    $1"; }
fail() { echo "FAIL  $1${2:+: $2}"; fails=$((fails + 1)); }
expect() { # name, command output, pattern
    if grep -qE -- "$3" <<<"$2"; then pass "$1"; else fail "$1" "$(head -c 300 <<<"$2")"; fi
}

echo REALFAKE | "$BIN" secret add gh --exec "$GH_REAL" --env GH_TOKEN >/dev/null || { echo "secret add failed"; exit 1; }
"$BIN" secret setup-gh --user tester >/dev/null
"$BIN" unlock gh >/dev/null || { echo "unlock failed"; exit 1; }
export DL_SOCK=$S/gh.sock

out=$("$BIN" exec gh -- api user 2>&1)
expect "gh api user reaches upstream" "$out" '"login": ?"tester"'
expect "upstream got the real token" "$(tail -1 "$T/upstream.log")" '"Authorization": "token REALFAKE"'

"$BIN" exec gh -- api slow >/dev/null 2>&1 &
SLOW=$!
sleep 0.8
GHPID=$(pgrep -f "$GH_REAL api slow" | head -1)
ENV_OF_GH=$(ps -wwE -o command= -p "$GHPID" 2>/dev/null)
expect "gh's environment holds only the capability" "$ENV_OF_GH" 'GH_TOKEN=dlcap_[0-9a-f]{64}'
if grep -q REALFAKE <<<"$ENV_OF_GH"; then fail "real token absent from gh's environment"; else pass "real token absent from gh's environment"; fi
CAP=$(grep -oE 'GH_TOKEN=dlcap_[0-9a-f]{64}' <<<"$ENV_OF_GH" | head -1 | cut -d= -f2)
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

out=$("$BIN" exec gh -- api graphql -f query='mutation { createCommitOnBranch(input: {}) { clientMutationId } }' 2>&1)
expect "GraphQL createCommitOnBranch refused with its rule" "$out" 'mutation createCommitOnBranch not allowed'
out=$("$BIN" exec gh -- api -X PUT repos/a/b/contents/x -f message=x 2>&1)
expect "contents write refused" "$out" 'never allowed'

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

"$BIN" exec fake -- wait api.github.com /user >"$T/wait.out" 2>&1 &
WAITER=$!
sleep 0.4
"$BIN" lock >/dev/null
wait "$WAITER"
expect "locked window answers 403 locked" "$(cat "$T/wait.out")" '403'
start=$(date +%s)
out=$(DEVLOGIN_NO_PROMPT=1 "$BIN" exec fake -- once api.github.com /user 2>&1)
expect "DEVLOGIN_NO_PROMPT=1 fails fast when locked" "$out" 'is locked'
(( $(date +%s) - start <= 2 )) && pass "…within 2 s" || fail "…within 2 s"

"$BIN" unlock fake >/dev/null
codesign -f -s - --identifier evil.re-signed "$T/bin/gh" 2>/dev/null
out=$(DEVLOGIN_NO_PROMPT=1 "$BIN" exec fake -- once api.github.com /user 2>&1)
expect "re-signed binary in place: quiet refusal, no repin hint" "$out" 'not a Homebrew upgrade'
out=$(DEVLOGIN_DEBUG_SKIP_STATIC_PIN=1 "$BIN" exec fake -- once api.github.com /user 2>&1)
expect "re-signed binary: agent refuses by cdhash" "$out" '403'
expect "…logged as cdhash" "$(tail -1 "$S/proxy.log")" 'cdhash'

# A gh upgrade: the pinned path is a symlink into a stand-in Cellar, like /opt/homebrew/bin/gh.
export DEVLOGIN_DEBUG_CELLAR=$T/Cellar
mkdir -p "$T/Cellar/gh/1.0/bin" "$T/Cellar/gh/2.0/bin" "$T/link" "$T/elsewhere/Cellar/gh/3.0/bin"
clang -O0 -o "$T/Cellar/gh/1.0/bin/gh" Tests/integration/fake_gh.c 2>/dev/null
ln -s "$T/Cellar/gh/1.0/bin/gh" "$T/link/gh"
echo REALFAKE | "$BIN" secret add up --exec "$T/link/gh" --env GH_TOKEN >/dev/null
"$BIN" unlock up >/dev/null
cp "$T/Cellar/gh/1.0/bin/gh" "$T/Cellar/gh/2.0/bin/gh"
codesign -f -s - --identifier upgraded "$T/Cellar/gh/2.0/bin/gh" 2>/dev/null
ln -sfn "$T/Cellar/gh/2.0/bin/gh" "$T/link/gh"
trusted_before=$(grep -c Trusted "$S/notifications.log" 2>/dev/null)
notes_before=$(wc -l <"$S/notifications.log")
pids=()
for i in 1 2 3 4 5 6; do "$BIN" exec up -- once api.github.com /user >"$T/par.$i" 2>&1 & pids+=($!); done
wait "${pids[@]}"
ok=$(cat "$T"/par.* | grep -c '^HTTP/1.1 200')
[[ $ok -eq 6 ]] && pass "parallel calls after an upgrade all succeed" || fail "parallel calls after an upgrade all succeed" "$ok of 6: $(head -c 300 "$T/par.1")"
trusted=$(( $(grep -c Trusted "$S/notifications.log") - trusted_before ))
[[ $trusted -eq 1 ]] && pass "…with one trust-and-unlock prompt" || fail "…with one trust-and-unlock prompt" "$trusted"
notes=$(( $(wc -l <"$S/notifications.log") - notes_before ))
[[ $notes -eq 1 ]] && pass "…and one notification" || fail "…and one notification" "$notes"
out=$(DEVLOGIN_NO_PROMPT=1 "$BIN" exec up -- once api.github.com /user 2>&1)
expect "background call after the upgrade is served" "$out" '^HTTP/1.1 200'
codesign -f -s - --identifier swapped "$T/Cellar/gh/2.0/bin/gh" 2>/dev/null
out=$("$BIN" exec up -- once api.github.com /user 2>&1)
expect "same version swapped in place: no automatic repin" "$out" 'not a Homebrew upgrade'
out=$(DEVLOGIN_NO_PROMPT=1 "$BIN" exec up -- once api.github.com /user 2>&1)
expect "…and background callers aren't told to repin it" "$out" 'not a Homebrew upgrade'
cp "$T/Cellar/gh/1.0/bin/gh" "$T/elsewhere/Cellar/gh/3.0/bin/gh"
codesign -f -s - --identifier elsewhere "$T/elsewhere/Cellar/gh/3.0/bin/gh" 2>/dev/null
ln -sfn "$T/elsewhere/Cellar/gh/3.0/bin/gh" "$T/link/gh"
out=$("$BIN" exec up -- once api.github.com /user 2>&1)
expect "a Cellar folder elsewhere: no automatic repin" "$out" 'not a Homebrew upgrade'
unset DEVLOGIN_DEBUG_CELLAR

# PostHog: curl stands in for my-bot, with the capability from its environment.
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
out=$(/usr/bin/curl -s --unix-socket "$S/posthog.sock" -H "Authorization: Bearer dlcap_x" http://localhost/api/projects/1001/conversations/tickets/ 2>&1)
expect "posthog: curl outside a session refused" "$out" 'no posthog session'
"$BIN" lock >/dev/null
expect "posthog: locked in the background answers 403 locked, the program still starts" \
    "$(DEVLOGIN_NO_PROMPT=1 ph GET /api/projects/1001/conversations/tickets/)" '^403$'
if grep -q "$PHKEY" "$S/proxy.log"; then fail "posthog key absent from proxy.log"; else pass "posthog key absent from proxy.log"; fi

# Discord: named webhooks in one record, tier C (no prompt), the secret only ever in the upstream path.
HOOKTOKEN=REALFAKEhook0000000000000000000000
printf '{"prOpened":"https://discord.com/api/webhooks/123456789012345678/%s","agentDone":"https://discord.com/api/webhooks/223456789012345678/%s"}' \
    "$HOOKTOKEN" "$HOOKTOKEN" | "$BIN" secret add discord --profile discord --exec /usr/bin/curl >/dev/null || fail "discord secret add"
dc() { # method, path
    DEVLOGIN_NO_PROMPT=1 DEVLOGIN_DEBUG_PROMPT=deny "$BIN" exec discord -- -s -o /dev/null -w '%{http_code}' --unix-socket "$S/discord.sock" \
        -X "$1" --variable %KEYLING_DISCORD --expand-header 'Authorization: Bearer {{KEYLING_DISCORD}}' \
        -H 'Content-Type: application/json' --data '{"content":"hi"}' "http://localhost$2" 2>&1
}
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

# myapi over a loopback TCP port: curl stands in for the myapi CLI, with MYAPI_BASE_URL and MYAPI_API_KEY.
APIKEY=REALFAKEmyapikey0000
echo "$APIKEY" | "$BIN" secret add myapi-prod --profile myapi --exec /usr/bin/curl --upstream api.example.com >/dev/null || fail "myapi secret add"
api() { # method, path, [extra curl args…]
    local method=$1 path=$2
    shift 2
    "$BIN" exec myapi-prod -- -s -o /dev/null -w '%{http_code}' -X "$method" --variable %MYAPI_BASE_URL --variable %MYAPI_API_KEY \
        --expand-url "{{MYAPI_BASE_URL}}$path" --expand-header 'Authorization: Bearer {{MYAPI_API_KEY}}' "$@" 2>&1
}
expect "myapi: read through the TCP port" "$(api GET /api/me)" '^200$'
expect "…upstream got the real key as Bearer" "$(tail -1 "$T/upstream.log")" "\"Authorization\": \"Bearer $APIKEY\""
expect "…at the record's host" "$(tail -1 "$T/upstream.log")" '"Host": "api.example.com"'
expect "myapi: the API spec" "$(api GET /openapi.json)" '^200$'
out=$("$BIN" exec myapi-prod -- -s -o /dev/null -w '%{http_code}' --variable %MYAPI_BASE_URL --expand-url '{{MYAPI_BASE_URL}}/openapi.json' 2>&1)
expect "myapi: the spec without a key, as the CLI fetches it" "$out" '^200$'
if grep -q Authorization <<<"$(tail -1 "$T/upstream.log")"; then fail "…and it goes upstream without one"; else pass "…and it goes upstream without one"; fi
expect "myapi: anything else without the capability is refused" \
    "$("$BIN" exec myapi-prod -- -s -o /dev/null -w '%{http_code}' --variable %MYAPI_BASE_URL --expand-url '{{MYAPI_BASE_URL}}/api/me' 2>&1)" '^403$'
expect "myapi prod: write" "$(api PUT /api/orders/1)" '^200$'
expect "myapi prod: settings write refused" "$(api POST /api/settings -H 'Content-Type: application/json' --data '{}')" '^403$'
expect "myapi: OAuth refused" "$(api POST /oauth/token)" '^403$'
expect "myapi prod: delete asks for Touch ID" "$(api DELETE /api/orders/abc)" '^200$'
expect "…and is refused in the background" "$(DEVLOGIN_NO_PROMPT=1 api DELETE /api/orders/abc)" '^403$'
expect "myapi: a Host that is not loopback refused" "$(api GET /api/me -H 'Host: api.example.com')" '^400$'
out=$("$BIN" exec myapi-prod -- --env dev 2>&1)
expect "myapi: --env refused before the program starts" "$out" 'off under Keyling'
# One curl, two requests: the first prints (unbuffered, on stderr) what its environment holds, the second keeps the session open.
"$BIN" exec myapi-prod -- -s --variable %MYAPI_BASE_URL --variable %MYAPI_API_KEY --expand-header 'Authorization: Bearer {{MYAPI_API_KEY}}' \
    --expand-write-out '%{stderr}{{MYAPI_API_KEY}} {{MYAPI_BASE_URL}}\n' -o /dev/null --expand-url "{{MYAPI_BASE_URL}}/api/me" \
    -o /dev/null --expand-url "{{MYAPI_BASE_URL}}/api/slow" >/dev/null 2>"$T/myapi-env" &
SLOW=$!
sleep 0.8
read -r APICAP APIURL < <(grep dlcap_ "$T/myapi-env")
expect "myapi: the program holds only a capability and the loopback URL" "$APICAP $APIURL" '^dlcap_[0-9a-f]{64} http://127\.0\.0\.1:4[0-8][0-9]{3}$'
out=$(/usr/bin/curl -s -H "Authorization: Bearer $APICAP" "$APIURL/api/me" 2>&1)
expect "myapi: a stolen capability from another process is refused while the session runs" "$out" 'does not come from a myapi session'
wait "$SLOW"
if grep -q "$APIKEY" "$S/proxy.log"; then fail "myapi key absent from proxy.log"; else pass "myapi key absent from proxy.log"; fi

# web-app: curl stands in for webpack's /api proxy, which forwards the browser's headers.
UITOKEN=REALFAKEuitoken0000
echo "Bearer $UITOKEN" | "$BIN" secret add web-app-me --profile web-app --exec /usr/bin/curl --upstream api.example.org >/dev/null \
    || fail "web-app secret add"
ui() { # path, [extra curl args…]
    local path=$1
    shift
    "$BIN" exec web-app-me -- -s -o /dev/null -w '%{http_code}' --variable %API_PROXY_TARGET --expand-url "{{API_PROXY_TARGET}}$path" \
        -H "Host: ${UIHOST:-localhost:3000}" -H 'Authorization: Bearer keyling' "$@" 2>&1
}
expect "web-app: same-origin request gets the stored token" "$(ui /api/me -H 'Sec-Fetch-Site: same-origin' -H 'Origin: http://localhost:3000')" '^200$'
expect "…injected as stored" "$(tail -1 "$T/upstream.log")" "\"Authorization\": \"Bearer $UITOKEN\""
expect "…at the record's host" "$(tail -1 "$T/upstream.log")" '"Host": "api.example.org"'
expect "web-app: cross-site refused" "$(ui /api/me -H 'Sec-Fetch-Site: cross-site')" '^403$'
expect "web-app: another origin refused" "$(ui /api/me -H 'Origin: http://localhost:4000')" '^403$'
expect "web-app: a rebinding Host refused" "$(UIHOST=evil.example.com:3000 ui /api/me)" '^400$'
UITARGET=$("$BIN" exec web-app-me -- -s -o /dev/null --variable %API_PROXY_TARGET --expand-write-out '{{API_PROXY_TARGET}}' http://127.0.0.1:1/ 2>/dev/null)
out=$(/usr/bin/curl -s -H 'Host: localhost:3000' "$UITARGET/api/me" 2>&1)
expect "web-app: a process without a session is refused" "$out" 'does not come from a web-app session'

# The myapi wrapper picks the secret by profile, with a stub in place of keyling.
printf '#!/bin/bash\necho "$*"\n' >"$T/bin/keyling-args" && chmod 755 "$T/bin/keyling-args"
mkdir -p "$T/home/Library/Application Support/com.example.my-cli"
echo '{"default_profile":"team","profiles":{}}' >"$T/home/Library/Application Support/com.example.my-cli/config.json"
w() { HOME=$T/home KEYLING=$T/bin/keyling-args scripts/myapi-wrapper.sh "$@" 2>&1; }
expect "wrapper: --profile picks the secret and is not passed on" "$(w --profile dev orders list)" '^exec myapi-dev -- orders list$'
expect "wrapper: --profile=x too" "$(w orders --profile=dev list)" '^exec myapi-dev -- orders list$'
expect "wrapper: then MYAPI_PROFILE" "$(MYAPI_PROFILE=alt w orders list)" '^exec myapi-alt -- orders list$'
expect "wrapper: then the CLI's default" "$(w orders list)" '^exec myapi-team -- orders list$'
expect "wrapper: auth login refused with a hint" "$(w auth login)" 'keyling secret add myapi-team --profile myapi'
expect "wrapper: odd profile names refused" "$(w --profile '../x' orders list)" 'lowercase letters'

if grep -qE "REALFAKE|$CAP" "$S/proxy.log"; then fail "proxy.log holds no token or capability"; else pass "proxy.log holds no token or capability"; fi
if grep -q "Set-Cookie" <<<"$("$BIN" exec gh -- api -i user 2>&1)"; then fail "Set-Cookie stripped"; else pass "Set-Cookie stripped"; fi

echo
[[ $fails -eq 0 ]] && echo "all passed" || echo "$fails failed"
exit $((fails > 0))
