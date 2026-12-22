import AppKit
import Foundation
import RemoteCore
import RemoteViewerKit

// Aufruf: RemoteViewer [host] [port] [--stats <sekunden>]
//   --stats: kein Fenster, nur Messwerte pro Sekunde ausgeben und danach beenden.
//         RemoteViewer pair new|show|import|status
if CommandLine.arguments.dropFirst().first == "pair" {
    exit(PairingCommand.run(Array(CommandLine.arguments.dropFirst(2)), tool: "RemoteViewer"))
}
var positional: [String] = []
var statsSeconds: Int?
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    if argument == "--stats" {
        statsSeconds = arguments.next().flatMap { Int($0) } ?? 10
    } else {
        positional.append(argument)
    }
}
let host = positional.first ?? "127.0.0.1"
let port = positional.dropFirst().first.flatMap { UInt16($0) } ?? 7444

let key: Data
do {
    guard let stored = try PairingKeyStore.load() else {
        print("Kein Pairing-Schlüssel im Schlüsselbund. Zuerst «RemoteViewer pair import» (oder «pair new»).")
        exit(1)
    }
    key = stored
} catch {
    print("Schlüsselbund-Fehler: \(error)")
    exit(1)
}

if let statsSeconds {
    let receiver = StreamReceiver(host: host, port: port, key: key)
    receiver.onFormat = { print("Format: \($0.width)×\($0.height) px") }
    receiver.onEnd = { reason in
        print(reason)
        exit(1)
    }
    // Im Messmodus gibt es nichts abzuwarten: ein nicht erreichbarer Host beendet die Messung.
    receiver.onWaiting = { reason in
        print(reason)
        exit(1)
    }
    receiver.start()
    var elapsed = 0
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + 1, repeating: 1)
    timer.setEventHandler {
        elapsed += 1
        let stats = receiver.takeStats()
        print("t=\(elapsed)s  \(stats.frames) Bilder/s  \(stats.keyframes) Keyframes  \(stats.bytes * 8 / 1000) kbit/s")
        if elapsed >= statsSeconds { exit(0) }
    }
    timer.resume()
    dispatchMain()
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = CommandLineViewerDelegate(host: host, port: port, key: key)
    app.delegate = delegate
    app.run()
}

/// Kommandozeilen-Viewer: genau ein Fenster; wird es geschlossen, endet das Programm.
@MainActor
final class CommandLineViewerDelegate: NSObject, NSApplicationDelegate {
    private let controller: ViewerWindowController

    init(host: String, port: UInt16, key: Data) {
        controller = ViewerWindowController(host: host, port: port, key: key)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.onClose = { NSApp.terminate(nil) }
        controller.show()
    }
}
