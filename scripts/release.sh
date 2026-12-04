#!/bin/bash
# Publishes a Keyling release: tags the current main as vX.Y.Z with release notes and pushes the
# tag to GitHub. Running Keyling apps then offer the update (Updater.swift). Run it by hand only.
#
#   scripts/release.sh 1.3.0
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:-}
[[ $# -eq 1 && $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { printf 'usage: scripts/release.sh X.Y.Z\n' >&2; exit 64; }
TAG=v$VERSION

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
trap 'rm -f "$NOTES"' EXIT
git log --format='%s' ${LAST:+"$LAST..HEAD"} >"$NOTES"
git tag -a "$TAG" -e -F "$NOTES"
git show --no-patch "$TAG"
read -r -p "Push $TAG to GitHub? [y/N] " answer
if [[ $answer == y || $answer == Y ]]; then
    git push origin "refs/tags/$TAG"
    echo "Released $TAG."
else
    echo "Not pushed. Delete the local tag with: git tag -d $TAG"
fi
