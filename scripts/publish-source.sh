#!/bin/zsh
# Zieht den öffentlichen Quellcode-Stand nach: ein Commit je Version, ohne die Historie dieses Repos.
#
#   scripts/publish-source.sh          exportieren, auf persönliche Angaben prüfen, Änderungen zeigen – ändert nichts
#   scripts/publish-source.sh --push   zusätzlich im öffentlichen Klon committen und pushen
#
# Voraussetzungen: Klon des öffentlichen Repos neben diesem Repo (oder PUBLIC_DIR setzen), dort als
# user.email eine GitHub-noreply-Adresse; die Sperrliste .publish-denylist im Repo-Root (von Git
# ausgeschlossen, ein regulärer Ausdruck pro Zeile, «#» leitet einen Kommentar ein).
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
PUSH=0
[[ "${1:-}" == "--push" ]] && PUSH=1

PUBLIC_DIR=${PUBLIC_DIR:-$ROOT/../remote-app-public}
DENYLIST=$ROOT/.publish-denylist
# Bleibt privat: interne Pläne mit Namen und Notizen.
EXCLUDED=(docs/plans)

fail() { print -u2 "Abbruch: $1"; exit 1; }

[[ -z "$(git status --porcelain)" ]] || fail "Arbeitsverzeichnis ist nicht sauber."
[[ -f "$DENYLIST" ]] || fail ".publish-denylist fehlt – ohne Sperrliste wird nichts exportiert."
[[ -d "$PUBLIC_DIR/.git" ]] || fail "Öffentlicher Klon nicht gefunden: $PUBLIC_DIR"
[[ -z "$(git -C "$PUBLIC_DIR" status --porcelain)" ]] || fail "Öffentlicher Klon ist nicht sauber."
PUBLIC_EMAIL=$(git -C "$PUBLIC_DIR" config user.email || true)
[[ "$PUBLIC_EMAIL" == *@users.noreply.github.com ]] \
    || fail "Im öffentlichen Klon ist keine GitHub-noreply-Adresse als user.email gesetzt."
BRANCH=$(git rev-parse --abbrev-ref HEAD)
if (( PUSH )); then
    [[ "$BRANCH" == "main" ]] || fail "Veröffentlicht wird nur von main (aktuell: $BRANCH)."
    git fetch -q origin main
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || fail "main ist nicht auf dem Stand von origin/main."
fi

VERSION=$(awk -F'"' '/MARKETING_VERSION:/ {print $2}' project.yml)
[[ -n "$VERSION" ]] || fail "Version nicht in project.yml gefunden."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/export"
git archive HEAD | tar -x -C "$WORK/export"
# Nicht «path» nennen: das ist in zsh an PATH gebunden.
for excluded in $EXCLUDED; do
    rm -rf "$WORK/export/$excluded"
done
# Leere Ordner, die nach dem Ausschluss übrig bleiben, gehören nicht in den Export.
find "$WORK/export" -type d -empty -delete

# Alle Muster stehen in der privaten Sperrliste, nicht hier: Dieses Skript wird selbst mit exportiert.
# Leere Zeilen und Kommentare fallen weg, weil ein leeres Muster auf jede Zeile passen würde.
awk 'NF && $0 !~ /^[[:space:]]*#/' "$DENYLIST" > "$WORK/patterns"
[[ -s "$WORK/patterns" ]] || fail ".publish-denylist enthält kein Muster."
# grep: 0 = Treffer, 1 = keine, alles andere = Fehler (etwa ein ungültiges Muster) – dann lieber abbrechen.
SCAN=0
grep -rnI -i -E -f "$WORK/patterns" "$WORK/export" > "$WORK/hits" || SCAN=$?
if (( SCAN == 0 )); then
    awk -v prefix="$WORK/export/" '{ print "  " substr($0, length(prefix) + 1) }' "$WORK/hits" >&2
    fail "Persönliche Angaben im Export gefunden (siehe oben). Nichts verändert."
elif (( SCAN != 1 )); then
    fail "Prüfung auf persönliche Angaben ist fehlgeschlagen (grep-Status $SCAN). Nichts verändert."
fi

