import Foundation
import Testing
@testable import RemoteCore

@Test func parsesHostWithDefaultPort() {
    #expect(PeerAddress(parsing: " 100.64.0.1 ") == PeerAddress(host: "100.64.0.1", port: 7444))
    #expect(PeerAddress(parsing: "MacBook-Air") == PeerAddress(host: "macbook-air", port: 7444))
}

@Test func parsesExplicitPort() {
    #expect(PeerAddress(parsing: "macbook-air:7445") == PeerAddress(host: "macbook-air", port: 7445))
}

@Test(arguments: ["", "   ", "host:", "host:0", "host:99999", "host:abc", ":7444", "zwei worte", "a/b", "host:1:2"])
func rejectsUnusableInput(text: String) {
    #expect(PeerAddress(parsing: text) == nil)
}

@Test func displayTextOmitsDefaultPort() {
    #expect(PeerAddress(host: "macbook-air").displayText == "macbook-air")
    #expect(PeerAddress(host: "macbook-air", port: 7445).displayText == "macbook-air:7445")
}

@Test func detectsConnectionToSelf() {
    let own = ["100.64.0.1"]
    #expect(PeerAddress(host: "100.64.0.1").isLocal(ownAddresses: own))
    #expect(PeerAddress(host: "127.0.0.1").isLocal(ownAddresses: own))
    #expect(PeerAddress(host: "localhost").isLocal(ownAddresses: []))
    #expect(!PeerAddress(host: "100.64.0.2").isLocal(ownAddresses: own))
}

@Test func recentPeersNewestFirstWithoutDuplicates() {
    var recent = RecentPeers()
    recent.add(PeerAddress(host: "a"))
    recent.add(PeerAddress(host: "b"))
    recent.add(PeerAddress(host: "a"))
    #expect(recent.peers.map(\.host) == ["a", "b"])
}

@Test func recentPeersAreLimited() {
    var recent = RecentPeers()
    for index in 0..<8 {
        recent.add(PeerAddress(host: "h\(index)"))
    }
    #expect(recent.peers.count == RecentPeers.limit)
    #expect(recent.peers.first?.host == "h7")
    #expect(recent.peers.last?.host == "h3")
}

@Test func recentPeersSurviveCoding() throws {
    var recent = RecentPeers()
    recent.add(PeerAddress(host: "macbook-air"))
    recent.add(PeerAddress(host: "100.64.0.2", port: 7445))
    let decoded = try JSONDecoder().decode(RecentPeers.self, from: JSONEncoder().encode(recent))
    #expect(decoded == recent)
}

@Test func detectsConnectionToSelfByDeviceName() {
    let own = ["192.168.1.20", "100.64.0.1"]
    // Eigener Tailscale-Name zeigt auf die eigene Adresse.
    #expect(PeerAddress(host: "macbook-air").isLocal(ownAddresses: own, resolvedAddresses: ["100.64.0.1"]))
    // Name, der auf Loopback zeigt.
    #expect(PeerAddress(host: "irgendwas").isLocal(ownAddresses: own, resolvedAddresses: ["127.0.0.1"]))
    // Fremder Name bleibt erlaubt.
    #expect(!PeerAddress(host: "mac-studio").isLocal(ownAddresses: own, resolvedAddresses: ["100.64.0.2"]))
    // Nicht auflösbarer Name: keine Aussage, also nicht lokal.
    #expect(!PeerAddress(host: "unbekannt").isLocal(ownAddresses: own, resolvedAddresses: []))
}

@Test func resolverHandlesLiteralsAndLocalhost() {
    #expect(PeerResolver.ipv4Addresses(for: "100.64.0.2") == ["100.64.0.2"])
    #expect(PeerResolver.ipv4Addresses(for: "localhost").contains("127.0.0.1"))
}

@Test func localAddressesIncludeLoopback() {
    #expect(ListenAddress.localIPv4Addresses().contains("127.0.0.1"))
}

// MARK: - Tailscale fehlt

@Test func tailscaleAddressNeedsTailscaleOnThisMac() {
    let lanOnly = ["127.0.0.1", "192.168.1.30"]
    #expect(PeerAddress(host: "100.64.0.2").needsMissingTailscale(ownAddresses: lanOnly))
    // Ein Gerätename, der auf eine Tailscale-Adresse zeigt (z. B. aus dem Resolver-Cache).
    #expect(PeerAddress(host: "mac-studio")
        .needsMissingTailscale(ownAddresses: lanOnly, resolvedAddresses: ["100.64.0.2"]))
}

@Test func unresolvedNameWithoutTailscaleIsReported() {
    // Tailscale-Gerätenamen lassen sich ohne Tailscale gar nicht erst auflösen.
    #expect(PeerAddress(host: "mac-studio").needsMissingTailscale(ownAddresses: ["192.168.1.30"]))
}

@Test func noTailscaleComplaintWhileTailscaleIsUp() {
    let own = ["192.168.1.30", "100.64.0.1"]
    #expect(!PeerAddress(host: "100.64.0.2").needsMissingTailscale(ownAddresses: own))
    #expect(!PeerAddress(host: "unbekannt").needsMissingTailscale(ownAddresses: own))
}

@Test func addressesOutsideTailscaleStayAllowedWithoutIt() {
    // Der Kommandozeilen-Host darf auch auf einer LAN- oder Loopback-Adresse lauschen.
    let lanOnly = ["192.168.1.30"]
    #expect(!PeerAddress(host: "192.168.1.24").needsMissingTailscale(ownAddresses: lanOnly))
    #expect(!PeerAddress(host: "shack.local")
        .needsMissingTailscale(ownAddresses: lanOnly, resolvedAddresses: ["192.168.1.24"]))
    // Gemischt aufgelöst: Es gibt einen Weg ohne Tailscale, also nicht blockieren.
    #expect(!PeerAddress(host: "shack")
        .needsMissingTailscale(ownAddresses: lanOnly, resolvedAddresses: ["100.64.0.2", "192.168.1.24"]))
}
