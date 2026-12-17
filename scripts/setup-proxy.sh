#!/bin/bash
# One-time switch of gh to Keyling's proxy. Run it yourself in Terminal:
#   scripts/setup-proxy.sh <your GitHub login>
# It builds and installs Keyling unless this checkout's build is already installed (then asking
# for the signing keychain password), asks Touch ID once (repin), and asks before deleting
# anything. It never prints a token.
set -euo pipefail
cd "$(dirname "$0")/.."

LOGIN="${1:?usage: scripts/setup-proxy.sh <github login>}"
KEYLING=~/.local/bin/keyling
ask() { read -r -p "$1 [y/N] " a; [[ "$a" == y || "$a" == Y ]]; }

echo "1/6  Developer Mode must stay off (it would let a debugger read the agent's memory)."
DevToolsSecurity -status

APP=~/Applications/Keyling.app
installed_commit() { plutil -extract KeylingCommit raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true; }
installed_dirty() { plutil -extract KeylingDirty raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true; }
if [[ -x $KEYLING && $(installed_commit) == $(git rev-parse HEAD) && $(installed_dirty) == false \
    && -z $(git status --porcelain --untracked-files=all) ]]; then
    echo "2/6  Keyling from this checkout is already installed; not building it again."
else
    echo "2/6  Build, sign and install (unlock the signing keychain when asked; it is relocked after)."
    ./build.sh install
fi

# The real gh: the first on PATH that is not Keyling's wrapper. Homebrew's, or one signed by GitHub.
GH=
while IFS= read -r candidate; do
    if grep -qE "(keyling|devlogin) exec gh --" "$candidate" 2>/dev/null; then continue; fi
    GH=$candidate
    break
done < <(type -ap gh)
[[ -n $GH ]] || { echo "No gh on PATH besides Keyling's wrapper. Install gh (brew install gh) and run this again." >&2; exit 1; }
REAL=$(realpath "$GH")
if [[ $REAL =~ ^(/opt/homebrew|/usr/local)/Cellar/gh/[^/]+/bin/gh$ && -f ${REAL%/bin/gh}/INSTALL_RECEIPT.json ]]; then
    echo "     gh: $GH (Homebrew)"
elif codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.CN] = "Developer ID Application: GitHub (*"' "$REAL" 2>/dev/null; then
    echo "     gh: $GH, signed by:"
    codesign -dv --verbose=2 "$REAL" 2>&1 | grep -E '^(Authority=Developer ID Application|TeamIdentifier)' | sed 's/^/       /'
    ask "     Use this gh?" || exit 1
else
    echo "$GH ($REAL) is neither Homebrew's gh nor signed by GitHub; Keyling won't give it the token." >&2
    exit 1
fi

echo "3/6  gh's own config for the proxy: ssh for git, no aliases, no token."
"$KEYLING" secret setup-gh --user "$LOGIN"

echo "4/6  Trust gh and move the gh secret to proxy mode (one Touch ID)."
"$KEYLING" repin gh

echo "5/6  gh's old token outside Keyling."
if security find-generic-password -s gh:github.com >/dev/null 2>&1; then
    echo "     gh still has its own token in the login keychain (service gh:github.com)."
    if ask "     Delete it? gh then only works through Keyling."; then
        security delete-generic-password -s gh:github.com >/dev/null
        echo "     deleted"
    fi
else
    echo "     none in the keychain"
fi
if [[ -f ~/.config/gh/hosts.yml ]] && grep -q oauth_token ~/.config/gh/hosts.yml; then
    echo "     ~/.config/gh/hosts.yml still holds an oauth_token. Remove that line (or the file) yourself."
else
    echo "     none in ~/.config/gh/hosts.yml"
fi

echo "6/6  Check by hand:"
echo "     - The token is fine-grained, limited to the repositories agents work on, with only: Contents, Issues,"
echo "       Pull requests and Actions read and write; Commit statuses and Metadata read (docs/secrets-and-gh.md)."
echo "       If it has more, or is a classic token, make a new one and run: keyling secret add gh --exec $GH --env GH_TOKEN"
echo "     - ~/.local/bin/gh still runs: exec ~/Applications/Keyling.app/Contents/MacOS/keyling exec gh -- \"\$@\""
echo "     - Required: the agent itself asks for Touch ID at gh's first request and for merges."
echo "       Check once that a windowless agent can show the prompt:"
echo "         keyling check-touch-id"
echo "       If no Touch ID prompt appears, gh fails with 'locked'; tell Claude."
echo
"$KEYLING" secret list
