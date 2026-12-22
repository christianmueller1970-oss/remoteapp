import AppKit
import RemoteCore
import Security
import Sparkle

/// Auto-Update über Sparkle: prüft und lädt still, installiert aber erst, wenn keine Fernsteuerung läuft.
@MainActor
final class UpdateController: NSObject, SPUUpdaterDelegate {
    enum Availability: Equatable {
        case ready
        /// Ad hoc signierter Entwicklungs-Build: soll sich nicht durch eine Release-Fassung ersetzen.
        case developmentBuild
        /// Update-Adresse oder öffentlicher Schlüssel fehlen in der Info.plist.
        case notConfigured
    }

    /// Kanal im Appcast für Fassungen, die erst auf dem DEV-Mac geprüft werden.
    static let preReleaseChannel = "beta"

    let availability: Availability
    /// Wird aufgerufen, wenn sich etwas ändert, das im Menü steht.
    var onChange: (() -> Void)?

    private let settings = AppSettings()
    private var controller: SPUStandardUpdaterController?
    private var gate = UpdateInstallGate()
    private var installHandler: (() -> Void)?
    private(set) var pendingVersion: String?

    override init() {
        availability = Self.determineAvailability()
        super.init()
    }

    func start() {
        guard availability == .ready, controller == nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    // MARK: - Für das Menü

    var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (Build \(build))"
    }

    var statusText: String? {
        switch availability {
        case .developmentBuild: return String(localized: "Updates off – development build")
        case .notConfigured: return String(localized: "Updates not set up")
        case .ready:
            guard let pendingVersion else { return nil }
            return gate.isBusy
                ? String(localized: "Update \(pendingVersion) ready – will be installed after the remote session")
                : String(localized: "Installing update \(pendingVersion) …")
        }
    }

    var canCheck: Bool { controller?.updater.canCheckForUpdates ?? false }
    var hasPendingUpdate: Bool { gate.hasPendingUpdate }

    var loadsPreReleases: Bool {
        get { settings.loadsPreReleases }
        set {
            settings.loadsPreReleases = newValue
            // Gleich nachsehen, ob es für die neue Auswahl etwas gibt.
            if canCheck {
                controller?.updater.checkForUpdatesInBackground()
            }
        }
    }

    /// Vom Nutzer ausgelöst: zeigt Sparkles eigene Fenster.
    func checkNow() {
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }

    /// Wartendes Update ohne Rücksicht auf eine laufende Fernsteuerung installieren.
    func installNow() {
        installHandler?()
    }

    // MARK: - Leerlauf

    /// `busy`: Es läuft eine Fernsteuerung (Viewer verbunden oder eigenes Viewer-Fenster offen).
    func setBusy(_ busy: Bool) {
        if gate.setBusy(busy) {
            installHandler?()
        }
    }

    // MARK: - SPUUpdaterDelegate

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        settings.loadsPreReleases ? [Self.preReleaseChannel] : []
    }

    /// Sparkle hat ein Update geladen und geprüft und würde es beim Beenden installieren.
    /// Wir übernehmen den Zeitpunkt: sofort, wenn nichts läuft, sonst nach dem Ende der Fernsteuerung.
    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        installHandler = immediateInstallHandler
        pendingVersion = item.displayVersionString
        let installNow = gate.offerUpdate()
        onChange?()
        if installNow {
            immediateInstallHandler()
        }
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        FileHandle.standardError.write(Data("[update] aborted: \(error.localizedDescription)\n".utf8))
        // Nach einem Abbruch ist der gemerkte Installations-Handler wirkungslos. Wartenden Zustand verwerfen,
        // damit das Menü wieder «Nach Updates suchen …» anbietet und die nächste Prüfung neu beginnt.
        guard gate.hasPendingUpdate else { return }
        gate.clear()
        installHandler = nil
        pendingVersion = nil
        onChange?()
    }

    // MARK: - Voraussetzungen

    private static func determineAvailability() -> Availability {
        guard isSignedByTeam() else { return .developmentBuild }
        let info = Bundle.main.infoDictionary
        let feed = (info?["SUFeedURL"] as? String).flatMap(URL.init(string:))
        let key = info?["SUPublicEDKey"] as? String ?? ""
        // Nur über HTTPS und nur mit Signaturschlüssel: ohne beides wird gar nicht erst gesucht.
        guard feed?.scheme == "https", !key.isEmpty else { return .notConfigured }
        return .ready
    }

    /// Wahr, wenn die laufende App mit einem Team-Zertifikat signiert ist (nicht ad hoc).
    private static func isSignedByTeam() -> Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &information) == errSecSuccess,
              let values = information as? [String: Any]
        else { return false }
        let team = values[kSecCodeInfoTeamIdentifier as String] as? String
        return team?.isEmpty == false
    }
}
