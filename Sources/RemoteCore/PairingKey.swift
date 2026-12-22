import Foundation
import Security

/// Pairing-Schlüssel (je 32 Zufallsbytes) liegen ausschliesslich im Schlüsselbund, einer je Gegenstelle.
/// Die Funktionen ohne Kennung meinen den ursprünglichen gemeinsamen Schlüssel (Kommandozeile, ältere Fassungen).
public enum PairingKeyStore {
    public static let keyLength = 32
    static let service = "net.funkwelt.remoteapp"
    static let legacyAccount = "pairing-key"

    public enum StoreError: Error, Equatable {
        case keychain(OSStatus)
        case alreadyExists
        case invalidKey
    }

    public static func generate() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: keyLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
        return Data(bytes)
    }

    /// Textform für die Übertragung auf den anderen Mac (Base64).
    public static func text(for key: Data) -> String {
        key.base64EncodedString()
    }

    public static func key(fromText text: String) throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let key = Data(base64Encoded: trimmed), key.count == keyLength else {
            throw StoreError.invalidKey
        }
        return key
    }

    /// Eintrag im Schlüsselbund für eine Kennung. Der ursprüngliche Schlüssel behält seinen alten Eintrag.
    static func account(for identity: String) -> String {
        identity == PairingTransport.legacyIdentity ? legacyAccount : "peer-\(identity)"
    }

    public static func load() throws -> Data? {
        try load(identity: PairingTransport.legacyIdentity)
    }

    public static func store(_ key: Data, replace: Bool) throws {
        try store(key, identity: PairingTransport.legacyIdentity, replace: replace)
    }

    public static func load(identity: String) throws -> Data? {
        var query = baseQuery(identity)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw StoreError.keychain(status)
        }
    }

    public static func store(_ key: Data, identity: String, replace: Bool) throws {
        guard key.count == keyLength else { throw StoreError.invalidKey }
        var attributes = baseQuery(identity)
        attributes[kSecValueData] = key
        attributes[kSecAttrLabel] = "RemoteApp Pairing-Schlüssel"
        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard replace else { throw StoreError.alreadyExists }
            status = SecItemUpdate(baseQuery(identity) as CFDictionary, [kSecValueData: key] as CFDictionary)
        }
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }

    /// Entfernt den Schlüssel einer Gegenstelle. Ein fehlender Eintrag ist kein Fehler.
    public static func delete(identity: String) throws {
        let status = SecItemDelete(baseQuery(identity) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoreError.keychain(status) }
    }

    private static func baseQuery(_ identity: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account(for: identity)]
    }
}
