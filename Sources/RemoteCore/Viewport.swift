import CoreGraphics
import Foundation

/// Welcher Teil des entfernten Bildes im Viewer-Fenster zu sehen ist, und wo.
///
/// Zwei Betriebsarten: «einpassen» (das ganze Bild, so gross wie es ins Fenster passt) und «Zoom» (feste
/// Vergrösserung, das Fenster zeigt einen verschiebbaren Ausschnitt). Alle Koordinaten in Punkten der Ansicht,
/// Ursprung oben links.
public struct Viewport: Equatable, Sendable {
    /// Wählbare Vergrösserungen: Punkte im Viewer je Bildpunkt des entfernten Bildes.
    public static let zoomSteps: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    /// Grösse des entfernten Bildes in Bildpunkten.
    public var videoSize: CGSize { didSet { clampOffset() } }
    /// Grösse der Ansicht im Viewer-Fenster.
    public var viewSize: CGSize { didSet { clampOffset() } }
    /// Feste Vergrösserung, oder `nil` für «einpassen».
    public private(set) var zoom: Double?
    /// Linke obere Ecke des sichtbaren Ausschnitts im vergrösserten Bild.
    public private(set) var offset = CGPoint.zero

    public init(videoSize: CGSize = .zero, viewSize: CGSize = .zero) {
        self.videoSize = videoSize
        self.viewSize = viewSize
    }

    private var isUsable: Bool {
        videoSize.width > 0 && videoSize.height > 0 && viewSize.width > 0 && viewSize.height > 0
    }

    /// Vergrösserung, bei der das ganze Bild gerade ins Fenster passt.
    public var fitScale: Double {
        guard isUsable else { return 0 }
        return min(viewSize.width / videoSize.width, viewSize.height / videoSize.height)
    }

    public var scale: Double { zoom ?? fitScale }

    /// Grösse des ganzen Bildes bei der aktuellen Vergrösserung.
    public var displayedSize: CGSize {
        CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
    }

    /// Wo das ganze Bild in der Ansicht liegt. Ragt es über die Ansicht hinaus, ist nur ein Ausschnitt sichtbar;
    /// ist es kleiner, wird es zentriert.
    public var videoFrame: CGRect {
        let size = displayedSize
        func origin(_ displayed: CGFloat, _ view: CGFloat, _ offset: CGFloat) -> CGFloat {
            displayed <= view ? (view - displayed) / 2 : -offset
        }
        return CGRect(
            x: origin(size.width, viewSize.width, offset.x),
            y: origin(size.height, viewSize.height, offset.y),
            width: size.width, height: size.height)
    }

    /// Wahr, wenn nicht das ganze Bild sichtbar ist.
    public var isCropped: Bool {
        displayedSize.width > viewSize.width + 0.5 || displayedSize.height > viewSize.height + 0.5
    }

    /// Position im entfernten Bild (0…1, Ursprung oben links) für einen Punkt der Ansicht.
    /// Punkte neben dem Bild werden auf dessen Rand gelegt.
    public func normalized(_ point: CGPoint) -> CGPoint? {
        let frame = videoFrame
        guard isUsable, frame.width > 0, frame.height > 0 else { return nil }
        return CGPoint(
            x: min(max((point.x - frame.minX) / frame.width, 0), 1),
            y: min(max((point.y - frame.minY) / frame.height, 0), 1))
    }

    /// Stellt die Vergrösserung um. Mit `anchor` bleibt die Bildstelle unter diesem Punkt der Ansicht stehen
    /// (z. B. unter dem Mauszeiger).
    public mutating func setZoom(_ newZoom: Double?, anchor: CGPoint? = nil) {
        let anchorPoint = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let fraction = normalized(anchorPoint)
        zoom = newZoom
        if let fraction {
            let size = displayedSize
            offset = CGPoint(
                x: fraction.x * size.width - anchorPoint.x,
                y: fraction.y * size.height - anchorPoint.y)
        }
        clampOffset()
    }

    /// Verschiebt den Ausschnitt. Liefert `true`, wenn er sich bewegt hat.
    @discardableResult
    public mutating func pan(dx: CGFloat, dy: CGFloat) -> Bool {
        let before = offset
        offset = CGPoint(x: offset.x + dx, y: offset.y + dy)
        clampOffset()
        return offset != before
    }

    /// Wie weit der Ausschnitt in diesem Schritt wandern soll, wenn der Mauszeiger am Rand der Ansicht steht.
    /// Je näher am Rand, desto schneller; `maxStep` gilt direkt am Rand. Null, wenn dort nichts mehr kommt.
    public func edgePan(pointer: CGPoint, margin: CGFloat, maxStep: CGFloat) -> CGVector {
        // Der äusserste Rand zählt mit: Im Vollbild bleibt der Zeiger genau dort stehen.
        guard isUsable, margin > 0,
              (0...viewSize.width).contains(pointer.x), (0...viewSize.height).contains(pointer.y)
        else { return .zero }
        func step(_ position: CGFloat, _ view: CGFloat, _ displayed: CGFloat, _ offset: CGFloat) -> CGFloat {
            guard displayed > view else { return 0 }
            if position < margin, offset > 0 {
                return -maxStep * (margin - position) / margin
            }
            if position > view - margin, offset < displayed - view {
                return maxStep * (position - (view - margin)) / margin
            }
            return 0
        }
        let size = displayedSize
        return CGVector(
            dx: step(pointer.x, viewSize.width, size.width, offset.x),
            dy: step(pointer.y, viewSize.height, size.height, offset.y))
    }

    /// Nächste Stufe beim Vergrössern oder Verkleinern. `nil` heisst «einpassen»: kleiner als das ganze Bild
    /// im Fenster wird nicht gezoomt.
    public func steppedZoom(larger: Bool) -> Double? {
        let current = scale
        let tolerance = 0.001
        if larger {
            return Self.zoomSteps.first { $0 > current + tolerance } ?? zoom ?? Self.zoomSteps.last
        }
        guard let smaller = Self.zoomSteps.last(where: { $0 < current - tolerance }), smaller > fitScale + tolerance
        else { return nil }
        return smaller
    }

    private mutating func clampOffset() {
        let size = displayedSize
        offset = CGPoint(
            x: min(max(offset.x, 0), max(0, size.width - viewSize.width)),
            y: min(max(offset.y, 0), max(0, size.height - viewSize.height)))
    }
}
