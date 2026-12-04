#!/bin/bash
# Double-click in Finder to build Keyling from this folder and install it in ~/Applications.
cd "$(dirname "$0")" || exit 1
./build.sh install
status=$?
if [[ $status -eq 0 ]]; then
    printf '  Done. Keyling is in ~/Applications. Later updates come from the app: menu bar > Check for Updates…\n\n'
else
    printf '  The install did not finish (see above). Nothing else was changed.\n\n'
fi
read -r -n 1 -s -p "  Press any key to close this window."
printf '\n'
exit $status
