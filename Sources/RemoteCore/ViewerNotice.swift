import Foundation

/// Was mittig im Viewer-Fenster steht, solange kein Bild zu sehen ist.
///
/// Der Hinweis darf nie etwas versprechen, das nicht mehr eintreten kann: Endet die Verbindung, bevor ein Bild
/// kam, ersetzt der Endgrund jede Wartemeldung.
public struct ViewerNotice: Equatable, Sendable {
    public private(set) var text: String?
    private var hasPicture = false
    private var ended = false

    public init() {}

    /// Der Host teilt mit, warum (noch) kein Bild kommt.
    public mutating func hostStatus(_ status: HostStatus) {
        guard !ended, !hasPicture else { return }
        text = status.viewerMessage
    }

    /// Das erste Bildformat ist da: Ab jetzt zeigt das Fenster den entfernten Bildschirm.
    public mutating func pictureStarted() {
        guard !ended else { return }
        hasPicture = true
        text = nil
    }

    /// Die Verbindung ist endgültig beendet. Über einem stehenden Bild bleibt es beim Fenstertitel.
    public mutating func connectionEnded(reason: String) {
        guard !ended else { return }
        ended = true
        if !hasPicture { text = reason }
    }
}
