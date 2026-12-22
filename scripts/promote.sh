#!/bin/zsh
# Gibt eine Vorabversion für alle Macs frei (auch für jene ohne «Vorabversionen laden»).
#
#   scripts/promote.sh            zeigt die Einträge im Appcast
#   scripts/promote.sh <build>    gibt diesen Build frei
#
# Erst freigeben, wenn die Fassung auf dem DEV-Mac als Host und als Viewer geprüft ist:
# Danach holt sie der HAM-Mac von selbst, und es gibt keinen automatischen Rückfall.
set -euo pipefail

cd "$(dirname "$0")/.."
RELEASES_DIR=${RELEASES_DIR:-$PWD/../remote-app-releases}
fail() { print -u2 "Abbruch: $1"; exit 1; }

[[ -d "$RELEASES_DIR/.git" ]] || fail "Release-Repo nicht gefunden: $RELEASES_DIR"
[[ -z "$(git -C "$RELEASES_DIR" status --porcelain)" ]] || fail "Release-Repo ist nicht sauber."
git -C "$RELEASES_DIR" pull -q --ff-only

if [[ -z "${1:-}" ]]; then
    python3 scripts/appcast.py list "$RELEASES_DIR/appcast.xml"
    exit 0
fi
BUILD=$1
FEED=$(awk -F'"' '/UPDATE_FEED_URL:/ {print $2}' project.yml)
OWNER_REPO=$(print -r -- "$FEED" | awk -F/ '{print $4 "/" $5}')
python3 scripts/appcast.py promote "$RELEASES_DIR/appcast.xml" --build "$BUILD"
TAG=$(gh release list --repo "$OWNER_REPO" --json tagName --jq ".[].tagName" | awk -v b="-$BUILD" 'substr($0, length($0) - length(b) + 1) == b' | head -1)
git -C "$RELEASES_DIR" commit -q -am "Build $BUILD freigegeben"
git -C "$RELEASES_DIR" push -q
[[ -n "$TAG" ]] && gh release edit "$TAG" --repo "$OWNER_REPO" --prerelease=false >/dev/null
print "Build $BUILD ist freigegeben."
