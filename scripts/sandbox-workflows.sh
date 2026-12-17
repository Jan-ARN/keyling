#!/bin/bash
# Runs everyday agent workflows the way Claude Code does with the sandbox on: each command goes
# through the delete-guard hook, then through keyling-shell with the pass the hook handed out.
# Works in a throwaway repo inside a temporary code folder in your home folder, with a debug
# build in harness mode (its own support folder; a popup counts as refused). Prints one line per
# step: the hook's verdict (free, silent pass, popup, refused) and whether the step worked.
#   scripts/sandbox-workflows.sh [--slow]   --slow also runs swift test, bun and a simulator boot
# Run it in your own terminal: sandboxes can't nest.
set -uo pipefail
cd "$(dirname "$0")/.."
if [[ ${KEYLING_SANDBOX:-} == 1 ]]; then echo "run this outside Keyling's sandbox" >&2; exit 1; fi
SLOW=0; [[ ${1:-} == --slow ]] && SLOW=1

swift build >/dev/null || exit 1
KEYLING=$PWD/.build/debug/Keyling
NAME=.keyling-workflows-$$
ROOT=$HOME/$NAME
CODE=$ROOT/code
REPO=$CODE/app
BIN=$ROOT/bin
export KEYLING_DEBUG_FAKE_TOKEN=workflows KEYLING_DEBUG_SUPPORT_DIR=$ROOT/support KEYLING_DEBUG_PROMPT=deny
export CLAUDE_CODE_SHELL_PREFIX=$BIN/keyling-shell
mkdir -p "$CODE" "$BIN" "$KEYLING_DEBUG_SUPPORT_DIR"
[[ -n ${KEEP:-} ]] || trap 'chmod -R u+w "$ROOT" 2>/dev/null; rm -rf "$ROOT"' EXIT
ln -s "$KEYLING" "$BIN/keyling-shell"
echo "[\"$NAME/code\"]" > "$KEYLING_DEBUG_SUPPORT_DIR/code-folders.json"
LOG=$KEYLING_DEBUG_SUPPORT_DIR/delete-guard.log
FAILED=0

# step <name> <dir> <command> [check]: the check runs unsandboxed in <dir> after a successful run.
# refused <name> <dir> <command> <check>: a known limit. The sandbox must refuse it and the check must still hold.
refused() { EXPECT_REFUSAL=1 step "$@"; }
step() {
    local name=$1 dir=$2 command=$3 check=${4:-true}
    local json before verdict output hook run quoted rc
    json=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]},"cwd":sys.argv[2]}))' "$command" "$dir")
    before=$(grep -c '^=== ' "$LOG" 2>/dev/null)
    output=$(printf '%s' "$json" | "$KEYLING" delete-guard 2>"$ROOT/hook.err"); hook=$?
    verdict=$(grep '^=== ' "$LOG" 2>/dev/null | tail -n +$(( ${before:-0} + 1 )) | tail -1 | sed 's/^=== [^ ]* //')
    verdict=${verdict:--}
    if [[ $hook == 2 ]]; then
        grep -q "did not approve" "$ROOT/hook.err" && verdict=popup || verdict="refused by hook"
        if [[ -n ${EXPECT_REFUSAL:-} && $verdict != popup ]] && (cd "$dir" && eval "$check") >/dev/null 2>&1; then
            printf '%-44s %-16s %s\n' "$name" "$verdict" "refused: known limit"
            return
        fi
        printf '%-44s %-16s %s\n' "$name" "$verdict" "FAIL: $(head -c 160 "$ROOT/hook.err" | tr '\n' ' ')"
        FAILED=$((FAILED + 1)); return
    fi
    run=$command
    if [[ -n $output ]]; then
        run=$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["hookSpecificOutput"]["updatedInput"]["command"], end="")')
    fi
    quoted=${run//\'/\'\\\'\'}
    (cd "$dir" && "$BIN/keyling-shell" "eval '$quoted' < /dev/null") >"$ROOT/out" 2>&1; rc=$?
    if [[ -n ${EXPECT_REFUSAL:-} ]]; then
        if [[ $rc != 0 ]] && grep -qiE "operation not permitted|permission to save" "$ROOT/out" && (cd "$dir" && eval "$check") >/dev/null 2>&1; then
            printf '%-44s %-16s %s\n' "$name" "$verdict" "refused: known limit"
        else
            printf '%-44s %-16s %s\n' "$name" "$verdict" "FAIL: not refused (exit $rc)"
            FAILED=$((FAILED + 1))
        fi
        return
    fi
    if [[ $rc == 0 ]] && (cd "$dir" && eval "$check") >/dev/null 2>&1; then
        printf '%-44s %-16s %s\n' "$name" "$verdict" "pass"
    else
        printf '%-44s %-16s %s\n' "$name" "$verdict" "FAIL (exit $rc): $(tail -c 200 "$ROOT/out" | tr '\n' ' ')"
        FAILED=$((FAILED + 1))
    fi
}

have() { command -v "$1" >/dev/null 2>&1; }

