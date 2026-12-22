import ApplicationServices
import CoreGraphics
import Foundation
import RemoteCore

/// Setzt empfangene Eingaben als `CGEvent` ab. Braucht das Recht «Bedienungshilfen»;
/// ohne dieses verwirft macOS die Ereignisse stillschweigend.
/// Nicht threadsicher: wird nur auf der Queue der `HostSession` benutzt.
final class InputInjector {
    /// Lage des aufgenommenen Bildschirms im globalen Koordinatensystem (Punkte, Ursprung oben links).
    var displayBounds: CGRect = .zero

    private let source = CGEventSource(stateID: .hidSystemState)
    private var pressedButtons: Set<UInt8> = []
    private var pressedKeys: Set<UInt16> = []
    private var warnedUntrusted = false

    /// Wird einmal aufgerufen, wenn Eingaben mangels Bedienungshilfen-Recht verworfen werden.
    var onBlocked: (() -> Void)?

    func handle(_ event: InputEvent) {
        guard HostPermissions.isAccessibilityTrusted(prompt: false) else {
            if !warnedUntrusted {
                warnedUntrusted = true
                onBlocked?()
            }
            return
        }
        switch event {
        case .mouseMove(let x, let y):
            guard let position = point(x, y) else { return }
            // Bei gedrückter Taste erwartet macOS «dragged» statt «moved».
            let (type, button): (CGEventType, CGMouseButton) =
                if pressedButtons.contains(0) { (.leftMouseDragged, .left) }
                else if pressedButtons.contains(1) { (.rightMouseDragged, .right) }
                else if let other = pressedButtons.min() { (.otherMouseDragged, Self.cgButton(other)) }
                else { (.mouseMoved, .left) }
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: button)?
                .post(tap: .cghidEventTap)

        case .mouseButton(let button, let isDown, let clickCount, let x, let y):
            guard let position = point(x, y) else { return }
            // Ein «up» ohne vorheriges «down» dieser Sitzung wird nicht weitergegeben.
            guard isDown || pressedButtons.contains(button) else { return }
            if isDown { pressedButtons.insert(button) } else { pressedButtons.remove(button) }
            postButton(button, isDown: isDown, clickCount: clickCount, at: position)

        case .scroll(let deltaX, let deltaY):
            CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                    wheel1: deltaY, wheel2: deltaX, wheel3: 0)?
                .post(tap: .cghidEventTap)

        case .key(let keyCode, let isDown, let modifierFlags):
            guard isDown || pressedKeys.contains(keyCode) else { return }
            if isDown { pressedKeys.insert(keyCode) } else { pressedKeys.remove(keyCode) }
            postKey(keyCode, isDown: isDown, flags: CGEventFlags(rawValue: modifierFlags))
        }
    }

    /// Lässt alles los, was der Viewer gedrückt hielt – sonst bleiben nach einem Abbruch Tasten hängen.
    func releaseAll() {
        guard HostPermissions.isAccessibilityTrusted(prompt: false) else { return }
        let position = CGEvent(source: nil)?.location ?? .zero
        for button in pressedButtons {
            postButton(button, isDown: false, clickCount: 1, at: position)
        }
        for keyCode in pressedKeys {
            postKey(keyCode, isDown: false, flags: [])
        }
        pressedButtons = []
        pressedKeys = []
    }

    private func postButton(_ button: UInt8, isDown: Bool, clickCount: UInt8, at position: CGPoint) {
        let type: CGEventType = switch button {
        case 0: isDown ? .leftMouseDown : .leftMouseUp
        case 1: isDown ? .rightMouseDown : .rightMouseUp
        default: isDown ? .otherMouseDown : .otherMouseUp
        }
        guard let event = CGEvent(
            mouseEventSource: source, mouseType: type, mouseCursorPosition: position,
            mouseButton: Self.cgButton(button))
        else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(max(clickCount, 1)))
        event.post(tap: .cghidEventTap)
    }

    private func postKey(_ keyCode: UInt16, isDown: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown) else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint? {
        guard x.isFinite, y.isFinite, !displayBounds.isEmpty else { return nil }
        // Knapp innerhalb bleiben: die rechte/untere Kante gehört nicht mehr zum Bildschirm.
        let px = displayBounds.minX + min(max(x, 0), 1) * (displayBounds.width - 1)
        let py = displayBounds.minY + min(max(y, 0), 1) * (displayBounds.height - 1)
        return CGPoint(x: px, y: py)
    }

    private static func cgButton(_ button: UInt8) -> CGMouseButton {
        CGMouseButton(rawValue: UInt32(button)) ?? .center
    }
}
