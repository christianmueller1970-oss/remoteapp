#!/bin/zsh
# Baut eine signierte Fassung von RemoteApp und bereitet sie als Vorabversion vor.
#
#   scripts/release.sh             bauen, prüfen, ZIP signieren – veröffentlicht nichts
#   scripts/release.sh --publish   zusätzlich als Vorabversion ins öffentliche Release-Repo stellen
#
# Voraussetzungen: App/Signing.local.xcconfig (Developer ID), Sparkle-Schlüssel im Schlüsselbund,
# Klon des Release-Repos neben diesem Repo (oder RELEASES_DIR setzen), angemeldetes «gh».
# Freigabe für alle Macs danach mit scripts/promote.sh.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
PUBLISH=0
[[ "${1:-}" == "--publish" ]] && PUBLISH=1

RELEASES_DIR=${RELEASES_DIR:-$ROOT/../remote-app-releases}
KEY_ACCOUNT=net.funkwelt.remoteapp
SPARKLE_BIN=build-release/SourcePackages/artifacts/sparkle/Sparkle/bin
APP=build-release/Build/Products/Release/RemoteApp.app

fail() { print -u2 "Abbruch: $1"; exit 1; }

[[ -f App/Signing.local.xcconfig ]] || fail "App/Signing.local.xcconfig fehlt – ohne Developer ID kein Release."
[[ -z "$(git status --porcelain)" ]] || fail "Arbeitsverzeichnis ist nicht sauber."
BRANCH=$(git rev-parse --abbrev-ref HEAD)
if (( PUBLISH )) && [[ "$BRANCH" != "main" ]]; then
    fail "Veröffentlicht wird nur von main (aktuell: $BRANCH)."
fi

VERSION=$(awk -F'"' '/MARKETING_VERSION:/ {print $2}' project.yml)
FEED=$(awk -F'"' '/UPDATE_FEED_URL:/ {print $2}' project.yml)
MIN_SYSTEM=$(awk -F'"' '/macOS:/ {print $2; exit}' project.yml)
BUILD=$(git rev-list --count HEAD)
[[ -n "$VERSION" && -n "$FEED" && -n "$MIN_SYSTEM" ]] || fail "Version, Update-Adresse oder Mindestsystem nicht in project.yml gefunden."
# https://raw.githubusercontent.com/<konto>/<repo>/main/appcast.xml
OWNER_REPO=$(print -r -- "$FEED" | awk -F/ '{print $4 "/" $5}')
TAG="v$VERSION-$BUILD"
ZIP_NAME="RemoteApp-$VERSION-$BUILD.zip"
ZIP="build-release/$ZIP_NAME"

print "Version $VERSION, Build $BUILD, Branch $BRANCH"

xcodegen generate >/dev/null
xcodebuild -project RemoteApp.xcodeproj -scheme RemoteApp -configuration Release \
    -derivedDataPath build-release CURRENT_PROJECT_VERSION="$BUILD" build 2>&1 \
    | awk '/error:|BUILD (SUCCEEDED|FAILED)/ && !/DVT|CoreSimulator/'
[[ -d "$APP" ]] || fail "Build hat keine App erzeugt."

# Xcode signiert nur die App und die Hülle von Sparkle.framework. Die Hilfsprogramme darin kommen ad hoc
# signiert aus dem Sparkle-Paket und müssen von innen nach aussen mit der eigenen Developer ID signiert
# werden (Vorgehen laut Sparkle-Dokumentation; kein --deep).
IDENTITY=$(awk -F' = ' '/^CODE_SIGN_IDENTITY/ {print $2}' App/Signing.local.xcconfig)
[[ -n "$IDENTITY" && "$IDENTITY" != "-" ]] || fail "Keine Signatur-Identität in App/Signing.local.xcconfig."
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
sign() { codesign --force --sign "$IDENTITY" --options runtime --timestamp "$@" 2>&1 | awk '!/replacing existing signature/'; }
sign "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
sign "$SPARKLE/Versions/B/Autoupdate"
sign "$SPARKLE/Versions/B/Updater.app"
sign "$SPARKLE"
sign "$APP"

