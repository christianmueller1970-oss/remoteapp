# RemoteApp

*Deutsch · [English](README.md)*

Schlanke Fernsteuerung von Mac zu Mac über [Tailscale](https://tailscale.com): Bildschirm sehen, Maus und Tastatur bedienen. Eine einzige Menüleisten-App kann beide Rollen – als **Host** den eigenen Bildschirm freigeben und als **Viewer** einen anderen Mac steuern.

> **Persönliches Projekt, ohne Gewähr und ohne Support.** Die App ist für den eigenen Gebrauch entstanden und wird so veröffentlicht, wie sie ist. Sie gibt Bildschirm und Eingabe eines Mac frei – lies den Abschnitt «Sicherheit», bevor du sie einsetzt.

## Was sie kann

- Bild in HEVC mit bis zu 30 Bildern pro Sekunde (ScreenCaptureKit, VideoToolbox), Maus und Tastatur in Gegenrichtung
- Zoom im Viewer mit mitlaufendem Ausschnitt, je Gegenstelle gemerkt
- Mehrere Gegenstellen, jede mit eigenem Schlüssel und eigenen Rechten
- Wahlweise Rückfrage am Host, bevor eine Gegenstelle steuern darf
- Start bei der Anmeldung, automatische Updates (Sparkle)
- Oberfläche auf Deutsch und Englisch, je nach Systemsprache des Mac
- Dateien an den gesteuerten Mac senden, indem man sie auf das Viewer-Fenster zieht – nur, wenn dieser Mac es der Gegenstelle erlaubt hat
- Gemeinsame Zwischenablage für reinen Text in beide Richtungen, solange das Viewer-Fenster aktiv ist – nur, wenn beide Macs sie füreinander eingeschaltet haben
- Der Viewer verbindet sich nach einem Netzausfall von selbst neu: Das letzte Bild bleibt abgedunkelt stehen, eine Minute lang wird neu versucht, danach bietet das Fenster «Erneut verbinden» an. Erkannt wird ein Ausfall nur, wenn auch der gesteuerte Mac diese Funktion kennt
- Der gesteuerte Mac passt Bitrate und Bildrate von selbst an die Leitung an, damit das Bild über Tethering oder ein schwaches WLAN nicht hinterherhinkt. Im Viewer-Fenster lässt sich zusätzlich eine Obergrenze für die Datenrate wählen: «Unbegrenzt» (bis 10 Mbit/s), «Sparsam» (bis 3 Mbit/s) oder «Minimal» (bis 1 Mbit/s), je Gegenstelle gemerkt. Die Werte gelten im Mittel, einzelne Sekunden können darüber liegen. Am genauesten regelt der gesteuerte Mac, wenn beide Macs diese Fassung haben
- Systemkürzel, die der eigene Mac abfängt (Programm wechseln, Spotlight, Mission Control, Schreibtisch wechseln), lassen sich über «Tasten senden» im Viewer-Fenster an den gesteuerten Mac schicken
- Klare Hinweise im Viewer und im Verbinden-Fenster, wenn etwas fehlt (Bestätigung am Host, Tailscale nicht verbunden)
- Der Host wartet auf Tailscale und startet von selbst, etwa nach einem Neustart des Mac
- Auf Wunsch bleibt der gesteuerte Mac wach: Mit «Diesen Mac am Netzteil wach halten» im Menü geht er nicht in den Ruhezustand, solange «Host aktiv» eingeschaltet ist und das Netzteil angeschlossen ist. Der Bildschirm darf trotzdem ausgehen und geht an, sobald sich ein Viewer verbindet. Standardmässig aus. Ein zugeklapptes MacBook ohne externen Bildschirm schläft weiterhin ein, ebenso ein Mac, den man von Hand in den Ruhezustand schickt

## Was sie nicht kann

- Keine Verbindung ohne Tailscale, kein Relay-Server, nichts über das offene Internet
- Nur ein Viewer gleichzeitig pro Host
- Kein Zugriff auf den Anmelde- oder Sperrbildschirm
- Ein schlafender Mac lässt sich nicht aus der Ferne wecken
- Keine Dateiübertragung vom gesteuerten Mac zurück, keine Ordner, kein Ton; die gemeinsame Zwischenablage überträgt nur reinen Text, keine Bilder und keine Formatierung
- Eine unterbrochene Dateiübertragung wird nach dem Wiederverbinden nicht fortgesetzt; sie muss neu gestartet werden
- Nur macOS, keine anderen Systeme

## Voraussetzungen

- macOS 26 oder neuer auf beiden Macs
- Tailscale auf beiden Macs, im selben Tailnet angemeldet und verbunden
- Am Host die Rechte «Bildschirmaufnahme» und «Bedienungshilfen» (die App bietet beide im Menü an)

## Fertige App laden

Die fertige App liegt als ZIP im Release-Repo: <https://github.com/christianmueller1970-oss/remote-app-releases/releases/latest>

Ab Version 0.4.3 ist sie mit einer Developer ID signiert und von Apple notarisiert. ZIP entpacken, `RemoteApp.app` in den Ordner «Programme» legen und starten. Danach hält sich die App selbst aktuell; im Menü lässt sich auch von Hand nach Updates suchen.

## Bauen

Zum Bauen braucht es Xcode und [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
swift test                      # Tests der Kernlogik
xcodegen generate               # erzeugt RemoteApp.xcodeproj
xcodebuild -project RemoteApp.xcodeproj -scheme RemoteApp -configuration Release build
```

Ohne weitere Einstellung wird nur ad hoc signiert. Das reicht zum Ausprobieren, aber macOS vergisst die erteilten Rechte dann bei jedem Neubau. Für eine stabile Signatur `App/Signing.local.xcconfig.example` nach `App/Signing.local.xcconfig` kopieren und die eigene Team-ID eintragen; die Datei ist von Git ausgeschlossen.

**Wichtig für eigene Builds:** In `project.yml` stehen `UPDATE_FEED_URL` und `UPDATE_PUBLIC_KEY` des Originalprojekts. Wer die App selbst baut und verteilt, sollte beide auf einen eigenen Appcast und einen eigenen Sparkle-Schlüssel umstellen – sonst sucht die App Updates beim Original. `scripts/release.sh` und `scripts/promote.sh` zeigen den hier verwendeten Ablauf.

## Einrichten

1. Auf beiden Macs RemoteApp starten. Sie erscheint nur in der Menüleiste.
2. Auf dem einen Mac «Pairing …» öffnen, einen Namen für die Gegenstelle eingeben und «Neuen Schlüssel erzeugen» wählen, dann «Schlüssel kopieren».
3. Auf dem anderen Mac unter «Pairing …» einen Namen eingeben, den Schlüssel einfügen und «Übernehmen» wählen.
4. Auf dem Mac, der gesteuert werden soll: bei der Gegenstelle «Darf diesen Mac steuern» einschalten, bei Bedarf auch «Verbindung muss an diesem Mac bestätigt werden». «Darf Dateien an diesen Mac senden» ist ein eigenes Recht und standardmässig aus. «Zwischenablage mit dieser Gegenstelle teilen» muss auf beiden Macs eingeschaltet sein. Dann «Host aktiv» im Menü einschalten und die beiden Rechte erteilen.
5. Auf dem steuernden Mac «Verbinden mit …» wählen. Die anderen Macs des Tailnets stehen zur Auswahl, mit Anzeige, ob sie online sind; ein Klick füllt das Adressfeld. Von Hand geht es weiterhin: Tailscale-Adresse oder Tailscale-Gerätename des Hosts, zum Beispiel `100.64.0.2` oder `mac-studio`.

Der Host lauscht ausschliesslich auf der Tailscale-Adresse des Mac, Standard-Port ist 7444.

## Kommandozeile

Neben der App gibt es zwei Kommandozeilen-Programme für Tests und Messungen. Sie verwenden einen einzelnen Schlüssel aus dem Schlüsselbund. Ihre Ausgaben sind englisch.

```sh
swift run RemoteHost pair new                 # Schlüssel erzeugen
swift run RemoteHost pair show                # Schlüssel anzeigen, am anderen Mac: RemoteViewer pair import
swift run RemoteHost 7444 --listen tailscale  # oder loopback (Standard) oder eine IPv4-Adresse
swift run RemoteViewer 100.64.0.2 7444
swift run RemoteViewer 100.64.0.2 7444 --stats 10   # ohne Fenster, nur Messwerte
```

## Sicherheit

- Die Verbindung läuft über TCP mit TLS 1.2 und einem vorab geteilten Schlüssel (TLS-PSK, `TLS_PSK_WITH_AES_128_GCM_SHA256`). Ohne denselben Schlüssel scheitert schon der Handshake.
- Diese Suite bietet keine Forward Secrecy. Dafür sorgt die Schicht darunter: Tailscale (WireGuard). Die App ist deshalb bewusst auf Tailscale beschränkt.
- Die Schlüssel liegen nur im macOS-Schlüsselbund.
- Die App läuft ohne Sandbox, weil systemweite Bildschirmaufnahme und Eingabe-Injektion sich nicht damit vertragen.
- Dateien zu empfangen ist ein eigenes Recht je Gegenstelle, standardmässig aus. Dateien landen nur im Ordner «Downloads», ersetzen nie eine vorhandene Datei, werden wie ein Download gekennzeichnet (Quarantäne) und nie geöffnet. Eine Grössengrenze gibt es nicht, ausser dass 1 GB auf dem Volume frei bleiben muss: Eine Gegenstelle mit diesem Recht kann die Platte weitgehend füllen.
- Die gemeinsame Zwischenablage ist standardmässig aus und muss auf beiden Macs eingeschaltet werden. Solange sie an ist, gelangt Text, der während einer Sitzung auf einem der Macs kopiert wird, auf den anderen. Einträge, die die kopierende App als vertraulich kennzeichnet (so machen es Passwort-Manager), werden nicht gesendet; ein von Hand kopiertes Passwort lässt sich nicht erkennen und geht hinaus wie jeder andere Text.
- Verbindet sich eine Gegenstelle erneut, während ihre frühere Sitzung am Host noch als aktiv gilt, löst die neue Verbindung die alte ab. Dafür muss sie sich mit ihrem Schlüssel als dieselbe Gegenstelle ausweisen; eine andere Gegenstelle bekommt «besetzt» und kann keine laufende Sitzung beenden. Wird derselbe Schlüssel auf zwei Macs benutzt, können sich diese gegenseitig ablösen.
- Der Code hat keine unabhängige Sicherheitsprüfung durchlaufen.

## Aufbau

| Teil | Inhalt |
|---|---|
| `Sources/RemoteCore` | Protokoll, Pairing, Adressen, Ausschnitt-Logik – ohne Oberfläche, mit Tests |
| `Sources/RemoteHostKit` | Aufnahme, Kodierung, Versand, Eingabe-Injektion |
| `Sources/RemoteViewerKit` | Empfang, Fenster, Eingabe-Erfassung |
| `Sources/RemoteHost`, `Sources/RemoteViewer` | Kommandozeilen-Programme |
| `App` | Menüleisten-App mit Pairing, Verbinden-Fenster und Updates |
| `scripts` | Release-Ablauf |

## Lizenz

[MIT](LICENSE). Die App verwendet [Sparkle](https://github.com/sparkle-project/Sparkle) für Updates (ebenfalls MIT).
