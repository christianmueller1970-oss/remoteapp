import CryptoKit
import Foundation
import Testing
@testable import RemoteCore

private func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
private let roomy: Int64 = 50_000_000_000

/// Schickt eine Datei in Stücken durch den Empfänger und liefert alle Schritte.
private func receive(_ content: Data, into receiver: inout FileReceiver, id: UInt32 = 1, name: String = "bericht.pdf") -> [FileReceiver.Step] {
    var steps = receiver.start(FileStart(id: id, size: Int64(content.count), name: name), allowed: true, freeBytes: roomy)
    var offset = 0
    while offset < content.count {
        let end = min(offset + FileTransfer.chunkSize, content.count)
        steps += receiver.chunk(FileChunk(id: id, data: content.subdata(in: offset..<end)))
        offset = end
    }
    steps += receiver.end(FileEnd(id: id, sha256: digest(content)))
    return steps
}

// MARK: - Nutzdaten

@Test func fileFramesRoundTrip() throws {
    let start = FileStart(id: 7, size: 5_000_000_000, name: "Bericht März.pdf")
    #expect(try FileStart(decoding: start.encoded()) == start)
    let chunk = FileChunk(id: 7, data: Data([1, 2, 3]))
    #expect(try FileChunk(decoding: chunk.encoded()) == chunk)
    #expect(try FileChunk(decoding: FileChunk(id: 7, data: Data()).encoded()).data.isEmpty)
    let end = FileEnd(id: 7, sha256: digest(Data("x".utf8)))
    #expect(try FileEnd(decoding: end.encoded()) == end)
    #expect(try FileCancel(decoding: FileCancel(id: 7).encoded()) == FileCancel(id: 7))
    for status in FileReply.Status.allCases {
        let reply = FileReply(id: 7, status: status, name: status == .completed ? "Bericht 2.pdf" : "")
        #expect(try FileReply(decoding: reply.encoded()) == reply)
    }
}

@Test func fileFramesPassThroughTheFrameDecoder() throws {
    var decoder = FrameDecoder()
    decoder.append(Frame(type: .fileStart, payload: FileStart(id: 1, size: 3, name: "a").encoded()).encoded())
    decoder.append(Frame(type: .hostCapabilities, payload: HostCapabilities.fileTransfer.encoded()).encoded())
    #expect(try decoder.next()?.type == .fileStart)
    let frame = try #require(try decoder.next())
    #expect(HostCapabilities(decoding: frame.payload).contains(.fileTransfer))
}

@Test func truncatedOrInvalidFileFramesAreRejected() {
    #expect(throws: PayloadError.truncated) { try FileStart(decoding: Data([0, 0, 0, 1])) }
    // Namenslänge verspricht mehr, als da ist.
    var short = FileStart(id: 1, size: 1, name: "abc").encoded()
    short.removeLast()
    #expect(throws: PayloadError.truncated) { try FileStart(decoding: short) }
    // Grösse jenseits von Int64.
    var huge = Data([0, 0, 0, 1])
    huge.append(Data(repeating: 0xFF, count: 8))
    huge.append(Data([0, 0]))
    #expect(throws: PayloadError.truncated) { try FileStart(decoding: huge) }
    // Kein gültiges UTF-8 im Namen.
    var badName = Data([0, 0, 0, 1])
    badName.append(Data(repeating: 0, count: 8))
    badName.append(Data([0, 2, 0xC3, 0x28]))
    #expect(throws: PayloadError.truncated) { try FileStart(decoding: badName) }
    #expect(throws: PayloadError.truncated) { try FileEnd(decoding: Data([0, 0, 0, 1, 9, 9])) }
    #expect(throws: PayloadError.truncated) { try FileCancel(decoding: Data([0, 0])) }
    #expect(throws: PayloadError.truncated) { try FileReply(decoding: Data([0, 0, 0, 1])) }
}

@Test func laterVersionsMayExtendFileFrames() throws {
    // Angehängte Bytes stören nicht.
    #expect(try FileStart(decoding: FileStart(id: 1, size: 2, name: "a").encoded() + Data([9, 9])).name == "a")
    #expect(try FileEnd(decoding: FileEnd(id: 1, sha256: digest(Data())).encoded() + Data([9])).id == 1)
    // Ein unbekanntes Ergebnis ist kein Erfolg.
    let unknown = try FileReply(decoding: Data([0, 0, 0, 1, 200, 0, 0]))
    #expect(unknown.status == .failed)
    #expect(unknown.status.isFinal)
    // Unbekannte Fähigkeiten bleiben stehen, leere Nutzdaten heissen «nichts».
    #expect(HostCapabilities(decoding: Data([0xFF])).contains(.fileTransfer))
    #expect(HostCapabilities(decoding: Data()).isEmpty)
    #expect(FileReply.Status.allCases.filter { !$0.isFinal } == [.accepted])
}