mkdir -p "$REPO/src" && cd "$REPO" || exit 1
git init -q -b main && git config user.name t && git config user.email t@t && git config commit.gpgsign false
printf 'a\nb\nc\n' > src/a.rs; printf 'dist/\nnode_modules/\n.build/\n' > .gitignore
git add -A && git commit -qm one && cd - >/dev/null || exit 1

echo "Step                                         Hook             Result"
step "git checkout -b / commit"                  "$REPO" "git checkout -b feature && git commit -q --allow-empty -m wip"
step "git switch"                                "$REPO" "git switch main"
(cd "$REPO" && git checkout -qb side && echo side > src/side.rs && git add -A && git commit -qm side && git checkout -q main)
step "git merge"                                 "$REPO" "git merge -q --no-edit side" "test -f src/side.rs"
(cd "$REPO" && git checkout -qb rb HEAD~1 && echo r > src/r.rs && git add -A && git commit -qm r && git checkout -q main)
step "git rebase"                                "$REPO" "git checkout -q rb && git rebase -q main && git checkout -q main" "git merge-base --is-ancestor main rb"
echo changed >> "$REPO/src/a.rs"
step "git stash / stash pop"                     "$REPO" "git stash -q && git stash pop -q" "grep -q changed src/a.rs"
(cd "$REPO" && git checkout -q src/a.rs)
echo new > "$REPO/src/new.rs"
step "git stash -u / stash pop"                  "$REPO" "git stash -q -u && git stash pop -q" "test -f src/new.rs"
rm "$REPO/src/new.rs"
step "git switch, then another program"         "$REPO" "git switch -q side && touch built.txt" "test -f built.txt"
(cd "$REPO" && git switch -q main)
step "mv a file inside the repo"                 "$REPO" "mv src/side.rs src/side2.rs" "test -f src/side2.rs && test ! -e src/side.rs"
(cd "$REPO" && git checkout -q -- . && rm -f src/side2.rs built.txt)
step "make build output"                        "$REPO" "mkdir -p dist out && echo 1 > dist/x.js && echo 2 > out/y.o"
step "git clean -fdx of that output"             "$REPO" "git clean -fdxq" "test ! -e out && test ! -e dist"
refused "make and clean in one call"             "$REPO" "mkdir -p out && echo 2 > out/y.o && git clean -fdxq" "test -e out/y.o"
step "git clean -fdx, after a split"             "$REPO" "git clean -fdxq" "test ! -e out"
step "git worktree add (.claude/worktrees)"      "$REPO" "git worktree add -q .claude/worktrees/w1 -b w1" "test -d .claude/worktrees/w1"
step "git worktree remove (.claude/worktrees)"   "$REPO" "git worktree remove .claude/worktrees/w1" "test ! -e .claude/worktrees/w1"
step "git worktree add (sibling)"                "$REPO" "git worktree add -q ../app-wt -b wt" "test -d ../app-wt"
step "git worktree remove (sibling)"             "$REPO" "git worktree remove ../app-wt" "test ! -e ../app-wt"
step "rm a tracked unchanged file"               "$REPO" "rm src/side.rs" "test ! -e src/side.rs"
(cd "$REPO" && git checkout -q src/side.rs)
step "make a scratch file"                      "$REPO" "echo x > notes-scratch.md"
step "rm the scratch file (next call)"           "$REPO" "rm notes-scratch.md" "test ! -e notes-scratch.md"
refused "make and rm a file in one call"         "$REPO" "echo x > notes-scratch.md && rm notes-scratch.md" "test -e notes-scratch.md"
(cd "$REPO" && rm notes-scratch.md)
step "sed -i on a tracked file"                  "$REPO" "sed -i '' s/b/B/ src/a.rs" "grep -q B src/a.rs"
step "sed -i again (now uncommitted)"            "$REPO" "sed -i '' s/B/BB/ src/a.rs" "grep -q BB src/a.rs"
(cd "$REPO" && git checkout -q src/a.rs)
refused "perl -pi on a tracked file"             "$REPO" "perl -pi -e s/b/B/ src/a.rs" "grep -q '^b$' src/a.rs"
refused "atomic save (temp + rename over)"       "$REPO" "printf 'new\n' > src/.a.rs.swp1 && mv src/.a.rs.swp1 src/a.rs" "grep -q b src/a.rs"
rm -f "$REPO/src/.a.rs.swp1"
step "overwrite a file in place"                 "$REPO" "printf 'a\nB\nc\n' > src/a.rs" "grep -q B src/a.rs"
(cd "$REPO" && git checkout -q src/a.rs)
step "python temp files (in TMPDIR)"             "$REPO" "python3 -c 'import os,tempfile; d=tempfile.mkdtemp(); open(d+\"/t\",\"w\").write(\"x\"); os.remove(d+\"/t\"); os.rmdir(d)'"
refused "python temp folder inside the repo"     "$REPO" "python3 -c 'import os,tempfile; d=tempfile.mkdtemp(dir=\".\"); open(d+\"/t\",\"w\").write(\"x\"); os.remove(d+\"/t\")'"
rm -rf "$REPO"/tmp*
refused "node deletes the folder it generated"   "$REPO" "node -e 'const fs=require(\"fs\"); fs.mkdirSync(\"gen\",{recursive:true}); fs.writeFileSync(\"gen/a.json\",\"1\"); fs.rmSync(\"gen\",{recursive:true})'" "test -e gen/a.json"
echo '["gen"]' > "$KEYLING_DEBUG_SUPPORT_DIR/sandbox-allowed.json"
step "same, after keyling sandbox allow gen"     "$REPO" "node -e 'const fs=require(\"fs\"); fs.mkdirSync(\"gen\",{recursive:true}); fs.writeFileSync(\"gen/a.json\",\"1\"); fs.rmSync(\"gen\",{recursive:true})'" "test ! -e gen"
rm "$KEYLING_DEBUG_SUPPORT_DIR/sandbox-allowed.json"

