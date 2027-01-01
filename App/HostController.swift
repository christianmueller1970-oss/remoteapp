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
        /// Eingeschaltet, lauscht aber (noch) nicht – der Host versucht es von selbst wieder.
        case waiting(String)
        case failed(String)

        var isOn: Bool { self != .off }

        /// Was der Zustand für das Wachhalten des Mac bedeutet.
        var keepAwakePhase: KeepAwake.HostPhase {
            switch self {
            case .off: .off
            case .failed: .failed
            case .starting, .listening, .viewerConnected, .waiting: .running
            }
        }
    }

    private(set) var state: State = .off {
        didSet { if state != oldValue { onChange?() } }
    }
    /// Letzte Meldung, die für den Nutzer wichtig ist (z. B. fehlendes Recht).
    private(set) var warning: String?
    /// Name der zuletzt empfangenen Datei im Ordner «Downloads», seit dem Programmstart.
    private(set) var lastReceivedFile: String?
    var onChange: (() -> Void)?
    /// Eine Gegenstelle verlangt eine Bestätigung am Mac.
    var onConfirmation: ((HostConfirmation) -> Void)?
    /// Ein Viewer ist zugelassen und bekommt gleich das Bild.
    var onViewerConnected: (() -> Void)?

    private let peers: PeerStore
    private var session: HostSession?
    private var listenAddress: String?
    /// Gegenstellen wurden geändert, während ein Viewer verbunden war: nach dessen Ende neu starten.
    private var restartPending = false
    /// Prüft regelmässig, ob der Host (neu) starten soll; läuft, solange der Host eingeschaltet ist.
    private var recoveryTimer: Timer?
    private static let recoveryInterval: TimeInterval = 5
    /// Die Rechte-Dialoge nur einmal je Programmlauf anstossen, nicht bei jedem Wiederholversuch.
    private var didRequestPermissions = false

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
            warning = String(localized: "Changed peers take effect after the current connection ends")
            onChange?()
        } else {
            stop()
            start()
        }
    }

    func start() {
        guard session == nil else { return }
        warning = nil
        startRecoveryTimer()
        do {
            let hostPeers = try peers.hostPeers()
            guard !hostPeers.isEmpty else {
                state = .failed(String(localized: "No peer may control this Mac – set one up under \"Pairing …\""))
                return
            }
            // In der App lauscht der Host ausschliesslich auf der Tailscale-Adresse.
            guard let address = ListenAddress.tailscaleIPv4() else {
                // Kein Fehler, sondern ein Wartezustand: Die App startet bei der Anmeldung oft vor Tailscale.
                state = .waiting(String(localized: "Waiting for Tailscale – the host starts on its own as soon as it is connected"))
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
            if !didRequestPermissions {
                didRequestPermissions = true
                if !HostPermissions.hasScreenCaptureAccess() {
                    HostPermissions.requestScreenCaptureAccess()
                }
                _ = HostPermissions.isAccessibilityTrusted(prompt: true)
            }
        } catch {
            state = .failed(String(localized: "Host could not start: \(String(describing: error))"))
        }
    }

    func stop() {
        recoveryTimer?.invalidate()
        recoveryTimer = nil
        haltSession()
        state = .off
    }

    /// Beendet die laufende Sitzung, lässt den Host aber eingeschaltet (für den Neustart von selbst).
    private func haltSession() {
        session?.stop()
        session = nil
        listenAddress = nil
        warning = nil
        restartPending = false
    }

    private func startRecoveryTimer() {
        guard recoveryTimer == nil else { return }
        let timer = Timer(timeInterval: Self.recoveryInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.recover() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        recoveryTimer = timer
    }

    private func recover() {
        let phase: HostRecovery.Phase
        switch state {
        case .waiting:
            phase = .waiting
        case .starting, .listening:
            guard let listenAddress else { return }
            phase = .idle(listenAddress: listenAddress)
        case .viewerConnected:
            phase = .busy
        case .off, .failed:
            // Aus, oder ein Fehler, den Warten nicht behebt (z. B. keine Gegenstelle eingerichtet).
            return
        }
        switch HostRecovery.action(phase: phase, tailscaleAddress: ListenAddress.tailscaleIPv4()) {
        case .none:
            break
        case .start:
            start()
        case .restart:
            haltSession()
            start()
        }
    }

    private func handle(_ event: HostEvent) {
        let address = listenAddress ?? "?"
        switch event {
        case .listening(let address):
            state = .listening(address: address)
        case .listenerFailed(let reason):
            session = nil
            listenAddress = nil
            state = .waiting(String(localized: "Listening failed (\(reason)) – another attempt follows automatically"))
        case .viewerConnected(let endpoint, let peer):
            warning = nil
            state = .viewerConnected(endpoint: endpoint, peer: peer, address: address)
            onViewerConnected?()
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
            warning = String(localized: "Capture not possible – is the \"Screen Recording\" permission missing?")
            onChange?()
        case .inputBlocked:
            warning = String(localized: "Input is being discarded – the \"Accessibility\" permission is missing")
            onChange?()
        case .fileReceived(let name):
            lastReceivedFile = name
            onChange?()
        case .captureStarted, .stopped, .note:
            break
        }
    }
}
