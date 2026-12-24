import Foundation

/// Schreibt das Protokoll des Viewers in eine Datei, solange «Messwerte anzeigen» eingeschaltet ist: jede Sekunde
/// eine Zeile mit dem, was ankam, und dem, was der Host misst. Gedacht zum Auswerten einer Leitung im Nachhinein;
/// ohne den Schalter entsteht keine Datei.
///
/// Die Datei liegt in `~/Library/Logs/RemoteApp/measurements.log` und bleibt auf diesem Mac. Wird sie grösser als
/// `maxBytes`, rückt sie beim nächsten Einschalten nach `measurements.old.log`.
final class MeasurementLog: @unchecked Sendable {
    static let shared = MeasurementLog(
        directory: FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/RemoteApp", isDirectory: true))

    static let maxBytes = 5_000_000

    let file: URL
    private let previous: URL
    private let queue = DispatchQueue(label: "net.funkwelt.remoteapp.measurement-log")
    private var handle: FileHandle?
    private let now: @Sendable () -> Date
    private let stamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        file = directory.appendingPathComponent("measurements.log")
        previous = directory.appendingPathComponent("measurements.old.log")
        self.now = now
    }

    func setEnabled(_ enabled: Bool) {
        queue.sync {
            guard enabled != (handle != nil) else { return }
            if enabled { open() } else { close() }
        }
    }

    func append(_ message: String) {
        queue.async {
            guard let handle = self.handle else { return }
            try? handle.write(contentsOf: Data("\(self.stamp.string(from: self.now())) \(message)\n".utf8))
        }
    }

    /// Wartet, bis alles Bisherige geschrieben ist. Für Tests.
    func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    private func open() {
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size = (try? manager.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        if size > Self.maxBytes {
            try? manager.removeItem(at: previous)
            try? manager.moveItem(at: file, to: previous)
        }
        if !manager.fileExists(atPath: file.path) {
            manager.createFile(atPath: file.path, contents: nil)
        }
        guard let opened = try? FileHandle(forWritingTo: file) else { return }
        _ = try? opened.seekToEnd()
        handle = opened
    }

    private func close() {
        try? handle?.close()
        handle = nil
    }
}
