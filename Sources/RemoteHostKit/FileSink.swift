import CoreServices
import Foundation
import RemoteCore

/// Legt die Dateien einer Gegenstelle im Zielordner ab. Die Entscheidungen trifft `FileReceiver`; hier wird nur
/// ausgeführt: verborgene Teildatei anlegen, anhängen, kennzeichnen, unter freiem Namen ablegen oder löschen.
/// Nicht threadsicher – alle Aufrufe von derselben Queue.
final class FileSink {
    /// Vorsilbe und Endung der Teildateien; der Punkt am Anfang verbirgt sie im Finder.
    static let partPrefix = ".RemoteApp-"
    static let partSuffix = ".part"

    /// Eine Datei liegt fertig im Zielordner.
    var onReceived: ((String) -> Void)?
    /// Hinweis fürs Protokoll.
    var onNote: ((String) -> Void)?

    private var receiver = FileReceiver()
    private let directory: URL?
    private let freeBytes: (URL) -> Int64?
    private var handle: FileHandle?
    private var partURL: URL?

    /// `directory`: Zielordner, oder `nil`, wenn diese Gegenstelle keine Dateien senden darf – dann wird jede
    /// Datei abgewiesen und nichts angefasst.
    init(directory: URL?, freeBytes: @escaping (URL) -> Int64? = FileSink.volumeFreeBytes) {
        self.directory = directory
        self.freeBytes = freeBytes
    }

    deinit { discard() }

    /// Verarbeitet einen Datei-Rahmen des Viewers und liefert die Rückmeldungen, die an ihn gehen.
    func handle(_ frame: Frame) -> [FileReply] {
        do {
            switch frame.type {
            case .fileStart:
                let start = try FileStart(decoding: frame.payload)
                let free = directory.flatMap { receiver.isReceiving ? 0 : freeBytes($0) }
                return perform(receiver.start(start, allowed: directory != nil, freeBytes: free))
            case .fileChunk:
                return perform(receiver.chunk(try FileChunk(decoding: frame.payload)))
            case .fileEnd:
                return perform(receiver.end(try FileEnd(decoding: frame.payload)))
            case .fileCancel:
                return perform(receiver.cancel(try FileCancel(decoding: frame.payload)))
            default:
                return []
            }
        } catch {
            // Ein unlesbarer Rahmen wird übergangen; fehlt dadurch ein Stück, scheitert die Datei an der Grösse.
            onNote?("Unreadable file frame ignored: \(error)")
            return []
        }
    }

    /// Die Verbindung ist weg: Eine angefangene Datei verschwindet.
    func connectionEnded() {
        _ = perform(receiver.connectionEnded())
    }

    /// Räumt Teildateien weg, die ein Absturz hinterlassen hat. Nur aufrufen, solange keine Datei läuft.
    func removeLeftovers() {
        guard let directory, !receiver.isReceiving,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else { return }
        for name in names where name.hasPrefix(Self.partPrefix) && name.hasSuffix(Self.partSuffix) {
            unlink(directory.appendingPathComponent(name).path)
        }
    }

    // MARK: - Ausführen

    private func perform(_ steps: [FileReceiver.Step]) -> [FileReply] {
        var replies: [FileReply] = []
        var pending = steps
        while !pending.isEmpty {
            let step = pending.removeFirst()
            do {
                switch step {
                case .begin:
                    try begin()
                case .write(let data):
                    guard let handle else { throw SinkError.noPartFile }
                    try handle.write(contentsOf: data)
                case .commit(let id, let name):
                    do {
                        let finalName = try commit(as: name)
                        replies.append(FileReply(id: id, status: .completed, name: finalName))
                        onReceived?(finalName)
                    } catch {
                        // Der Empfänger hat die Datei schon abgeschlossen; hier selbst aufräumen und melden.
                        onNote?("File could not be stored: \(error)")
                        discard()
                        replies.append(FileReply(id: id, status: .failed))
                    }
                case .discard:
                    discard()
                case .reply(let reply):
                    replies.append(reply)
                }
            } catch {
                onNote?("File could not be written: \(error)")
                // Was nach dem gescheiterten Schritt geplant war (etwa «angenommen»), entfällt.
                pending = receiver.writeFailed()
            }
        }
        return replies
    }

    private func begin() throws {
        guard let directory else { throw SinkError.noDirectory }
        discard()
        let url = directory.appendingPathComponent(Self.partPrefix + UUID().uuidString + Self.partSuffix)
        // Nur neu anlegen, nie einem vorhandenen Eintrag oder Verweis folgen.
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard descriptor >= 0 else { throw SinkError.posix(errno) }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        partURL = url
    }

    /// Kennzeichnet die Teildatei wie einen Download und legt sie unter dem ersten freien Namen ab.
    private func commit(as name: String) throws -> String {
        guard let directory, let handle, let partURL else { throw SinkError.noPartFile }
        try handle.synchronize()
        try handle.close()
        self.handle = nil
        // Vor dem Umbenennen: Unter ihrem endgültigen Namen gibt es die Datei nie ohne Kennzeichnung.
        try Self.markAsDownloaded(partURL)
        for _ in 0..<100 {
            let candidate = FileTransfer.availableName(for: name) { Self.entryExists(directory.appendingPathComponent($0)) }
            // RENAME_EXCL: scheitert, statt zu überschreiben, falls der Name inzwischen vergeben wurde.
            if renamex_np(partURL.path, directory.appendingPathComponent(candidate).path, UInt32(RENAME_EXCL)) == 0 {
                self.partURL = nil
                return candidate
            }
            guard errno == EEXIST else { throw SinkError.posix(errno) }
        }
        throw SinkError.posix(EEXIST)
    }

    private func discard() {
        try? handle?.close()
        handle = nil
        if let partURL {
            unlink(partURL.path)
        }
        partURL = nil
    }

    // MARK: - Hilfen

    /// Auch ein Verweis ins Leere zählt als vorhanden – `FileManager.fileExists` würde ihm folgen.
    private static func entryExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// Quarantäne-Attribut wie bei einem Download: Gatekeeper prüft ein empfangenes Programm vor dem ersten Start.
    static func markAsDownloaded(_ url: URL) throws {
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineAgentNameKey as String: "RemoteApp",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
        ]
        var target = url
        try target.setResourceValues(values)
        guard getxattr(url.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0 else {
            throw SinkError.notQuarantined
        }
    }

    /// Freier Platz auf dem Volume des Ordners, `nil` wenn er sich nicht ermitteln lässt.
    static func volumeFreeBytes(_ directory: URL) -> Int64? {
        let values = try? directory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    enum SinkError: Error {
        case noDirectory
        case noPartFile
        case notQuarantined
        case posix(Int32)
    }
}
