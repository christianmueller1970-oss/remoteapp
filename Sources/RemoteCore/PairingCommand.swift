import Foundation

/// Unterbefehl `pair` für Host und Viewer: Schlüssel erzeugen, anzeigen, importieren.
public enum PairingCommand {
    public static func run(_ arguments: [String], tool: String) -> Int32 {
        do {
            switch arguments.first {
            case "new":
                let replace = arguments.contains("--replace")
                try PairingKeyStore.store(try PairingKeyStore.generate(), replace: replace)
                print("Neuer Pairing-Schlüssel im Schlüsselbund gespeichert.")
                print("Für den anderen Mac: «\(tool) pair show» zeigt ihn an, dort mit «\(tool) pair import» einlesen.")
            case "show":
                guard let key = try PairingKeyStore.load() else { return missing(tool) }
                print(PairingKeyStore.text(for: key))
            case "import":
                let replace = arguments.contains("--replace")
                let text: String
                if isatty(STDIN_FILENO) != 0 {
                    // Ohne Echo lesen, damit der Schlüssel nicht im Terminal-Verlauf stehen bleibt.
                    guard let input = getpass("Pairing-Schlüssel: ") else { return 1 }
                    text = String(cString: input)
                } else {
                    text = readLine() ?? ""
                }
                try PairingKeyStore.store(try PairingKeyStore.key(fromText: text), replace: replace)
                print("Pairing-Schlüssel im Schlüsselbund gespeichert.")
            case "status":
                guard try PairingKeyStore.load() != nil else { return missing(tool) }
                print("Pairing-Schlüssel vorhanden.")
            default:
                print("Aufruf: \(tool) pair new [--replace] | show | import [--replace] | status")
                return 2
            }
            return 0
        } catch PairingKeyStore.StoreError.alreadyExists {
            print("Es gibt bereits einen Pairing-Schlüssel. Mit --replace überschreiben (der andere Mac braucht dann den neuen).")
        } catch PairingKeyStore.StoreError.invalidKey {
            print("Das ist kein gültiger Pairing-Schlüssel (erwartet: 32 Bytes als Base64).")
        } catch {
            print("Schlüsselbund-Fehler: \(error)")
        }
        return 1
    }

    private static func missing(_ tool: String) -> Int32 {
        print("Kein Pairing-Schlüssel im Schlüsselbund. Anlegen mit «\(tool) pair new» oder «\(tool) pair import».")
        return 1
    }
}