// MARK: - Dateiname

@Test func nameNeverLeavesTheTargetFolder() {
    #expect(FileTransfer.sanitizedName("bericht.pdf") == "bericht.pdf")
    #expect(FileTransfer.sanitizedName("/etc/passwd") == "passwd")
    #expect(FileTransfer.sanitizedName("../../Library/LaunchAgents/x.plist") == "x.plist")
    #expect(FileTransfer.sanitizedName("ordner/") == "ordner")
    #expect(FileTransfer.sanitizedName("..") == FileTransfer.fallbackName)
    #expect(FileTransfer.sanitizedName(".") == FileTransfer.fallbackName)
    #expect(FileTransfer.sanitizedName("") == FileTransfer.fallbackName)
    #expect(FileTransfer.sanitizedName("///") == FileTransfer.fallbackName)
    #expect(FileTransfer.sanitizedName(" \n ") == FileTransfer.fallbackName)
    for name in ["/etc/passwd", "../x", "a/../../b", "..", ".versteckt", "a\u{0}b/c"] {
        let clean = FileTransfer.sanitizedName(name)
        #expect(!clean.contains("/") && !clean.hasPrefix(".") && !clean.isEmpty)
    }
}

@Test func nameLosesHiddenDotControlAndDirectionCharacters() {
    #expect(FileTransfer.sanitizedName(".zshrc") == "zshrc")
    #expect(FileTransfer.sanitizedName("...  .profile") == "profile")
    #expect(FileTransfer.sanitizedName("a\u{0}b\nc\td.txt") == "abcd.txt")
    // Richtungswechsel könnte «exe.txt» wie «txt.exe» aussehen lassen.
    #expect(FileTransfer.sanitizedName("foto\u{202E}gpj.app") == "fotogpj.app")
    #expect(FileTransfer.sanitizedName("a:b.txt") == "a-b.txt")
    #expect(FileTransfer.sanitizedName("  Übersicht 2026.xlsx  ") == "Übersicht 2026.xlsx")
    #expect(FileTransfer.sanitizedName("Ferien 🏕️.jpg") == "Ferien 🏕️.jpg")
}

@Test func dotHiddenBehindACombiningCharacterIsStillRemoved() {
    // Für Swift bilden Punkt und Akzent ein einziges Zeichen; auf der Platte beginnt der Name trotzdem mit «.».
    for name in [".\u{0301}profile", ".\u{200D}profile", "..\u{0301}.profile", " .\u{0301} .profile"] {
        let clean = FileTransfer.sanitizedName(name)
        #expect(clean == "profile", "\(name.unicodeScalars.map { String($0.value, radix: 16) })")
        #expect(clean.utf8.first != 0x2E)
    }
    #expect(FileTransfer.sanitizedName(".\u{0301}") == FileTransfer.fallbackName)
    // Ein Akzent mitten im Namen bleibt.
    #expect(FileTransfer.sanitizedName("re\u{0301}sume\u{0301}.pdf") == "re\u{0301}sume\u{0301}.pdf")
}

@Test func overlongNameIsShortenedButKeepsItsExtension() {
    let long = String(repeating: "ä", count: 300) + ".pdf"
    let clean = FileTransfer.sanitizedName(long)
    #expect(clean.utf8.count <= FileTransfer.maxNameBytes)
    #expect(clean.hasSuffix(".pdf"))
    #expect(clean.hasPrefix("ää"))
    // Ohne Endung, und mit einer «Endung», die keine ist.
    #expect(FileTransfer.sanitizedName(String(repeating: "x", count: 500)).utf8.count == FileTransfer.maxNameBytes)
    let odd = FileTransfer.sanitizedName("a." + String(repeating: "y", count: 500))
    #expect(odd.utf8.count <= FileTransfer.maxNameBytes && odd.hasPrefix("a.y"))
    // Auch der Zusatz bei Namensgleichheit passt noch ins Dateisystem.
    #expect(FileTransfer.availableName(for: clean) { $0 == clean }.utf8.count <= 255)
}

