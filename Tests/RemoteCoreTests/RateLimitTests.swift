import Foundation
import Testing
@testable import RemoteCore

@Test func rateLimitRoundTripsThroughFrame() throws {
    for limit in RateLimit.allCases {
        var decoder = FrameDecoder()
        decoder.append(Frame(type: .rateLimit, payload: limit.encoded()).encoded())
        let frame = try #require(try decoder.next())
        #expect(frame.type == .rateLimit)
        #expect(RateLimit(decoding: frame.payload) == limit)
    }
    #expect(Frame(type: .rateLimit, payload: RateLimit.minimal.encoded()).encoded() == Data([15, 0, 0, 0, 1, 2]))
}

@Test func unknownOrEmptyRateLimitIsIgnored() {
    #expect(RateLimit(decoding: Data()) == nil)
    #expect(RateLimit(decoding: Data([3])) == nil)
    #expect(RateLimit(decoding: Data([200])) == nil)
    // Spätere Fassungen dürfen Angaben anhängen.
    #expect(RateLimit(decoding: Data([1, 9])) == .economy)
}

@Test func tiersOnlyEverLowerTheRate() {
    // Die oberste Stufe entspricht dem, was der Host ohne Auswahl sendet; jede weitere liegt darunter.
    #expect(RateLimit.unlimited.maxBitRate == 10_000_000)
    #expect(RateLimit.economy.maxBitRate == 3_000_000)
    #expect(RateLimit.minimal.maxBitRate == 1_000_000)
    let rates = RateLimit.allCases.map(\.maxBitRate)
    #expect(rates == rates.sorted(by: >))
    #expect(Set(RateLimit.allCases.map(\.label)).count == RateLimit.allCases.count)
}

@Test func capabilitiesCarryTheRateLimitBit() {
    #expect(HostCapabilities.rateLimit.encoded() == Data([8]))
    #expect(HostCapabilities(decoding: Data([8])).contains(.rateLimit))
    // Host 0.7.0 kündigt Dateien, Zwischenablage und Lebenszeichen an, aber keine Obergrenze.
    #expect(!HostCapabilities(decoding: HostCapabilities([.clipboard, .fileTransfer, .heartbeat]).encoded()).contains(.rateLimit))
}
