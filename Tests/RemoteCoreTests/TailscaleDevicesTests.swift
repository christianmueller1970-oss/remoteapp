import Foundation
import Testing
@testable import RemoteCore

private func status(
    backend: String = "Running", magicDNS: Bool = true, peers: [String: [String: Any]]
) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "BackendState": backend,
        "CurrentTailnet": ["MagicDNSEnabled": magicDNS],
        "Self": ["HostName": "MacBook-Air", "OS": "macOS", "TailscaleIPs": ["100.64.0.1"]],
        "Peer": peers,
    ])
}

private func mac(_ dnsLabel: String, _ address: String, online: Bool = true, os: String = "macOS") -> [String: Any] {
    [
        "HostName": dnsLabel.uppercased(), "DNSName": "\(dnsLabel).beispiel.ts.net.", "OS": os,
        "TailscaleIPs": [address, "fd7a:115c:a1e0::1"], "Online": online,
    ]
}

@Test func listsOtherMacsOnlineFirst() throws {
    let data = try status(peers: [
        "a": mac("mac-studio", "100.64.0.2", online: false),
        "b": mac("mac-mini", "100.64.0.3"),
        "c": mac("imac", "100.64.0.4"),
    ])
    let devices = TailscaleDevices.parse(data)
    #expect(devices.map(\.name) == ["imac", "mac-mini", "mac-studio"])
    #expect(devices.map(\.isOnline) == [true, true, false])
    #expect(devices.last?.address == "100.64.0.2")
}

@Test func onlyMacsAreOffered() throws {
    let data = try status(peers: [
        "a": mac("server", "100.64.0.5", os: "linux"),
        "b": mac("telefon", "100.64.0.6", os: "iOS"),
        "c": mac("mac-studio", "100.64.0.2"),
    ])
    #expect(TailscaleDevices.parse(data).map(\.name) == ["mac-studio"])
}

@Test func thisMacIsNotInTheList() throws {
    // «Self» steht in der Ausgabe getrennt von den Peers und wird nie gelesen.
    let devices = TailscaleDevices.parse(try status(peers: ["a": mac("mac-studio", "100.64.0.2")]))
    #expect(!devices.contains { $0.address == "100.64.0.1" })
}

@Test func nameGoesIntoTheFieldOnlyWhenMagicDNSResolvesIt() throws {
    let peers = ["a": mac("mac-studio", "100.64.0.2")]
    #expect(TailscaleDevices.parse(try status(magicDNS: true, peers: peers)).first?.connectText == "mac-studio")
    #expect(TailscaleDevices.parse(try status(magicDNS: false, peers: peers)).first?.connectText == "100.64.0.2")
}

@Test func whatGoesIntoTheFieldIsAlwaysAValidAddress() throws {
    var odd = mac("mac-studio", "100.64.0.2")
    odd["DNSName"] = "mac_studio büro.beispiel.ts.net."
    let device = try #require(TailscaleDevices.parse(try status(peers: ["a": odd])).first)
    #expect(device.connectText == "100.64.0.2")
    #expect(PeerAddress(parsing: device.connectText) != nil)
}

@Test func missingFieldsDropOnlyThatDevice() throws {
    var noAddress = mac("ohne-adresse", "100.64.0.7")
    noAddress["TailscaleIPs"] = ["fd7a:115c:a1e0::7"]
    var noNames = mac("x", "100.64.0.8")
    noNames["DNSName"] = nil
    noNames["HostName"] = nil
    noNames["Online"] = nil
    let devices = TailscaleDevices.parse(try status(peers: [
        "a": noAddress, "b": noNames, "c": mac("mac-studio", "100.64.0.2"),
    ]))
    // Ohne Namen steht die Adresse da, ohne Online-Angabe gilt das Gerät als offline.
    #expect(devices.map(\.name) == ["mac-studio", "100.64.0.8"])
    #expect(devices.last?.isOnline == false)
    #expect(devices.last?.connectText == "100.64.0.8")
}

@Test func stoppedTailscaleGivesNoList() throws {
    let data = try status(backend: "Stopped", peers: ["a": mac("mac-studio", "100.64.0.2", online: false)])
    #expect(TailscaleDevices.parse(data).isEmpty)
}

@Test(arguments: ["", "kein json", "[]", "{}", #"{"BackendState":"Running"}"#, #"{"BackendState":"Running","Peer":[]}"#])
func unusableOutputGivesNoList(text: String) {
    #expect(TailscaleDevices.parse(Data(text.utf8)).isEmpty)
}

@Test func emptyTailnetGivesNoList() throws {
    #expect(TailscaleDevices.parse(try status(peers: [:])).isEmpty)
}

@Test func nameIsReplacedByAddressWhenThisMacCannotResolveIt() throws {
    let devices = TailscaleDevices.parse(try status(peers: [
        "a": mac("mac-studio", "100.64.0.2"),
        "b": mac("mac-mini", "100.64.0.3"),
        "c": mac("imac", "100.64.0.4"),
    ]))
    // mac-mini löst sich gar nicht auf, imac zeigt auf ein anderes Gerät (etwa ein gleichnamiger Rechner im LAN).
    let checked = TailscaleDevices.withReachableConnectText(devices) { name in
        ["mac-studio": ["100.64.0.2"], "imac": ["192.168.1.40"]][name] ?? []
    }
    #expect(checked.map(\.name) == ["imac", "mac-mini", "mac-studio"])
    #expect(checked.map(\.connectText) == ["100.64.0.4", "100.64.0.3", "mac-studio"])
}

@Test func addressInTheFieldIsNeverLookedUp() throws {
    let devices = TailscaleDevices.parse(try status(magicDNS: false, peers: ["a": mac("mac-studio", "100.64.0.2")]))
    var lookups = 0
    let checked = TailscaleDevices.withReachableConnectText(devices) { _ in
        lookups += 1
        return []
    }
    #expect(lookups == 0)
    #expect(checked == devices)
}
