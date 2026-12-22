import Foundation

/// Entscheidet, ob ein eingeschalteter Host von selbst (neu) starten soll.
///
/// Der Host lauscht nur auf der Tailscale-Adresse. Die kann beim Start noch fehlen (die App startet bei der
/// Anmeldung oft vor Tailscale) oder später wegfallen und wiederkommen. Ohne diese Regel bliebe der Mac dann
/// unerreichbar, bis jemand vor Ort «Host aktiv» aus- und wieder einschaltet.
public enum HostRecovery {
    public enum Phase: Equatable, Sendable {
        /// Eingeschaltet, lauscht aber nicht: Tailscale fehlte oder das Lauschen ist gescheitert.
        case waiting
        /// Startet oder lauscht auf dieser Adresse, ohne verbundenen Viewer.
        case idle(listenAddress: String)
        /// Ein Viewer ist verbunden: nichts anfassen. Fällt die Adresse weg, endet die Verbindung von selbst.
        case busy
    }

    public enum Action: Equatable, Sendable {
        case none
        /// Jetzt starten: Es gibt wieder eine Tailscale-Adresse.
        case start
        /// Die Adresse, auf der gelauscht wird, gibt es nicht mehr: anhalten und neu beginnen.
        case restart
    }

    public static func action(phase: Phase, tailscaleAddress: String?) -> Action {
        switch phase {
        case .waiting:
            return tailscaleAddress == nil ? .none : .start
        case .idle(let listenAddress):
            return tailscaleAddress == listenAddress ? .none : .restart
        case .busy:
            return .none
        }
    }
}
