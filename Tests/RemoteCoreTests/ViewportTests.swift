import CoreGraphics
import Foundation
import Testing
@testable import RemoteCore

/// Der Fall aus der Praxis: 3440×1440 vom HAM-Mac in einem Fenster auf dem MacBook Air.
private func wideScreenInSmallWindow() -> Viewport {
    Viewport(videoSize: CGSize(width: 3440, height: 1440), viewSize: CGSize(width: 1376, height: 800))
}

@Test func fitShowsWholeImageCentered() {
    let viewport = wideScreenInSmallWindow()
    #expect(viewport.zoom == nil)
    #expect(abs(viewport.scale - 0.4) < 0.0001)
    // 3440×1440 bei 0.4 = 1376×576, vertikal zentriert.
    #expect(viewport.videoFrame == CGRect(x: 0, y: 112, width: 1376, height: 576))
    #expect(!viewport.isCropped)
    #expect(viewport.normalized(CGPoint(x: 688, y: 400)) == CGPoint(x: 0.5, y: 0.5))
    // Im schwarzen Rand: auf den Bildrand gelegt.
    #expect(viewport.normalized(CGPoint(x: 0, y: 0)) == CGPoint(x: 0, y: 0))
    #expect(viewport.normalized(CGPoint(x: 1376, y: 800)) == CGPoint(x: 1, y: 1))
}

@Test func zoomShowsCropAndMapsPointerThroughOffset() {
    var viewport = wideScreenInSmallWindow()
    viewport.setZoom(1)
    #expect(viewport.isCropped)
    #expect(viewport.displayedSize == CGSize(width: 3440, height: 1440))
    // Standard-Anker ist die Fenstermitte: Die Bildmitte bleibt in der Mitte.
    #expect(viewport.normalized(CGPoint(x: 688, y: 400)) == CGPoint(x: 0.5, y: 0.5))
    #expect(viewport.offset == CGPoint(x: 1032, y: 320))
    // Linke obere Fensterecke zeigt auf Bildpunkt (1032, 320).
    let corner = viewport.normalized(.zero)!
    #expect(abs(corner.x * 3440 - 1032) < 0.001)
    #expect(abs(corner.y * 1440 - 320) < 0.001)
}

@Test func zoomKeepsImagePointUnderPointer() {
    var viewport = wideScreenInSmallWindow()
    let pointer = CGPoint(x: 1000, y: 300)
    let before = viewport.normalized(pointer)!
    viewport.setZoom(1, anchor: pointer)
    let after = viewport.normalized(pointer)!
    #expect(abs(before.x - after.x) < 0.0001)
    #expect(abs(before.y - after.y) < 0.0001)
    // Und zurück zum Einpassen: kein Ausschnitt mehr.
    viewport.setZoom(nil, anchor: pointer)
    #expect(viewport.offset == .zero)
    #expect(!viewport.isCropped)
}

@Test func panIsClampedToImage() {
    var viewport = wideScreenInSmallWindow()
    viewport.setZoom(1)
    #expect(viewport.pan(dx: -5000, dy: -5000) == true)
    #expect(viewport.offset == .zero)
    #expect(viewport.pan(dx: -10, dy: -10) == false)
    #expect(viewport.pan(dx: 99999, dy: 99999) == true)
    #expect(viewport.offset == CGPoint(x: 3440 - 1376, y: 1440 - 800))
    // Rechte untere Fensterecke ist jetzt die rechte untere Bildecke.
    #expect(viewport.normalized(CGPoint(x: 1376, y: 800)) == CGPoint(x: 1, y: 1))
}

@Test func edgePanOnlyNearEdgesAndOnlyTowardsHiddenContent() {
    var viewport = wideScreenInSmallWindow()
    // Eingepasst: nichts zu verschieben.
    #expect(viewport.edgePan(pointer: CGPoint(x: 1, y: 400), margin: 40, maxStep: 30) == .zero)
    viewport.setZoom(1)
    viewport.pan(dx: -5000, dy: -5000)  // ganz links oben
    // Am linken Rand, aber links kommt nichts mehr.
    #expect(viewport.edgePan(pointer: CGPoint(x: 1, y: 400), margin: 40, maxStep: 30) == .zero)
    // In der Mitte: keine Bewegung.
    #expect(viewport.edgePan(pointer: CGPoint(x: 688, y: 400), margin: 40, maxStep: 30) == .zero)
    // Am rechten Rand: nach rechts, direkt am Rand mit voller Geschwindigkeit, weiter innen langsamer.
    #expect(viewport.edgePan(pointer: CGPoint(x: 1376, y: 400), margin: 40, maxStep: 30) == CGVector(dx: 30, dy: 0))
    #expect(viewport.edgePan(pointer: CGPoint(x: 1356, y: 400), margin: 40, maxStep: 30) == CGVector(dx: 15, dy: 0))
    // Unten rechts: beide Richtungen.
    let diagonal = viewport.edgePan(pointer: CGPoint(x: 1376, y: 800), margin: 40, maxStep: 30)
    #expect(diagonal == CGVector(dx: 30, dy: 30))
    // Zeiger ausserhalb der Ansicht: nichts.
    #expect(viewport.edgePan(pointer: CGPoint(x: 1400, y: 400), margin: 40, maxStep: 30) == .zero)
}

@Test func zoomStepsUpAndDownAndBackToFit() {
    var viewport = wideScreenInSmallWindow()  // eingepasst bei 0.4
    #expect(viewport.steppedZoom(larger: true) == 0.5)
    viewport.setZoom(0.5)
    #expect(viewport.steppedZoom(larger: true) == 0.75)
    // Kleiner als 0.5 gäbe es nur noch «einpassen».
    #expect(viewport.steppedZoom(larger: false) == nil)
    viewport.setZoom(2)
    #expect(viewport.steppedZoom(larger: true) == 2)
    #expect(viewport.steppedZoom(larger: false) == 1.5)
}

@Test func smallImageInLargeWindowIsCenteredNotCropped() {
    var viewport = Viewport(videoSize: CGSize(width: 800, height: 600), viewSize: CGSize(width: 1600, height: 1000))
    viewport.setZoom(1)
    #expect(!viewport.isCropped)
    #expect(viewport.videoFrame == CGRect(x: 400, y: 200, width: 800, height: 600))
    #expect(viewport.offset == .zero)
    // Verkleinern unter die Einpass-Grösse gibt es nicht: von 1.0 abwärts liegt alles unter fitScale (1.67).
    #expect(viewport.steppedZoom(larger: false) == nil)
}

@Test func resizingWindowKeepsOffsetValid() {
    var viewport = wideScreenInSmallWindow()
    viewport.setZoom(1)
    viewport.pan(dx: 99999, dy: 99999)
    viewport.viewSize = CGSize(width: 3000, height: 1440)
    #expect(viewport.offset == CGPoint(x: 440, y: 0))
    #expect(Viewport().normalized(.zero) == nil)
}
