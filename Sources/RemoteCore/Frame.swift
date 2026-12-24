import Foundation

/// Nachrichtentypen auf der Leitung zwischen Host und Viewer.
public enum FrameType: UInt8, Sendable {
    /// Parameter-Sets des Encoders (VPS/SPS/PPS), Host → Viewer.
    case videoConfig = 1
    /// Ein kodiertes Bild, Host → Viewer.
    case videoFrame = 2
    /// Maus- oder Tastaturereignis, Viewer → Host.
    case input = 3
    /// Nachweis, welche Gegenstelle der Viewer ist; erster Rahmen Viewer → Host, falls ausgehandelt.
    case peerProof = 4
    /// Mitteilung, warum (noch) kein Bild kommt; Host → Viewer, nur an Gegenseiten mit ausgehandeltem Nachweis.
    case hostStatus = 5
    /// Was der Host dieser Gegenstelle über Bild und Eingabe hinaus anbietet; Host → Viewer, nur an Gegenseiten
    /// mit ausgehandeltem Nachweis.
    case hostCapabilities = 6
    /// Ankündigung einer Datei (Name, Grösse); Viewer → Host.
    case fileStart = 7
    /// Ein Stück der angekündigten Datei; Viewer → Host.
    case fileChunk = 8
    /// Ende der Datei mit Prüfsumme; Viewer → Host.
    case fileEnd = 9
    /// Antwort des Hosts auf Ankündigung oder Ende; Host → Viewer.
    case fileReply = 10
    /// Der Viewer bricht die laufende Datei ab; Viewer → Host.
    case fileCancel = 11
    /// Inhalt der Zwischenablage; in beide Richtungen, sobald beide Seiten sie angekündigt haben.
    case clipboard = 12
    /// Was der Viewer über Bild und Eingabe hinaus mitmacht; Viewer → Host, als Antwort auf `hostCapabilities`.
    case viewerCapabilities = 13
    /// Lebenszeichen ohne Inhalt, in festem Takt; Host → Viewer, nur an Gegenseiten mit ausgehandeltem Nachweis.
    /// Ohne es wäre ein stehendes Bild nicht von einem Netzausfall zu unterscheiden: Das System meldet ihn nicht.
    case heartbeat = 14
    /// Gewählte Obergrenze für die Datenrate des Bildes; Viewer → Host, nur an Hosts, die sie angekündigt haben.
    case rateLimit = 15
    /// Empfangsbestätigung für ein Bild (dessen Zeitstempel); Viewer → Host, nur an Hosts, die sie angekündigt
    /// haben. Daran erkennt der Host, was die Leitung trägt.
    case videoReceipt = 16
    /// Messwerte des Hosts zum laufenden Bild (`StreamStats`), einmal je Sekunde; Host → Viewer, nur an Viewer,
    /// die sie angekündigt haben. Dient allein der Anzeige.
    case streamStats = 17
    /// Bitte um ein Schlüsselbild, ohne Inhalt; Viewer → Host, nur an Hosts, die es angekündigt haben. Der
    /// Viewer schickt sie, wenn sein Decoder aus dem Tritt ist und ohne Schlüsselbild nichts mehr zeigen kann.
    case keyframeRequest = 18
}

/// Das Lebenszeichen des Host.
public enum Heartbeat {
    /// Abstand zwischen zwei Lebenszeichen in Sekunden.
    public static let interval = 2
    public static let frame = Frame(type: .heartbeat, payload: Data())
}

/// Ein Rahmen: 1 Byte Typ, 4 Byte Länge (Big Endian), danach die Nutzdaten.
public struct Frame: Equatable, Sendable {
    public static let headerSize = 5
    /// Obergrenze, damit ein defekter oder fremder Header keinen Riesenpuffer anfordert.
    public static let maxPayloadSize = 16 * 1024 * 1024

    public var type: FrameType
    public var payload: Data

    public init(type: FrameType, payload: Data) {
        self.type = type
        self.payload = payload
    }

    public func encoded() -> Data {
        var data = Data(capacity: Frame.headerSize + payload.count)
        data.append(type.rawValue)
        let length = UInt32(payload.count)
        data.append(UInt8(truncatingIfNeeded: length >> 24))
        data.append(UInt8(truncatingIfNeeded: length >> 16))
        data.append(UInt8(truncatingIfNeeded: length >> 8))
        data.append(UInt8(truncatingIfNeeded: length))
        data.append(payload)
        return data
    }
}

public enum FrameError: Error, Equatable {
    case payloadTooLarge(Int)
}

/// Setzt Rahmen aus einem Bytestrom zusammen, der in beliebigen Stücken ankommt.
public struct FrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// Liefert den nächsten vollständigen Rahmen oder `nil`, wenn noch Bytes fehlen.
    /// Rahmen unbekannten Typs (neuere Gegenseite) werden übersprungen statt die Verbindung zu beenden.
    public mutating func next() throws -> Frame? {
        while buffer.count >= Frame.headerSize {
            let start = buffer.startIndex
            let length = (1...4).reduce(0) { ($0 << 8) | Int(buffer[start + $1]) }
            guard length <= Frame.maxPayloadSize else {
                throw FrameError.payloadTooLarge(length)
            }
            let total = Frame.headerSize + length
            guard buffer.count >= total else { return nil }
            let type = FrameType(rawValue: buffer[start])
            let payload = Data(buffer[(start + Frame.headerSize)..<(start + total)])
            buffer = Data(buffer[(start + total)...])
            if let type {
                return Frame(type: type, payload: payload)
            }
        }
        return nil
    }
}
