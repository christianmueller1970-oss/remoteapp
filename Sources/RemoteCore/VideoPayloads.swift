import Foundation

public enum PayloadError: Error, Equatable {
    case truncated
    case unknownKind(UInt8)
}

/// Nutzdaten von `FrameType.videoConfig`: die Parameter-Sets des Encoders (bei HEVC: VPS, SPS, PPS).
/// Format: 1 Byte Anzahl, danach je Set 4 Byte Länge (Big Endian) und die Bytes.
public struct VideoConfig: Equatable, Sendable {
    public var parameterSets: [Data]

    public init(parameterSets: [Data]) {
        self.parameterSets = parameterSets
    }

    public init(decoding data: Data) throws {
        var reader = ByteReader(data)
        let count = Int(try reader.readUInt8())
        var sets: [Data] = []
        for _ in 0..<count {
            let length = Int(try reader.readUInt32())
            sets.append(try reader.readBytes(length))
        }
        parameterSets = sets
    }

    public func encoded() -> Data {
        var data = Data([UInt8(parameterSets.count)])
        for set in parameterSets {
            data.appendBigEndian(UInt32(set.count))
            data.append(set)
        }
        return data
    }
}

/// Nutzdaten von `FrameType.videoFrame`.
/// Format: 8 Byte Zeitstempel in Nanosekunden (Big Endian), 1 Byte Flags (Bit 0 = Keyframe),
/// danach die NAL-Units mit 4-Byte-Längenpräfix, so wie VideoToolbox sie liefert.
public struct VideoFramePayload: Equatable, Sendable {
    public var ptsNanoseconds: Int64
    public var isKeyframe: Bool
    public var data: Data

    public init(ptsNanoseconds: Int64, isKeyframe: Bool, data: Data) {
        self.ptsNanoseconds = ptsNanoseconds
        self.isKeyframe = isKeyframe
        self.data = data
    }

    public init(decoding data: Data) throws {
        var reader = ByteReader(data)
        ptsNanoseconds = Int64(bitPattern: try reader.readUInt64())
        isKeyframe = try reader.readUInt8() & 1 == 1
        self.data = reader.remaining()
    }

    /// Nur der Zeitstempel, ohne die Bilddaten zu kopieren.
    public static func pts(of payload: Data) throws -> Int64 {
        var reader = ByteReader(payload)
        return Int64(bitPattern: try reader.readUInt64())
    }

    public func encoded() -> Data {
        var out = Data(capacity: 9 + data.count)
        out.appendBigEndian(UInt64(bitPattern: ptsNanoseconds))
        out.append(isKeyframe ? 1 : 0)
        out.append(data)
        return out
    }
}

extension Data {
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}

struct ByteReader {
    private let data: Data
    private var offset: Data.Index

    init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    mutating func readBytes(_ count: Int) throws -> Data {
        guard count >= 0, data.endIndex - offset >= count else { throw PayloadError.truncated }
        defer { offset += count }
        return Data(data[offset..<(offset + count)])
    }

    mutating func readUInt8() throws -> UInt8 {
        try readBytes(1).first!
    }

    mutating func readUInt16() throws -> UInt16 {
        try readBytes(2).reduce(0) { ($0 << 8) | UInt16($1) }
    }

    mutating func readDouble() throws -> Double {
        Double(bitPattern: try readUInt64())
    }

    mutating func readUInt32() throws -> UInt32 {
        try readBytes(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }

    mutating func readUInt64() throws -> UInt64 {
        try readBytes(8).reduce(0) { ($0 << 8) | UInt64($1) }
    }

    mutating func remaining() -> Data {
        defer { offset = data.endIndex }
        return Data(data[offset...])
    }
}
