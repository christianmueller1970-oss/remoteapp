import Foundation

/// Messwerte des Hosts zum laufenden Bild, einmal je Sekunde; Host → Viewer, Rahmentyp 17. Nur zur Anzeige im
/// Viewer-Fenster: Der Viewer regelt damit nichts.
///
/// Nutzdaten: 4 Byte gestellte Bitrate (bit/s), 4 Byte in der letzten Sekunde vom Encoder erzeugte Bits,
/// 1 Byte Bildrate, 4 Byte Verzug in Millisekunden (`UInt32.max` = unbekannt), 1 Byte Merker. Big Endian.
/// Längere Nutzdaten neuerer Fassungen werden hinten übergangen.
public struct StreamStats: Equatable, Sendable {
    /// Bitrate, auf die der Encoder gerade gestellt ist.
    public var targetBitRate: Int
    /// Was der Encoder in der letzten Sekunde an Bildern erzeugt und dem System zum Senden übergeben hat, in
    /// bit/s. Das ist nicht, was die Leitung in dieser Sekunde getragen hat: Bei Stau liegt ein Teil noch im
    /// Puffer. Was ankommt, zeigt der Verzug.
    public var producedBitRate: Int
    public var frameRate: Int
    /// Wie weit der Viewer hinter dem Host zurückliegt; `nil`, solange der Viewer keinen Empfang bestätigt.
    public var delayMilliseconds: Int?
    /// Der Host hält gerade Bilder zurück, bis der Stau abgeflossen ist.
    public var isHolding: Bool

    public static let encodedLength = 14

    public init(targetBitRate: Int, producedBitRate: Int, frameRate: Int, delayMilliseconds: Int?, isHolding: Bool) {
        self.targetBitRate = targetBitRate
        self.producedBitRate = producedBitRate
        self.frameRate = frameRate
        self.delayMilliseconds = delayMilliseconds
        self.isHolding = isHolding
    }

    public init?(decoding data: Data) {
        guard data.count >= Self.encodedLength else { return nil }
        let bytes = [UInt8](data.prefix(Self.encodedLength))
        func word(_ offset: Int) -> UInt32 {
            bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
        }
        targetBitRate = Int(word(0))
        producedBitRate = Int(word(4))
        frameRate = Int(bytes[8])
        let delay = word(9)
        delayMilliseconds = delay == .max ? nil : Int(delay)
        isHolding = bytes[13] & 1 != 0
    }

    public func encoded() -> Data {
        var data = Data(capacity: Self.encodedLength)
        func append(_ value: UInt32) {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(clamping: targetBitRate))
        append(UInt32(clamping: producedBitRate))
        data.append(UInt8(clamping: frameRate))
        // Der höchste Wert ist für «unbekannt» vergeben.
        append(delayMilliseconds.map { min(UInt32(clamping: $0), .max - 1) } ?? .max)
        data.append(isHolding ? 1 : 0)
        return data
    }

    /// Kurzfassung für die Titelleiste des Viewer-Fensters, etwa «2400/3000 kbit/s · 20 fps · 180 ms».
    public var summary: String {
        var parts = ["\(producedBitRate / 1000)/\(targetBitRate / 1000) kbit/s", "\(frameRate) fps"]
        if let delayMilliseconds { parts.append("\(delayMilliseconds) ms") }
        if isHolding { parts.append("⏸") }
        return parts.joined(separator: " · ")
    }
}
