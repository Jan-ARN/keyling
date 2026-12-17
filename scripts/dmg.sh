#!/bin/bash
# Turns an unsigned Keyling.app into a notarized DMG for people who don't build Keyling themselves:
# signs the app with a Developer ID Application identity (hardened runtime, secure timestamp),
# notarizes and staples it, packs it into a DMG with a link to /Applications, then signs,
# notarizes and staples the DMG. Called by `./build.sh dmg` and `scripts/release.sh dmg`.
#
#   scripts/dmg.sh <Keyling.app> <out.dmg>
#   scripts/dmg.sh --check-identity     only the identity check (build.sh runs it before building)
#
#   KEYLING_SIGN_IDENTITY   SHA-1 of a "Developer ID Application: …" identity
#   KEYLING_NOTARY_PROFILE  notarytool keychain profile (default keyling-notary)
#   KEYLING_SIGN_KEYCHAIN   locked again at the end, as build.sh does (default ~/Library/Keychains/signing.keychain-db)
set -euo pipefail

usage() { printf 'usage: scripts/dmg.sh <Keyling.app> <out.dmg> | --check-identity\n' >&2; exit 64; }
CHECK_ONLY=NO
if [[ $# -eq 1 && $1 == --check-identity ]]; then CHECK_ONLY=YES; else [[ $# -eq 2 && -d $1 && $2 == *.dmg ]] || usage; fi
APP=${1:-} DMG=${2:-}
IDENTITY=${KEYLING_SIGN_IDENTITY:-}
PROFILE=${KEYLING_NOTARY_PROFILE:-keyling-notary}

# Pinned by SHA-1 like build.sh, and only a Developer ID Application identity: Gatekeeper rejects
# anything else on a download, and this keeps a company or App Store certificate from being used by mistake.
[[ $IDENTITY =~ ^[0-9A-Fa-f]{40}$ ]] || {
    printf 'Set KEYLING_SIGN_IDENTITY to the SHA-1 of your "Developer ID Application: …" identity\n(security find-identity -v -p codesigning).\n' >&2
    exit 64
}
NAME=$(security find-identity -v -p codesigning | grep -i -m1 " $IDENTITY " | sed -n 's/^.*"\(.*\)"$/\1/p' || true)
[[ $NAME == "Developer ID Application: "* ]] || {
    printf '%s is %s, not a "Developer ID Application: …" identity.\n' "$IDENTITY" "${NAME:-not a valid signing identity}" >&2
    exit 64
}
TEAM=${NAME##*(}
TEAM=${TEAM%)}
printf '  Signing as %s (team %s)\n' "$NAME" "$TEAM"
if [[ $CHECK_ONLY == YES ]]; then exit 0; fi

SIGNING_KEYCHAIN=${KEYLING_SIGN_KEYCHAIN:-$HOME/Library/Keychains/signing.keychain-db}
WORK=$(mktemp -d -t keyling-dmg)
cleanup() {
    rm -rf "$WORK"
    if [[ -e $SIGNING_KEYCHAIN ]]; then security lock-keychain "$SIGNING_KEYCHAIN" 2>/dev/null || true; fi
}
trap cleanup EXIT

# notarytool exits 0 for a rejected upload too, so the status decides.
notarize() {
    local result id status
    result=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json) \
        || { printf 'notarytool failed. Is the "%s" profile stored? (docs/maintainers.md)\n' "$PROFILE" >&2; exit 1; }
    id=$(plutil -extract id raw -o - - <<<"$result")
    status=$(plutil -extract status raw -o - - <<<"$result")
    if [[ $status != Accepted ]]; then
        printf 'Notarization of %s: %s\n' "$(basename "$1")" "$status" >&2
        xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true
        exit 1
    fi
    printf '  ✓ Notarized %s\n' "$(basename "$1")"
}

BUNDLE_ID=$(plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist")
codesign --force --options runtime --timestamp --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP"
codesign --verify --strict --deep "$APP"
[[ $(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p') == "$TEAM" ]] || { printf 'The app is not signed by team %s.\n' "$TEAM" >&2; exit 1; }

ditto -c -k --keepParent "$APP" "$WORK/Keyling.zip"
notarize "$WORK/Keyling.zip"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl -a -t exec -vvv "$APP"

mkdir "$WORK/root"
ditto "$APP" "$WORK/root/Keyling.app"
ln -s /Applications "$WORK/root/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname Keyling -srcfolder "$WORK/root" -fs HFS+ -format UDZO "$DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
# A DMG is checked as a document by its own signature; plain `spctl -a` rejects every DMG.
spctl -a -t open --context context:primary-signature -vvv "$DMG"
printf '  ✓ %s\n' "$DMG"
