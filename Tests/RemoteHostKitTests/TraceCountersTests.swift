import Testing
@testable import RemoteHostKit

@Test func traceLineCarriesRatesAndBackpressure() {
    var counters = TraceCounters()
    counters.captured = 30
    counters.held = 4
    counters.encoded = 26
    counters.queuedBytes = 250_000
    counters.sentBytes = 125_000
    counters.maxPendingBytes = 2_100_000
    let line = counters.line(second: 7, bitRate: 3_000_000, frameRate: 15, pendingBytes: 1_900_000, blocked: true)
    #expect(line == "t=7s  target 3000 kbit/s 15 fps  captured 30  encoded 26  held 4  queued 2000 kbit/s  "
        + "sent 1000 kbit/s  pending 1900 kB (max 2100 kB)  BLOCKED")
    #expect(!TraceCounters().line(second: 1, bitRate: 10_000_000, frameRate: 30, pendingBytes: 0, blocked: false)
        .contains("BLOCKED"))
}

@Test func wireSuffixCarriesWhatTheSystemReports() {
    let suffix = TraceCounters.wire(sentBytes: 187_500, retransmittedBytes: 48_000, smoothedRTT: 0.0214)
    #expect(suffix == "  wire 1500 kbit/s  rtt 21 ms  resent 48 kB")
}
