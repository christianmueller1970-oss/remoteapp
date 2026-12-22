import Foundation

/// Nutzdaten von `FrameType.input`: ein Maus- oder Tastaturereignis, Viewer → Host.
/// Positionen sind auf den aufgenommenen Bildschirm normiert: (0,0) oben links, (1,1) unten rechts.
/// Tasten gehen als virtuelle Keycodes (physische Taste) über die Leitung; welches Zeichen daraus wird,
/// bestimmt das Tastaturlayout des Hosts.
public enum InputEvent: Equatable, Sendable {
    case mouseMove(x: Double, y: Double)
    /// `button`: 0 = links, 1 = rechts, 2 = Mitte, höhere Nummern = Zusatztasten.
    case mouseButton(button: UInt8, isDown: Bool, clickCount: UInt8, x: Double, y: Double)
    /// Scrollweg in Pixeln.
    case scroll(deltaX: Int32, deltaY: Int32)
    /// `modifierFlags`: geräteunabhängige Modifier-Bits (Shift 1<<17, Control 1<<18, Option 1<<19, Command 1<<20).
    case key(keyCode: UInt16, isDown: Bool, modifierFlags: UInt64)

    public init(decoding data: Data) throws {
        var reader = ByteReader(data)
        switch try reader.readUInt8() {
        case 1:
            self = .mouseMove(x: try reader.readDouble(), y: try reader.readDouble())
        case 2:
            let button = try reader.readUInt8()
            let isDown = try reader.readUInt8() != 0
            let clickCount = try reader.readUInt8()
            self = .mouseButton(
                button: button, isDown: isDown, clickCount: clickCount,
                x: try reader.readDouble(), y: try reader.readDouble())
        case 3:
            let deltaX = Int32(bitPattern: try reader.readUInt32())
            let deltaY = Int32(bitPattern: try reader.readUInt32())
            self = .scroll(deltaX: deltaX, deltaY: deltaY)
        case 4:
            let keyCode = try reader.readUInt16()
            let isDown = try reader.readUInt8() != 0
            self = .key(keyCode: keyCode, isDown: isDown, modifierFlags: try reader.readUInt64())
        case let kind:
            throw PayloadError.unknownKind(kind)
        }
    }

    public func encoded() -> Data {
        var data = Data()
        switch self {
        case .mouseMove(let x, let y):
            data.append(1)
            data.appendBigEndian(x.bitPattern)
            data.appendBigEndian(y.bitPattern)
        case .mouseButton(let button, let isDown, let clickCount, let x, let y):
            data.append(contentsOf: [2, button, isDown ? 1 : 0, clickCount])
            data.appendBigEndian(x.bitPattern)
            data.appendBigEndian(y.bitPattern)
        case .scroll(let deltaX, let deltaY):
            data.append(3)
            data.appendBigEndian(UInt32(bitPattern: deltaX))
            data.appendBigEndian(UInt32(bitPattern: deltaY))
        case .key(let keyCode, let isDown, let modifierFlags):
            data.append(4)
            data.appendBigEndian(keyCode)
            data.append(isDown ? 1 : 0)
            data.appendBigEndian(modifierFlags)
        }
        return data
    }
}
