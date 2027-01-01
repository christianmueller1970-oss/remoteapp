import Foundation
import RemoteCore

/// Was die App zwischen zwei Starts behält. Nie der Pairing-Schlüssel – der liegt nur im Schlüsselbund.
@MainActor
struct AppSettings {
    private let defaults = UserDefaults.standard
    private let hostEnabledKey = "hostEnabled"
    private let keepsHostAwakeKey = "keepsHostAwake"
    private let recentPeersKey = "recentPeers"
    private let loadsPreReleasesKey = "loadsPreReleases"
    private let peerDirectoryKey = "peerDirectory"
    private let peerForAddressKey = "peerForAddress"
    private let peerDirectoryDamagedKey = "peerDirectoryWasDamaged"
    private let peerDirectoryBackupKey = "peerDirectory.damaged"

    /// Beim allerersten Start aus: Der Mac wird erst fernsteuerbar, wenn es bewusst eingeschaltet wurde.
    var hostEnabled: Bool {
        get { defaults.bool(forKey: hostEnabledKey) }
        nonmutating set { defaults.set(newValue, forKey: hostEnabledKey) }
    }

    /// Den Mac am Netzteil wach halten, solange der Host läuft. Standard aus: Dass ein Mac nicht mehr
    /// einschläft, soll bewusst eingeschaltet werden.
    var keepsHostAwake: Bool {
        get { defaults.bool(forKey: keepsHostAwakeKey) }
        nonmutating set { defaults.set(newValue, forKey: keepsHostAwakeKey) }
    }

    /// Auch Vorabversionen laden. Standard aus: Nur ein Mac, auf dem das bewusst eingeschaltet wurde,
    /// bekommt Fassungen, die noch nicht für alle freigegeben sind.
    var loadsPreReleases: Bool {
        get { defaults.bool(forKey: loadsPreReleasesKey) }
        nonmutating set { defaults.set(newValue, forKey: loadsPreReleasesKey) }
    }

    /// Namen und Rechte der Gegenstellen (ohne Schlüssel). `nil`, solange nie etwas gespeichert wurde.
    var peerDirectory: PeerDirectory? {
        get {
            defaults.data(forKey: peerDirectoryKey).flatMap { try? JSONDecoder().decode(PeerDirectory.self, from: $0) }
        }
        nonmutating set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: peerDirectoryKey)
        }
    }

    /// Das gespeicherte Verzeichnis, wie es abgelegt ist; `nil`, solange nie etwas gespeichert wurde.
    var storedPeerDirectory: Data? { defaults.data(forKey: peerDirectoryKey) }

    /// Es gab einmal ein unlesbares Verzeichnis. Seither wird der Schlüssel aus der Zeit mit einem einzigen
    /// gemeinsamen Schlüssel nicht mehr von selbst übernommen (er bekäme sonst wieder alle Rechte).
    var peerDirectoryWasDamaged: Bool {
        get { defaults.bool(forKey: peerDirectoryDamagedKey) }
        nonmutating set { defaults.set(newValue, forKey: peerDirectoryDamagedKey) }
    }

    /// Legt das unlesbare Verzeichnis zur Seite, damit es nicht verloren geht, wenn das neue gespeichert wird.
    func keepDamagedPeerDirectory(_ data: Data) {
        defaults.set(data, forKey: peerDirectoryBackupKey)
    }

    /// Mit welcher Gegenstelle (Schlüssel-Kennung) zuletzt zu einer Adresse verbunden wurde.
    var peerForAddress: [String: String] {
        get { defaults.dictionary(forKey: peerForAddressKey) as? [String: String] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: peerForAddressKey) }
    }

    var recentPeers: RecentPeers {
        get {
            guard let data = defaults.data(forKey: recentPeersKey),
                  let decoded = try? JSONDecoder().decode(RecentPeers.self, from: data)
            else { return RecentPeers() }
            return decoded
        }
        nonmutating set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: recentPeersKey)
        }
    }
}
