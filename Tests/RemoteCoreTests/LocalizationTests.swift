import Foundation
import Testing
@testable import RemoteCore

/// Die String-Kataloge werden als Dateien gelesen, nicht über die Sprache des Testlaufs: Das Testprogramm
/// kennt nur Englisch und liefert auch auf einem deutsch eingestellten Mac den englischen Text.
private enum Catalogs {
    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Alle Kataloge des Projekts; ein Katalog, der noch nicht existiert, zählt als leer.
    static let paths = [
        "Sources/RemoteCore/Resources/Localizable.xcstrings",
        "Sources/RemoteViewerKit/Resources/Localizable.xcstrings",
        "App/Localizable.xcstrings",
    ]

    struct Entry {
        let catalog: String
        let key: String
        let german: String?
    }

    static func entries() throws -> [Entry] {
        try paths.flatMap { path -> [Entry] in
            let url = repository.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }
            let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
            let strings = root?["strings"] as? [String: Any] ?? [:]
            return strings.map { key, value in
                let localizations = (value as? [String: Any])?["localizations"] as? [String: Any]
                let unit = (localizations?["de"] as? [String: Any])?["stringUnit"] as? [String: Any]
                let translated = unit?["state"] as? String == "translated"
                return Entry(catalog: path, key: key, german: translated ? unit?["value"] as? String : nil)
            }
        }
    }

    /// Platzhalter wie `%@`, `%lld` oder `%1$@` vereinheitlichen, damit sie sich mit der Liste vergleichen lassen.
    static func normalized(_ text: String) -> String {
        text.replacing(/%(\d+\$)?(@|lld|ld|d)/, with: "%@")
    }
}

@Test func everyCatalogEntryHasAGermanTranslation() throws {
    let entries = try Catalogs.entries()
    #expect(!entries.isEmpty)
    let missing = entries.filter { ($0.german ?? "").isEmpty }.map { "\($0.catalog): \($0.key)" }
    #expect(missing.isEmpty, "Ohne deutsche Fassung: \(missing)")
}

