#!/bin/bash
# Builds build/Keyling.app. `./build.sh install` also copies it to ~/Applications, links the CLI
# to ~/.local/bin/keyling (and ~/.local/bin/devlogin for old scripts), and replaces the old
# ~/Applications/DevLogin.app.
set -euo pipefail
cd "$(dirname "$0")"

# Signing with a stable identity keeps keychain "Always Allow" grants valid across rebuilds.
# Pinned by SHA-1 to "Apple Development: 72962267+Jan-ARN@users.noreply.github.com" (Personal Team); a name would also
# match another certificate. The key lives in the signing keychain, which must be unlocked.
IDENTITY="${DEVLOGIN_SIGN_IDENTITY:-0000000000000000000000000000000000000000}"
SIGNING_KEYCHAIN="${DEVLOGIN_SIGN_KEYCHAIN:-$HOME/Library/Keychains/signing.keychain-db}"
# Kept on purpose after the rename to Keyling: keychain ACLs, the designated requirement,
# Accessibility, notifications and the login item are bound to this identifier.
BUNDLE_ID=io.github.jan-arn.keyling
# Relock the signing keychain however the script ends: while it is unlocked, any process
# running as Jan could sign its own binary with his certificate.
trap 'security lock-keychain "$SIGNING_KEYCHAIN" 2>/dev/null || true' EXIT

# Quiet output: one line per step; the compiler's full log only when something fails.
LOG=$(mktemp -t keyling-build)
step() { printf '  %s\n' "$1"; }
fail() {
    printf '\n  ✗ %s\n\n' "$1"
    grep -E "error:" "$LOG" | sed 's/^/    /' | head -20
    printf '\n  Full log: %s\n' "$LOG"
    exit 1
}
printf '\n  Keyling\n\n'
START=$SECONDS
step "Building…"
swift build -c release ${KEYLING_SANDBOX:+--disable-sandbox} >"$LOG" 2>&1 || fail "Build failed"
printf '\033[1A\033[2K'; step "✓ Built ($((SECONDS - START)) s)"
APP=build/Keyling.app
rm -rf "$APP" build/DevLogin.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/keyling "$APP/Contents/MacOS/"
rm -rf build/AppIcon.iconset
.build/release/keyling __render-icon build/AppIcon.iconset >>"$LOG" 2>&1 || fail "Icon failed"
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns" >>"$LOG" 2>&1 || fail "Icon failed"
cp Info.plist "$APP/Contents/"
# Hardened runtime: blocks DYLD_INSERT_LIBRARIES and unsigned code from being loaded into the app,
# which holds keychain access and the Accessibility permission.
step "Signing… (asks to unlock the signing keychain, then to use the key: choose Always Allow there)"
codesign --force --options runtime --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP" >>"$LOG" 2>&1 || fail "Signing failed (wrong password, or the prompt was cancelled)"
printf '\033[1A\033[2K'; step "✓ Signed"

if [[ "${1:-}" == install ]]; then
    # Matches both the old (DevLogin.app/…/devlogin) and the new (Keyling.app/…/keyling) install.
    RUNNING='(DevLogin\.app/Contents/MacOS/devlogin|Keyling\.app/Contents/MacOS/keyling)'
    # The agent only talks to its own exact build (cdhash), so stop the old one first.
    # Builds before the proxy don't know __stop-agent (and would open the app), so ask only newer ones.
    for cli in ~/.local/bin/keyling ~/.local/bin/devlogin; do
        if "$cli" help 2>/dev/null | grep -qE "(devlogin|keyling) policy allow"; then
            "$cli" __stop-agent >/dev/null 2>&1 || true
            break
        fi
    done
    sleep 0.3
    pkill -f "$RUNNING __agent" 2>/dev/null || true
    # The new agent only talks to its own build, so a running old app would lose it. Quit the
    # app and reopen the new one afterwards.
    APP_WAS_RUNNING=0
    if pgrep -qf "$RUNNING$"; then
        APP_WAS_RUNNING=1
        osascript -e "quit app id \"$BUNDLE_ID\"" 2>/dev/null || true
        for _ in $(seq 20); do pgrep -qf "$RUNNING$" || break; sleep 0.2; done
        pkill -f "$RUNNING$" 2>/dev/null || true
    fi
    mkdir -p ~/Applications ~/.local/bin
    rm -rf ~/Applications/Keyling.app ~/Applications/DevLogin.app
    cp -R "$APP" ~/Applications/
    BIN=~/Applications/Keyling.app/Contents/MacOS/keyling
    ln -sf "$BIN" ~/.local/bin/keyling
    # Claude Code's CLAUDE_CODE_SHELL_PREFIX: the same binary, started under this name, sandboxes each command.
    ln -sf "$BIN" ~/.local/bin/keyling-shell
    # Old scripts still call devlogin.
    ln -sf "$BIN" ~/.local/bin/devlogin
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
    # Leave one copy only, so Spotlight and Launchpad don't show a second Keyling.
    rm -rf "$APP"
    step "✓ Installed in ~/Applications"
    if [[ $APP_WAS_RUNNING == 1 ]]; then open ~/Applications/Keyling.app; step "✓ Keyling restarted"; fi
    printf '\n'
    rm -f "$LOG"
fi
