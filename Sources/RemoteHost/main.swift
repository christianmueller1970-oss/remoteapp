import Foundation
import RemoteCore
import RemoteHostKit

// Aufruf: RemoteHost [port] [--listen loopback|tailscale|<ipv4>]   (Standard: Port 7444, loopback)
//         RemoteHost pair new|show|import|status
var remaining = Array(CommandLine.arguments.dropFirst())
if remaining.first == "pair" {
    exit(PairingCommand.run(Array(remaining.dropFirst()), tool: "RemoteHost"))
}

var listenArgument = "loopback"
if let index = remaining.firstIndex(of: "--listen") {
    guard index + 1 < remaining.count else {
        log("--listen braucht einen Wert: loopback, tailscale oder eine IPv4-Adresse")
        exit(2)
    }
    listenArgument = remaining[index + 1]
    remaining.removeSubrange(index...(index + 1))
}
let port = remaining.first.flatMap { UInt16($0) } ?? 7444

guard let listenHost = ListenAddress.resolve(listenArgument) else {
    log(listenArgument == "tailscale"
        ? "Keine Tailscale-Adresse (100.64.0.0/10) gefunden – läuft Tailscale?"
        : "Ungültige Lauschadresse «\(listenArgument)». Erlaubt: loopback, tailscale oder eine konkrete IPv4-Adresse.")
    exit(2)
}

do {
    guard let key = try PairingKeyStore.load() else {
        log("Kein Pairing-Schlüssel im Schlüsselbund. Zuerst «RemoteHost pair new» (oder «pair import»).")
        exit(1)
    }
    let session = try HostSession(listenHost: listenHost, port: port, key: key)
    session.onEvent = { event in
        log(event.message)
        if case .listenerFailed = event { exit(1) }
    }
    session.start()
    if !HostPermissions.isAccessibilityTrusted(prompt: true) {
        log("Recht «Bedienungshilfen» fehlt noch: Bild läuft, Maus und Tastatur werden verworfen.")
    }
    log("Port \(port) – beenden mit Ctrl-C")
    dispatchMain()
} catch {
    log("Start fehlgeschlagen: \(error)")
    exit(1)
}

@Sendable nonisolated func log(_ message: String) {
    FileHandle.standardError.write(Data("[host] \(message)\n".utf8))
}