# --checksum: nach Inhalt vergleichen; die Zeitstempel aus «git archive» sind immer neu.
SYNC=(rsync -a --checksum --delete --exclude .git --exclude .build --exclude .swiftpm "$WORK/export/" "$PUBLIC_DIR/")
# Nur Übertragungen («>») und Löschungen («*deleting») zählen; reine Zeitstempel-Unterschiede nicht.
changes() { $SYNC --dry-run --itemize-changes | awk '$1 ~ /^[>*]/ {print "  " $0}'; }
print "Version $VERSION, Branch $BRANCH – Export ohne persönliche Angaben."

# Die Vorschau holt nur den Stand des öffentlichen Repos (fetch), Branch und Dateien des Klons bleiben unberührt.
git -C "$PUBLIC_DIR" fetch -q
UPSTREAM=$(git -C "$PUBLIC_DIR" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null) \
    || fail "Der öffentliche Klon hat keinen Upstream-Branch."
BEHIND=$(git -C "$PUBLIC_DIR" rev-list --count "HEAD..$UPSTREAM")
AHEAD=$(git -C "$PUBLIC_DIR" rev-list --count "$UPSTREAM..HEAD")

if (( ! PUSH )); then
    (( BEHIND == 0 )) || print "Hinweis: Der öffentliche Klon liegt $BEHIND Commit(s) hinter $UPSTREAM; die Vorschau vergleicht mit dem lokalen Stand."
    (( AHEAD == 0 )) || print "Hinweis: Im öffentlichen Klon liegen $AHEAD unveröffentlichte Commit(s)."
    CHANGES=$(changes)
    if [[ -z "$CHANGES" ]]; then
        print "Der öffentliche Klon ist bereits auf diesem Stand."
    else
        print "Das würde sich im öffentlichen Klon ändern:"
        print -r -- "$CHANGES"
        print "Nichts verändert. Zum Veröffentlichen: scripts/publish-source.sh --push"
    fi
    exit 0
fi

# Lokale Commits im Klon würden mit veröffentlicht, ohne dass die Sperrliste sie je gesehen hat. Erlaubt ist
# nur der eine Fall «Commit dieses Skripts, dessen Push gescheitert ist»: genau ein Commit, dessen Inhalt
# dem eben geprüften Export entspricht.
if (( AHEAD > 0 )); then
    (( BEHIND == 0 )) || fail "Der öffentliche Klon ist von $UPSTREAM abgewichen ($AHEAD voraus, $BEHIND zurück). Bitte von Hand klären."
    if (( AHEAD == 1 )) && [[ -z "$(changes)" ]]; then
        git -C "$PUBLIC_DIR" push -q
        print "Ausstehenden Commit veröffentlicht: $(git -C "$PUBLIC_DIR" log -1 --format=%s)."
        exit 0
    fi
    fail "Im öffentlichen Klon liegen $AHEAD unveröffentlichte Commit(s), die nicht dem geprüften Export entsprechen. Bitte von Hand klären."
fi
git -C "$PUBLIC_DIR" merge -q --ff-only "$UPSTREAM"

$SYNC
git -C "$PUBLIC_DIR" add -A
if [[ -z "$(git -C "$PUBLIC_DIR" status --porcelain)" ]]; then
    print "Der öffentliche Klon ist bereits auf diesem Stand – nichts zu veröffentlichen."
    exit 0
fi
# Ohne Build-Nummer: Sie zählt die Commits dieses Repos und weicht vom veröffentlichten Build ab, sobald nach
# dem Release noch etwas dazukommt. Ein zweiter Stand zur selben Version heisst «Nachtrag».
SUBJECT="RemoteApp $VERSION"
[[ "$(git -C "$PUBLIC_DIR" log -1 --format=%s)" == "$SUBJECT"* ]] && SUBJECT="RemoteApp $VERSION, Nachtrag"
git -C "$PUBLIC_DIR" commit -q -m "$SUBJECT"
git -C "$PUBLIC_DIR" push -q \
    || fail "Push gescheitert. Der Commit liegt im öffentlichen Klon; ein erneuter Aufruf mit --push holt den Push nach."
print "Veröffentlicht: $SUBJECT."
