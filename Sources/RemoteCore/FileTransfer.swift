import CryptoKit
import Foundation

/// Dateiübertragung vom Viewer zum Host: Nutzdaten der Rahmen, Regeln für Namen und Platz.
/// Ablauf: Der Viewer schickt `FileStart` und wartet auf `FileReply(.accepted)`. Danach folgen `FileChunk`s und
/// ein `FileEnd` mit der Prüfsumme; der Host antwortet mit `.completed` oder einem Grund für das Scheitern.
public enum FileTransfer {
    /// Grösse eines Datenstücks. Klein genug, dass Eingaben des Viewers nicht lange hinter einem Stück warten.
    public static let chunkSize = 64 * 1024
    /// So viel muss auf dem Zielvolume nach der Datei frei bleiben: Ein randvolles Systemvolume macht den Mac
    /// unbedienbar, auch aus der Ferne.
    public static let reserveBytes: Int64 = 1_000_000_000
    /// Obergrenze für den Dateinamen in UTF-8-Bytes. Unter den 255 des Dateisystems, damit ein Zusatz wie « 12»
    /// bei Namensgleichheit noch Platz hat.
    public static let maxNameBytes = 200
    /// Name, wenn von dem der Gegenseite nach der Bereinigung nichts übrig bleibt.
    public static let fallbackName = "file"

    /// Passt eine Datei dieser Grösse auf das Volume, ohne die Reserve anzutasten?
    public static func hasRoom(forSize size: Int64, freeBytes: Int64) -> Bool {
        size >= 0 && freeBytes >= reserveBytes && size <= freeBytes - reserveBytes
    }

    /// Macht aus einem Namen der Gegenseite einen, der sicher im Zielordner bleibt: nur der letzte
    /// Pfadbestandteil, keine Steuer- und Richtungszeichen, kein führender Punkt, begrenzte Länge.
    public static func sanitizedName(_ raw: String) -> String {
        let lastComponent = raw.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
        var scalars = String.UnicodeScalarView()
        for scalar in lastComponent.unicodeScalars where !isUnwanted(scalar) {
            // Der Doppelpunkt ist im Finder der Pfadtrenner.
            scalars.append(scalar == ":" ? "-" : scalar)
        }
        var name = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        // Kein führender Punkt: keine verborgenen Dateien, und «.» sowie «..» fallen gleich mit weg.
        // Auf Ebene der einzelnen Zeichenwerte: Ein Punkt mit angehängtem Akzent oder Verbinder gilt für Swift
        // nicht als «beginnt mit Punkt», auf der Platte wäre die Datei trotzdem verborgen.
        var cleaned = Substring.UnicodeScalarView(name.unicodeScalars)
        while let first = cleaned.first, first == "." || first == " " || first.properties.generalCategory == .nonspacingMark
            || first.properties.generalCategory == .format {
            cleaned.removeFirst()
        }
        name = String(cleaned)
        guard !name.isEmpty else { return fallbackName }
        return truncated(name)
    }

    /// Erster freier Name im Zielordner: «Bericht.pdf», dann «Bericht 2.pdf», «Bericht 3.pdf» …
    public static func availableName(for name: String, exists: (String) -> Bool) -> String {
        guard exists(name) else { return name }
        let (stem, suffix) = split(name)
        var counter = 2
        while true {
            let candidate = "\(stem) \(counter)\(suffix)"
            if !exists(candidate) { return candidate }
            counter += 1
        }
    }

