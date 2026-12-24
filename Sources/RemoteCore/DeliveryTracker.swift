import Foundation

/// Empfangsbestätigung des Viewers für ein Bild: dessen Zeitstempel. Viewer → Host, Rahmentyp 16.
public struct VideoReceipt: Equatable, Sendable {
    public var ptsNanoseconds: Int64

    public init(ptsNanoseconds: Int64) {
        self.ptsNanoseconds = ptsNanoseconds
    }

    /// `nil` bei zu kurzem Inhalt. Weitere Bytes (spätere Fassung) werden übergangen.
    public init?(decoding data: Data) {
        guard data.count >= 8 else { return nil }
        ptsNanoseconds = Int64(bitPattern: data.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    }

    public func encoded() -> Data {
        var out = Data(capacity: 8)
        out.appendBigEndian(UInt64(bitPattern: ptsNanoseconds))
        return out
    }
}

/// Führt beim Host Buch darüber, welche Bilder der Viewer bestätigt hat – reine Logik ohne Netz.
///
/// Der Rückstau im eigenen Socket zeigt einen Stau erst, wenn die Puffer des Systems und der Leitung voll
/// sind; bis dahin liegen schon Sekunden an Bild unterwegs. Die Bestätigungen zeigen ihn sofort: Was längst
/// angekommen sein müsste und nicht bestätigt ist, ist überfällig. Und was bestätigt wird, ist genau das, was
/// die Leitung trägt.
///
/// Zeiten sind Sekunden einer beliebigen, gleichmässig laufenden Uhr des Host; die Uhr des Viewers spielt
/// keine Rolle.
public struct DeliveryTracker: Sendable {
    private struct Entry {
        var pts: Int64
        var bytes: Int
        var queuedAt: Double
    }

    /// Unbestätigte Bilder, ältestes zuerst.
    private var unconfirmed: [Entry] = []
    /// Mehr wird nicht nachgehalten; so wächst die Liste nicht, wenn ein Viewer das Bestätigen einstellt.
    private static let capacity = 4096
    private var deliveredBytes = 0
    /// Kürzeste Laufzeit (Versand bis Bestätigung) im laufenden und im vorigen Zeitfenster. Zwei Fenster, damit
    /// ein Wechsel auf einen längeren Weg nach kurzer Zeit als neue Grundlaufzeit gilt.
    private var shortest: (current: Double, previous: Double) = (.infinity, .infinity)
    private var windowStart = 0.0
    private static let window = 15.0
    /// So viel über der Grundlaufzeit darf eine Bestätigung ausbleiben, bevor das Bild als überfällig gilt.
    private static let grace = 0.15

    /// Hat der Viewer Bestätigungen angekündigt oder je etwas bestätigt? Ältere Fassungen tun beides nie; dann
    /// taugen die Werte hier nichts.
    public var isReporting: Bool { expectsReceipts || hasReceived }
    /// Der Viewer hat angekündigt, dass er bestätigt.
    public var expectsReceipts = false
    private var hasReceived = false
    private var firstQueuedAt: Double?
    /// Grösse und Laufzeit dessen, was die erste Bestätigung abdeckt (in der Regel das erste, grosse Bild).
    /// War es lange unterwegs, ist das die erste Schätzung der Leitung.
    public private(set) var firstDelivery: (bytes: Int, seconds: Double)?
    /// Länger wartet der Host nicht auf die erste Bestätigung.
    private static let firstReceiptPatience = 15.0

    /// Wahr zwischen dem ersten Bild und dessen Bestätigung, wenn der Viewer sie angekündigt hat. In dieser
    /// Zeit ist über die Leitung noch nichts bekannt.
    public func awaitsFirstReceipt(at now: Double) -> Bool {
        guard expectsReceipts, !hasReceived, let firstQueuedAt else { return false }
        return now - firstQueuedAt < Self.firstReceiptPatience
    }

    public init() {}

    /// Ein Bild wurde dem Socket übergeben.
    public mutating func queued(pts: Int64, bytes: Int, at now: Double) {
        if unconfirmed.count >= Self.capacity {
            unconfirmed.removeFirst()
        }
        unconfirmed.append(Entry(pts: pts, bytes: bytes, queuedAt: now))
        if firstQueuedAt == nil { firstQueuedAt = now }
    }

    /// Der Viewer bestätigt ein Bild – und damit alle davor. Unbekannte Zeitstempel werden übergangen.
    public mutating func received(pts: Int64, at now: Double) {
        guard let index = unconfirmed.firstIndex(where: { $0.pts == pts }) else { return }
        if !hasReceived {
            hasReceived = true
            firstDelivery = (
                bytes: unconfirmed[...index].reduce(0) { $0 + $1.bytes },
                seconds: max(0, now - unconfirmed[0].queuedAt))
        }
        if now - windowStart >= Self.window {
            shortest = (.infinity, shortest.current)
            windowStart = now
        }
        shortest.current = min(shortest.current, max(0, now - unconfirmed[index].queuedAt))
        deliveredBytes += unconfirmed[...index].reduce(0) { $0 + $1.bytes }
        unconfirmed.removeSubrange(...index)
    }

    /// Ab diesem Verzug schickt der Host keine weiteren Bilder mehr, und unter diesem fährt er fort.
    public static let holdAboveDelay = 1.0
    public static let resumeBelowDelay = 0.3

    /// Soll der Host jetzt Bilder zurückhalten? `held`: ob er es gerade tut.
    ///
    /// Zurückgehalten wird zwischen dem ersten Bild und dessen Bestätigung und immer dann, wenn der Viewer weit
    /// hinterherhinkt. Bleibt die erste Bestätigung trotz Ankündigung aus, gilt der Viewer von da an als einer,
    /// der nicht bestätigt: Die Sperre fällt, und gemessen wird wieder am eigenen Socket.
    public mutating func holdsPictures(at now: Double, held: Bool) -> Bool {
        if expectsReceipts, !hasReceived, let firstQueuedAt, now - firstQueuedAt >= Self.firstReceiptPatience {
            expectsReceipts = false
        }
        guard isReporting else { return false }
        if awaitsFirstReceipt(at: now) { return true }
        let delay = delay(at: now)
        return held ? delay >= Self.resumeBelowDelay : delay > Self.holdAboveDelay
    }

    /// Seit dem letzten Aufruf bestätigte Bytes.
    public mutating func takeDeliveredBytes() -> Int {
        defer { deliveredBytes = 0 }
        return deliveredBytes
    }

    /// Bytes der Bilder, deren Bestätigung überfällig ist. Ein einzelnes überfälliges Bild zählt nicht: Ein
    /// grosses Bild ist an einer langsamen Leitung eben länger unterwegs. Ein Stau ist es erst, wenn dahinter
    /// weitere warten.
    public func overdueBytes(at now: Double) -> Int {
        let base = min(shortest.current, shortest.previous)
        guard base.isFinite else { return 0 }
        let deadline = now - base - Self.grace
        let overdue = unconfirmed.prefix { $0.queuedAt <= deadline }
        return overdue.count >= 2 ? overdue.reduce(0) { $0 + $1.bytes } : 0
    }

    /// Alter des ältesten unbestätigten Bildes in Sekunden: so weit hinkt der Viewer höchstens hinterher.
    public func delay(at now: Double) -> Double {
        unconfirmed.first.map { max(0, now - $0.queuedAt) } ?? 0
    }
}
