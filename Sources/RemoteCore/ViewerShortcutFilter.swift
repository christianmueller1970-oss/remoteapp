import Foundation

/// Entscheidet, ob ein Tastendruck im Viewer die Darstellung umschaltet oder an den Host geht.
///
/// Zusammengehörige Tastenereignisse bleiben beisammen: Wer das «gedrückt» bekommen hat (Host oder Viewer),
/// bekommt auch das «losgelassen» – unabhängig davon, welche Sondertasten dazwischen dazukamen oder wegfielen.
public struct ViewerShortcutFilter: Sendable {
    public enum Decision: Equatable, Sendable {
        /// An den Host weitergeben.
        case forward
        /// Zoomstufe wechseln; geht nicht an den Host.
        case zoom(larger: Bool)
        /// Gehört zu einem lokal behandelten Tastendruck; geht nicht an den Host.
        case swallow
    }

    public static let arrowUp: UInt16 = 126
    public static let arrowDown: UInt16 = 125

    /// Tasten, deren «gedrückt» lokal behandelt wurde.
    private var localKeys: Set<UInt16> = []

    public init() {}

    /// - Parameters:
    ///   - shortcutModifiersHeld: ctrl, alt und cmd sind alle gehalten.
    ///   - heldAtHost: Tasten, die der Host gerade als gedrückt kennt.
    public mutating func decide(
        isDown: Bool, keyCode: UInt16, shortcutModifiersHeld: Bool, heldAtHost: Set<UInt16>
    ) -> Decision {
        if localKeys.contains(keyCode) {
            // Tastenwiederholung oder Loslassen eines lokal behandelten Drucks.
            if !isDown { localKeys.remove(keyCode) }
            return .swallow
        }
        guard isDown, shortcutModifiersHeld, keyCode == Self.arrowUp || keyCode == Self.arrowDown,
              !heldAtHost.contains(keyCode)
        else { return .forward }
        localKeys.insert(keyCode)
        return .zoom(larger: keyCode == Self.arrowUp)
    }

    /// Das Fenster hat den Fokus verloren: Die «losgelassen»-Ereignisse kommen nicht mehr an.
    public mutating func reset() {
        localKeys = []
    }
}