    private static func isUnwanted(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F: true          // Steuerzeichen
        case 0x2028, 0x2029: true                    // Zeilen- und Absatztrenner
        case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: true  // Schreibrichtung: könnte die Endung verschleiern
        default: false
        }
    }

    /// Teilt in Stamm und Endung (mit Punkt). Ohne Endung ist der zweite Teil leer.
    private static func split(_ name: String) -> (stem: String, suffix: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        let suffix = String(name[dot...])
        // Eine überlange «Endung» ist keine; sonst bliebe beim Kürzen vom Stamm nichts übrig.
        guard suffix.utf8.count <= 16 else { return (name, "") }
        return (String(name[..<dot]), suffix)
    }

    private static func truncated(_ name: String) -> String {
        guard name.utf8.count > maxNameBytes else { return name }
        let (stem, suffix) = split(name)
        var shortened = stem
        while shortened.utf8.count + suffix.utf8.count > maxNameBytes, !shortened.isEmpty {
            shortened.removeLast()
        }
        let result = (shortened.trimmingCharacters(in: .whitespaces) + suffix)
        return result.isEmpty || result.unicodeScalars.first == "." ? fallbackName : result
    }
}

// MARK: - Nutzdaten

/// Nutzdaten von `FrameType.hostCapabilities`: 1 Byte mit Bits. Spätere Fassungen dürfen Bits und Bytes ergänzen.
public struct HostCapabilities: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    /// Dieser Host nimmt von dieser Gegenstelle Dateien an.
    public static let fileTransfer = HostCapabilities(rawValue: 1 << 0)
    /// Dieser Host teilt mit dieser Gegenstelle die Zwischenablage.
    public static let clipboard = HostCapabilities(rawValue: 1 << 1)
    /// Dieser Host schickt in festem Takt ein Lebenszeichen (`FrameType.heartbeat`). Nur dann darf ein Viewer
    /// aus Stille auf einen Unterbruch schliessen.
    public static let heartbeat = HostCapabilities(rawValue: 1 << 2)
    /// Dieser Host hält sich an eine Obergrenze für die Datenrate, die der Viewer wählt (`FrameType.rateLimit`).
    public static let rateLimit = HostCapabilities(rawValue: 1 << 3)
    /// Dieser Host wertet Empfangsbestätigungen für Bilder aus (`FrameType.videoReceipt`).
    public static let deliveryReport = HostCapabilities(rawValue: 1 << 4)
    /// Dieser Host schickt auf Wunsch Messwerte zum laufenden Bild (`FrameType.streamStats`).
    public static let statistics = HostCapabilities(rawValue: 1 << 5)
    /// Dieser Host schickt auf Bitte des Viewers ein Schlüsselbild (`FrameType.keyframeRequest`).
    public static let keyframeRequest = HostCapabilities(rawValue: 1 << 6)

    public init(decoding data: Data) { self.init(rawValue: data.first ?? 0) }
    public func encoded() -> Data { Data([rawValue]) }
}

/// Nutzdaten von `FrameType.fileStart`: 4 Byte Übertragungsnummer, 8 Byte Grösse, 2 Byte Namenslänge, Name (UTF-8).
public struct FileStart: Equatable, Sendable {
    public var id: UInt32
    public var size: Int64
    public var name: String

    public init(id: UInt32, size: Int64, name: String) {
        self.id = id
        self.size = size
        self.name = name
    }

    public init(decoding data: Data) throws {
        var reader = ByteReader(data)
        id = try reader.readUInt32()
        guard let size = Int64(exactly: try reader.readUInt64()) else { throw PayloadError.truncated }
        self.size = size
        let nameBytes = try reader.readBytes(Int(try reader.readUInt16()))
        guard let name = String(data: nameBytes, encoding: .utf8) else { throw PayloadError.truncated }
        self.name = name
    }

    public func encoded() -> Data {
        var data = Data()
        data.appendBigEndian(id)
        data.appendBigEndian(UInt64(max(size, 0)))
        data.appendName(name)
        return data
    }
}

/// Nutzdaten von `FrameType.fileChunk`: 4 Byte Übertragungsnummer, danach die Bytes.
public struct FileChunk: Equatable, Sendable {
    public var id: UInt32
    public var data: Data

    public init(id: UInt32, data: Data) {
        self.id = id
        self.data = data
    }

    public init(decoding data: Data) throws {
        var reader = ByteReader(data)
        id = try reader.readUInt32()
        self.data = reader.remaining()
    }

