#!/bin/bash
# One-time switch of gh to DevLogin's proxy. Run it yourself in Terminal:
#   scripts/setup-proxy.sh <your GitHub login>
# It asks for the signing keychain password once (build) and Touch ID once (repin), and asks
# before deleting anything. It never prints a token.
set -euo pipefail
cd "$(dirname "$0")/.."

LOGIN="${1:?usage: scripts/setup-proxy.sh <github login>}"
DEVLOGIN=~/.local/bin/devlogin
ask() { read -r -p "$1 [y/N] " a; [[ "$a" == y || "$a" == Y ]]; }

echo "1/6  Developer Mode must stay off (it would let a debugger read the agent's memory)."
DevToolsSecurity -status

echo "2/6  Build, sign and install (unlock the signing keychain when asked; it is relocked after)."
./build.sh install

echo "3/6  gh's own config for the proxy: ssh for git, no aliases, no token."
"$DEVLOGIN" secret setup-gh --user "$LOGIN"

echo "4/6  Trust gh and move the gh secret to proxy mode (one Touch ID)."
"$DEVLOGIN" repin gh

echo "5/6  gh's old token outside DevLogin."
if security find-generic-password -s gh:github.com >/dev/null 2>&1; then
    echo "     gh still has its own token in the login keychain (service gh:github.com)."
    if ask "     Delete it? gh then only works through DevLogin."; then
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
echo "     - The classic token has only 'repo' and 'read:org' (no 'workflow'): https://github.com/settings/tokens"
echo "       If it has more, make a new one and run: devlogin secret add gh --exec /opt/homebrew/bin/gh --env GH_TOKEN"
echo "     - ~/.local/bin/gh still runs: exec ~/Applications/DevLogin.app/Contents/MacOS/devlogin exec gh -- \"\$@\""
echo "     - Required for merge, workflow dispatch and releases: the agent itself asks for Touch ID"
echo "       for those. Check once that a windowless agent can show the prompt:"
echo "         swift build && .build/debug/devlogin debug-prompt"
echo "       If no Touch ID prompt appears, those writes fail (everything else still works); tell Claude."
echo "       If it appears, you can also let the agent unlock on the first request (fewer prompts):"
echo "         touch \"$HOME/Library/Application Support/DevLogin/lazy-unlock\""
echo
"$DEVLOGIN" secret list
