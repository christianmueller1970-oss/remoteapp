import ApplicationServices
import CoreGraphics

/// Was der Host nach aussen meldet – für die Statusanzeige der App und das Log der Kommandozeile.
public enum HostEvent: Sendable {
    case listening(address: String)
    case listenerFailed(String)
    /// `peer`: Name der Gegenstelle, falls feststeht, welche es ist.
    case viewerConnected(endpoint: String, peer: String?)
    /// Die Gegenstelle verlangt eine Bestätigung am Mac; bis zur Antwort läuft weder Bild noch Eingabe.
    case confirmationRequested(HostConfirmation)
    case viewerDisconnected
    case captureStarted(width: Int, height: Int)
    case captureFailed(String)
    /// Eingaben werden verworfen, weil das Recht «Bedienungshilfen» fehlt.
    case inputBlocked
    case stopped
    /// Übrige Meldungen ohne eigene Bedeutung für die Oberfläche.
    case note(String)

    public var message: String {
        switch self {
        case .listening(let address):
            "Host lauscht auf \(address) (TLS mit Pairing-Schlüssel)"
        case .listenerFailed(let reason):
            "Listener fehlgeschlagen: \(reason)"
        case .viewerConnected(let endpoint, let peer):
            "Viewer verbunden: \(peer.map { "\($0), " } ?? "")\(endpoint)"
        case .confirmationRequested(let request):
            "Bestätigung nötig für \(request.peerName ?? "unbekannte Gegenstelle") (\(request.endpoint))"
        case .viewerDisconnected:
            "Viewer getrennt"
        case .captureStarted(let width, let height):
            "Aufnahme läuft: \(width)×\(height) px, HEVC"
        case .captureFailed(let reason):
            "Aufnahme konnte nicht starten: \(reason). Fehlt das Recht «Bildschirmaufnahme»? Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme (für das Programm, das den Host ausführt)."
        case .inputBlocked:
            "Eingabe verworfen: Recht «Bedienungshilfen» fehlt (Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen, für das Programm, das den Host ausführt)."
        case .stopped:
            "Host gestoppt"
        case .note(let text):
            text
        }
    }
}

/// Rückfrage des Hosts, ob eine Gegenstelle diesen Mac steuern darf.
public struct HostConfirmation: Sendable {
    public static let timeoutSeconds = 30

    public let peerName: String?
    public let endpoint: String
    /// Genau einmal aufrufen. Ohne Antwort lehnt der Host nach `timeoutSeconds` selbst ab;
    /// eine spätere Antwort bewirkt dann nichts mehr.
    public let respond: @Sendable (_ allowed: Bool) -> Void
}

/// Die beiden Rechte, die der Host von macOS braucht.
public enum HostPermissions {
    /// Bedienungshilfen: nötig, um Maus und Tastatur zu steuern. `prompt` blendet bei Bedarf den Systemdialog ein.
    public static func isAccessibilityTrusted(prompt: Bool) -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
    }

    /// Bildschirmaufnahme: nötig, um den Bildschirm zu senden.
    public static func hasScreenCaptureAccess() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Löst den Systemdialog für die Bildschirmaufnahme aus, falls noch nicht entschieden.
    @discardableResult
    public static func requestScreenCaptureAccess() -> Bool {
        CGRequestScreenCaptureAccess()
    }
}
