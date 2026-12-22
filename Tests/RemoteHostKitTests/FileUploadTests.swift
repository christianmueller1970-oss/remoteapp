import CryptoKit
import Foundation
import Testing
@testable import RemoteCore
@testable import RemoteHostKit
@testable import RemoteViewerKit

/// Viewer-Seite und Host-Seite ohne Netz verbunden: Was der Sender abgibt, landet direkt in der Ablage,
/// deren Antworten gehen zurück an den Sender.
private final class Link {
    let source: URL
    let target: URL
    let sink: FileSink
    private(set) var uploader: FileUploader!
    private(set) var events: [FileUploader.Event] = []
    /// Gesendete Rahmen nach Typ.
    private(set) var sent: [FrameType] = []
    /// Hält die Stücke zurück, um mitten in der Übertragung einzugreifen.
    var holdChunks = false
    private var held: [() -> Void] = []

    init(allowed: Bool = true, freeBytes: Int64 = 50_000_000_000) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("remoteapp-upload-\(UUID().uuidString)")
        source = base.appendingPathComponent("quelle")
        target = base.appendingPathComponent("ziel")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        sink = FileSink(directory: allowed ? target : nil) { _ in freeBytes }
        uploader = FileUploader { [unowned self] frame, done in
            self.sent.append(frame.type)
            let replies = self.sink.handle(frame)
            replies.forEach(self.uploader.handle)
            if frame.type == .fileChunk, self.holdChunks {
                self.held.append(done)
            } else {
                done()
            }
        }
        uploader.onEvent = { [unowned self] in self.events.append($0) }
    }

    deinit { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }

    func file(_ name: String, _ content: Data) throws -> URL {
        let url = source.appendingPathComponent(name)
        try content.write(to: url)
        return url
    }

    func release() {
        let waiting = held
        held = []
        waiting.forEach { $0() }
    }

    var received: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []).sorted() }
    func receivedData(_ name: String) -> Data? { try? Data(contentsOf: target.appendingPathComponent(name)) }
    var results: [FileUploader.Event] {
        events.filter { if case .progress = $0 { false } else { true } }
    }
}

private func content(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 5) }) }

@Test func fileTravelsFromViewerToHostUnchanged() throws {
    let link = try Link()
    let data = content(5 * FileTransfer.chunkSize + 123)
    link.uploader.enqueue([try link.file("bericht.pdf", data)])

    #expect(link.results == [.finished(name: "bericht.pdf", remoteName: "bericht.pdf")])
    #expect(link.receivedData("bericht.pdf") == data)
    #expect(link.sent.filter { $0 == .fileChunk }.count == 6)
    #expect(link.sent.first == .fileStart && link.sent.last == .fileEnd)
    // Fortschritt beginnt bei null und endet bei der vollen Grösse.
    #expect(link.events.first == .progress(name: "bericht.pdf", sent: 0, total: Int64(data.count)))
    #expect(link.events.contains(.progress(name: "bericht.pdf", sent: Int64(data.count), total: Int64(data.count))))
    #expect(!link.uploader.isBusy)
}

@Test func severalFilesGoOneAfterTheOther() throws {
    let link = try Link()
    try Data("alt".utf8).write(to: link.target.appendingPathComponent("a.txt"))
    link.uploader.enqueue([
        try link.file("a.txt", Data("neu".utf8)), try link.file("leer.txt", Data()), try link.file("b.bin", content(70_000)),
    ])
    #expect(link.results == [
        .finished(name: "a.txt", remoteName: "a 2.txt"),
        .finished(name: "leer.txt", remoteName: "leer.txt"),
        .finished(name: "b.bin", remoteName: "b.bin"),
    ])
    #expect(link.received == ["a 2.txt", "a.txt", "b.bin", "leer.txt"])
    #expect(link.receivedData("a.txt") == Data("alt".utf8))
}

@Test func refusedFileSendsNoData() throws {
    let noRight = try Link(allowed: false)
    noRight.uploader.enqueue([try noRight.file("a.txt", Data("x".utf8))])
    #expect(noRight.results == [.failed(name: "a.txt", .rejected(.notAllowed))])
    #expect(noRight.sent == [.fileStart])

    let full = try Link(freeBytes: FileTransfer.reserveBytes)
    full.uploader.enqueue([try full.file("a.txt", Data("x".utf8)), try full.file("leer.txt", Data())])
    // Die zweite Datei braucht keinen Platz und geht durch.
    #expect(full.results == [.failed(name: "a.txt", .rejected(.noSpace)), .finished(name: "leer.txt", remoteName: "leer.txt")])
    #expect(!full.sent.contains(.fileChunk))
    #expect(full.received == ["leer.txt"])
}

@Test func foldersAndMissingFilesAreSkipped() throws {
    let link = try Link()
    let folder = link.source.appendingPathComponent("ordner")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    link.uploader.enqueue([folder, link.source.appendingPathComponent("fehlt.txt"), try link.file("da.txt", Data("x".utf8))])
    #expect(link.results == [
        .failed(name: "ordner", .notAFile), .failed(name: "fehlt.txt", .notAFile), .finished(name: "da.txt", remoteName: "da.txt"),
    ])
    #expect(link.received == ["da.txt"])
}

@Test func cancelStopsSendingAndLeavesNothingOnTheHost() throws {
    let link = try Link()
    link.holdChunks = true
    link.uploader.enqueue([try link.file("gross.bin", content(4 * FileTransfer.chunkSize)), try link.file("danach.txt", Data("x".utf8))])
    #expect(link.sent == [.fileStart, .fileChunk])
    #expect(link.uploader.isBusy)

    link.uploader.cancelAll()
    link.release()

    #expect(link.results == [.failed(name: "gross.bin", .cancelled)])
    #expect(link.sent == [.fileStart, .fileChunk, .fileCancel])
    // Weder die halbe Datei noch die wartende kommen an.
    #expect(link.received.isEmpty)
    #expect(!link.uploader.isBusy)
}

@Test func lostConnectionStopsQuietly() throws {
    let link = try Link()
    link.holdChunks = true
    link.uploader.enqueue([try link.file("gross.bin", content(3 * FileTransfer.chunkSize))])
    link.uploader.connectionEnded()
    link.sink.connectionEnded()
    link.release()
    #expect(link.results.isEmpty)
    #expect(link.sent == [.fileStart, .fileChunk])
    #expect(link.received.isEmpty)
}

@Test func fileThatShrinksWhileSendingIsAbandoned() throws {
    let link = try Link()
    link.holdChunks = true
    let url = try link.file("log.txt", content(3 * FileTransfer.chunkSize))
    link.uploader.enqueue([url])
    try FileHandle(forWritingTo: url).truncate(atOffset: 10)
    link.release()
    #expect(link.results == [.failed(name: "log.txt", .unreadable)])
    #expect(link.sent.last == .fileCancel)
    #expect(link.received.isEmpty)
}

@Test func everyOutcomeHasAText() {
    let events: [FileUploader.Event] = [
        .progress(name: "a", sent: 1, total: 2), .finished(name: "a", remoteName: "a 2"),
        .failed(name: "a", .rejected(.notAllowed)), .failed(name: "a", .rejected(.noSpace)),
        .failed(name: "a", .rejected(.failed)), .failed(name: "a", .unreadable),
        .failed(name: "a", .notAFile), .failed(name: "a", .cancelled),
    ]
    let texts = events.map(FileTransferText.text(for:))
    #expect(Set(texts).count == events.count)
    #expect(texts.allSatisfy { $0.count > 10 })
    #expect(texts[1].contains("a 2"))
}
