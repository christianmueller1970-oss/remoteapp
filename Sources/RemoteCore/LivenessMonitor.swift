import Foundation

/// Entscheidet, ob eine Verbindung noch lebt – ohne Netz und ohne eigene Uhr.
///
/// Das System meldet einen Netzausfall über Tailscale nicht, und bei stehendem Bild schickt ein Host von sich aus
/// nichts. Stille bedeutet deshalb nur dann einen Unterbruch, wenn der Host ein Lebenszeichen angekündigt hat
/// (`HostCapabilities.heartbeat`); gegen ältere Hosts bleibt die Überwachung aus.
public struct LivenessMonitor: Sendable {
    /// So lange darf nichts ankommen: zwei Lebenszeichen verpasst, das dritte überfällig. Gemessen kamen sie
    /// über WLAN und Tethering in Abständen von höchstens 2,2 s an.
    public static let silenceLimit: Duration = .seconds(3 * Heartbeat.interval)

    private var lastReceived: ContinuousClock.Instant?
    public private(set) var isWatching = false

    public init() {}

    /// Der Host hat gesagt, was er anbietet. Die Frist beginnt mit dieser Mitteilung.
    public mutating func hostAnnounced(_ capabilities: HostCapabilities, at now: ContinuousClock.Instant) {
        isWatching = capabilities.contains(.heartbeat)
        lastReceived = now
    }

    /// Es ist etwas angekommen, gleich was: Bild, Lebenszeichen, Zwischenablage.
    public mutating func received(at now: ContinuousClock.Instant) {
        lastReceived = now
    }

    /// Gilt die Verbindung als unterbrochen?
    public func isInterrupted(at now: ContinuousClock.Instant) -> Bool {
        guard isWatching, let lastReceived else { return false }
        return now - lastReceived > Self.silenceLimit
    }
}
