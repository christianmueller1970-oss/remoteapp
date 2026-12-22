import CryptoKit
import Foundation

/// Nachweis des Viewers, welche Gegenstelle er ist.
///
/// Der Host nimmt im TLS-Handshake mehrere Schlüssel an, erfährt vom System aber nicht, welcher benutzt wurde.
/// Der Viewer schickt deshalb seine Kennung und einen Prüfwert (HMAC-SHA256) über das Sitzungsgeheimnis,
/// gebildet mit seinem Pairing-Schlüssel. Das Sitzungsgeheimnis kennen nur die beiden Enden genau dieser
/// TLS-Sitzung; wer den Schlüssel einer Gegenstelle nicht hat, kann sich nicht als sie ausgeben, und ein
/// mitgeschnittener Nachweis ist in keiner anderen Sitzung gültig.
public struct PeerProof: Equatable, Sendable {
    private static let version: UInt8 = 1
    private static let context = Data("remoteapp viewer proof 1".utf8)
    private static let tagLength = 32
    public static let maxIdentityLength = 64

    public var identity: String
    public var tag: Data

    public init(credential: PairingCredential, sessionSecret: Data) {
        identity = credential.identity
        tag = Self.tag(key: credential.key, sessionSecret: sessionSecret)
    }

    public func isValid(key: Data, sessionSecret: Data) -> Bool {
        // Vergleich in konstanter Zeit.
        HMAC<SHA256>.isValidAuthenticationCode(
            tag, authenticating: sessionSecret + Self.context, using: SymmetricKey(data: key))
    }

    private static func tag(key: Data, sessionSecret: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: sessionSecret + context, using: SymmetricKey(data: key)))
    }

    /// 1 Byte Version, 1 Byte Länge der Kennung, Kennung (UTF-8), 32 Byte Prüfwert.
    public func encoded() -> Data {
        let name = Data(identity.utf8)
        var data = Data([Self.version, UInt8(truncatingIfNeeded: name.count)])
        data.append(name)
        data.append(tag)
        return data
    }

    public init(decoding data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, bytes[0] == Self.version else { throw PayloadError.truncated }
        let length = Int(bytes[1])
        guard length > 0, length <= Self.maxIdentityLength, bytes.count == 2 + length + Self.tagLength,
              let name = String(bytes: bytes[2..<(2 + length)], encoding: .utf8)
        else { throw PayloadError.truncated }
        identity = name
        tag = Data(bytes[(2 + length)...])
    }
}
