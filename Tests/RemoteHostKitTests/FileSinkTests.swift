import CryptoKit
import Foundation
import Testing
@testable import RemoteCore
@testable import RemoteHostKit

/// Eigener Ordner je Test, der am Ende wieder verschwindet.
private final class Folder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("remoteapp-filesink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// Alle Einträge, auch verborgene.
    var entries: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
    func data(_ name: String) -> Data? { try? Data(contentsOf: url.appendingPathComponent(name)) }
    func write(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: url.appendingPathComponent(name))
    }
}

private let roomy: @Sendable (URL) -> Int64? = { _ in 50_000_000_000 }
private func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
private func frame(_ start: FileStart) -> Frame { Frame(type: .fileStart, payload: start.encoded()) }
private func frame(_ chunk: FileChunk) -> Frame { Frame(type: .fileChunk, payload: chunk.encoded()) }
private func frame(_ end: FileEnd) -> Frame { Frame(type: .fileEnd, payload: end.encoded()) }

/// Schickt eine ganze Datei durch die Ablage.
@discardableResult
private func send(_ content: Data, name: String, id: UInt32 = 1, to sink: FileSink, sha256: Data? = nil) -> [FileReply] {
    var replies = sink.handle(frame(FileStart(id: id, size: Int64(content.count), name: name)))
    guard replies.last?.status == .accepted else { return replies }
    var offset = 0
    while offset < content.count {
        let end = min(offset + FileTransfer.chunkSize, content.count)
        replies += sink.handle(frame(FileChunk(id: id, data: content.subdata(in: offset..<end))))
        offset = end
    }
    replies += sink.handle(frame(FileEnd(id: id, sha256: sha256 ?? digest(content))))
    return replies
}

@Test func fileArrivesCompleteAndQuarantined() throws {
    let folder = try Folder()
    let sink = FileSink(directory: folder.url, freeBytes: roomy)
    var received: [String] = []
    sink.onReceived = { received.append($0) }
    let content = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })

    let replies = send(content, name: "bericht.pdf", to: sink)

    #expect(replies.map(\.status) == [.accepted, .completed])
    #expect(replies.last?.name == "bericht.pdf")
    #expect(folder.entries == ["bericht.pdf"])
    #expect(folder.data("bericht.pdf") == content)
    #expect(received == ["bericht.pdf"])
    let path = folder.url.appendingPathComponent("bericht.pdf").path
    #expect(getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
}

@Test func partialFileIsHiddenUntilTheChecksumMatches() throws {
    let folder = try Folder()
    let sink = FileSink(directory: folder.url, freeBytes: roomy)
    _ = sink.handle(frame(FileStart(id: 1, size: 4, name: "a.txt")))
    _ = sink.handle(frame(FileChunk(id: 1, data: Data([1, 2]))))
    // Unterwegs gibt es nur die verborgene Teildatei.
    #expect(folder.entries.count == 1)
    #expect(folder.entries[0].hasPrefix(".RemoteApp-") && folder.entries[0].hasSuffix(".part"))
}

@Test func existingFileStaysUntouched() throws {
    let folder = try Folder()
    try folder.write("a.txt", "alt")
    try folder.write("a 2.txt", "auch alt")
    let sink = FileSink(directory: folder.url, freeBytes: roomy)

    let replies = send(Data("neu".utf8), name: "a.txt", to: sink)

    #expect(replies.last == FileReply(id: 1, status: .completed, name: "a 3.txt"))
    #expect(folder.data("a.txt") == Data("alt".utf8))
    #expect(folder.data("a 2.txt") == Data("auch alt".utf8))
    #expect(folder.data("a 3.txt") == Data("neu".utf8))
}

@Test func danglingLinkIsNotFollowedOrReplaced() throws {
    let folder = try Folder()
    let outside = try Folder()
    let target = outside.url.appendingPathComponent("ziel.txt")
    try FileManager.default.createSymbolicLink(at: folder.url.appendingPathComponent("a.txt"), withDestinationURL: target)
    let sink = FileSink(directory: folder.url, freeBytes: roomy)

    let replies = send(Data("neu".utf8), name: "a.txt", to: sink)

    #expect(replies.last == FileReply(id: 1, status: .completed, name: "a 2.txt"))
    #expect(!FileManager.default.fileExists(atPath: target.path))
    #expect(outside.entries.isEmpty)
}

@Test func nameFromThePeerCannotLeaveTheFolder() throws {
    let parent = try Folder()
    let inner = parent.url.appendingPathComponent("ziel")
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
    let sink = FileSink(directory: inner, freeBytes: roomy)

    let replies = send(Data("x".utf8), name: "../../ausbruch.txt", to: sink)

    #expect(replies.last == FileReply(id: 1, status: .completed, name: "ausbruch.txt"))
    #expect(parent.entries == ["ziel"])
    #expect(FileManager.default.fileExists(atPath: inner.appendingPathComponent("ausbruch.txt").path))
}

