/// Rückstau-Steuerung für den Versand: Solange zu viele Bytes unversendet sind, wird nichts Neues kodiert.
/// Das jeweils neueste zurückgehaltene Element bleibt aber aufbewahrt und wird nachgereicht, sobald der
/// Rückstau abgebaut ist – sonst bliebe bei danach ruhendem Bildschirm ein veraltetes Bild stehen.
public struct BackpressureGate<Item> {
    /// Lässt sich im Betrieb ändern; ein kleinerer Wert sperrt, bis der Rückstau darunter gefallen ist.
    public var limit: Int
    public private(set) var pendingBytes = 0
    private var deferred: Item?
    /// Von aussen gesperrt, unabhängig vom eigenen Rückstau – etwa, weil die Gegenseite weit hinterherhinkt.
    public private(set) var isHeld = false

    public init(limit: Int) {
        self.limit = limit
    }

    public var isBlocked: Bool { isHeld || pendingBytes >= limit }

    /// Sperrt oder gibt frei. Liefert beim Freigeben das zurückgehaltene Element, falls auch sonst nichts sperrt.
    public mutating func setHeld(_ held: Bool) -> Item? {
        isHeld = held
        guard !isBlocked, let item = deferred else { return nil }
        deferred = nil
        return item
    }

    /// Neues Element anbieten. Liefert es zurück, wenn es jetzt verarbeitet werden soll;
    /// bei Rückstau wird es zurückgehalten (und ersetzt ein älteres zurückgehaltenes).
    public mutating func offer(_ item: Item) -> Item? {
        if isBlocked {
            deferred = item
            return nil
        }
        deferred = nil
        return item
    }

    public mutating func didQueue(bytes: Int) {
        pendingBytes += bytes
    }

    /// Versand abgeschlossen. Liefert das zurückgehaltene Element, falls der Rückstau damit abgebaut ist.
    public mutating func didSend(bytes: Int) -> Item? {
        pendingBytes = max(0, pendingBytes - bytes)
        guard !isBlocked, let item = deferred else { return nil }
        deferred = nil
        return item
    }

    public mutating func reset() {
        isHeld = false
        pendingBytes = 0
        deferred = nil
    }
}
