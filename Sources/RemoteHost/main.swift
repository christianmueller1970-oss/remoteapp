import Foundation
import RemoteCore
import RemoteHostKit

// Aufruf: RemoteHost [port] [--listen loopback|tailscale|<ipv4>] [--trace] [--rates <kbit>:<fps>,…]
//         (Standard: Port 7444, loopback)
//   --trace: Messmodus – pro Sekunde eine Zeile über Aufnahme, Kodierung, Versand und Rückstau.
//   --rates: nur zum Messen – stellt nach dem Verbinden alle 15 s auf das nächste Paar aus Bitrate (kbit/s)
//            und Bildrate um, z. B. 10000:30,3000:15,1000:10,10000:30.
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
let traces = remaining.contains("--trace")
remaining.removeAll { $0 == "--trace" }
var rateSteps: [(bitRate: Int, frameRate: Int)] = []
if let index = remaining.firstIndex(of: "--rates") {
    guard index + 1 < remaining.count else {
        log("--rates needs a value like 10000:30,3000:15")
        exit(2)
    }
    for step in remaining[index + 1].split(separator: ",") {
        let parts = step.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else {
            log("Invalid --rates step \"\(step)\". Expected <kbit/s>:<fps>.")
            exit(2)
        }
        rateSteps.append((bitRate: parts[0] * 1000, frameRate: parts[1]))
    }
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
    let steps = rateSteps
    nonisolated(unsafe) var rateTimer: DispatchSourceTimer?
    session.onEvent = { event in
        log(event.message)
        if case .listenerFailed = event { exit(1) }
        // Messreihe: mit jeder neuen Sitzung von vorn.
        guard !steps.isEmpty else { return }
        DispatchQueue.main.async {
            switch event {
            case .captureStarted:
                rateTimer?.cancel()
                var index = 0
                let timer = DispatchSource.makeTimerSource(queue: .main)
                timer.schedule(deadline: .now(), repeating: 15)
                timer.setEventHandler {
                    guard index < steps.count else {
                        timer.cancel()
                        return
                    }
                    log("Rate step \(index + 1) of \(steps.count): \(steps[index].bitRate / 1000) kbit/s, \(steps[index].frameRate) fps")
                    session.setRate(bitRate: steps[index].bitRate, frameRate: steps[index].frameRate)
                    index += 1
                }
                rateTimer = timer
                timer.resume()
            case .viewerDisconnected:
                rateTimer?.cancel()
                rateTimer = nil
            default: break
            }
        }
    }
    if traces {
        session.onTrace = { log($0) }
    }
    // Eine Messreihe stellt von Hand; die Regelung würde dazwischenfunken.
    session.adjustsRateAutomatically = steps.isEmpty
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