@Test func wrongChecksumLeavesNothingBehind() throws {
    let folder = try Folder()
    let sink = FileSink(directory: folder.url, freeBytes: roomy)
    let replies = send(Data("inhalt".utf8), name: "a.txt", to: sink, sha256: digest(Data("anders".utf8)))
    #expect(replies.map(\.status) == [.accepted, .checksumMismatch])
    #expect(folder.entries.isEmpty)
}

@Test func lostConnectionAndCancelLeaveNothingBehind() throws {
    let folder = try Folder()
    let sink = FileSink(directory: folder.url, freeBytes: roomy)
    _ = sink.handle(frame(FileStart(id: 1, size: 100, name: "a.txt")))
    _ = sink.handle(frame(FileChunk(id: 1, data: Data(repeating: 1, count: 40))))
    #expect(folder.entries.count == 1)
    sink.connectionEnded()
    #expect(folder.entries.isEmpty)

    _ = sink.handle(frame(FileStart(id: 2, size: 100, name: "b.txt")))
    #expect(sink.handle(Frame(type: .fileCancel, payload: FileCancel(id: 2).encoded())).isEmpty)
    #expect(folder.entries.isEmpty)
    // Danach geht die nächste Datei normal durch.
    #expect(send(Data("ok".utf8), name: "c.txt", id: 3, to: sink).last?.status == .completed)
    #expect(folder.entries == ["c.txt"])
}

@Test func withoutRoomNothingIsCreated() throws {
    let folder = try Folder()
    let sink = FileSink(directory: folder.url) { _ in FileTransfer.reserveBytes + 5 }
    #expect(send(Data(repeating: 0, count: 6), name: "a.bin", to: sink).map(\.status) == [.noSpace])
    #expect(folder.entries.isEmpty)
    #expect(send(Data(repeating: 0, count: 5), name: "a.bin", to: sink).map(\.status) == [.accepted, .completed])
}

@Test func withoutTheRightNothingIsTouched() throws {
    let sink = FileSink(directory: nil) { _ in
        Issue.record("Ohne Recht darf nicht einmal der Platz abgefragt werden")
        return nil
    }
    #expect(send(Data("x".utf8), name: "a.txt", to: sink).map(\.status) == [.notAllowed])
    #expect(sink.handle(frame(FileChunk(id: 1, data: Data([1])))).isEmpty)
}

@Test func missingFolderIsReportedInsteadOfAccepted() throws {
    let folder = try Folder()
    let gone = folder.url.appendingPathComponent("gibt-es-nicht")
    let sink = FileSink(directory: gone, freeBytes: roomy)
    // Die Teildatei lässt sich nicht anlegen: Der Viewer bekommt kein «angenommen».
    #expect(send(Data("x".utf8), name: "a.txt", to: sink).map(\.status) == [.failed])
    #expect(folder.entries.isEmpty)
}

@Test func secondFileIsTurnedAwayWhileTheFirstRuns() throws {
    let folder = try Folder()
    let sink = FileSink(directory: folder.url, freeBytes: roomy)
    _ = sink.handle(frame(FileStart(id: 1, size: 2, name: "eins.txt")))
    #expect(sink.handle(frame(FileStart(id: 2, size: 2, name: "zwei.txt"))).map(\.status) == [.busy])
    _ = sink.handle(frame(FileChunk(id: 1, data: Data("ab".utf8))))
    #expect(sink.handle(frame(FileEnd(id: 1, sha256: digest(Data("ab".utf8))))).map(\.status) == [.completed])
    #expect(folder.entries == ["eins.txt"])
}

@Test func leftoversOfACrashAreRemovedButNothingElse() throws {
    let folder = try Folder()
    try folder.write(".RemoteApp-ALT.part", "halb")
    try folder.write(".andere-verborgene", "bleibt")
    try folder.write("notiz.part", "bleibt")
    let sink = FileSink(directory: folder.url, freeBytes: roomy)
    sink.removeLeftovers()
    #expect(folder.entries == [".andere-verborgene", "notiz.part"])
}

@Test func unreadableFramesAreIgnored() throws {
    let folder = try Folder()
    let sink = FileSink(directory: folder.url, freeBytes: roomy)
    var notes = 0
    sink.onNote = { _ in notes += 1 }
    #expect(sink.handle(Frame(type: .fileStart, payload: Data([1, 2]))).isEmpty)
    #expect(sink.handle(Frame(type: .input, payload: Data())).isEmpty)
    #expect(notes == 1)
    #expect(folder.entries.isEmpty)
}

@Test func freeSpaceOfARealVolumeCanBeRead() throws {
    let folder = try Folder()
    #expect((FileSink.volumeFreeBytes(folder.url) ?? 0) > 0)
}
