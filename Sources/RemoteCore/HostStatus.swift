import Foundation

/// Was der Host einem Viewer mitteilt, solange (oder weil) er kein Bild schickt. Host → Viewer, Rahmentyp 5.
public enum HostStatus: UInt8, Sendable, CaseIterable {
    /// Am Host läuft die Rückfrage; das Bild kommt, sobald dort erlaubt wurde.
    case awaitingConfirmation = 1
    /// Am Host wurde «Ablehnen» gewählt.
    case declined = 2
    /// Am Host hat innert des Zeitlimits niemand geantwortet.
    case noAnswer = 3
    /// Es ist bereits ein anderer Viewer verbunden.
    case busy = 4

    /// Nach diesen Zuständen trennt der Host die Verbindung.
    public var isFinal: Bool { self != .awaitingConfirmation }

    /// Text für das Viewer-Fenster.
    public var viewerMessage: String {
        switch self {
        case .awaitingConfirmation: localized("Waiting for confirmation on the other Mac …")
        case .declined: localized("The connection was declined on the other Mac.")
        case .noAnswer: localized("Nobody responded to the prompt on the other Mac.")
        case .busy: localized("The other Mac is already being controlled by someone else.")
        }
    }

    public func encoded() -> Data { Data([rawValue]) }

    /// `nil` bei leerem Inhalt oder einem Zustand, den diese Fassung noch nicht kennt – dann wird er übergangen.
    public init?(decoding data: Data) {
        guard let first = data.first, let status = HostStatus(rawValue: first) else { return nil }
        self = status
    }
}
