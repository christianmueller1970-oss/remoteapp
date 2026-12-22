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
        log("--listen needs a value: loopback, tailscale or an IPv4 address")
        exit(2)
    }
    listenArgument = remaining[index + 1]
    remaining.removeSubrange(index...(index + 1))
}
let port = remaining.first.flatMap { UInt16($0) } ?? 7444

guard let listenHost = ListenAddress.resolve(listenArgument) else {
    log(listenArgument == "tailscale"
        ? "No Tailscale address (100.64.0.0/10) found – is Tailscale running?"
        : "Invalid listen address \"\(listenArgument)\". Allowed: loopback, tailscale or a specific IPv4 address.")
    exit(2)
}

do {
    guard let key = try PairingKeyStore.load() else {
        log("No pairing key in the keychain. Run \"RemoteHost pair new\" (or \"pair import\") first.")
        exit(1)
    }
    let session = try HostSession(listenHost: listenHost, port: port, key: key)
    session.onEvent = { event in
        log(event.message)
        if case .listenerFailed = event { exit(1) }
    }
    session.start()
    if !HostPermissions.isAccessibilityTrusted(prompt: true) {
        log("The \"Accessibility\" permission is still missing: video works, mouse and keyboard are discarded.")
    }
    log("Port \(port) – quit with Ctrl-C")
    dispatchMain()
} catch {
    log("Start failed: \(error)")
    exit(1)
}

@Sendable nonisolated func log(_ message: String) {
    FileHandle.standardError.write(Data("[host] \(message)\n".utf8))
}
