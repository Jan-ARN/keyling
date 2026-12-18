#!/bin/bash
# Builds build/Keyling.app. `./build.sh install` also copies it to ~/Applications, links the CLI
# to ~/.local/bin/keyling (and updates ~/.local/bin/devlogin where an install from before the
# rename made it), and replaces the old ~/Applications/DevLogin.app.
#
# `./build.sh update --pid <app pid> --expect <commit> [--source <checkout>]` is what Keyling's
# "Update and Restart" runs (Updater.swift): it builds only that exact commit (in the checkout or in
# a temporary worktree of it), prints `::stage` / `::progress` lines for the app's progress bar, and
# leaves a detached step that swaps the app in once Keyling has quit.
#
# `./build.sh install-prebuilt --pid <pid> --expect <commit> --zip <path> --sha256 <hex> [--source <checkout>]`
# installs a release's CI build instead of building it: run from a checkout at that release, it
# checks the zip and the app inside, signs it with the local signing identity and swaps it in like `update`.
#
# `./build.sh bundle` builds and assembles build/Keyling.app without signing it (release.yml).
#
# `./build.sh dmg` builds the same unsigned bundle and hands it to scripts/dmg.sh, which signs it with a
# Developer ID Application identity, notarizes it and wraps it in a notarized DMG (docs/maintainers.md).
set -euo pipefail
cd "$(dirname "$0")"

