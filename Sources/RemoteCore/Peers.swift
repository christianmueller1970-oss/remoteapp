import Foundation

/// Eine Gegenstelle, wie sie im Verbinden-Fenster eingegeben wird: `host` oder `host:port`.
public struct PeerAddress: Equatable, Hashable, Sendable, Codable {
    public static let defaultPort: UInt16 = 7444

    public var host: String
    public var port: UInt16

    public init(host: String, port: UInt16 = PeerAddress.defaultPort) {
        self.host = host
        self.port = port
    }

    /// Liest `100.64.0.1`, `macbook-air` oder `macbook-air:7445`. `nil` bei leerer oder unbrauchbarer Eingabe.
    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var hostPart = trimmed
        var port = PeerAddress.defaultPort
        if let colon = trimmed.lastIndex(of: ":") {
            let portText = trimmed[trimmed.index(after: colon)...]
            guard let parsed = UInt16(portText), parsed > 0 else { return nil }
            port = parsed
            hostPart = String(trimmed[..<colon])
        }
        // Erlaubt sind IPv4-Adressen und Gerätenamen; alles andere (Leerzeichen, Schrägstriche …) ist ein Tippfehler.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        guard !hostPart.isEmpty, hostPart.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        self.host = hostPart.lowercased()
        self.port = port
    }

    /// Anzeige: der Standard-Port wird weggelassen.
    public var displayText: String {
        port == PeerAddress.defaultPort ? host : "\(host):\(port)"
    }

    /// Zeigt die Adresse auf diesen Mac selbst? Eine Verbindung zu sich selbst ergibt Bild-im-Bild
    /// samt Eingabe-Rückkopplung und wird deshalb abgelehnt.
    /// `resolvedAddresses` sind die Adressen, auf die `host` per DNS zeigt – nötig, damit auch der eigene
    /// Gerätename (z. B. der Tailscale-Name dieses Mac) erkannt wird.
    public func isLocal(ownAddresses: [String], resolvedAddresses: [String] = []) -> Bool {
        let local = Set(["127.0.0.1", "localhost"] + ownAddresses.map { $0.lowercased() })
        if local.contains(host) { return true }
        return resolvedAddresses.contains { local.contains($0) || $0.hasPrefix("127.") }
    }

    /// Ist die Gegenstelle nur über Tailscale erreichbar, obwohl dieser Mac gerade keine Tailscale-Adresse hat?
    /// Dann lohnt der Verbindungsversuch nicht, und das Verbinden-Fenster kann den wahren Grund nennen.
    /// Ziele ausserhalb des Tailscale-Bereichs (LAN, Loopback) bleiben erlaubt. Ein Name, der sich gar nicht
    /// auflösen lässt, zählt als Tailscale-Name: Ohne Tailscale gibt es dessen Namensauflösung nicht.
    public func needsMissingTailscale(ownAddresses: [String], resolvedAddresses: [String] = []) -> Bool {
        guard !ownAddresses.contains(where: Self.isTailscaleAddress) else { return false }
        let targets = Self.ipv4Octets(host) != nil ? [host] : resolvedAddresses
        return targets.allSatisfy(Self.isTailscaleAddress)
    }

    private static func isTailscaleAddress(_ address: String) -> Bool {
        ipv4Octets(address).map(ListenAddress.isTailscale) ?? false
    }

    /// Die vier Oktette einer ausgeschriebenen IPv4-Adresse, sonst `nil`.
    private static func ipv4Octets(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        return parts.count == 4 && octets.count == 4 ? octets : nil
    }
}

/// Zuletzt benutzte Gegenstellen, neueste zuerst, ohne Doppelte, begrenzt in der Länge.
public struct RecentPeers: Equatable, Sendable, Codable {
    public static let limit = 5

    public private(set) var peers: [PeerAddress]

    public init(peers: [PeerAddress] = []) {
        self.peers = []
        for peer in peers.reversed() {
            add(peer)
        }
    }

    public mutating func add(_ peer: PeerAddress) {
        peers.removeAll { $0 == peer }
        peers.insert(peer, at: 0)
        if peers.count > RecentPeers.limit {
            peers.removeLast(peers.count - RecentPeers.limit)
        }
    }
}

/// Namensauflösung für die Prüfung «ist das dieser Mac selbst?».
public enum PeerResolver {
    /// IPv4-Adressen, auf die `host` zeigt. Blockiert bis zur Antwort des Resolvers – nicht auf dem Main-Thread aufrufen.
    public static func ipv4Addresses(for host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0 else { return [] }
        defer { freeaddrinfo(result) }
        var addresses: [String] = []
        var cursor = result
        while let entry = cursor {
            defer { cursor = entry.pointee.ai_next }
            guard let address = entry.pointee.ai_addr else { continue }
            let octets = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                withUnsafeBytes(of: $0.pointee.sin_addr.s_addr) { Array($0) }
            }
            let text = octets.map(String.init).joined(separator: ".")
            if !addresses.contains(text) {
                addresses.append(text)
            }
        }
        return addresses
    }
}
