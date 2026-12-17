#!/bin/bash
# Publishes a Keyling release: tags the current main as vX.Y.Z, signed with the maintainer's SSH key,
# with release notes, and pushes the tag. GitHub Actions (release.yml) then builds the app and
# attaches it unsigned; this script waits for that, checks the zip and signs its checksum, so
# Keyling installs the CI build only when the maintainer vouched for it. Run it by hand only.
#
#   scripts/release.sh 1.3.0         tag, push, wait for CI, sign the download
#   scripts/release.sh sign 1.3.0    only the last step, e.g. after CI took longer than the wait
#   scripts/release.sh dmg 1.3.0     after that: wraps the same CI build in a notarized DMG (scripts/dmg.sh)
#                                    and attaches it; the updater ignores it
set -euo pipefail
cd "$(dirname "$0")/.."

usage() { printf 'usage: scripts/release.sh [sign | dmg] X.Y.Z\n' >&2; exit 64; }
STEP=all
if [[ ${1:-} == sign || ${1:-} == dmg ]]; then STEP=$1; shift; fi
VERSION=${1:-}
[[ $# -eq 1 && $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || usage
TAG=v$VERSION
ZIP=Keyling-$TAG.zip
SIGNERS=$PWD/release-signers
NOTES=
WORK=
trap 'rm -rf "${NOTES:-/nonexistent}" "${WORK:-/nonexistent}"' EXIT

verify_tag() { git -c gpg.ssh.allowedSignersFile="$SIGNERS" tag -v "$TAG" >/dev/null 2>&1; }

# The public half of the key git signs with. user.signingkey holds it ("ssh-ed25519 …" or
# "key::ssh-ed25519 …"); an SSH agent signs, so the private key can stay in it.
signing_key_file() {
    local key
    key=$(git config user.signingkey || true)
    key=${key#key::}
    [[ $key == ssh-* ]] || { echo "user.signingkey is not a public key; set it to your SSH signing key." >&2; exit 1; }
    printf '%s\n' "$key" >"$WORK/signing.pub"
}

# Waits for release.yml's assets and checks the zip is Keyling built from the tag; leaves it
# unpacked in $WORK/unpacked and sets the caller's commit and sha.
download_verified() {
    WORK=$(mktemp -d -t keyling-release)
    verify_tag || { echo "$TAG is not signed by the key in release-signers. Not using its download." >&2; exit 1; }
    commit=$(git rev-parse "refs/tags/$TAG^{commit}")
    printf 'Waiting for GitHub Actions to attach %s' "$ZIP"
    for _ in $(seq 120); do
        if gh release view "$TAG" --json assets --jq '.assets[].name' 2>/dev/null | grep -qx "$ZIP.sha256"; then break; fi
        printf '.'
        sleep 15
    done
    printf '\n'
    gh release download "$TAG" --pattern "$ZIP" --pattern "$ZIP.sha256" --dir "$WORK" \
        || { echo "The release has no $ZIP yet. Check the Actions run, then: scripts/release.sh sign $VERSION" >&2; exit 1; }
    (cd "$WORK" && shasum -a 256 -c "$ZIP.sha256") || { echo "$ZIP does not match its checksum." >&2; exit 1; }
    ditto -x -k "$WORK/$ZIP" "$WORK/unpacked"
    local plist=$WORK/unpacked/Keyling.app/Contents/Info.plist
    get() { plutil -extract "$1" raw -o - "$plist" 2>/dev/null || true; }
    [[ $(/bin/ls -A "$WORK/unpacked") == Keyling.app ]] || { echo "$ZIP holds more than Keyling.app." >&2; exit 1; }
    [[ $(get CFBundleIdentifier) == "$(plutil -extract CFBundleIdentifier raw -o - Info.plist)" ]] || { echo "$ZIP is not Keyling." >&2; exit 1; }
    [[ $(get KeylingCommit) == "$commit" ]] || { echo "$ZIP was built from $(get KeylingCommit), not $TAG ($commit)." >&2; exit 1; }
    [[ $(get KeylingVersion) == "$TAG" && $(get KeylingDirty) == false ]] || { echo "$ZIP is not stamped as $TAG." >&2; exit 1; }
    sha=$(shasum -a 256 "$WORK/$ZIP" | cut -d' ' -f1)
}

# Signs "keyling-release <tag> <commit> <sha256>" (ReleaseSigning.downloadMessage) and uploads the .sig.
sign_download() {
    local commit sha
    download_verified
    printf 'keyling-release %s %s %s\n' "$TAG" "$commit" "$sha" >"$WORK/message"
    signing_key_file
    # Called the way git signs a tag with a literal key (-U: the key is in the agent), through the same
    # program (gpg.ssh.program, e.g. a password manager's signer), so the same prompt.
    "$(git config gpg.ssh.program || echo ssh-keygen)" -Y sign -n keyling-release -f "$WORK/signing.pub" -U "$WORK/message"
    ssh-keygen -Y verify -f "$SIGNERS" -I jan -n keyling-release -s "$WORK/message.sig" <"$WORK/message" >/dev/null \
        || { echo "The signature does not verify against release-signers. Not uploading it." >&2; exit 1; }
    cp "$WORK/message.sig" "$WORK/$ZIP.sig"
    gh release upload "$TAG" "$WORK/$ZIP.sig" --clobber
    echo "Signed the download of $TAG. Keyling installs it without building."
}

# The app inside is the CI build the signed zip holds, signed again with a Developer ID.
attach_dmg() {
    local commit sha
    download_verified
    scripts/dmg.sh "$WORK/unpacked/Keyling.app" "$WORK/Keyling-$TAG.dmg"
    gh release upload "$TAG" "$WORK/Keyling-$TAG.dmg" --clobber
    echo "Attached Keyling-$TAG.dmg to $TAG."
}

if [[ $STEP != all ]]; then
    git fetch --quiet origin "+refs/tags/$TAG:refs/tags/$TAG"
    if [[ $STEP == sign ]]; then sign_download; else attach_dmg; fi
    exit 0
fi

[[ $(git symbolic-ref --short -q HEAD || true) == main ]] || { echo "Switch to main first." >&2; exit 1; }
[[ -z $(git status --porcelain --untracked-files=all) ]] || { echo "Commit or stash your changes first." >&2; exit 1; }
git fetch --quiet origin main --tags
[[ $(git rev-parse HEAD) == $(git rev-parse origin/main) ]] \
    || { echo "main is not the same as origin/main. Push or pull first: a release must be on GitHub's main." >&2; exit 1; }
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then echo "$TAG exists already." >&2; exit 1; fi

LAST=$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)
if [[ -n $LAST ]] && [[ $(printf '%s\n%s\n' "${LAST#v}" "$VERSION" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1) != "$VERSION" ]]; then
    echo "$TAG is not above the last release $LAST." >&2
    exit 1
fi

# The tag message is what Keyling shows under "What's new". The editor opens with the commit
# subjects since the last release; trim them to what matters.
NOTES=$(mktemp -t keyling-release)
git log --format='%s' ${LAST:+"$LAST..HEAD"} >"$NOTES"
git tag -s "$TAG" -e -F "$NOTES"
if ! verify_tag; then
    echo "$TAG is not signed by the key in release-signers, so Keyling would not install it. Not pushed." >&2
    echo "Delete it with: git tag -d $TAG" >&2
    exit 1
fi
git show --no-patch "$TAG"
read -r -p "Push $TAG to GitHub? [y/N] " answer
if [[ $answer == y || $answer == Y ]]; then
    git push origin "refs/tags/$TAG"
    echo "Pushed $TAG. GitHub Actions builds it now."
    sign_download
else
    echo "Not pushed. Delete the local tag with: git tag -d $TAG"
fi
