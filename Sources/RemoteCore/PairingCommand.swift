import Foundation

/// Unterbefehl `pair` für Host und Viewer: Schlüssel erzeugen, anzeigen, importieren.
public enum PairingCommand {
    public static func run(_ arguments: [String], tool: String) -> Int32 {
        do {
            switch arguments.first {
            case "new":
                let replace = arguments.contains("--replace")
                try PairingKeyStore.store(try PairingKeyStore.generate(), replace: replace)
                print("New pairing key stored in the keychain.")
                print("For the other Mac: \"\(tool) pair show\" displays it; read it in there with \"\(tool) pair import\".")
            case "show":
                guard let key = try PairingKeyStore.load() else { return missing(tool) }
                print(PairingKeyStore.text(for: key))
            case "import":
                let replace = arguments.contains("--replace")
                let text: String
                if isatty(STDIN_FILENO) != 0 {
                    // Ohne Echo lesen, damit der Schlüssel nicht im Terminal-Verlauf stehen bleibt.
                    guard let input = getpass("Pairing key: ") else { return 1 }
                    text = String(cString: input)
                } else {
                    text = readLine() ?? ""
                }
                try PairingKeyStore.store(try PairingKeyStore.key(fromText: text), replace: replace)
                print("Pairing key stored in the keychain.")
            case "status":
                guard try PairingKeyStore.load() != nil else { return missing(tool) }
                print("Pairing key present.")
            default:
                print("Usage: \(tool) pair new [--replace] | show | import [--replace] | status")
                return 2
            }
            return 0
        } catch PairingKeyStore.StoreError.alreadyExists {
            print("A pairing key already exists. Overwrite it with --replace (the other Mac then needs the new one).")
        } catch PairingKeyStore.StoreError.invalidKey {
            print("That is not a valid pairing key (expected: 32 bytes as Base64).")
        } catch {
            print("Keychain error: \(error)")
        }
        return 1
    }

    private static func missing(_ tool: String) -> Int32 {
        print("No pairing key in the keychain. Create one with \"\(tool) pair new\" or \"\(tool) pair import\".")
        return 1
    }
}
