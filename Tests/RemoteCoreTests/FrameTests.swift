import Foundation
import Testing
@testable import RemoteCore

@Test func roundTrip() throws {
    let frame = Frame(type: .videoFrame, payload: Data([1, 2, 3, 4]))
    var decoder = FrameDecoder()
    decoder.append(frame.encoded())
    #expect(try decoder.next() == frame)
    #expect(try decoder.next() == nil)
}

@Test func emptyPayload() throws {
    let frame = Frame(type: .input, payload: Data())
    var decoder = FrameDecoder()
    decoder.append(frame.encoded())
    #expect(try decoder.next() == frame)
}

@Test func byteWiseDeliveryAndTwoFramesInOneChunk() throws {
    let first = Frame(type: .videoConfig, payload: Data(repeating: 0xAB, count: 300))
    let second = Frame(type: .videoFrame, payload: Data([9]))
    var decoder = FrameDecoder()

    let bytes = first.encoded()
    for byte in bytes.dropLast() {
        decoder.append(Data([byte]))
        #expect(try decoder.next() == nil)
    }
    decoder.append(Data([bytes.last!]) + second.encoded())
    #expect(try decoder.next() == first)
    #expect(try decoder.next() == second)
    #expect(try decoder.next() == nil)
}

@Test func unknownTypeIsSkipped() throws {
    var decoder = FrameDecoder()
    decoder.append(Data([0xFF, 0, 0, 0, 0]))
    // Unbekannter Typ (neuere Gegenseite) wird übersprungen, der Rahmen danach kommt an.
    decoder.append(Frame(type: .input, payload: Data([7])).encoded())
    #expect(try decoder.next() == Frame(type: .input, payload: Data([7])))
    #expect(try decoder.next() == nil)
}

@Test func oversizedLengthIsRejected() {
    var decoder = FrameDecoder()
    decoder.append(Data([2, 0xFF, 0xFF, 0xFF, 0xFF]))
    #expect(throws: FrameError.payloadTooLarge(0xFFFF_FFFF)) { try decoder.next() }
}

@Test func heartbeatIsAnEmptyFrameOlderViewersSkip() throws {
    #expect(Heartbeat.frame.encoded() == Data([14, 0, 0, 0, 0]))
    var decoder = FrameDecoder()
    decoder.append(Heartbeat.frame.encoded())
    #expect(try decoder.next() == Frame(type: .heartbeat, payload: Data()))
    #expect(Heartbeat.interval == 2)
}
