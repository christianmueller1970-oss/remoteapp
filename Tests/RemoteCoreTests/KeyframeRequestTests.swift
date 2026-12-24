import Foundation
import Testing
@testable import RemoteCore

@Suite struct KeyframeRequestLimiterTests {
    /// `#expect` verträgt keine mutierenden Aufrufe: Ergebnis erst holen, dann prüfen.
    private func allow(_ limiter: inout KeyframeRequestLimiter, at now: Double) -> Bool {
        limiter.allow(at: now)
    }

    @Test func firstRequestGoesAtOnceAndRepeatsAreSpaced() {
        var limiter = KeyframeRequestLimiter()
        let first = allow(&limiter, at: 100)
        let tooSoon = allow(&limiter, at: 100.5)
        let stillTooSoon = allow(&limiter, at: 101.9)
        let due = allow(&limiter, at: 102)
        let afterDue = allow(&limiter, at: 102.1)
        #expect(first)
        #expect(!tooSoon)
        #expect(!stillTooSoon)
        #expect(due)
        #expect(!afterDue)
    }

    @Test func resetLetsTheNextRequestThroughAtOnce() {
        var limiter = KeyframeRequestLimiter()
        _ = allow(&limiter, at: 10)
        limiter.reset()
        let next = allow(&limiter, at: 10.1)
        #expect(next)
    }

    @Test func requestFrameIsEmptyAndSurvivesTheWire() throws {
        let frame = Frame(type: .keyframeRequest, payload: Data())
        var decoder = FrameDecoder()
        decoder.append(frame.encoded())
        #expect(try decoder.next() == frame)
    }
}