@Test func existingFilesAreNeverReplaced() {
    #expect(FileTransfer.availableName(for: "a.pdf") { _ in false } == "a.pdf")
    #expect(FileTransfer.availableName(for: "a.pdf") { $0 == "a.pdf" } == "a 2.pdf")
    #expect(FileTransfer.availableName(for: "a.pdf") { ["a.pdf", "a 2.pdf", "a 3.pdf"].contains($0) } == "a 4.pdf")
    #expect(FileTransfer.availableName(for: "LIESMICH") { $0 == "LIESMICH" } == "LIESMICH 2")
    #expect(FileTransfer.availableName(for: "archiv.tar.gz") { $0 == "archiv.tar.gz" } == "archiv.tar 2.gz")
}

// MARK: - Platz

@Test func oneGigabyteStaysFree() {
    let reserve = FileTransfer.reserveBytes
    #expect(reserve == 1_000_000_000)
    #expect(FileTransfer.hasRoom(forSize: 0, freeBytes: reserve))
    #expect(FileTransfer.hasRoom(forSize: 500, freeBytes: reserve + 500))
    #expect(!FileTransfer.hasRoom(forSize: 501, freeBytes: reserve + 500))
    #expect(!FileTransfer.hasRoom(forSize: 0, freeBytes: reserve - 1))
    #expect(!FileTransfer.hasRoom(forSize: 1, freeBytes: 0))
    #expect(!FileTransfer.hasRoom(forSize: -1, freeBytes: roomy))
    // Kein Überlauf bei absurden Angaben.
    #expect(!FileTransfer.hasRoom(forSize: .max, freeBytes: .max - 1))
    #expect(!FileTransfer.hasRoom(forSize: 1, freeBytes: .min))
}

// MARK: - Empfangsablauf

@Test func completeFileIsCommittedAfterTheChecksumMatches() {
    var receiver = FileReceiver()
    let content = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0) })
    let steps = receive(content, into: &receiver, name: "../bericht.pdf")
    #expect(steps.first == .begin(name: "bericht.pdf", size: 200_000))
    #expect(steps[1] == .reply(FileReply(id: 1, status: .accepted)))
    let written = steps.reduce(into: Data()) { if case .write(let data) = $1 { $0.append(data) } }
    #expect(written == content)
    #expect(steps.last == .commit(id: 1, name: "bericht.pdf"))
    #expect(!steps.contains(.discard))
    #expect(!receiver.isReceiving)
}

@Test func emptyFileIsAllowed() {
    var receiver = FileReceiver()
    #expect(receive(Data(), into: &receiver) == [
        .begin(name: "bericht.pdf", size: 0), .reply(FileReply(id: 1, status: .accepted)), .commit(id: 1, name: "bericht.pdf"),
    ])
}

@Test func fileIsRefusedBeforeAnyDataWithoutRightOrRoom() {
    var receiver = FileReceiver()
    let start = FileStart(id: 3, size: 10, name: "a")
    #expect(receiver.start(start, allowed: false, freeBytes: roomy) == [.reply(FileReply(id: 3, status: .notAllowed))])
    #expect(receiver.start(start, allowed: true, freeBytes: FileTransfer.reserveBytes + 9) == [.reply(FileReply(id: 3, status: .noSpace))])
    // Unbekannter Platz: lieber ablehnen als blind schreiben.
    #expect(receiver.start(start, allowed: true, freeBytes: nil) == [.reply(FileReply(id: 3, status: .noSpace))])
    #expect(receiver.start(FileStart(id: 3, size: -5, name: "a"), allowed: true, freeBytes: roomy) == [.reply(FileReply(id: 3, status: .failed))])
    #expect(!receiver.isReceiving)
    // Daten zu einer abgelehnten Datei werden übergangen, nichts wird geschrieben.
    #expect(receiver.chunk(FileChunk(id: 3, data: Data([1]))).isEmpty)
    #expect(receiver.end(FileEnd(id: 3, sha256: digest(Data([1])))).isEmpty)
}

@Test func tooManyBytesDiscardTheFile() {
    var receiver = FileReceiver()
    _ = receiver.start(FileStart(id: 1, size: 3, name: "a"), allowed: true, freeBytes: roomy)
    #expect(receiver.chunk(FileChunk(id: 1, data: Data([1, 2]))) == [.write(Data([1, 2]))])
    #expect(receiver.chunk(FileChunk(id: 1, data: Data([3, 4]))) == [.discard, .reply(FileReply(id: 1, status: .failed))])
    #expect(!receiver.isReceiving)
    // Was danach noch kommt, wird übergangen.
    #expect(receiver.chunk(FileChunk(id: 1, data: Data([5]))).isEmpty)
}