usage() {
    cat >&2 <<'USAGE'
usage: ./build.sh [build | install | bundle | dmg]
  build     build/Keyling.app, signed (the default)
  install   build, sign, install in ~/Applications and link the CLI into ~/.local/bin
  bundle    build/Keyling.app, not signed
  dmg       build/Keyling-<version>.dmg, signed with a Developer ID Application identity and notarized

  KEYLING_SIGN_IDENTITY   SHA-1 of your Apple Development signing identity (build, install),
                          or of a Developer ID Application identity (dmg)
  KEYLING_NOTARY_PROFILE  notarytool keychain profile (dmg, default keyling-notary)
  KEYLING_SIGN_KEYCHAIN   keychain holding its key (default ~/Library/Keychains/signing.keychain-db)

To build and test without a signing identity: swift build --build-tests && scripts/test.sh
USAGE
    exit 64
}
# Before anything else, so a wrong call never builds or touches the signing keychain.
MODE=build PID= EXPECT= SOURCE= ZIP= SHA256=
case "${1:-}" in
    "" | build) [[ $# -le 1 ]] || usage ;;
    install) MODE=install; [[ $# -eq 1 ]] || usage ;;
    bundle) MODE=bundle; [[ $# -eq 1 ]] || usage ;;
    dmg) MODE=dmg; [[ $# -eq 1 ]] || usage ;;
    update | install-prebuilt)
        MODE=$1
        [[ $MODE == install-prebuilt ]] && MODE=prebuilt
        shift
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --pid) [[ $# -ge 2 ]] || usage; PID=$2; shift 2 ;;
                --expect) [[ $# -ge 2 ]] || usage; EXPECT=$2; shift 2 ;;
                --source) [[ $# -ge 2 && $2 == /* && -d $2 ]] || usage; SOURCE=$2; shift 2 ;;
                --zip) [[ $MODE == prebuilt && $# -ge 2 && $2 == /* && -f $2 ]] || usage; ZIP=$2; shift 2 ;;
                --sha256) [[ $MODE == prebuilt && $# -ge 2 ]] || usage; SHA256=$2; shift 2 ;;
                *) usage ;;
            esac
        done
        [[ $PID =~ ^[1-9][0-9]*$ && $EXPECT =~ ^[0-9a-f]{40}$ ]] || usage
        if [[ $MODE == prebuilt ]]; then [[ -n $ZIP && $SHA256 =~ ^[0-9a-f]{64}$ ]] || usage; fi
        ;;
    *) usage ;;
esac
if [[ ${KEYLING_BUILD_ARGS_ONLY:-} == 1 ]]; then
    if [[ $MODE == prebuilt ]]; then
        printf '%s %s %s %s %s %s\n' "$MODE" "$PID" "$EXPECT" "$SOURCE" "$ZIP" "$SHA256"
    else
        printf '%s %s %s %s\n' "$MODE" "$PID" "$EXPECT" "$SOURCE"
    fi
    exit 0
fi
# update and install-prebuilt report to the app and end in the detached swap.
SWAPS=NO
if [[ $MODE == update || $MODE == prebuilt ]]; then SWAPS=YES; fi

# Signing with a stable identity keeps keychain "Always Allow" grants valid across rebuilds.
# Pinned by SHA-1 (security find-identity -v -p codesigning), because a name could match another
# certificate. KEYLING_SIGN_KEYCHAIN names a keychain of its own for the key (default
# ~/Library/Keychains/signing.keychain-db, if it exists); Keyling locks it again after signing.
IDENTITY="${KEYLING_SIGN_IDENTITY:-}"
SIGNING_KEYCHAIN="${KEYLING_SIGN_KEYCHAIN:-$HOME/Library/Keychains/signing.keychain-db}"
if [[ $MODE == dmg ]]; then
    # Before the build, so a wrong identity fails now and not after it.
    scripts/dmg.sh --check-identity
elif [[ $MODE != bundle && ! $IDENTITY =~ ^[0-9A-Fa-f]{40}$ ]]; then
    cat >&2 <<'MISSING'
Set KEYLING_SIGN_IDENTITY to the SHA-1 of your Apple Development signing identity:
  security find-identity -v -p codesigning
lists your identities; take the 40-hex SHA-1 of one named "Apple Development: …".
To build and test without one: swift build --build-tests && scripts/test.sh
MISSING
    exit 64
fi
# Keychain ACLs, the designated requirement, Accessibility, notifications and the login item are
# bound to this identifier, so it comes from the one Info.plist.
BUNDLE_ID=$(plutil -extract CFBundleIdentifier raw -o - Info.plist) || { printf "Info.plist has no bundle id\n" >&2; exit 1; }
# Agents can write .git/config; git must not run programs named there.
GIT=(git -c core.fsmonitor=false -c core.hooksPath=/dev/null)
# Matches both the old (DevLogin.app/…/devlogin) and the new (Keyling.app/…/keyling) install.
RUNNING='(DevLogin\.app/Contents/MacOS/devlogin|Keyling\.app/Contents/MacOS/keyling)'
LOGS=~/Library/Logs/Keyling
STAGE=~/Applications/Keyling.app.new
SCRATCH=
# Relock the signing keychain however the script ends: while it is unlocked, any process
# running as the same user could sign its own binary with that certificate.
cleanup() {
    if [[ $MODE != bundle && -e $SIGNING_KEYCHAIN ]]; then security lock-keychain "$SIGNING_KEYCHAIN" 2>/dev/null || true; fi
    if [[ -n $SCRATCH ]]; then rm -rf "$SCRATCH"; fi
}
trap cleanup EXIT
# Cancel in the app sends TERM to the whole group; exiting runs the EXIT trap.
trap 'exit 143' TERM INT

if [[ $SWAPS == YES ]]; then
    mkdir -p "$LOGS"
    LOG=$LOGS/update.log
    : >"$LOG"
    chmod 600 "$LOG"
    stage() { printf '::stage %s\n' "$1"; }
    progress() { printf '::progress %s\n' "$1"; }
else
    LOG=$(mktemp -t keyling-build)
    stage() { :; }
    progress() { :; }
fi

# Quiet output: one line per step; the compiler's full log only when something fails.
step() { printf '  %s\n' "$1"; }
replace_step() {
    if [[ -t 1 ]]; then printf '\033[1A\033[2K'; fi
    step "$1"
}
fail() {
    if [[ $SWAPS == YES ]]; then printf '::failed %s\n' "$1"; fi
    printf '\n  ✗ %s\n\n' "$1"
    grep -E "error:" "$LOG" | sed 's/^/    /' | head -20 || true
    printf '\n  Full log: %s\n' "$LOG"
    exit 1
}

# An update builds exactly the commit the user approved, with nothing uncommitted. (A release is
# built in a detached worktree, so the branch is not checked here; the app checks it.)
check_pinned() {
    # core.worktree in .git/config would point git's checks at another folder than the one built.
    [[ $("${GIT[@]}" rev-parse --show-toplevel) == "$(pwd -P)" ]] || fail "git's work tree is not this folder"
    [[ $("${GIT[@]}" rev-parse HEAD) == "$EXPECT" ]] || fail "The checkout moved to another commit. Check for updates again."
    [[ -z $("${GIT[@]}" status --porcelain --untracked-files=all) ]] || fail "The checkout has uncommitted changes"
}

cdhash_of() { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }

# The agent only talks to its own exact build (cdhash), so stop the old one first.
# Builds before the proxy don't know __stop-agent (and would open the app), so ask only newer ones.
stop_agent() {
    for cli in ~/.local/bin/keyling ~/.local/bin/devlogin; do
        if "$cli" help 2>/dev/null | grep -qE "(devlogin|keyling) policy allow"; then
            "$cli" __stop-agent >/dev/null 2>&1 || true
            break
        fi
    done
    sleep 0.3
    pkill -f "$RUNNING __agent" 2>/dev/null || true
}

link_clis() {
    mkdir -p ~/.local/bin
    BIN=~/Applications/Keyling.app/Contents/MacOS/keyling
    ln -sf "$BIN" ~/.local/bin/keyling
    # Claude Code's CLAUDE_CODE_SHELL_PREFIX: the same binary, started under this name, sandboxes each command.
    ln -sf "$BIN" ~/.local/bin/keyling-shell
    # Installs from before the rename have a devlogin link that old scripts call; new ones get none.
    if [[ -L ~/.local/bin/devlogin ]]; then ln -sf "$BIN" ~/.local/bin/devlogin; fi
    # The gh wrapper is written by hand; point it at the new binary only if it is ours.
    GH_WRAPPER=~/.local/bin/gh
    if [[ -f $GH_WRAPPER && ! -L $GH_WRAPPER ]] \
        && grep -qE "(DevLogin|Keyling)\.app/Contents/MacOS/(devlogin|keyling) exec gh --" "$GH_WRAPPER"; then
        printf '%s\n' '#!/bin/sh' \
            '# gh through Keyling: the token stays behind Touch ID and only reaches the pinned gh binary.' \
            "exec $BIN exec gh -- \"\$@\"" >"$GH_WRAPPER.new"
        chmod 755 "$GH_WRAPPER.new"
        mv -f "$GH_WRAPPER.new" "$GH_WRAPPER"
        step "✓ gh wrapper points at the new build"
    fi
}

# What the relaunched app reads once to say whether the swap worked.
write_result() {
    printf 'status=%s\ncommit=%s\nsummary=%s\nlog=%s\n' "$1" "$EXPECT" "${2:-}" "$LOGS/update-swap.log" >"$LOGS/update-result.new" \
        && mv -f "$LOGS/update-result.new" "$LOGS/update-result"
}

# Runs detached after the foreground script exits: waits for the app to quit, checks the staged
# build is still the one this script signed, swaps it in, relaunches. Any failure keeps or restores
# the old app and relaunches that.
swap_in() {
    set +e
    local app=~/Applications/Keyling.app backup=~/Applications/Keyling.app.old
    printf '%s  update to %s\n' "$(date)" "$EXPECT"
    for _ in $(seq 600); do kill -0 "$PID" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$PID" 2>/dev/null; then
        write_result failed "Keyling did not quit, so nothing was installed."
        rm -rf "$STAGE"
        return
    fi
    if ! codesign --verify --strict "$STAGE" || [[ $(cdhash_of "$STAGE") != "$CDHASH" ]]; then
        write_result failed "The new build was changed after it was signed, so nothing was installed."
        rm -rf "$STAGE"
        /usr/bin/open "$app"
        return
    fi
    stop_agent
    rm -rf "$backup"
    if [[ -e $app ]] && ! mv "$app" "$backup"; then
        write_result failed "The old Keyling could not be moved aside, so nothing was installed."
        rm -rf "$STAGE"
        /usr/bin/open "$app"
        return
    fi
    if ! mv "$STAGE" "$app"; then
        mv "$backup" "$app"
        write_result failed "The new Keyling could not be moved into place. The old one is back."
        /usr/bin/open "$app"
        return
    fi
    link_clis
    rm -rf "$backup" ~/Applications/DevLogin.app
    write_result ok
    /usr/bin/open "$app"
}

if [[ $SWAPS == YES ]] && "${GIT[@]}" config --local --includes --get-regexp '^filter\.' >/dev/null 2>&1; then
    # git would run a filter command named in the checkout's own config, which agents can write.
    fail "The checkout's git config sets a filter. Remove it, then update again."
fi
COMMIT=$("${GIT[@]}" rev-parse HEAD 2>/dev/null || true)
COMMIT_DATE=$("${GIT[@]}" log -1 --format=%cI 2>/dev/null || true)
BRANCH=$("${GIT[@]}" symbolic-ref --short -q HEAD 2>/dev/null || true)
DIRTY=NO
if [[ -n $("${GIT[@]}" status --porcelain --untracked-files=all 2>/dev/null || true) ]]; then DIRTY=YES; fi
# A release build is named by its tag; anything else is "dev" on top of the release it contains.
VERSION_TAG=$("${GIT[@]}" describe --tags --exact-match --match 'v[0-9]*' HEAD 2>/dev/null || true)
if [[ ! $VERSION_TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ || $DIRTY == YES ]]; then VERSION_TAG=; fi
BASE_TAG=$("${GIT[@]}" describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null || true)
if [[ ! $BASE_TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then BASE_TAG=; fi

printf '\n  Keyling\n\n'
START=$SECONDS
plist_get() { plutil -extract "$2" raw -o - "$1/Contents/Info.plist" 2>/dev/null || true; }

if [[ $MODE == prebuilt ]]; then
    check_pinned
    # The app checked the download already; this checks it again, from the zip, in a folder of its own.
    stage verifying
    step "Checking the download…"
    [[ $(shasum -a 256 "$ZIP" | cut -d' ' -f1) == "$SHA256" ]] || fail "The download does not match its checksum"
    SCRATCH=$(mktemp -d -t keyling-prebuilt)
    ditto -x -k "$ZIP" "$SCRATCH/unpacked" >>"$LOG" 2>&1 || fail "Could not unpack the download"
    APP=$SCRATCH/unpacked/Keyling.app
    [[ $(/bin/ls -A "$SCRATCH/unpacked") == Keyling.app && -d $APP && ! -L $APP ]] || fail "The download does not hold just Keyling.app"
    [[ -z $(find "$APP" -type l -print -quit) ]] || fail "The download holds a symbolic link"
    [[ -f $APP/Contents/MacOS/keyling && ! -L $APP/Contents/MacOS/keyling ]] || fail "The download has no keyling binary"
    [[ $(plist_get "$APP" CFBundleIdentifier) == "$BUNDLE_ID" ]] || fail "The download is not Keyling"
    [[ $(plist_get "$APP" KeylingCommit) == "$EXPECT" ]] || fail "The download was built from another commit"
    [[ -n $VERSION_TAG && $(plist_get "$APP" KeylingVersion) == "$VERSION_TAG" ]] || fail "The download is not stamped as this release"
    [[ $(plist_get "$APP" KeylingDirty) == false ]] || fail "The download was built from uncommitted changes"
    # CI cannot know where the local checkout is; the local signature seals the corrected path.
    plutil -replace KeylingSource -string "${SOURCE:-$(pwd -P)}" "$APP/Contents/Info.plist" || fail "Could not stamp the source folder"
    xattr -cr "$APP"
    replace_step "✓ Download checked"
else
    # A CI bundle leaves the source empty (the app then assumes <first code folder>/keyling); install-prebuilt sets it.
    SOURCE_STAMP=${SOURCE:-$(pwd -P)}
    if [[ $MODE == bundle || $MODE == dmg ]]; then SOURCE_STAMP=; fi
    # A download must be exactly a commit.
    if [[ $MODE == dmg && $DIRTY == YES ]]; then fail "Commit or stash your changes first: a DMG is built from a clean checkout"; fi
    PRODUCTS=.build/release
    SWIFT_ARGS=(-c release)
    if [[ -n ${KEYLING_SANDBOX:-} ]]; then SWIFT_ARGS+=(--disable-sandbox); fi
    if [[ $MODE == update ]]; then
        check_pinned
        # A fresh build folder: .build in the checkout is writable by agents, and its objects
        # would be linked in without showing up in the commit list.
        SCRATCH=$(mktemp -d -t keyling-update)
        PRODUCTS=$SCRATCH/release
        SWIFT_ARGS+=(--scratch-path "$SCRATCH")
    fi
    # SwiftPM compiles the living field's shader with it; without it the build fails deep in the log.
    xcrun metal --version >/dev/null 2>&1 \
        || fail "The Metal Toolchain is missing. Install it once with: xcodebuild -downloadComponent MetalToolchain"
    stage building
    step "Building…"
    if [[ $MODE == update ]]; then
        # Streamed, so the app can show swift's [n/m] lines as progress.
        swift build "${SWIFT_ARGS[@]}" 2>&1 | tee -a "$LOG" || fail "Build failed"
        check_pinned
    else
        swift build "${SWIFT_ARGS[@]}" >"$LOG" 2>&1 || fail "Build failed"
    fi
    replace_step "✓ Built ($((SECONDS - START)) s)"
    APP=build/Keyling.app
    rm -rf "$APP" build/DevLogin.app
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    cp "$PRODUCTS/keyling" "$APP/Contents/MacOS/"
    # The field's shader, from SwiftPM's resource bundle; the app loads it as its default library.
    METALLIB=$PRODUCTS/keyling_Keyling.bundle/Contents/Resources/default.metallib
    [[ -f $METALLIB ]] || METALLIB=$PRODUCTS/keyling_Keyling.bundle/default.metallib
    cp "$METALLIB" "$APP/Contents/Resources/" 2>>"$LOG" || fail "The build has no field shader (default.metallib)"
    rm -rf build/AppIcon.iconset
    "$PRODUCTS/keyling" __render-icon build/AppIcon.iconset >>"$LOG" 2>&1 || fail "Icon failed"
    iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns" >>"$LOG" 2>&1 \
        || python3 -I scripts/pack-icns.py build/AppIcon.iconset "$APP/Contents/Resources/AppIcon.icns" >>"$LOG" 2>&1 \
        || fail "Icon failed"
    cp Info.plist "$APP/Contents/"
    # Before signing: the signature seals Info.plist. Read by BuildStamp (Updater.swift).
    PLIST=$APP/Contents/Info.plist
    plutil -insert KeylingCommit -string "$COMMIT" "$PLIST" \
        && plutil -insert KeylingCommitDate -string "$COMMIT_DATE" "$PLIST" \
        && plutil -insert KeylingBranch -string "$BRANCH" "$PLIST" \
        && plutil -insert KeylingDirty -bool "$DIRTY" "$PLIST" \
        && plutil -insert KeylingBuiltAt -string "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$PLIST" \
        && plutil -insert KeylingSource -string "$SOURCE_STAMP" "$PLIST" \
        && plutil -insert KeylingVersion -string "${VERSION_TAG:-dev ${COMMIT:0:7}}" "$PLIST" \
        && plutil -insert KeylingBaseVersion -string "$BASE_TAG" "$PLIST" \
        || fail "Could not stamp the version"
    if [[ -n $VERSION_TAG ]]; then plutil -replace CFBundleShortVersionString -string "${VERSION_TAG#v}" "$PLIST"; fi
fi
if [[ $MODE == dmg ]]; then
    step "✓ $APP built; signing and notarizing (a few minutes per upload)…"
    scripts/dmg.sh "$APP" "build/Keyling-${VERSION_TAG:-${COMMIT:0:7}}.dmg"
    rm -f "$LOG"
    exit 0
fi
if [[ $MODE == bundle ]]; then
    step "✓ $APP, not signed"
    printf '\n'
    rm -f "$LOG"
    exit 0
fi
if [[ $MODE == update ]]; then progress 0.85; fi
# Hardened runtime: blocks DYLD_INSERT_LIBRARIES and unsigned code from being loaded into the app,
# which holds keychain access and the Accessibility permission.
stage signing
step "Signing… (asks to unlock the signing keychain, then to use the key: choose Always Allow there)"
codesign --force --options runtime --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP" >>"$LOG" 2>&1 || fail "Signing failed (wrong password, or the prompt was cancelled)"
CDHASH=$(cdhash_of "$APP")
replace_step "✓ Signed"

if [[ $MODE == install ]]; then
    stop_agent
    # The new agent only talks to its own build, so a running old app would lose it. Quit the
    # app and reopen the new one afterwards.
    APP_WAS_RUNNING=0
    if pgrep -qf "$RUNNING$"; then
        APP_WAS_RUNNING=1
        osascript -e "quit app id \"$BUNDLE_ID\"" 2>/dev/null || true
        for _ in $(seq 20); do pgrep -qf "$RUNNING$" || break; sleep 0.2; done
        pkill -f "$RUNNING$" 2>/dev/null || true
    fi
    mkdir -p ~/Applications
    rm -rf ~/Applications/Keyling.app ~/Applications/DevLogin.app
    cp -R "$APP" ~/Applications/
    link_clis
    # Leave one copy only, so Spotlight and Launchpad don't show a second Keyling.
    rm -rf "$APP"
    step "✓ Installed in ~/Applications"
    if [[ $APP_WAS_RUNNING == 1 ]]; then open ~/Applications/Keyling.app; step "✓ Keyling restarted"; fi
    printf '\n'
    rm -f "$LOG"
elif [[ $SWAPS == YES ]]; then
    stage installing
    step "Installing…"
    mkdir -p ~/Applications
    rm -rf "$STAGE"
    cp -R "$APP" "$STAGE" >>"$LOG" 2>&1 || fail "Could not copy the new build to ~/Applications"
    rm -rf "$APP"
    rm -f "$LOGS/update-result"
    # Its own output, and HUP and PIPE ignored: the app reading this script's output quits next.
    (
        trap - EXIT
        trap '' HUP PIPE
        swap_in
    ) >>"$LOGS/update-swap.log" 2>&1 </dev/null &
    disown
    progress 0.97
    stage restarting
    replace_step "✓ Ready to restart"
    printf '::ready\n'
fi
