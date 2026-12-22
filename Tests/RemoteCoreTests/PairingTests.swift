import Foundation
import Network
import Testing
@testable import RemoteCore

@Test func keyTextRoundTrip() throws {
    let key = try PairingKeyStore.generate()
    #expect(key.count == 32)
    #expect(try PairingKeyStore.key(fromText: "  " + PairingKeyStore.text(for: key) + "\n") == key)
}

@Test func keyTextRejectsGarbageAndWrongLength() {
    #expect(throws: PairingKeyStore.StoreError.invalidKey) { try PairingKeyStore.key(fromText: "kein base64 !!") }
    #expect(throws: PairingKeyStore.StoreError.invalidKey) {
        try PairingKeyStore.key(fromText: Data(repeating: 1, count: 16).base64EncodedString())
    }
}

@Test func tailscaleRange() {
    #expect(ListenAddress.isTailscale([100, 64, 0, 1]))
    #expect(ListenAddress.isTailscale([100, 127, 255, 254]))
    #expect(!ListenAddress.isTailscale([100, 63, 0, 1]))
    #expect(!ListenAddress.isTailscale([100, 128, 0, 1]))
    #expect(!ListenAddress.isTailscale([192, 168, 1, 10]))
}

@Test func listenAddressResolution() {
    #expect(ListenAddress.resolve("loopback") == "127.0.0.1")
    #expect(ListenAddress.resolve("100.101.102.103") == "100.101.102.103")
    #expect(ListenAddress.resolve("0.0.0.0") == nil)
    #expect(ListenAddress.resolve("quatsch") == nil)
}

/// Einmal-Ergebnis für die Callback-Welt von Network.framework.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
    func finish(_ value: Bool) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

/// Baut über Loopback eine echte TLS-PSK-Verbindung auf; `true`, wenn «ping» beim Server ankommt.
private func pingArrives(serverKey: Data, clientKey: Data) async throws -> Bool {
    let queue = DispatchQueue(label: "pairing-test")
    let serverParameters = PairingTransport.parameters(key: serverKey)
    serverParameters.requiredInterfaceType = .loopback
    let listener = try NWListener(using: serverParameters, on: .any)
    nonisolated(unsafe) var client: NWConnection?
    defer {
        listener.cancel()
        queue.sync { client?.cancel() }
    }
    return await withCheckedContinuation { continuation in
        let once = Once(continuation)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { data, _, _, _ in
                once.finish(data == Data("ping".utf8))
                connection.cancel()
            }
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                guard client == nil, let port = listener.port else { return }
                let connection = NWConnection(
                    host: "127.0.0.1", port: port, using: PairingTransport.parameters(key: clientKey))
                client = connection
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        connection.send(content: Data("ping".utf8), completion: .contentProcessed { _ in })
                    case .failed, .waiting:
                        once.finish(false)
                    default: break
                    }
                }
                connection.start(queue: queue)
            case .failed:
                once.finish(false)
            default: break
            }
        }
        listener.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { once.finish(false) }
    }
}

@Test func sameKeyConnects() async throws {
    let key = try PairingKeyStore.generate()
    #expect(try await pingArrives(serverKey: key, clientKey: key))
}

@Test func differentKeyIsRejected() async throws {
    #expect(try await pingArrives(serverKey: PairingKeyStore.generate(), clientKey: PairingKeyStore.generate()) == false)
}

@Test func tailscaleAddressIsOneOfTheLocalAddresses() {
    let local = ListenAddress.localIPv4Addresses()
    let expected = local.first { ListenAddress.isTailscale($0.split(separator: ".").compactMap { UInt8($0) }) }
    // Läuft Tailscale, wird genau diese Adresse gefunden; läuft es nicht, gibt es keine.
    #expect(ListenAddress.tailscaleIPv4() == expected)
    if let expected {
        #expect(ListenAddress.resolve("tailscale") == expected)
    }
}

@Test func onlyTheHostAsksTheSystemToDropADeadPeer() throws {
    let credential = PairingCredential(identity: "test", key: Data(repeating: 7, count: 32))
    func tcp(_ parameters: NWParameters) throws -> NWProtocolTCP.Options {
        try #require(parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)
    }
    let host = try tcp(PairingTransport.parameters(credentials: [credential], dropsDeadPeer: true))
    #expect(host.connectionDropTime == 10)
    #expect(host.enableKeepalive)
    // Ältere Viewer ohne Lebenszeichen: 5 s Ruhe, dann drei Nachfragen im Abstand von 2 s.
    #expect(host.keepaliveIdle + host.keepaliveInterval * host.keepaliveCount == 11)
    #expect(host.noDelay)

    let viewer = try tcp(PairingTransport.parameters(credentials: [credential]))
    #expect(!viewer.enableKeepalive)
    #expect(viewer.connectionDropTime == 0)
    #expect(viewer.noDelay)
}