/// Deutsch ist seit der Umstellung auf Englisch als Quellsprache «nur» eine Übersetzung. Dieser Test hält fest,
/// dass dabei kein deutscher Text verändert wurde: Jeder muss wörtlich im Quelltext von Version 0.4.4 stehen.
/// Texte, die erst nach 0.4.4 entstanden sind, gehören in `newSinceBaseline`.
@Test func germanTextsMatchTheLastGermanOnlyVersion() throws {
    let fixture = Catalogs.repository.appendingPathComponent("Tests/RemoteCoreTests/Fixtures/german-v0.4.4.json")
    let baseline = Set(try JSONDecoder().decode([String].self, from: Data(contentsOf: fixture)))
    let newSinceBaseline: Set<String> = [
        // Dateiübertragung
        "Darf Dateien an diesen Mac senden",
        "Dateien, die am anderen Mac auf das Viewer-Fenster gezogen werden, landen im Ordner «Downloads» dieses Mac.",
        "Empfangen: %@",
        "«%@» wird gesendet … %@ von %@",
        "«%@» gesendet – liegt im Ordner «Downloads» des anderen Mac.",
        "Der andere Mac nimmt von diesem Mac keine Dateien an. Das lässt sich dort unter «Pairing …» erlauben.",
        "Auf dem anderen Mac ist nicht genug Platz für «%@».",
        "«%@» konnte nicht gesendet werden.",
        "«%@» konnte nicht gelesen werden.",
        "Ordner lassen sich nicht senden: «%@».",
        "Senden abgebrochen.",
        "Der andere Mac kann keine Dateien empfangen – RemoteApp ist dort älter.",
        "Dateien lassen sich senden, sobald das Bild da ist.",
        // Zwischenablage
        "Zwischenablage mit dieser Gegenstelle teilen",
        "Kopierter Text wird während einer Fernsteuerung in beide Richtungen ausgetauscht, wenn beide Macs das eingeschaltet haben. Passwörter, die ein Passwort-Manager als vertraulich kennzeichnet, werden nicht gesendet.",
        // Neu verbinden
        "Verbindung unterbrochen: Der Host antwortet nicht mehr",
        "Eine andere Verbindung mit demselben Pairing-Schlüssel hat übernommen.",
        "Verbindung unterbrochen, neuer Versuch …",
        "Verbindung unterbrochen. Der andere Mac war nicht erreichbar.",
        "Erneut verbinden",
        // Sparmodus
        "Unbegrenzt",
        "Sparsam",
        "Minimal",
        "Obergrenze für die Datenrate des Bildes. Der andere Mac bleibt darunter, auch wenn die Leitung mehr hergäbe. Wird je Gegenstelle gemerkt.",
        // Tasten senden
        "Tasten senden",
        "Programm wechseln (⌘⇥)",
        "Spotlight (⌘Leertaste)",
        "Mission Control (⌃↑)",
        "Schreibtisch links (⌃←)",
        "Schreibtisch rechts (⌃→)",
        "Schickt ein Kürzel an den anderen Mac, das dieser Mac sonst selbst abfängt. Was es dort bewirkt, hängt von den Tastaturkurzbefehlen des anderen Mac ab.",
        // Unlesbare Einstellungen
        "Die gespeicherten Gegenstellen liessen sich nicht lesen. Bitte unter «Pairing …» neu einrichten.",
        // Host wach halten
        "Diesen Mac am Netzteil wach halten",
        "Verhindert den Ruhezustand, solange der Host aktiv ist, damit dieser Mac erreichbar bleibt. Der Bildschirm darf trotzdem ausgehen. Ein zugeklapptes MacBook schläft weiterhin ein.",
        // Aufgefrischtes Menü
        "Dieser Mac",
        "Einstellungen",
        "Host aus",
        "Dieser Mac ist nicht fernsteuerbar",
        "Host bereit",
        "Lauscht auf %@",
        "Wird gesteuert von %@",
        "Host wartet",
        "Host-Fehler",
        // Messwerte
        "Messwerte anzeigen",
        "Vom anderen Mac gemessen: erzeugte Datenrate des Bildes / gestellte Datenrate, Bilder pro Sekunde, Verzug dieses Fensters. ⏸ heisst, er hält Bilder zurück, bis die Leitung aufgeholt hat.",
    ]
    let changed = try Catalogs.entries().compactMap { entry -> String? in
        guard let german = entry.german else { return nil }
        let text = Catalogs.normalized(german)
        return baseline.contains(text) || newSinceBaseline.contains(text) ? nil : "\(entry.catalog): \(german)"
    }
    #expect(changed.isEmpty, "Nicht wortgleich mit v0.4.4: \(changed)")
}

@Test func placeholdersSurviveTranslation() throws {
    // Gleiche Platzhalter in gleicher Reihenfolge, sonst landet ein Wert an der falschen Stelle oder fehlt.
    for entry in try Catalogs.entries() {
        guard let german = entry.german else { continue }
        let pattern = /%(\d+\$)?(@|lld|ld|d)/
        #expect(entry.key.matches(of: pattern).map { String($0.0) } == german.matches(of: pattern).map { String($0.0) },
                "Platzhalter weichen ab: \(entry.key)")
    }
}

@Test func packageTextsAreFoundInTheBundle() {
    // Belegt, dass der Katalog im Paket ankommt: Der Text ist nicht leer und nicht bloss ein interner Schlüssel.
    for status in HostStatus.allCases {
        #expect(status.viewerMessage.count > 10)
    }
    #expect(!PeerDirectory.legacyName.isEmpty)
}

@Test func germanAndEnglishAreBothBuiltIntoThePackage() throws {
    // Ausdrücklich je Sprache nachschlagen, unabhängig davon, in welcher Sprache der Testlauf läuft.
    func text(_ key: String, in language: String) throws -> String {
        let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path)).localizedString(forKey: key, value: "FEHLT", table: nil)
    }
    #expect(try text("My Macs", in: "de") == "Eigene Macs")
    #expect(try text("Waiting for confirmation on the other Mac …", in: "de") == "Warte auf Bestätigung am anderen Mac …")
    // Englisch ist die Quellsprache: Der Schlüssel ist der Text.
    #expect(PeerDirectory.legacyName == "My Macs" || PeerDirectory.legacyName == "Eigene Macs")
}
