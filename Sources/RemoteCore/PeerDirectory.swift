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
    /// Darf diese Gegenstelle während einer Fernsteuerung Dateien an diesen Mac senden? Eigenes Recht, weil
    /// Steuern und Dateien schreiben zwei verschiedene Dinge sind.
    public var maySendFilesToThisMac: Bool
    /// Teilt dieser Mac während einer Fernsteuerung die Zwischenablage mit dieser Gegenstelle? Gilt in beiden
    /// Rollen und wirkt nur, wenn der andere Mac es ebenfalls eingeschaltet hat.
    public var sharesClipboard: Bool

    public init(
        id: String, name: String, mayControlThisMac: Bool, requiresConfirmation: Bool, maySendFilesToThisMac: Bool = false,
        sharesClipboard: Bool = false
    ) {
        self.sharesClipboard = sharesClipboard
        self.id = id
        self.name = name
        self.mayControlThisMac = mayControlThisMac
        self.requiresConfirmation = requiresConfirmation
        self.maySendFilesToThisMac = maySendFilesToThisMac
    }

    /// Einträge aus Fassungen vor der Dateiübertragung kennen das Recht nicht: Sie lesen sich als «nicht erlaubt».
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        mayControlThisMac = try container.decode(Bool.self, forKey: .mayControlThisMac)
        requiresConfirmation = try container.decode(Bool.self, forKey: .requiresConfirmation)
        maySendFilesToThisMac = try container.decodeIfPresent(Bool.self, forKey: .maySendFilesToThisMac) ?? false
        sharesClipboard = try container.decodeIfPresent(Bool.self, forKey: .sharesClipboard) ?? false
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

    /// Was beim Start aus den gespeicherten Einstellungen wird.
    public struct Startup: Equatable, Sendable {
        public var directory: PeerDirectory
        /// Das Verzeichnis hat sich gegenüber dem Gespeicherten geändert und soll gesichert werden.
        public var needsSave: Bool
        /// Gespeichert war etwas, aber es liess sich nicht lesen. Das Verzeichnis ist dann leer.
        public var isDamaged: Bool
    }

    /// Liest das gespeicherte Verzeichnis und übernimmt, wo vorgesehen, den Schlüssel aus der Zeit mit einem
    /// einzigen gemeinsamen Schlüssel.
    ///
    /// Unlesbar Gespeichertes ist **keine** Ersteinrichtung: Sonst bekäme der alte Schlüssel wieder das Recht,
    /// diesen Mac ohne Rückfrage zu steuern, auch wenn es ihm inzwischen entzogen war. Das Verzeichnis beginnt
    /// dann leer – niemand darf steuern, bis die Gegenstellen neu eingerichtet sind.
    ///
    /// - Parameters:
    ///   - stored: die gespeicherten Daten, `nil`, wenn nie etwas gespeichert wurde.
    ///   - legacyTakeoverBlocked: Es gab schon einmal ein unlesbares Verzeichnis; der alte Schlüssel wird nie
    ///     mehr von selbst übernommen.
    ///   - hasLegacyKey: wird nur gefragt, wenn eine Übernahme in Frage kommt (Zugriff auf den Schlüsselbund).
    public static func startup(stored: Data?, legacyTakeoverBlocked: Bool, hasLegacyKey: () -> Bool) -> Startup {
        var directory = PeerDirectory()
        if let stored {
            guard let decoded = try? JSONDecoder().decode(PeerDirectory.self, from: stored) else {
                return Startup(directory: PeerDirectory(), needsSave: false, isDamaged: true)
            }
            directory = decoded
        }
        guard !legacyTakeoverBlocked, directory.record(id: PairingTransport.legacyIdentity) == nil, hasLegacyKey() else {
            return Startup(directory: directory, needsSave: false, isDamaged: false)
        }
        initial(hasLegacyKey: true).records.forEach { directory.add($0) }
        return Startup(directory: directory, needsSave: true, isDamaged: false)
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
    /// Darf diese Gegenstelle Dateien an diesen Mac senden?
    public var maySendFiles: Bool
    /// Teilt der Host mit dieser Gegenstelle die Zwischenablage?
    public var sharesClipboard: Bool

    public init(
        credential: PairingCredential, name: String, requiresConfirmation: Bool, maySendFiles: Bool = false,
        sharesClipboard: Bool = false
    ) {
        self.sharesClipboard = sharesClipboard
        self.credential = credential
        self.name = name
        self.requiresConfirmation = requiresConfirmation
        self.maySendFiles = maySendFiles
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

    /// Dateien nimmt der Host nur von einer Gegenstelle an, die sich ausgewiesen hat und das Recht besitzt.
    /// Ohne Nachweis (ältere Fassung) nie – auch nicht, wenn nur ein Schlüssel in Frage kommt.
    public static func maySendFiles(provenIdentity: String?, peers: [HostPeer]) -> Bool {
        guard let provenIdentity else { return false }
        return peers.first { $0.credential.identity == provenIdentity }?.maySendFiles ?? false
    }

    /// Die Zwischenablage teilt der Host nur mit einer Gegenstelle, die sich ausgewiesen hat und für die es
    /// eingeschaltet ist. Ohne Nachweis nie.
    public static func sharesClipboard(provenIdentity: String?, peers: [HostPeer]) -> Bool {
        guard let provenIdentity else { return false }
        return peers.first { $0.credential.identity == provenIdentity }?.sharesClipboard ?? false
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
