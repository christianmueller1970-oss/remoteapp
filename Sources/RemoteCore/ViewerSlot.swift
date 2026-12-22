/// Verwaltet den einzigen Viewer-Platz des Hosts.
/// Verbindungen ohne abgeschlossenen TLS-Handshake gelten nur als «unbestätigt» und belegen den Platz nicht –
/// sonst könnte ein blosser Port-Test einen echten Viewer aussperren.
public struct ViewerSlot<ID: Hashable> {
    /// Obergrenze unbestätigter Verbindungen, damit sie nicht beliebig Ressourcen binden.
    public let maxPending: Int
    public private(set) var active: ID?
    private var pending: Set<ID> = []

    public init(maxPending: Int) {
        self.maxPending = maxPending
    }

    public func isPending(_ id: ID) -> Bool {
        pending.contains(id)
    }

    /// Neue, noch unbestätigte Verbindung aufnehmen. `false`, wenn die Obergrenze erreicht ist.
    public mutating func admit(_ id: ID) -> Bool {
        guard pending.count < maxPending, id != active else { return false }
        pending.insert(id)
        return true
    }

    /// Handshake geschafft. `true`, wenn die Verbindung damit der Viewer wird;
    /// `false`, wenn sie unbekannt ist oder bereits ein Viewer verbunden ist.
    public mutating func authenticate(_ id: ID) -> Bool {
        guard pending.remove(id) != nil, active == nil else { return false }
        active = id
        return true
    }

    /// Verbindung beendet. `true`, wenn es der aktive Viewer war.
    public mutating func remove(_ id: ID) -> Bool {
        pending.remove(id)
        guard active == id else { return false }
        active = nil
        return true
    }
}
