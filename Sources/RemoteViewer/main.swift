import AppKit
import Foundation
import RemoteCore
import RemoteViewerKit

// Aufruf: RemoteViewer [host] [port] [--stats <sekunden>] [--trace]
//   --stats: kein Fenster, nur Messwerte pro Sekunde ausgeben und danach beenden.
//   --trace: zusammen mit --stats; schreibt mit, was das System über die Verbindung meldet, dazu pro Sekunde
//            die Lebenszeichen des Host, den grössten Abstand zwischen zwei Empfängen und die Stille seit dem
//            letzten. Wartet bei «nicht erreichbar» weiter, statt die Messung zu beenden.
//         RemoteViewer pair new|show|import|status
if CommandLine.arguments.dropFirst().first == "pair" {
    exit(PairingCommand.run(Array(CommandLine.arguments.dropFirst(2)), tool: "RemoteViewer"))
}
var positional: [String] = []
var statsSeconds: Int?
var trace = false
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    if argument == "--stats" {
        statsSeconds = arguments.next().flatMap { Int($0) } ?? 10
    } else if argument == "--trace" {
        trace = true
    } else {
        positional.append(argument)
    }
}
let host = positional.first ?? "127.0.0.1"
let port = positional.dropFirst().first.flatMap { UInt16($0) } ?? 7444

let key: Data
do {
    guard let stored = try PairingKeyStore.load() else {
        print("No pairing key in the keychain. Run \"RemoteViewer pair import\" (or \"pair new\") first.")
        exit(1)
    }
    key = stored
} catch {
    print("Keychain error: \(error)")
    exit(1)
}

if let statsSeconds {
    let receiver = StreamReceiver(host: host, port: port, key: key)
    let trace = trace
    let started = Date()
    let stamp: @Sendable () -> String = { String(format: "t=%.2fs", Date().timeIntervalSince(started)) }
    setvbuf(stdout, nil, _IOLBF, 0)
    receiver.onFormat = { print("Format: \($0.width)×\($0.height) px") }
    receiver.onEnd = { end, reason in
        print(trace ? "\(stamp())  END (\(end)): \(reason)" : reason)
        exit(1)
    }
    // Im Messmodus gibt es nichts abzuwarten: ein nicht erreichbarer Host beendet die Messung.
    receiver.onWaiting = { reason in
        guard trace else {
            print(reason)
            exit(1)
        }
        print("\(stamp())  WAITING: \(reason)")
    }
    if trace {
        receiver.onDiagnostic = { print("\(stamp())  \($0)") }
    }
    receiver.start()
    var elapsed = 0
    var longestGap: Duration = .zero
    let seconds: (Duration) -> String = { String(format: "%.2fs", Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18) }
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + 1, repeating: 1)
    timer.setEventHandler {
        elapsed += 1
        let stats = receiver.takeStats()
        var line = "t=\(elapsed)s  \(stats.frames) frames/s  \(stats.keyframes) keyframes  \(stats.bytes * 8 / 1000) kbit/s"
        if trace {
            longestGap = max(longestGap, stats.longestGap)
            line += "  \(stats.heartbeats) heartbeats  gap \(seconds(stats.longestGap))"
            line += "  quiet \(stats.quietFor.map(seconds) ?? "-")"
        }
        print(line)
        if elapsed >= statsSeconds {
            if trace { print("longest gap between two receives: \(seconds(longestGap))") }
            exit(0)
        }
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
