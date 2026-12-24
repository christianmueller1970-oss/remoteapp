import Foundation

/// Bitte des Viewers um ein Schlüsselbild – wann sie hinausgeht und wie oft der Host ihr nachkommt.
///
/// Ein Schlüsselbild ist ein Vielfaches eines gewöhnlichen Bildes gross. Beide Seiten bremsen deshalb: Der
/// Viewer bittet nicht bei jedem verworfenen Bild neu, und der Host lässt sich nicht zu einer Flut zwingen.
public struct KeyframeRequestLimiter: Sendable {
    /// Mindestabstand zwischen zwei Bitten bzw. zwei erfüllten Bitten, in Sekunden.
    public static let interval: Double = 2

    private var last: Double?

    public init() {}

    /// `true`: Jetzt bitten bzw. der Bitte nachkommen. `now` in Sekunden einer gleichmässig laufenden Uhr.
    public mutating func allow(at now: Double) -> Bool {
        if let last, now - last < Self.interval { return false }
        last = now
        return true
    }

    /// Das Schlüsselbild ist da (oder die Verbindung neu): Die nächste Bitte geht sofort.
    public mutating func reset() {
        last = nil
    }
}