@Test func oversizedChunkDiscardsTheFile() {
    var receiver = FileReceiver()
    _ = receiver.start(FileStart(id: 1, size: 1_000_000, name: "a"), allowed: true, freeBytes: roomy)
    let big = Data(repeating: 0, count: FileTransfer.chunkSize + 1)
    #expect(receiver.chunk(FileChunk(id: 1, data: big)) == [.discard, .reply(FileReply(id: 1, status: .failed))])
}

@Test func tooFewBytesDiscardTheFile() {
    var receiver = FileReceiver()
    _ = receiver.start(FileStart(id: 1, size: 3, name: "a"), allowed: true, freeBytes: roomy)
    _ = receiver.chunk(FileChunk(id: 1, data: Data([1, 2])))
    #expect(receiver.end(FileEnd(id: 1, sha256: digest(Data([1, 2])))) == [.discard, .reply(FileReply(id: 1, status: .failed))])
}

@Test func wrongChecksumDiscardsTheFile() {
    var receiver = FileReceiver()
    _ = receiver.start(FileStart(id: 1, size: 2, name: "a"), allowed: true, freeBytes: roomy)
    _ = receiver.chunk(FileChunk(id: 1, data: Data([1, 2])))
    #expect(receiver.end(FileEnd(id: 1, sha256: digest(Data([1, 3])))) == [.discard, .reply(FileReply(id: 1, status: .checksumMismatch))])
    #expect(!receiver.isReceiving)
}

@Test func cancelAndLostConnectionLeaveNothingBehind() {
    var receiver = FileReceiver()
    _ = receiver.start(FileStart(id: 1, size: 9, name: "a"), allowed: true, freeBytes: roomy)
    // Abbruch einer anderen Nummer betrifft die laufende Datei nicht.
    #expect(receiver.cancel(FileCancel(id: 2)).isEmpty)
    #expect(receiver.isReceiving)
    #expect(receiver.cancel(FileCancel(id: 1)) == [.discard])
    #expect(!receiver.isReceiving)
    #expect(receiver.connectionEnded().isEmpty)

    _ = receiver.start(FileStart(id: 2, size: 9, name: "b"), allowed: true, freeBytes: roomy)
    #expect(receiver.connectionEnded() == [.discard])
    #expect(!receiver.isReceiving)
}

@Test func secondFileDuringTheFirstIsTurnedAwayAndTheFirstContinues() {
    var receiver = FileReceiver()
    let content = Data([1, 2, 3, 4])
    _ = receiver.start(FileStart(id: 1, size: 4, name: "eins"), allowed: true, freeBytes: roomy)
    _ = receiver.chunk(FileChunk(id: 1, data: content.prefix(2)))
    #expect(receiver.start(FileStart(id: 2, size: 1, name: "zwei"), allowed: true, freeBytes: roomy) == [.reply(FileReply(id: 2, status: .busy))])
    // Stücke und Ende der abgewiesenen Datei ändern nichts an der ersten.
    #expect(receiver.chunk(FileChunk(id: 2, data: Data([9]))).isEmpty)
    #expect(receiver.end(FileEnd(id: 2, sha256: digest(Data([9])))).isEmpty)
    #expect(receiver.chunk(FileChunk(id: 1, data: content.suffix(2))) == [.write(Data([3, 4]))])
    #expect(receiver.end(FileEnd(id: 1, sha256: digest(content))) == [.commit(id: 1, name: "eins")])
    // Danach ist der Empfänger wieder frei.
    #expect(receiver.start(FileStart(id: 3, size: 0, name: "drei"), allowed: true, freeBytes: roomy).first == .begin(name: "drei", size: 0))
}

@Test func failedWriteDiscardsAndReports() {
    var receiver = FileReceiver()
    #expect(receiver.writeFailed().isEmpty)
    _ = receiver.start(FileStart(id: 4, size: 9, name: "a"), allowed: true, freeBytes: roomy)
    #expect(receiver.writeFailed() == [.discard, .reply(FileReply(id: 4, status: .failed))])
    #expect(!receiver.isReceiving)
}
