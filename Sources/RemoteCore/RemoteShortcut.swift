import Foundation

/// Tastenkürzel, die macOS am Viewer selbst abfängt und die deshalb nie beim Host ankämen. Der Viewer schickt
/// sie auf Wunsch als fertige Folge von Tastenereignissen.
public enum RemoteShortcut: CaseIterable, Sendable {
    /// Cmd-Tab: zum zuletzt benutzten Programm.
    case appSwitcher
    /// Cmd-Leertaste: Spotlight (falls am Host so belegt).
    case spotlight
    /// Ctrl-Pfeil hoch: Mission Control.
    case missionControl
    /// Ctrl-Pfeil links bzw. rechts: zum benachbarten Schreibtisch.
    case desktopLeft
    case desktopRight
    // Alt-Cmd-Esc («Programme sofort beenden») fehlt mit Absicht: Als geschicktes Tastenereignis löst es am
    // Host nichts aus (geprüft am 2026-12-24 auf macOS 27.2, mit und ohne Pause zwischen den Ereignissen).

    private static let shift: UInt64 = 1 << 17
    private static let control: UInt64 = 1 << 18
    private static let command: UInt64 = 1 << 20
    /// Pfeiltasten tragen auf einer echten Tastatur diese beiden Bits; ohne sie erkennt macOS sie nicht überall.
    private static let arrowFlags: UInt64 = 1 << 21 | 1 << 23

    /// Sondertasten in der Reihenfolge, in der sie gedrückt werden (mehrere sind möglich): (Keycode der linken Taste, Bit).
    private var modifiers: [(keyCode: UInt16, flag: UInt64)] {
        switch self {
        case .appSwitcher, .spotlight: [(55, Self.command)]
        case .missionControl, .desktopLeft, .desktopRight: [(59, Self.control)]
        }
    }

    private var key: (keyCode: UInt16, extraFlags: UInt64) {
        switch self {
        case .appSwitcher: (48, 0)
        case .spotlight: (49, 0)
        case .missionControl: (126, Self.arrowFlags)
        case .desktopLeft: (123, Self.arrowFlags)
        case .desktopRight: (124, Self.arrowFlags)
        }
    }

    /// Die vollständige Folge: Sondertasten drücken, Taste drücken und loslassen, Sondertasten in umgekehrter
    /// Reihenfolge loslassen. Am Ende ist am Host nichts mehr gedrückt.
    public var events: [InputEvent] {
        var events: [InputEvent] = []
        var flags: UInt64 = 0
        for modifier in modifiers {
            flags |= modifier.flag
            events.append(.key(keyCode: modifier.keyCode, isDown: true, modifierFlags: flags))
        }
        events.append(.key(keyCode: key.keyCode, isDown: true, modifierFlags: flags | key.extraFlags))
        events.append(.key(keyCode: key.keyCode, isDown: false, modifierFlags: flags | key.extraFlags))
        for modifier in modifiers.reversed() {
            flags &= ~modifier.flag
            events.append(.key(keyCode: modifier.keyCode, isDown: false, modifierFlags: flags))
        }
        return events
    }
}

/// Merkt sich, welche Maustasten der Viewer am Host gedrückt hält. Verliert das Fenster den Fokus, lässt es alle
/// los – sonst zöge der Host weiter, obwohl am Viewer niemand mehr drückt. Ein «losgelassen», das danach doch
/// noch eintrifft, geht nicht ein zweites Mal hinaus.
public struct HeldMouseButtons: Sendable {
    private var held: Set<UInt8> = []
    private var position: (x: Double, y: Double) = (0, 0)

    public init() {}

    public var isEmpty: Bool { held.isEmpty }

    /// Für jedes Ereignis aufrufen, bevor es hinausgeht. `false`: nicht senden (die Taste ist am Host schon los).
    public mutating func shouldSend(_ event: InputEvent) -> Bool {
        switch event {
        case .mouseMove(let x, let y):
            position = (x, y)
        case .mouseButton(let button, let isDown, _, let x, let y):
            position = (x, y)
            if isDown {
                held.insert(button)
            } else if held.remove(button) == nil {
                return false
            }
        case .scroll, .key:
            break
        }
        return true
    }

    /// Lässt alles los, an der letzten bekannten Position. Liefert die Ereignisse, die dafür hinausmüssen.
    public mutating func releaseAll() -> [InputEvent] {
        let events = held.sorted().map {
            InputEvent.mouseButton(button: $0, isDown: false, clickCount: 1, x: position.x, y: position.y)
        }
        held = []
        return events
    }

    /// Die Verbindung ist weg, der Host hat selbst alles losgelassen.
    public mutating func reset() {
        held = []
    }
}
