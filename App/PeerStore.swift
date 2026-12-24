import Foundation
import RemoteCore

/// Die Gegenstellen dieses Mac: Namen und Rechte in den Einstellungen, die Schlüssel im Schlüsselbund.
@MainActor
final class PeerStore {
    private let settings = AppSettings()
    private(set) var directory: PeerDirectory
    /// Wird nach jeder Änderung aufgerufen (ein laufender Host muss die Schlüssel neu laden).
    var onChange: (() -> Void)?

    /// Die gespeicherten Gegenstellen liessen sich beim Start nicht lesen; das Verzeichnis ist leer. Bleibt
    /// stehen, bis wieder eine Gegenstelle eingerichtet ist.
    private(set) var loadProblem = false

    init() {
        // Übernahme: Der Schlüssel aus der Zeit mit genau einem gemeinsamen Schlüssel wird zur ersten Gegenstelle.
        // Er bleibt an seinem Platz im Schlüsselbund. Ist er nicht lesbar, wird beim nächsten Start erneut geprüft.
        let stored = settings.storedPeerDirectory
        let startup = PeerDirectory.startup(
            stored: stored, legacyTakeoverBlocked: settings.peerDirectoryWasDamaged,
            hasLegacyKey: { (try? PairingKeyStore.load()) != nil })
        directory = startup.directory
        if startup.isDamaged, let stored {
            // Nichts überschreiben: Das Unlesbare bleibt zur Seite gelegt, und bis zur nächsten Änderung auch
            // an seinem Platz – so meldet sich der Fehler bei jedem Start, bis neu eingerichtet ist.
            settings.keepDamagedPeerDirectory(stored)
            settings.peerDirectoryWasDamaged = true
            loadProblem = true
        } else if startup.needsSave {
            settings.peerDirectory = directory
        }
    }

    var records: [PeerRecord] { directory.records }

    func credential(for id: String) throws -> PairingCredential? {
        guard directory.record(id: id) != nil, let key = try PairingKeyStore.load(identity: id) else { return nil }
        return PairingCredential(identity: id, key: key)
    }

    /// Text zum Übertragen auf den anderen Mac.
    func code(for id: String) throws -> String? {
        try credential(for: id).map(PairingCode.text(for:))
    }

    /// Genau die Gegenstellen, die diesen Mac steuern dürfen.
    func hostPeers() throws -> [HostPeer] {
        try records.filter(\.mayControlThisMac).compactMap { record in
            try credential(for: record.id).map {
                HostPeer(
                    credential: $0, name: record.name, requiresConfirmation: record.requiresConfirmation,
                    maySendFiles: record.maySendFilesToThisMac, sharesClipboard: record.sharesClipboard)
            }
        }
    }

    /// Neue Gegenstelle mit frisch erzeugtem Schlüssel; zunächst ohne Rechte.
    @discardableResult
    func create(name: String) throws -> PeerRecord {
        let record = PeerRecord.new(id: PeerIdentity.generate(), name: name)
        try PairingKeyStore.store(try PairingKeyStore.generate(), identity: record.id, replace: false)
        save { $0.add(record) }
        return record
    }

    enum ImportError: Error {
        /// Für diese Kennung gibt es schon eine Gegenstelle (mit diesem Namen).
        case alreadyExists(String)
    }

    /// Übernimmt einen Schlüssel, der auf einem anderen Mac erzeugt wurde; die neue Gegenstelle hat zunächst
    /// keine Rechte. Ein Schlüssel für eine bereits bekannte Kennung wird abgelehnt: Sonst bekäme ein fremder
    /// Schlüssel stillschweigend die Rechte, die der bisherige Eintrag hat.
    @discardableResult
    func importCode(_ text: String, name: String) throws -> PeerRecord {
        let credential = try PairingCode.credential(fromText: text)
        if let existing = directory.record(id: credential.identity) {
            throw ImportError.alreadyExists(existing.name)
        }
        try PairingKeyStore.store(credential.key, identity: credential.identity, replace: true)
        let record = PeerRecord.new(id: credential.identity, name: name)
        save { $0.add(record) }
        return record
    }

    func update(_ record: PeerRecord) {
        guard directory.record(id: record.id) != record else { return }
        save { $0.add(record) }
    }

    /// Entfernt die Gegenstelle samt Schlüssel. Sie kann sich danach nicht mehr verbinden.
    func remove(id: String) throws {
        try PairingKeyStore.delete(identity: id)
        save { $0.remove(id: id) }
    }

    private func save(_ change: (inout PeerDirectory) -> Void) {
        change(&directory)
        settings.peerDirectory = directory
        loadProblem = false
        onChange?()
    }
}
