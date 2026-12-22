/// Verwaltet den einzigen Viewer-Platz des Hosts.
/// Verbindungen ohne abgeschlossenen TLS-Handshake gelten nur als «unbestätigt» und belegen den Platz nicht –
/// sonst könnte ein blosser Port-Test einen echten Viewer aussperren.
///
/// Ist der Platz besetzt, kann ihn nur dieselbe Gegenstelle übernehmen, und nur mit gültigem Nachweis: Fällt
/// beim Viewer das Netz aus, hält der Host dessen Verbindung noch lange für lebendig, und der Neuversuch
/// desselben Viewers bekäme sonst «besetzt». Jede andere Gegenstelle wird weiterhin abgewiesen.
public struct ViewerSlot<ID: Hashable> {
    /// Ergebnis des abgeschlossenen Handshakes.
    public enum Authentication: Equatable {
        /// Der Platz war frei: Diese Verbindung ist jetzt der Viewer.
        case viewer
        /// Der Platz ist besetzt; die Verbindung darf mit ihrem Nachweis belegen, dass sie dieselbe Gegenstelle ist.
        /// `displacing`: eine frühere wartende Verbindung, die damit hinfällig ist und getrennt werden soll.
        case challenger(displacing: ID?)
        /// Besetzt, und ein Ablösen kommt nicht in Frage.
        case rejected
    }

    /// Ergebnis, nachdem sich die wartende Verbindung ausgewiesen hat.
    public enum ChallengeResult: Equatable {
        /// Dieselbe Gegenstelle: Sie übernimmt den Platz, diese Verbindung ist abgelöst.
        case replaced(ID)
        /// Der Platz ist inzwischen frei geworden: Die Verbindung wird wie jede erste zugelassen.
        case admitted
        /// Eine andere Gegenstelle hält den Platz (oder es war gar nicht die wartende Verbindung): «besetzt».
        case rejected
    }

    /// Obergrenze unbestätigter Verbindungen, damit sie nicht beliebig Ressourcen binden.
    public let maxPending: Int
    public private(set) var active: ID?
    /// Ausgewiesene Kennung des aktiven Viewers, sobald er Bild bekommt. `nil`, solange er noch auf Nachweis
    /// oder Bestätigung wartet, und bei einer älteren Gegenseite ohne Nachweis – dann kann niemand ablösen.
    public private(set) var activeIdentity: String?
    /// Höchstens eine Verbindung wartet darauf, sich als dieselbe Gegenstelle auszuweisen – immer die neueste:
    /// Bleibt ein Neuversuch mitten im Aufbau hängen, soll er den nächsten nicht aussperren.
    public private(set) var challenger: ID?
    private var pending: Set<ID> = []

    public init(maxPending: Int) {
        self.maxPending = maxPending
    }

    public func isPending(_ id: ID) -> Bool {
        pending.contains(id)
    }

    /// Neue, noch unbestätigte Verbindung aufnehmen. `false`, wenn die Obergrenze erreicht ist.
    public mutating func admit(_ id: ID) -> Bool {
        guard pending.count < maxPending, id != active, id != challenger else { return false }
        pending.insert(id)
        return true
    }

    /// Handshake geschafft. `canProve`: Die Gegenseite hat den Nachweis ausgehandelt.
    public mutating func authenticate(_ id: ID, canProve: Bool) -> Authentication {
        guard pending.remove(id) != nil else { return .rejected }
        guard active != nil else {
            active = id
            return .viewer
        }
        guard canProve, activeIdentity != nil else { return .rejected }
        let previous = challenger
        challenger = id
        return .challenger(displacing: previous)
    }

    /// Der aktive Viewer bekommt jetzt Bild. `provenIdentity`: Kennung aus seinem gültigen Nachweis.
    public mutating func activated(_ id: ID, provenIdentity: String?) {
        guard active == id else { return }
        activeIdentity = provenIdentity
    }

    /// Die wartende Verbindung hat sich mit gültigem Nachweis als `provenIdentity` ausgewiesen. Ist das die
    /// Gegenstelle des aktiven Viewers, übernimmt sie den Platz. Hat der Host die alte Verbindung inzwischen
    /// selbst aufgegeben, ist der Platz frei und sie bekommt ihn wie jede erste Verbindung – «besetzt» wäre
    /// dann falsch und beendete beim Viewer die Neuversuche.
    public mutating func resolveChallenge(_ id: ID, provenIdentity: String) -> ChallengeResult {
        guard challenger == id else { return .rejected }
        challenger = nil
        guard let displaced = active else {
            active = id
            return .admitted
        }
        guard activeIdentity == provenIdentity else { return .rejected }
        active = id
        // Die neue Verbindung durchläuft die Zulassung von vorn; bis sie Bild bekommt, kann niemand ablösen.
        activeIdentity = nil
        return .replaced(displaced)
    }

    /// Verbindung beendet. `true`, wenn es der aktive Viewer war.
    public mutating func remove(_ id: ID) -> Bool {
        pending.remove(id)
        if challenger == id { challenger = nil }
        guard active == id else { return false }
        active = nil
        activeIdentity = nil
        return true
    }
}
