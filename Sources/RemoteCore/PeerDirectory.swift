import Foundation

/// Eine Gegenstelle, wie sie dieser Mac kennt. Der Schlüssel selbst liegt im Schlüsselbund, nicht hier.
public struct PeerRecord: Codable, Equatable, Sendable, Identifiable {
    /// Kennung des Schlüssels; auf beiden Macs dieselbe.
    public var id: String
    public var name: String
    /// Darf diese Gegenstelle diesen Mac steuern? Ohne das Recht wird ihr Schlüssel vom Host gar nicht angenommen.
    public var mayControlThisMac: Bool
    /// Muss eine Verbindung dieser Gegenstelle am Mac bestätigt werden?
    public var requiresConfirmation: Bool

    public init(id: String, name: String, mayControlThisMac: Bool, requiresConfirmation: Bool) {
        self.id = id
        self.name = name
        self.mayControlThisMac = mayControlThisMac
        self.requiresConfirmation = requiresConfirmation
    }

    /// Neue Gegenstellen dürfen zunächst nichts; die Rechte werden bewusst erteilt.
    public static func new(id: String, name: String) -> PeerRecord {
        PeerRecord(id: id, name: name, mayControlThisMac: false, requiresConfirmation: true)
    }
}

/// Alle Gegenstellen dieses Mac.
public struct PeerDirectory: Codable, Equatable, Sendable {
    /// Name der Gegenstelle, die aus der Zeit mit einem einzigen gemeinsamen Schlüssel übernommen wird.
    public static var legacyName: String { localized("My Macs") }

    public private(set) var records: [PeerRecord]

    public init(records: [PeerRecord] = []) {
        self.records = []
        records.forEach { add($0) }
    }

    /// Erster Start mit der neuen Schlüsselablage: Ein vorhandener Schlüssel aus der Zeit mit genau einem
    /// gemeinsamen Schlüssel wird als erste Gegenstelle übernommen – mit den Rechten, die er bisher hatte.
    public static func initial(hasLegacyKey: Bool) -> PeerDirectory {
        guard hasLegacyKey else { return PeerDirectory() }
        return PeerDirectory(records: [
            PeerRecord(
                id: PairingTransport.legacyIdentity, name: legacyName,
                mayControlThisMac: true, requiresConfirmation: false)
        ])
    }

    public func record(id: String) -> PeerRecord? {
        records.first { $0.id == id }
    }

    /// Fügt hinzu oder ersetzt den Eintrag mit derselben Kennung.
    public mutating func add(_ record: PeerRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
    }

    public mutating func remove(id: String) {
        records.removeAll { $0.id == id }
    }
}

/// Ein Schlüssel, den der Host annimmt, samt dem, was er über die Gegenstelle wissen muss.
public struct HostPeer: Equatable, Sendable {
    public var credential: PairingCredential
    public var name: String
    public var requiresConfirmation: Bool

    public init(credential: PairingCredential, name: String, requiresConfirmation: Bool) {
        self.credential = credential
        self.name = name
        self.requiresConfirmation = requiresConfirmation
    }
}

/// Entscheidet, wie der Host mit einem Viewer umgeht, dessen TLS-Handshake gelungen ist.
public enum HostAdmission: Equatable, Sendable {
    case reject
    /// `name` ist `nil`, wenn nicht feststeht, welche Gegenstelle es ist.
    case accept(name: String?, requiresConfirmation: Bool)

    /// `provenIdentity`: Kennung aus einem gültigen Nachweis, oder `nil`, wenn die Gegenseite (ältere Fassung)
    /// keinen Nachweis beherrscht.
    public static func decide(provenIdentity: String?, peers: [HostPeer]) -> HostAdmission {
        if let provenIdentity {
            guard let peer = peers.first(where: { $0.credential.identity == provenIdentity }) else { return .reject }
            return .accept(name: peer.name, requiresConfirmation: peer.requiresConfirmation)
        }
        // Ohne Nachweis: Nimmt der Host nur einen Schlüssel an, steht die Gegenstelle durch den Handshake fest.
        if peers.count == 1, let only = peers.first {
            return .accept(name: only.name, requiresConfirmation: only.requiresConfirmation)
        }
        // Sonst könnte es jede sein: die strengste Einstellung gilt, damit sich eine Rückfrage nicht umgehen lässt.
        guard !peers.isEmpty else { return .reject }
        return .accept(name: nil, requiresConfirmation: peers.contains { $0.requiresConfirmation })
    }
}

/// Textform eines Schlüssels samt Kennung, um ihn auf einen anderen Mac zu übertragen.
public enum PairingCode {
    private static let prefix = "ra1"

    /// Der ursprüngliche gemeinsame Schlüssel behält seine alte Form (nur Base64), damit ältere Fassungen
    /// ihn weiterhin einlesen können. Neue Schlüssel: `ra1:<kennung>:<base64>`.
    public static func text(for credential: PairingCredential) -> String {
        let key = PairingKeyStore.text(for: credential.key)
        return credential.identity == PairingTransport.legacyIdentity ? key : "\(prefix):\(credential.identity):\(key)"
    }

    public static func credential(fromText text: String) throws -> PairingCredential {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 1 {
            return PairingCredential(
                identity: PairingTransport.legacyIdentity, key: try PairingKeyStore.key(fromText: trimmed))
        }
        guard parts.count == 3, parts[0] == prefix, PeerIdentity.isValid(parts[1]) else {
            throw PairingKeyStore.StoreError.invalidKey
        }
        return PairingCredential(identity: parts[1], key: try PairingKeyStore.key(fromText: parts[2]))
    }
}

/// Kennung eines neu erzeugten Schlüssels. Nicht geheim, nur eindeutig.
public enum PeerIdentity {
    public static func generate() -> String {
        (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    public static func isValid(_ identity: String) -> Bool {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        return !identity.isEmpty && identity.count <= PeerProof.maxIdentityLength && identity.allSatisfy(allowed.contains)
    }
}
