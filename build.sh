#!/bin/bash
# Builds build/DevLogin.app. `./build.sh install` also copies it to ~/Applications
# and links the CLI to ~/.local/bin/devlogin.
set -euo pipefail
cd "$(dirname "$0")"

# Signing with a stable identity keeps keychain "Always Allow" grants valid across rebuilds.
# Pinned by SHA-1 to "Apple Development: 72962267+Jan-ARN@users.noreply.github.com" (Personal Team); a name would also
# match another certificate. The key lives in the signing keychain, which must be unlocked.
IDENTITY="${DEVLOGIN_SIGN_IDENTITY:-0000000000000000000000000000000000000000}"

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
    mkdir -p ~/Applications ~/.local/bin
    rm -rf ~/Applications/DevLogin.app
    cp -R "$APP" ~/Applications/
    ln -sf ~/Applications/DevLogin.app/Contents/MacOS/devlogin ~/.local/bin/devlogin
    # Leave one copy only, so Spotlight and Launchpad don't show a second Dev Login.
    rm -rf "$APP"
    echo "Installed ~/Applications/DevLogin.app and ~/.local/bin/devlogin"
fi
