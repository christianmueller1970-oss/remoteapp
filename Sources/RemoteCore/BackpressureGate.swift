/// Rückstau-Steuerung für den Versand: Solange zu viele Bytes unversendet sind, wird nichts Neues kodiert.
/// Das jeweils neueste zurückgehaltene Element bleibt aber aufbewahrt und wird nachgereicht, sobald der
/// Rückstau abgebaut ist – sonst bliebe bei danach ruhendem Bildschirm ein veraltetes Bild stehen.
public struct BackpressureGate<Item> {
    public let limit: Int
    public private(set) var pendingBytes = 0
    private var deferred: Item?

    public init(limit: Int) {
        self.limit = limit
    }

    public var isBlocked: Bool { pendingBytes >= limit }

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
        pendingBytes = 0
        deferred = nil
    }
}