    public func encoded() -> Data {
        var out = Data(capacity: 4 + data.count)
        out.appendBigEndian(id)
        out.append(data)
        return out
    }
}

/// Nutzdaten von `FrameType.fileEnd`: 4 Byte Übertragungsnummer, 32 Byte SHA-256 über die ganze Datei.
public struct FileEnd: Equatable, Sendable {
    public static let digestLength = 32
    public var id: UInt32
    public var sha256: Data

    public init(id: UInt32, sha256: Data) {
        self.id = id
        self.sha256 = sha256
    }

    public init(decoding data: Data) throws {
        var reader = ByteReader(data)
        id = try reader.readUInt32()
        sha256 = try reader.readBytes(Self.digestLength)
    }

    public func encoded() -> Data {
        var out = Data()
        out.appendBigEndian(id)
        out.append(sha256)
        return out
    }
}

/// Nutzdaten von `FrameType.fileCancel`: 4 Byte Übertragungsnummer.
public struct FileCancel: Equatable, Sendable {
    public var id: UInt32

    public init(id: UInt32) { self.id = id }

    public init(decoding data: Data) throws {
        var reader = ByteReader(data)
        id = try reader.readUInt32()
    }

    public func encoded() -> Data {
        var out = Data()
        out.appendBigEndian(id)
        return out
    }
}

/// Nutzdaten von `FrameType.fileReply`: 4 Byte Übertragungsnummer, 1 Byte Ergebnis, 2 Byte Namenslänge, Name.
/// Der Name ist nur bei `.completed` gefüllt: so heisst die Datei am Host tatsächlich.
public struct FileReply: Equatable, Sendable {
    public enum Status: UInt8, Sendable, CaseIterable {
        /// Der Host ist bereit; der Viewer darf die Daten senden.
        case accepted = 1
        /// Die Datei liegt vollständig und geprüft im Zielordner.
        case completed = 2
        /// Diese Gegenstelle darf keine Dateien senden.
        case notAllowed = 3
        /// Auf dem Zielvolume ist nicht genug Platz.
        case noSpace = 4
        /// Es läuft bereits eine Datei.
        case busy = 5
        /// Die Prüfsumme stimmt nicht; die Datei wurde verworfen.
        case checksumMismatch = 6
        /// Der Host konnte die Datei nicht schreiben, oder der Ablauf war ungültig.
        case failed = 7

        /// Nach allem ausser `.accepted` ist die Übertragung zu Ende.
        public var isFinal: Bool { self != .accepted }
    }

    public var id: UInt32
    public var status: Status
    public var name: String

    public init(id: UInt32, status: Status, name: String = "") {
        self.id = id
        self.status = status
        self.name = name
    }

    public init(decoding data: Data) throws {
        var reader = ByteReader(data)
        id = try reader.readUInt32()
        // Ein Ergebnis, das diese Fassung noch nicht kennt, ist jedenfalls kein Erfolg.
        status = Status(rawValue: try reader.readUInt8()) ?? .failed
        let nameBytes = try reader.readBytes(Int(try reader.readUInt16()))
        name = String(data: nameBytes, encoding: .utf8) ?? ""
    }

    public func encoded() -> Data {
        var data = Data()
        data.appendBigEndian(id)
        data.append(status.rawValue)
        data.appendName(name)
        return data
    }
}

private extension Data {
    /// 2 Byte Länge (Big Endian) und der Name in UTF-8; ein überlanger Name wird an einer Zeichengrenze gekürzt.
    mutating func appendName(_ name: String) {
        var text = name
        while text.utf8.count > Int(UInt16.max) { text.removeLast() }
        let bytes = Data(text.utf8)
        appendBigEndian(UInt16(bytes.count))
        append(bytes)
    }
}

// MARK: - Empfang

