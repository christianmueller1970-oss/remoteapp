import Foundation
import Network
import Testing
@testable import RemoteCore

private final class Outcome: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<HandshakeResult?, Never>?
    init(_ continuation: CheckedContinuation<HandshakeResult?, Never>) { self.continuation = continuation }
    func finish(_ value: HandshakeResult?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

struct HandshakeResult: Equatable {
    var hostSupportsProof: Bool
    var viewerSupportsProof: Bool
    var secretsMatch: Bool
}

/// Echte TLS-PSK-Verbindung über Loopback. `nil`, wenn «ping» nicht beim Host ankommt.
private func handshake(
    host: [PairingCredential], viewer: PairingCredential,
    hostAnnounces: Bool = true, viewerAnnounces: Bool = true
) async throws -> HandshakeResult? {
    let queue = DispatchQueue(label: "multi-key-test")
    let serverParameters = PairingTransport.parameters(credentials: host, announcesPeerProof: hostAnnounces)
    serverParameters.requiredInterfaceType = .loopback
    let listener = try NWListener(using: serverParameters, on: .any)
    nonisolated(unsafe) var client: NWConnection?
    defer {
        listener.cancel()
        queue.sync { client?.cancel() }
    }
    return await withCheckedContinuation { (continuation: CheckedContinuation<HandshakeResult?, Never>) in
        let outcome = Outcome(continuation)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { data, _, _, _ in
                guard data == Data("ping".utf8), let client else {
                    outcome.finish(nil)
                    return
                }
                let hostSecret = PairingTransport.sessionSecret(of: connection)
                let viewerSecret = PairingTransport.sessionSecret(of: client)
                // Nachweis so, wie ihn Viewer und Host im Betrieb bilden und prüfen.
                var proven = false
                if let hostSecret, let viewerSecret {
                    let proof = PeerProof(credential: viewer, sessionSecret: viewerSecret)
                    let known = host.first { $0.identity == proof.identity }
                    proven = known.map { proof.isValid(key: $0.key, sessionSecret: hostSecret) } ?? false
                }
                outcome.finish(HandshakeResult(
                    hostSupportsProof: PairingTransport.supportsPeerProof(connection),
                    viewerSupportsProof: PairingTransport.supportsPeerProof(client),
                    secretsMatch: hostSecret != nil && hostSecret == viewerSecret && proven))
                connection.cancel()
            }
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                guard client == nil, let port = listener.port else { return }
                let connection = NWConnection(
                    host: "127.0.0.1", port: port,
                    using: PairingTransport.parameters(credentials: [viewer], announcesPeerProof: viewerAnnounces))
                client = connection
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        connection.send(content: Data("ping".utf8), completion: .contentProcessed { _ in })
                    case .failed, .waiting:
                        outcome.finish(nil)
                    default: break
                    }
                }
                connection.start(queue: queue)
            case .failed:
                outcome.finish(nil)
            default: break
            }
        }
        listener.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { outcome.finish(nil) }
    }
}

private let bothNew = HandshakeResult(hostSupportsProof: true, viewerSupportsProof: true, secretsMatch: true)
private let mixed = HandshakeResult(hostSupportsProof: false, viewerSupportsProof: false, secretsMatch: true)

@Test func hostAcceptsEachOfSeveralKeys() async throws {
    let first = PairingCredential(identity: PairingTransport.legacyIdentity, key: try PairingKeyStore.generate())
    let second = PairingCredential(identity: "gegenstelle-2", key: try PairingKeyStore.generate())
    #expect(try await handshake(host: [first, second], viewer: first) == bothNew)
    #expect(try await handshake(host: [first, second], viewer: second) == bothNew)
    // Reihenfolge der Schlüssel beim Host darf keine Rolle spielen.
    #expect(try await handshake(host: [second, first], viewer: first) == bothNew)
}

@Test func hostRejectsUnknownKeyAndMismatchedIdentity() async throws {
    let first = PairingCredential(identity: "gegenstelle-1", key: try PairingKeyStore.generate())
    let second = PairingCredential(identity: "gegenstelle-2", key: try PairingKeyStore.generate())
    let stranger = PairingCredential(identity: "fremd", key: try PairingKeyStore.generate())
    #expect(try await handshake(host: [first, second], viewer: stranger) == nil)
    // Richtige Kennung, falscher Schlüssel.
    #expect(try await handshake(host: [first, second], viewer: PairingCredential(identity: first.identity, key: stranger.key)) == nil)
    // Schlüssel der einen Gegenstelle unter der Kennung der anderen.
    #expect(try await handshake(host: [first, second], viewer: PairingCredential(identity: first.identity, key: second.key)) == nil)
}

/// Gemischter Betrieb während eines Updates: Eine Seite kennt den Nachweis noch nicht.
/// Die Verbindung muss trotzdem stehen, und beide Seiten müssen wissen, dass kein Nachweis folgt.
@Test func olderVersionsStillConnectWithoutPeerProof() async throws {
    let legacy = PairingCredential(identity: PairingTransport.legacyIdentity, key: try PairingKeyStore.generate())
    let other = PairingCredential(identity: "gegenstelle-2", key: try PairingKeyStore.generate())
    #expect(try await handshake(host: [legacy], viewer: legacy, hostAnnounces: false, viewerAnnounces: true) == mixed)
    #expect(try await handshake(host: [legacy, other], viewer: legacy, hostAnnounces: true, viewerAnnounces: false) == mixed)
    #expect(try await handshake(host: [legacy], viewer: legacy, hostAnnounces: false, viewerAnnounces: false) == mixed)
}
