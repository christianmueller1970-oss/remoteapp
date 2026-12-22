import Foundation

/// Warum eine Verbindung des Viewers geendet hat – so weit, wie es für die Frage «neu versuchen?» zählt.
public enum ConnectionEnd: Equatable, Sendable {
    /// Der Host hat mit einer Absage getrennt (abgelehnt, keine Antwort, besetzt).
    case dismissed(HostStatus)
    /// Seit zu langer Zeit kam nichts mehr an (`LivenessMonitor`).
    case interrupted
    /// Das System hat die Verbindung mit einem Fehler beendet oder sie kam gar nicht zustande.
    case lost
    /// Der Host hat ohne Absage geschlossen, etwa weil die App dort beendet wurde.
    case closedByHost
    /// Was ankam, war kein gültiger Datenstrom – kein Netzproblem.
    case invalidStream
}

/// Entscheidet ohne Netz und ohne eigene Uhr, ob der Viewer nach dem Ende einer Verbindung neu verbindet,
/// nach welcher Wartezeit, und wann er aufgibt.
///
/// Neu versucht wird nur, wenn schon Bild da war und die Verbindung ohne Absage des Host endete. Vor dem ersten
/// Bild ist ein Ende kein Aussetzer, sondern das Ergebnis des Verbindens; eine Absage ist eine Entscheidung
/// des Host, die ein Neuversuch nicht übergehen soll.
public struct ReconnectPolicy: Sendable {
    public enum Decision: Equatable, Sendable {
        /// Nach dieser Wartezeit neu verbinden.
        case retry(after: Duration)
        /// Die Zeit für Neuversuche ist um: stehen bleiben und «Erneut verbinden» anbieten.
        case giveUp
        /// Kein Neuversuch: Der Endgrund bleibt stehen.
        case stop
    }

    /// So lange nach dem Unterbruch wird höchstens neu versucht.
    public static let window: Duration = .seconds(60)
    /// Wartezeiten vor dem ersten, zweiten, … Neuversuch; die letzte gilt für alle weiteren.
    public static let delays: [Duration] = [.zero, .seconds(1), .seconds(2), .seconds(4), .seconds(8)]
    /// So lange darf ein Neuversuch brauchen, bis die Verbindung steht. Über Tailscale meldet das System
    /// einen unerreichbaren Host nicht von selbst; ohne diese Frist hinge ein Versuch bis zum Ende der Zeit.
    public static let connectTimeout: Duration = .seconds(5)

    /// So lange darf ein Neuversuch auf die Rückfrage am Host warten. Der Host sagt nach 30 s selbst ab;
    /// kommt auch diese Absage nicht an, ist das Netz erneut weg und der Versuch gescheitert.
    public static let confirmationTimeout: Duration = .seconds(40)

    private var hadPicture = false
    /// Beginn der laufenden Folge von Neuversuchen; `nil`, solange keine läuft.
    private var retryingSince: ContinuousClock.Instant?
    private var attempts = 0

    public init() {}

    /// Läuft gerade eine Folge von Neuversuchen?
    public var isRetrying: Bool { retryingSince != nil }

    /// Der Host schickt Bild: Die Verbindung steht, eine laufende Folge ist zu Ende.
    public mutating func pictureStarted() {
        hadPicture = true
        retryingSince = nil
        attempts = 0
    }

    /// Die Verbindung – die ursprüngliche oder ein Neuversuch – ist zu Ende.
    public mutating func connectionEnded(_ end: ConnectionEnd, at now: ContinuousClock.Instant) -> Decision {
        switch end {
        case .dismissed, .invalidStream:
            retryingSince = nil
            attempts = 0
            return .stop
        case .interrupted, .lost, .closedByHost:
            break
        }
        guard hadPicture else { return .stop }
        let since = retryingSince ?? now
        let delay = Self.delays[min(attempts, Self.delays.count - 1)]
        guard (now - since) + delay < Self.window else {
            retryingSince = nil
            attempts = 0
            return .giveUp
        }
        retryingSince = since
        attempts += 1
        return .retry(after: delay)
    }

    /// «Erneut verbinden» wurde gewählt: Es beginnt eine neue Folge, der erste Versuch läuft sofort.
    public mutating func retryRequested(at now: ContinuousClock.Instant) {
        hadPicture = true
        retryingSince = now
        attempts = 1
    }
}
