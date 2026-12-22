import Foundation
import RemoteCore
import RemoteHostKit

/// Steuert die Host-Rolle der App: starten, stoppen, Zustand für das Menü.
@MainActor
final class HostController {
    enum State: Equatable {
        case off
        case starting
        case listening(address: String)
        case viewerConnected(endpoint: String, peer: String?, address: String)
        case failed(String)

        var isOn: Bool { self != .off }
    }

    private(set) var state: State = .off {
        didSet { if state != oldValue { onChange?() } }
    }
    /// Letzte Meldung, die für den Nutzer wichtig ist (z. B. fehlendes Recht).
    private(set) var warning: String?
    var onChange: (() -> Void)?
    /// Eine Gegenstelle verlangt eine Bestätigung am Mac.
    var onConfirmation: ((HostConfirmation) -> Void)?

    private let peers: PeerStore
    private var session: HostSession?
    private var listenAddress: String?
    /// Gegenstellen wurden geändert, während ein Viewer verbunden war: nach dessen Ende neu starten.
    private var restartPending = false

    init(peers: PeerStore) {
        self.peers = peers
    }

    private var isViewerConnected: Bool {
        if case .viewerConnected = state { return true }
        return false
    }

    /// Nach einer Änderung an den Gegenstellen: Der Host kennt seine Schlüssel nur ab Start.
    func peersChanged() {
        guard state.isOn else { return }
        if isViewerConnected {
            restartPending = true
            warning = "Geänderte Gegenstellen gelten nach dem Ende der laufenden Verbindung"
            onChange?()
        } else {
            stop()
            start()
        }
    }

    func start() {
        guard session == nil else { return }
        warning = nil
        do {
            let hostPeers = try peers.hostPeers()
            guard !hostPeers.isEmpty else {
                state = .failed("Keine Gegenstelle darf diesen Mac steuern – unter «Pairing …» einrichten")
                return
            }
            // In der App lauscht der Host ausschliesslich auf der Tailscale-Adresse.
            guard let address = ListenAddress.tailscaleIPv4() else {
                state = .failed("Tailscale ist nicht verbunden")
                return
            }
            let newSession = try HostSession(listenHost: address, port: PeerAddress.defaultPort, peers: hostPeers)
            newSession.onEvent = { [weak self, weak newSession] event in
                DispatchQueue.main.async {
                    // Nachzügler einer bereits gestoppten Sitzung nicht mehr anzeigen.
                    guard let self, let newSession, self.session === newSession else { return }
                    self.handle(event)
                }
            }
            session = newSession
            listenAddress = address
            state = .starting
            newSession.start()
            // Rechte früh anfragen, damit die Dialoge nicht erst beim ersten Viewer kommen.
            if !HostPermissions.hasScreenCaptureAccess() {
                HostPermissions.requestScreenCaptureAccess()
            }
            _ = HostPermissions.isAccessibilityTrusted(prompt: true)
        } catch {
            state = .failed("Host konnte nicht starten: \(error)")
        }
    }

    func stop() {
        session?.stop()
        session = nil
        listenAddress = nil
        warning = nil
        restartPending = false
        state = .off
    }

    private func handle(_ event: HostEvent) {
        let address = listenAddress ?? "?"
        switch event {
        case .listening(let address):
            state = .listening(address: address)
        case .listenerFailed(let reason):
            session = nil
            state = .failed("Lauschen fehlgeschlagen: \(reason)")
        case .viewerConnected(let endpoint, let peer):
            warning = nil
            state = .viewerConnected(endpoint: endpoint, peer: peer, address: address)
        case .confirmationRequested(let request):
            if let onConfirmation {
                onConfirmation(request)
            } else {
                request.respond(false)
            }
        case .viewerDisconnected:
            state = .listening(address: address)
            if restartPending {
                stop()
                start()
            }
        case .captureFailed:
            warning = "Aufnahme nicht möglich – Recht «Bildschirmaufnahme» fehlt?"
            onChange?()
        case .inputBlocked:
            warning = "Eingaben werden verworfen – Recht «Bedienungshilfen» fehlt"
            onChange?()
        case .captureStarted, .stopped, .note:
            break
        }
    }
}
