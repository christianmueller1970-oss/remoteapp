import Foundation

/// Was mittig im Viewer-Fenster steht: solange kein Bild zu sehen ist, und über einem stehenden Bild,
/// sobald die Verbindung unterbrochen ist.
///
/// Der Hinweis darf nie etwas versprechen, das nicht mehr eintreten kann: Endet die Verbindung, bevor ein Bild
/// kam, ersetzt der Endgrund jede Wartemeldung.
public struct ViewerNotice: Equatable, Sendable {
    public private(set) var text: String?
    /// Das letzte Bild steht noch, lebt aber nicht mehr: abgedunkelt zeigen.
    public private(set) var dimsPicture = false
    /// Die Neuversuche sind vorbei; der Knopf «Erneut verbinden» gehört unter den Hinweis.
    public private(set) var offersRetry = false
    private var hasPicture = false
    private var ended = false

    public init() {}

    /// Der Host teilt mit, warum (noch) kein Bild kommt. Auch während eines Neuversuchs: Dann steht etwa
    /// die Rückfrage am Host über dem abgedunkelten Bild.
    public mutating func hostStatus(_ status: HostStatus) {
        guard !ended, !hasPicture || dimsPicture else { return }
        text = status.viewerMessage
    }

    /// Ein Bildformat ist da: Ab jetzt zeigt das Fenster den entfernten Bildschirm – zum ersten Mal oder wieder.
    public mutating func pictureStarted() {
        guard !ended else { return }
        hasPicture = true
        text = nil
        dimsPicture = false
        offersRetry = false
    }

    /// Die Verbindung ist unterbrochen, der Viewer versucht es von selbst neu.
    public mutating func interrupted() {
        guard !ended, hasPicture else { return }
        text = localized("Connection interrupted, reconnecting …")
        dimsPicture = true
        offersRetry = false
    }

    /// Die Zeit für Neuversuche ist um. Das Fenster bleibt stehen und bietet den Neuversuch von Hand an.
    public mutating func gaveUp() {
        guard !ended, hasPicture else { return }
        text = localized("Connection interrupted. The other Mac could not be reached.")
        dimsPicture = true
        offersRetry = true
    }

    /// Die Verbindung ist endgültig beendet. Über einem lebenden Bild bleibt es beim Fenstertitel; war das
    /// Bild schon abgedunkelt (Neuversuch), ersetzt der Endgrund den Hinweis.
    public mutating func connectionEnded(reason: String) {
        guard !ended else { return }
        ended = true
        offersRetry = false
        if !hasPicture || dimsPicture { text = reason }
    }
}
