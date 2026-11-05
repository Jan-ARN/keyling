#!/bin/bash
# Builds build/DevLogin.app. `./build.sh install` also copies it to ~/Applications
# and links the CLI to ~/.local/bin/devlogin.
set -euo pipefail
cd "$(dirname "$0")"

# Signing with a stable identity keeps keychain "Always Allow" grants valid across rebuilds.
# Pinned by SHA-1 to "Apple Development: 72962267+Jan-ARN@users.noreply.github.com" (Personal Team); a name would also
# match another certificate. The key lives in the signing keychain, which must be unlocked.
IDENTITY="${DEVLOGIN_SIGN_IDENTITY:-0000000000000000000000000000000000000000}"
SIGNING_KEYCHAIN="${DEVLOGIN_SIGN_KEYCHAIN:-$HOME/Library/Keychains/signing.keychain-db}"
# Relock the signing keychain however the script ends: while it is unlocked, any process
# running as Jan could sign its own binary with his certificate.
trap 'security lock-keychain "$SIGNING_KEYCHAIN" 2>/dev/null || true' EXIT

swift build -c release
APP=build/DevLogin.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/devlogin "$APP/Contents/MacOS/"
rm -rf build/AppIcon.iconset
.build/release/devlogin __render-icon build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cp Info.plist "$APP/Contents/"
# Hardened runtime: blocks DYLD_INSERT_LIBRARIES and unsigned code from being loaded into the app,
# which holds keychain access and the Accessibility permission.
codesign --force --options runtime --sign "$IDENTITY" --identifier io.github.jan-arn.keyling "$APP"

if [[ "${1:-}" == install ]]; then
    # The agent only talks to its own exact build (cdhash), so stop the old one first.
    # Builds before the proxy don't know __stop-agent (and would open the app), so ask only newer ones.
    if ~/.local/bin/devlogin help 2>/dev/null | grep -q "devlogin policy allow"; then
        ~/.local/bin/devlogin __stop-agent >/dev/null 2>&1 || true
    fi
    sleep 0.3
    pkill -f "DevLogin.app/Contents/MacOS/devlogin __agent" 2>/dev/null || true
    # The new agent only talks to its own build, so a running old app would lose it. Quit the
    # app and reopen the new one afterwards.
    APP_WAS_RUNNING=0
    if pgrep -qf "DevLogin.app/Contents/MacOS/devlogin$"; then
        APP_WAS_RUNNING=1
        osascript -e 'quit app id "io.github.jan-arn.keyling"' 2>/dev/null || true
        for _ in $(seq 20); do pgrep -qf "DevLogin.app/Contents/MacOS/devlogin$" || break; sleep 0.2; done
        pkill -f "DevLogin.app/Contents/MacOS/devlogin$" 2>/dev/null || true
    fi
    mkdir -p ~/Applications ~/.local/bin
    rm -rf ~/Applications/DevLogin.app
    cp -R "$APP" ~/Applications/
    ln -sf ~/Applications/DevLogin.app/Contents/MacOS/devlogin ~/.local/bin/devlogin
    # Leave one copy only, so Spotlight and Launchpad don't show a second Dev Login.
    rm -rf "$APP"
    echo "Installed ~/Applications/DevLogin.app and ~/.local/bin/devlogin"
    if [[ $APP_WAS_RUNNING == 1 ]]; then open ~/Applications/DevLogin.app; fi
fi
