/// Hält ein bereitstehendes Update zurück, solange eine Fernsteuerung läuft.
///
/// Die App meldet hier, ob sie gerade beschäftigt ist (Viewer verbunden oder eigenes Viewer-Fenster offen)
/// und ob ein Update bereitsteht. Die Rückgabewerte sagen, wann installiert werden darf.
public struct UpdateInstallGate: Sendable {
    public private(set) var isBusy = false
    public private(set) var hasPendingUpdate = false

    public init() {}

    /// Ein Update steht bereit. Liefert `true`, wenn es sofort installiert werden darf.
    public mutating func offerUpdate() -> Bool {
        hasPendingUpdate = true
        return !isBusy
    }

    /// Beschäftigt-Zustand hat sich geändert. Liefert `true`, wenn damit ein wartendes Update fällig wird.
    /// Bleibt der Zustand gleich, wird nichts ausgelöst – so startet nicht jede Menü-Aktualisierung eine Installation.
    public mutating func setBusy(_ busy: Bool) -> Bool {
        let wasBusy = isBusy
        isBusy = busy
        return hasPendingUpdate && wasBusy && !busy
    }

    /// Das Update ist erledigt oder hinfällig.
    public mutating func clear() {
        hasPendingUpdate = false
    }
}
