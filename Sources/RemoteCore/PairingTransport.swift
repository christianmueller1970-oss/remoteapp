import Foundation
import Network

/// Baut die Verbindungsparameter: TCP mit TLS 1.2, authentisiert und verschlüsselt über den Pairing-Schlüssel
/// (Pre-Shared Key). Ohne denselben Schlüssel scheitert schon der TLS-Handshake.
/// Hinweis: reine PSK-Suite, also keine Forward Secrecy – dafür sorgt darunter Tailscale (WireGuard).
/// Ein Pairing-Schlüssel samt der Kennung, unter der er im TLS-Handshake angeboten wird.
/// Die Kennung ist nicht geheim; sie sagt dem Host nur, welchen seiner Schlüssel der Viewer meint.
public struct PairingCredential: Sendable, Equatable {
    public let identity: String
    public let key: Data

    public init(identity: String, key: Data) {
        self.identity = identity
        self.key = key
    }
}

public enum PairingTransport {
    /// Kennung des ursprünglichen, einzigen Schlüssels. Bleibt so, damit ältere Fassungen weiter verbinden.
    public static let legacyIdentity = "net.funkwelt.remoteapp"

    public static func parameters(key: Data) -> NWParameters {
        parameters(credentials: [PairingCredential(identity: legacyIdentity, key: key)])
    }

    /// Im TLS-Handshake ausgehandelte Protokollkennung (ALPN) der Fassungen, die den Gegenstellen-Nachweis
    /// beherrschen. Ältere Fassungen kennen sie nicht; dann wird nichts ausgehandelt und alles läuft wie bisher.
    public static let peerProofProtocol = "remoteapp-peer-proof-1"

    /// Nach so vielen Sekunden ohne Bestätigung gesendeter Daten lässt das System die Verbindung fallen. Der Host
    /// schickt alle 2 s ein Lebenszeichen; bleibt der Viewer weg, steht also fast sofort etwas Unbestätigtes aus.
    public static let deadPeerDropSeconds = 10
    /// Für Gegenseiten ohne Lebenszeichen (ältere Viewer): Nach so vielen Sekunden Ruhe fragt das System nach …
    public static let keepaliveIdleSeconds = 5
    /// … in diesem Abstand …
    public static let keepaliveIntervalSeconds = 2
    /// … und gibt nach so vielen unbeantworteten Nachfragen auf.
    public static let keepaliveCount = 3

    /// Viewer: genau ein Schlüssel. Host: alle Schlüssel, die er annimmt.
    /// `announcesPeerProof: false` verhält sich wie die Fassungen vor dem Gegenstellen-Nachweis (für Tests).
    /// `dropsDeadPeer`: Das System beendet die Verbindung von selbst, wenn die Gegenseite verschwunden ist.
    /// Für den Host – sonst hielte er die Sitzung eines Viewers, dessen Netz weg ist, noch minutenlang offen,
    /// samt gedrückter Tasten und laufender Aufnahme.
    public static func parameters(
        credentials: [PairingCredential], announcesPeerProof: Bool = true, dropsDeadPeer: Bool = false
    ) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        if announcesPeerProof {
            sec_protocol_options_add_tls_application_protocol(options, peerProofProtocol)
        }
        for credential in credentials {
            let keyData = credential.key.withUnsafeBytes { DispatchData(bytes: $0) }
            let identityData = Data(credential.identity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
            sec_protocol_options_add_pre_shared_key(options, keyData as __DispatchData, identityData as __DispatchData)
        }
        // TLS_PSK_WITH_AES_128_GCM_SHA256 (0x00A8): die PSK-Suite, die Network.framework nachweislich unterstützt.
        if let suite = tls_ciphersuite_t(rawValue: 0x00A8) {
            sec_protocol_options_append_tls_ciphersuite(options, suite)
        }
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        if dropsDeadPeer {
            tcp.connectionDropTime = deadPeerDropSeconds
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = keepaliveIdleSeconds
            tcp.keepaliveInterval = keepaliveIntervalSeconds
            tcp.keepaliveCount = keepaliveCount
        }
        return NWParameters(tls: tls, tcp: tcp)
    }

    /// Wahr, wenn beide Seiten den Gegenstellen-Nachweis beherrschen (nach `.ready`).
    public static func supportsPeerProof(_ connection: NWConnection) -> Bool {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
              let negotiated = sec_protocol_metadata_get_negotiated_protocol(metadata.securityProtocolMetadata)
        else { return false }
        return String(cString: negotiated) == peerProofProtocol
    }

    /// Geheimnis, das nur die beiden Enden genau dieser TLS-Sitzung kennen (RFC 5705). Grundlage des Nachweises.
    public static func sessionSecret(of connection: NWConnection) -> Data? {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { return nil }
        let label = "remoteapp peer proof"
        guard let secret = sec_protocol_metadata_create_secret(
            metadata.securityProtocolMetadata, label.utf8.count, label, 32)
        else { return nil }
        return Data(copying: secret as DispatchData)
    }

    /// Kennungen aller Schlüssel, die für diese Verbindung hinterlegt sind. Achtung: Auf der Host-Seite sind das
    /// alle angenommenen Schlüssel, nicht nur der benutzte – zur Erkennung der Gegenstelle taugt das nicht.
    static func configuredIdentities(of connection: NWConnection) -> [String] {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { return [] }
        var identities: [String] = []
        _ = sec_protocol_metadata_access_pre_shared_keys(metadata.securityProtocolMetadata) { _, identity in
            let data = Data(copying: identity as DispatchData)
            if let text = String(data: data, encoding: .utf8) {
                identities.append(text)
            }
        }
        return identities
    }
}

private extension Data {
    init(copying dispatchData: DispatchData) {
        self.init()
        dispatchData.enumerateBytes { buffer, _, _ in
            self.append(contentsOf: buffer)
        }
    }
}

/// Auswahl der Adresse, auf der der Host lauscht. Bewusst nie «alle Schnittstellen».
public enum ListenAddress {
    /// Tailscale vergibt Adressen aus dem CGNAT-Bereich 100.64.0.0/10.
    public static func isTailscale(_ octets: [UInt8]) -> Bool {
        octets.count == 4 && octets[0] == 100 && (64...127).contains(octets[1])
    }

    /// Erste lokale IPv4-Adresse aus dem Tailscale-Bereich, falls Tailscale läuft.
    public static func tailscaleIPv4() -> String? {
        localIPv4Addresses().first { address in
            isTailscale(address.split(separator: ".").compactMap { UInt8($0) })
        }
    }

    /// Alle IPv4-Adressen der eigenen Netzwerkschnittstellen.
    public static func localIPv4Addresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var addresses: [String] = []
        var cursor = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let octets = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                withUnsafeBytes(of: $0.pointee.sin_addr.s_addr) { Array($0) }
            }
            addresses.append(octets.map(String.init).joined(separator: "."))
        }
        return addresses
    }

    /// Löst `loopback`, `tailscale` oder eine ausgeschriebene IPv4-Adresse auf.
    public static func resolve(_ argument: String) -> String? {
        switch argument {
        case "loopback": return "127.0.0.1"
        case "tailscale": return tailscaleIPv4()
        default:
            guard IPv4Address(argument) != nil, argument != "0.0.0.0" else { return nil }
            return argument
        }
    }
}
