#!/bin/bash
# Builds build/DevLogin.app. `./build.sh install` also copies it to ~/Applications
# and links the CLI to ~/.local/bin/devlogin.
set -euo pipefail
cd "$(dirname "$0")"

# Signing with a stable identity keeps keychain "Always Allow" grants valid across rebuilds.
IDENTITY="${DEVLOGIN_SIGN_IDENTITY:-Apple Development}"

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
    echo "Installed ~/Applications/DevLogin.app and ~/.local/bin/devlogin"
fi