# Signatur: Developer ID mit Hardened Runtime, und zwar auch für alles, was in Sparkle steckt.
codesign --verify --deep --strict "$APP" || fail "Signaturprüfung fehlgeschlagen."
TEAM=$(codesign -dvv "$APP" 2>&1 | awk -F= '/^TeamIdentifier=/ {print $2}')
[[ -n "$TEAM" && "$TEAM" != "not set" ]] || fail "App ist nicht mit einem Team-Zertifikat signiert."
codesign -dvv "$APP" 2>&1 | awk '/^Authority=Developer ID Application/ {found=1} END {exit !found}' \
    || fail "App ist nicht mit «Developer ID Application» signiert."
find "$APP/Contents" \( -name "*.xpc" -o -name "*.app" -o -name "*.framework" -o -name Autoupdate \) -print0 \
    | while IFS= read -r -d '' nested; do
        nestedTeam=$(codesign -dvv "$nested" 2>&1 | awk -F= '/^TeamIdentifier=/ {print $2}')
        [[ "$nestedTeam" == "$TEAM" ]] || fail "Nicht mit dem eigenen Team signiert: $nested"
        codesign -dvv "$nested" 2>&1 | awk '/flags=.*runtime/ {found=1} END {exit !found}' \
            || fail "Ohne Hardened Runtime: $nested"
    done
if codesign -d --entitlements - "$APP" 2>/dev/null | awk '/get-task-allow/ {found=1} END {exit !found}'; then
    fail "Release trägt das Debug-Entitlement get-task-allow."
fi
[[ "$(defaults read "$ROOT/$APP/Contents/Info" CFBundleVersion)" == "$BUILD" ]] || fail "Build-Nummer in der App stimmt nicht."
[[ -n "$(defaults read "$ROOT/$APP/Contents/Info" SUPublicEDKey)" ]] || fail "Öffentlicher Sparkle-Schlüssel fehlt in der App."

rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
SIGNATURE=$("$SPARKLE_BIN/sign_update" --account "$KEY_ACCOUNT" -p "$ZIP")
[[ -n "$SIGNATURE" ]] || fail "Sparkle-Signatur konnte nicht erzeugt werden."
LENGTH=$(stat -f %z "$ZIP")
print "ZIP: $ZIP ($LENGTH Bytes), Signaturen geprüft."

if (( ! PUBLISH )); then
    print "Nichts veröffentlicht. Zum Veröffentlichen als Vorabversion: scripts/release.sh --publish"
    exit 0
fi

[[ -d "$RELEASES_DIR/.git" ]] || fail "Release-Repo nicht gefunden: $RELEASES_DIR"
[[ -z "$(git -C "$RELEASES_DIR" status --porcelain)" ]] || fail "Release-Repo ist nicht sauber."
git -C "$RELEASES_DIR" pull -q --ff-only
URL="https://github.com/$OWNER_REPO/releases/download/$TAG/$ZIP_NAME"
python3 scripts/appcast.py add "$RELEASES_DIR/appcast.xml" --version "$VERSION" --build "$BUILD" \
    --url "$URL" --signature "$SIGNATURE" --length "$LENGTH" --min-system "$MIN_SYSTEM"
# Erst das ZIP, dann der Appcast: sonst zeigt der Appcast kurz auf eine Datei, die es noch nicht gibt.
gh release create "$TAG" "$ZIP" --repo "$OWNER_REPO" --prerelease --title "RemoteApp $VERSION ($BUILD)" \
    --notes "Vorabversion, Build $BUILD."
git -C "$RELEASES_DIR" commit -q -am "RemoteApp $VERSION ($BUILD) als Vorabversion"
git -C "$RELEASES_DIR" push -q
print "Veröffentlicht als Vorabversion: $TAG. Freigeben mit: scripts/promote.sh $BUILD"
