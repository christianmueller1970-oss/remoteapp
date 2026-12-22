import Foundation

/// Ein anderes Gerät im eigenen Tailnet, wie es das Fenster «Verbinden mit …» zur Auswahl anbietet.
public struct TailscaleDevice: Equatable, Sendable, Identifiable {
    /// Gerätename in Tailscale, z. B. `mac-studio`.
    public let name: String
    /// Tailscale-IPv4-Adresse.
    public let address: String
    public let isOnline: Bool
    /// Was beim Auswählen ins Adressfeld kommt: der Name, wenn er sich auflösen lässt, sonst die Adresse.
    public let connectText: String

    public var id: String { address }

    public init(name: String, address: String, isOnline: Bool, connectText: String) {
        self.name = name
        self.address = address
        self.isOnline = isOnline
        self.connectText = connectText
    }
}

/// Liest die Ausgabe von `tailscale status --json`.
///
/// Das Format ist von Tailscale nicht zugesichert. Darum werden nur wenige Felder gelesen, und alles
/// Unerwartete ergibt eine leere Liste oder lässt das betroffene Gerät weg – nie einen Fehler.
public enum TailscaleDevices {
    /// Die anderen Macs des Tailnets: online zuerst, dann nach Name. Leer, wenn Tailscale nicht läuft.
    public static func parse(_ data: Data) -> [TailscaleDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["BackendState"] as? String == "Running",
              let peers = root["Peer"] as? [String: Any]
        else { return [] }
        let tailnet = root["CurrentTailnet"] as? [String: Any]
        let namesResolve = tailnet?["MagicDNSEnabled"] as? Bool ?? false

        let devices = peers.values.compactMap { value -> TailscaleDevice? in
            // RemoteApp gibt es nur für macOS; Server und Telefone wären nie ein gültiges Ziel.
            guard let peer = value as? [String: Any], peer["OS"] as? String == "macOS",
                  let addresses = peer["TailscaleIPs"] as? [String],
                  let address = addresses.first(where: isTailscaleIPv4)
            else { return nil }
            // «mac-studio.beispiel.ts.net.» → «mac-studio»; ohne DNS-Namen der Gerätename.
            let dnsLabel = (peer["DNSName"] as? String)?.split(separator: ".").first.map { $0.lowercased() } ?? ""
            let hostName = (peer["HostName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = !dnsLabel.isEmpty ? dnsLabel : (!hostName.isEmpty ? hostName : address)
            // Nur ein Name, den das Adressfeld annimmt und den MagicDNS auflöst, taugt zum Verbinden.
            let usableName = namesResolve && !dnsLabel.isEmpty && PeerAddress(parsing: dnsLabel) != nil
            return TailscaleDevice(
                name: name, address: address, isOnline: peer["Online"] as? Bool ?? false,
                connectText: usableName ? dnsLabel : address)
        }
        return devices.sorted { first, second in
            if first.isOnline != second.isOnline { return first.isOnline }
            if first.name != second.name { return first.name < second.name }
            return first.address < second.address
        }
    }

    /// Ersetzt den Namen im Adressfeld durch die Adresse, wo der Name auf diesem Mac nicht auf das Gerät zeigt.
    /// MagicDNS kann im Tailnet eingeschaltet sein, ohne dass dieser Mac die Tailscale-Namen übernimmt; dann
    /// liesse sich der Name nicht auflösen, obwohl die Adresse bekannt und erreichbar ist.
    /// `resolve` liefert die IPv4-Adressen eines Namens und darf blockieren – nicht auf dem Main-Thread aufrufen.
    public static func withReachableConnectText(
        _ devices: [TailscaleDevice], resolve: (String) -> [String]
    ) -> [TailscaleDevice] {
        devices.map { device in
            guard device.connectText != device.address, !resolve(device.connectText).contains(device.address) else {
                return device
            }
            return TailscaleDevice(
                name: device.name, address: device.address, isOnline: device.isOnline, connectText: device.address)
        }
    }

    private static func isTailscaleIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        return parts.count == 4 && octets.count == 4 && ListenAddress.isTailscale(octets)
    }
}
