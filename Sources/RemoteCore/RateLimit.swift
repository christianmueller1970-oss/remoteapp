import Foundation

/// Obergrenze für die Datenrate des Bildes, gewählt im Viewer-Fenster. Viewer → Host, Rahmentyp 15.
///
/// Über die Leitung geht nur die Nummer einer Stufe, nie eine freie Zahl: Die Gegenstelle soll dem Host keine
/// beliebige Bitrate vorgeben können. Unbekannte Stufen (neuerer Viewer) übergeht der Host.
public enum RateLimit: UInt8, Sendable, CaseIterable {
    /// Wie bisher: bis 10 Mbit/s.
    case unlimited = 0
    case economy = 1
    case minimal = 2

    /// Höchste mittlere Bitrate des Bildes in bit/s.
    public var maxBitRate: Int {
        switch self {
        case .unlimited: 10_000_000
        case .economy: 3_000_000
        case .minimal: 1_000_000
        }
    }

    /// Bezeichnung in der Auswahl des Viewer-Fensters.
    public var label: String {
        switch self {
        case .unlimited: localized("Unlimited")
        case .economy: localized("Economical")
        case .minimal: localized("Minimal")
        }
    }

    public func encoded() -> Data { Data([rawValue]) }

    /// `nil` bei leerem Inhalt oder einer Stufe, die diese Fassung noch nicht kennt – dann bleibt alles, wie es ist.
    public init?(decoding data: Data) {
        guard let first = data.first, let limit = RateLimit(rawValue: first) else { return nil }
        self = limit
    }
}
