import CryptoKit
import Foundation
import RemoteCore

/// Schickt Dateien nacheinander an den Host: ankündigen, auf «angenommen» warten, Stück für Stück senden –
/// das nächste erst, wenn das vorige abgegeben ist –, zum Schluss die Prüfsumme.
/// Nicht threadsicher: alle Aufrufe und das Abschluss-Signal von `send` auf derselben Queue.
public final class FileUploader {
    public enum Failure: Equatable, Sendable {
        /// Der Host hat abgelehnt oder ist gescheitert.
        case rejected(FileReply.Status)
        case unreadable
        case notAFile
        case cancelled
    }

    public enum Event: Equatable, Sendable {
        case progress(name: String, sent: Int64, total: Int64)
        /// `remoteName`: so heisst die Datei am Host (bei Namensgleichheit mit Zusatz).
        case finished(name: String, remoteName: String)
        case failed(name: String, Failure)
    }

    private enum Phase { case awaitingAccept, sending, awaitingResult }

    private struct Current {
        let id: UInt32
        let name: String
        let handle: FileHandle
        let size: Int64
        var sent: Int64 = 0
        var reported: Int64 = 0
        var hasher = SHA256()
        var phase = Phase.awaitingAccept
    }

    public var onEvent: ((Event) -> Void)?
    /// Gibt einen Rahmen an die Verbindung; `done` meldet, dass er abgegeben ist.
    private let send: (Frame, @escaping () -> Void) -> Void
    private var waiting: [URL] = []
    private var current: Current?
    private var nextID: UInt32 = 0

    public init(send: @escaping (Frame, @escaping () -> Void) -> Void) {
        self.send = send
    }

    public var isBusy: Bool { current != nil }

    public func enqueue(_ urls: [URL]) {
        waiting.append(contentsOf: urls)
        startNext()
    }

    /// Antwort des Hosts. Antworten zu einer anderen als der laufenden Datei sind überholt.
    public func handle(_ reply: FileReply) {
        guard var file = current, file.id == reply.id else { return }
        switch reply.status {
        case .accepted:
            guard file.phase == .awaitingAccept else { return }
            file.phase = .sending
            current = file
            sendNextChunk()
        case .completed:
            finish(.finished(name: file.name, remoteName: reply.name.isEmpty ? file.name : reply.name))
        case .notAllowed, .noSpace, .busy, .checksumMismatch, .failed:
            finish(.failed(name: file.name, .rejected(reply.status)))
        }
    }

    /// Bricht die laufende Datei ab und verwirft die wartenden.
    public func cancelAll() {
        waiting.removeAll()
        guard let file = current else { return }
        send(Frame(type: .fileCancel, payload: FileCancel(id: file.id).encoded())) {}
        finish(.failed(name: file.name, .cancelled))
    }

    /// Die Verbindung ist weg: nichts mehr senden, nichts mehr melden.
    public func connectionEnded() {
        waiting.removeAll()
        try? current?.handle.close()
        current = nil
    }

    private func startNext() {
        while current == nil, !waiting.isEmpty {
            let url = waiting.removeFirst()
            let name = url.lastPathComponent
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
                onEvent?(.failed(name: name, .notAFile))
                continue
            }
            guard let handle = try? FileHandle(forReadingFrom: url),
                  let size = try? handle.seekToEnd(), (try? handle.seek(toOffset: 0)) != nil,
                  let total = Int64(exactly: size)
            else {
                onEvent?(.failed(name: name, .unreadable))
                continue
            }
            nextID &+= 1
            current = Current(id: nextID, name: name, handle: handle, size: total)
            onEvent?(.progress(name: name, sent: 0, total: total))
            send(Frame(type: .fileStart, payload: FileStart(id: nextID, size: total, name: name).encoded())) {}
        }
    }

    private func sendNextChunk() {
        guard var file = current, file.phase == .sending else { return }
        let id = file.id
        guard file.sent < file.size else {
            file.phase = .awaitingResult
            let digest = Data(file.hasher.finalize())
            current = file
            send(Frame(type: .fileEnd, payload: FileEnd(id: id, sha256: digest).encoded())) {}
            return
        }
        // Höchstens bis zur angekündigten Grösse: Wächst die Datei inzwischen, bleibt es beim Stand vom Anfang.
        let wanted = Int(min(Int64(FileTransfer.chunkSize), file.size - file.sent))
        guard let data = try? file.handle.read(upToCount: wanted), !data.isEmpty else {
            // Lesefehler, oder die Datei ist inzwischen kürzer.
            send(Frame(type: .fileCancel, payload: FileCancel(id: id).encoded())) {}
            finish(.failed(name: file.name, .unreadable))
            return
        }
        file.hasher.update(data: data)
        file.sent += Int64(data.count)
        // Nicht jedes Stück melden: bei schnellem Netz wären das über tausend Meldungen je Sekunde.
        if file.sent - file.reported >= max(file.size / 100, Int64(FileTransfer.chunkSize)) || file.sent == file.size {
            file.reported = file.sent
            onEvent?(.progress(name: file.name, sent: file.sent, total: file.size))
        }
        current = file
        send(Frame(type: .fileChunk, payload: FileChunk(id: id, data: data).encoded())) { [weak self] in
            // Inzwischen abgebrochen oder vom Host beendet? Dann ist dies nicht mehr die laufende Datei.
            guard let self, self.current?.id == id else { return }
            self.sendNextChunk()
        }
    }

    private func finish(_ event: Event) {
        try? current?.handle.close()
        current = nil
        onEvent?(event)
        startNext()
    }
}

/// Texte zur Dateiübertragung für das Viewer-Fenster.
enum FileTransferText {
    static func text(for event: FileUploader.Event) -> String {
        switch event {
        case .progress(let name, let sent, let total):
            localized("Sending \"\(name)\" … \(bytes(sent)) of \(bytes(total))")
        case .finished(_, let remoteName):
            localized("\"\(remoteName)\" sent – it is in the Downloads folder of the other Mac.")
        case .failed(_, .rejected(.notAllowed)):
            notAllowed
        case .failed(let name, .rejected(.noSpace)):
            localized("Not enough free space on the other Mac for \"\(name)\".")
        case .failed(let name, .rejected):
            localized("\"\(name)\" could not be sent.")
        case .failed(let name, .unreadable):
            localized("\"\(name)\" could not be read.")
        case .failed(let name, .notAFile):
            localized("Folders cannot be sent: \"\(name)\".")
        case .failed(_, .cancelled):
            localized("Sending cancelled.")
        }
    }

    static var notAllowed: String {
        localized("The other Mac does not accept files from this Mac. This can be allowed there under \"Pairing …\".")
    }
    static var unsupported: String { localized("The other Mac cannot receive files – its RemoteApp is older.") }
    static var notConnected: String { localized("Files can be sent as soon as the picture is there.") }
    static var cancel: String { localized("Cancel") }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
