import Foundation
import RemoteCore

/// Holt die Geräte des Tailnets vom Tailscale-Programm auf diesem Mac. Liest nur, ändert nichts an Tailscale.
enum TailscaleQuery {
    /// Zuerst das Programm in der Tailscale-App; die beiden anderen Orte sind Kommandozeilen-Installationen.
    private static let candidates = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "/usr/local/bin/tailscale",
        "/opt/homebrew/bin/tailscale",
    ]
    private static let timeout: TimeInterval = 3

    /// Die anderen Macs im Tailnet. Leer, wenn Tailscale fehlt, nicht läuft oder nicht rechtzeitig antwortet –
    /// die Auswahl ist eine Hilfe, kein Fehlerfall.
    static func devices() async -> [TailscaleDevice] {
        await Task.detached(priority: .userInitiated) {
            guard let output = statusOutput() else { return [] }
            // Namen nur anbieten, wenn dieser Mac sie auch auflöst; sonst steht die Adresse im Feld.
            return TailscaleDevices.withReachableConnectText(
                TailscaleDevices.parse(output), resolve: PeerResolver.ipv4Addresses(for:))
        }.value
    }

    /// Blockiert bis zur Antwort oder bis zur Zeitgrenze – nicht auf dem Main-Thread aufrufen.
    private static func statusOutput() -> Data? {
        guard let path = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        // Process ist nicht Sendable; terminate() darf aber von einem anderen Thread kommen.
        nonisolated(unsafe) let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["status", "--json"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let watchdog = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        // Erst lesen, dann warten: Sonst blockiert ein voller Pipe-Puffer das Programm.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return process.terminationStatus == 0 ? data : nil
    }
}