/// Empfangsablauf am Host als Zustandsmaschine ohne Netz und ohne Dateisystem: Sie entscheidet, der Aufrufer
/// führt die Schritte aus. Eine Datei aufs Mal.
public struct FileReceiver {
    /// Was der Aufrufer in dieser Reihenfolge tun soll.
    public enum Step: Equatable, Sendable {
        /// Teildatei für diesen (bereits bereinigten) Namen anlegen.
        case begin(name: String, size: Int64)
        /// Bytes an die Teildatei anhängen.
        case write(Data)
        /// Teildatei unter dem endgültigen Namen ablegen; danach meldet der Aufrufer `.completed` mit diesem Namen.
        case commit(id: UInt32, name: String)
        /// Teildatei löschen.
        case discard
        /// Rückmeldung an den Viewer senden.
        case reply(FileReply)
    }

    private struct Active {
        var id: UInt32
        var name: String
        var size: Int64
        var received: Int64 = 0
        var hasher = SHA256()
    }

    private var active: Active?

    public init() {}

    public var isReceiving: Bool { active != nil }

    /// `allowed`: das Recht dieser Gegenstelle. `freeBytes`: freier Platz auf dem Zielvolume, `nil` wenn unbekannt
    /// – dann wird abgelehnt, statt blind zu schreiben.
    public mutating func start(_ start: FileStart, allowed: Bool, freeBytes: Int64?) -> [Step] {
        guard allowed else { return [.reply(FileReply(id: start.id, status: .notAllowed))] }
        // Die laufende Datei bleibt unberührt; nur die neue wird abgewiesen.
        guard active == nil else { return [.reply(FileReply(id: start.id, status: .busy))] }
        guard start.size >= 0 else { return [.reply(FileReply(id: start.id, status: .failed))] }
        guard let freeBytes, FileTransfer.hasRoom(forSize: start.size, freeBytes: freeBytes) else {
            return [.reply(FileReply(id: start.id, status: .noSpace))]
        }
        let name = FileTransfer.sanitizedName(start.name)
        active = Active(id: start.id, name: name, size: start.size)
        return [.begin(name: name, size: start.size), .reply(FileReply(id: start.id, status: .accepted))]
    }

    public mutating func chunk(_ chunk: FileChunk) -> [Step] {
        // Verspätete Stücke einer abgelehnten oder abgebrochenen Datei: stillschweigend übergehen.
        guard var current = active, current.id == chunk.id else { return [] }
        guard chunk.data.count <= FileTransfer.chunkSize, current.received + Int64(chunk.data.count) <= current.size else {
            return abort(.failed)
        }
        current.received += Int64(chunk.data.count)
        current.hasher.update(data: chunk.data)
        active = current
        return chunk.data.isEmpty ? [] : [.write(chunk.data)]
    }

    public mutating func end(_ end: FileEnd) -> [Step] {
        guard let current = active, current.id == end.id else { return [] }
        guard current.received == current.size else { return abort(.failed) }
        guard Data(current.hasher.finalize()) == end.sha256 else { return abort(.checksumMismatch) }
        active = nil
        return [.commit(id: current.id, name: current.name)]
    }

    /// Der Viewer bricht ab: aufräumen, keine Rückmeldung nötig.
    public mutating func cancel(_ cancel: FileCancel) -> [Step] {
        guard let current = active, current.id == cancel.id else { return [] }
        active = nil
        return [.discard]
    }

    /// Die Verbindung ist weg: aufräumen.
    public mutating func connectionEnded() -> [Step] {
        guard active != nil else { return [] }
        active = nil
        return [.discard]
    }

    /// Der Aufrufer konnte einen Schritt nicht ausführen (Anlegen, Schreiben): verwerfen und melden.
    public mutating func writeFailed() -> [Step] {
        abort(.failed)
    }

    private mutating func abort(_ status: FileReply.Status) -> [Step] {
        guard let current = active else { return [] }
        active = nil
        return [.discard, .reply(FileReply(id: current.id, status: status))]
    }
}
