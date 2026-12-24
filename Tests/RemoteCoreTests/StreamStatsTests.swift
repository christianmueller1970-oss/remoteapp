import Foundation
import Testing
@testable import RemoteCore

@Suite struct StreamStatsTests {
    @Test func survivesTheWire() {
        let stats = StreamStats(
            targetBitRate: 3_000_000, producedBitRate: 2_412_345, frameRate: 20, delayMilliseconds: 180, isHolding: true)
        let data = stats.encoded()
        #expect(data.count == StreamStats.encodedLength)
        #expect(StreamStats(decoding: data) == stats)
    }

    @Test func unknownDelayStaysUnknown() {
        let stats = StreamStats(
            targetBitRate: 10_000_000, producedBitRate: 0, frameRate: 30, delayMilliseconds: nil, isHolding: false)
        #expect(StreamStats(decoding: stats.encoded()) == stats)
    }

    @Test func hugeValuesAreClampedNotWrapped() {
        let stats = StreamStats(
            targetBitRate: Int.max, producedBitRate: -5, frameRate: 999, delayMilliseconds: Int.max, isHolding: false)
        let decoded = StreamStats(decoding: stats.encoded())
        #expect(decoded?.targetBitRate == Int(UInt32.max))
        #expect(decoded?.producedBitRate == 0)
        #expect(decoded?.frameRate == 255)
        // Ein riesiger Verzug darf nicht als «unbekannt» ankommen.
        #expect(decoded?.delayMilliseconds == Int(UInt32.max) - 1)
    }

    @Test func tooShortIsRejectedAndLongerIsRead() {
        let data = StreamStats(
            targetBitRate: 1_000_000, producedBitRate: 900_000, frameRate: 15, delayMilliseconds: 40, isHolding: false
        ).encoded()
        #expect(StreamStats(decoding: data.dropLast()) == nil)
        #expect(StreamStats(decoding: Data()) == nil)
        #expect(StreamStats(decoding: data + Data([7, 7, 7]))?.delayMilliseconds == 40)
        // Auch ein Ausschnitt mit verschobenem Anfang wird richtig gelesen.
        #expect(StreamStats(decoding: (Data([0]) + data).dropFirst())?.frameRate == 15)
    }

    @Test func summaryNamesWhatIsKnown() {
        #expect(StreamStats(
            targetBitRate: 3_000_000, producedBitRate: 2_412_345, frameRate: 20, delayMilliseconds: 180, isHolding: false
        ).summary == "2412/3000 kbit/s · 20 fps · 180 ms")
        #expect(StreamStats(
            targetBitRate: 300_000, producedBitRate: 0, frameRate: 10, delayMilliseconds: nil, isHolding: true
        ).summary == "0/300 kbit/s · 10 fps · ⏸")
    }
}
