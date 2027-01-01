import Foundation

/// Entscheidet, ob die App den Mac am Einschlafen hindern soll.
///
/// Ein schlafender Mac fällt aus dem Tailnet und lässt sich aus der Ferne nicht wecken. Wer ihn dauernd
/// erreichen will, schaltet «wach halten» ein; die App hält den Mac dann wach, solange der Host läuft und
/// der Mac am Netzteil hängt. Der Bildschirm darf trotzdem ausgehen.
public enum KeepAwake {
    public enum HostPhase: Equatable, Sendable {
        case off
        /// Eingeschaltet: lauscht, wird gesteuert oder wartet (z. B. auf Tailscale) und versucht es von selbst wieder.
        case running
        /// Eingeschaltet, aber mit einem Fehler, den Warten nicht behebt (z. B. keine Gegenstelle eingerichtet).
        /// Niemand kann sich verbinden, also gibt es auch keinen Grund, den Mac wach zu halten.
        case failed
    }

    /// - Parameters:
    ///   - enabled: der Schalter des Nutzers.
    ///   - onACPower: Hängt der Mac am Netzteil? Macs ohne Akku gelten immer als am Netzteil.
    public static func shouldHold(enabled: Bool, host: HostPhase, onACPower: Bool) -> Bool {
        enabled && host == .running && onACPower
    }
}