if [[ -x $HOME/.local/bin/biome ]]; then
    printf 'let  a = 1;;\n' > "$REPO/src/fmt.js"
    step "biome lint --write"                    "$REPO" "$HOME/.local/bin/biome lint --write src/fmt.js >/dev/null 2>&1; true" "test -f src/fmt.js"
    step "biome format --write"                  "$REPO" "$HOME/.local/bin/biome format --write src/fmt.js" "! grep -q 'let  a' src/fmt.js"
fi
if have swift && swift format --version >/dev/null 2>&1; then
    printf 'let  a = 1\n' > "$REPO/src/fmt.swift"
    refused "swift format -i (saves by renaming)" "$REPO" "swift format -i src/fmt.swift" "grep -q 'let  a' src/fmt.swift"
    step "swift format to stdout, written back"  "$REPO" "swift format src/fmt.swift > \$TMPDIR/f.swift && cat \$TMPDIR/f.swift > src/fmt.swift" "grep -q '^let a = 1' src/fmt.swift"
fi
if have npm; then
    printf '{"name":"app","version":"1.0.0","private":true,"dependencies":{"is-number":"7.0.0"},"scripts":{"build":"node -e \\"const fs=require(%s);fs.rmSync(%s,{recursive:true,force:true});fs.mkdirSync(%s);fs.writeFileSync(%s,%s)\\""}}\n' \
        "'fs'" "'dist'" "'dist'" "'dist/x.js'" "'1'" > "$REPO/package.json"
    (cd "$REPO" && git add package.json && git commit -qm npm)
    step "npm install"                           "$REPO" "npm install --no-audit --no-fund --silent" "test -d node_modules/is-number"
    step "npm run build (twice)"                 "$REPO" "npm run -s build && npm run -s build" "test -f dist/x.js"
    step "rm -rf node_modules"                   "$REPO" "rm -rf node_modules" "test ! -e node_modules"
fi
if [[ $SLOW == 1 ]] && have bun; then
    step "bun install"                           "$REPO" "bun install --silent" "test -d node_modules/is-number"
fi

if have swift; then
    mkdir -p "$CODE/pkg"
    (cd "$CODE/pkg" && swift package init --type library --name Pkg >/dev/null 2>&1 && git init -q && git add -A && git -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm one)
    refused "swift build (no flag: nested sandbox)" "$CODE/pkg" "swift build -q"
    step "swift build --disable-sandbox"         "$CODE/pkg" "swift build -q --disable-sandbox"
    [[ $SLOW == 1 ]] && step "swift test --disable-sandbox" "$CODE/pkg" "swift test -q --disable-sandbox"
    step "rm -rf .build"                         "$CODE/pkg" "rm -rf .build" "test ! -e .build"
fi
if have xcodebuild && xcodebuild -version >/dev/null 2>&1; then
    step "xcodebuild -showdestinations"          "$CODE/pkg" "xcodebuild -showdestinations -scheme Pkg -quiet >/dev/null"
    step "simctl list"                           "$REPO" "xcrun simctl list devices >/dev/null"
    if [[ $SLOW == 1 ]]; then
        runtime=$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; r=[x for x in json.load(sys.stdin)["runtimes"] if x["isAvailable"] and x["platform"]=="iOS"]; print(r[-1]["identifier"] if r else "")')
        if [[ -n $runtime ]]; then
            udid=$(xcrun simctl create keyling-workflows com.apple.CoreSimulator.SimDeviceType.iPhone-16 "$runtime" 2>/dev/null)
            [[ -n $udid ]] && step "simctl boot / shutdown"  "$REPO" "xcrun simctl boot $udid && xcrun simctl shutdown $udid"
            [[ -n $udid ]] && xcrun simctl delete "$udid"
        fi
    fi
fi
if have gh; then
    step "gh through the proxy (gh api)"         "$REPO" "gh api rate_limit --jq .rate.limit"
fi

echo
echo "$FAILED failed. Hook decisions: $LOG (removed on exit)"
[[ $FAILED == 0 ]]
