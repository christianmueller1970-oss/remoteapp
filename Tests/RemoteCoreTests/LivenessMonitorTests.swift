import Testing
@testable import RemoteCore

private let start = ContinuousClock.now

@Test func silenceLimitIsThreeHeartbeats() {
    #expect(LivenessMonitor.silenceLimit == .seconds(6))
}

@Test func withoutAnnouncementSilenceMeansNothing() {
    // Host 0.6.0: bei stehendem Bild kommt minutenlang nichts, ohne dass etwas gestört ist.
    var monitor = LivenessMonitor()
    #expect(!monitor.isInterrupted(at: start + .seconds(600)))
    monitor.hostAnnounced([.fileTransfer, .clipboard], at: start)
    monitor.received(at: start + .seconds(1))
    #expect(!monitor.isWatching)
    #expect(!monitor.isInterrupted(at: start + .seconds(600)))
}

@Test func announcedHeartbeatKeepsTheConnectionAlive() {
    var monitor = LivenessMonitor()
    monitor.hostAnnounced(.heartbeat, at: start)
    for second in stride(from: 2, through: 120, by: 2) {
        monitor.received(at: start + .seconds(second))
        #expect(!monitor.isInterrupted(at: start + .seconds(second + 2)))
    }
}

@Test func silenceBeyondTheLimitInterrupts() {
    var monitor = LivenessMonitor()
    monitor.hostAnnounced(.heartbeat, at: start)
    monitor.received(at: start + .seconds(10))
    // Zwei verpasste Lebenszeichen reichen noch nicht, auch nicht mit dem gemessenen Zuschlag.
    #expect(!monitor.isInterrupted(at: start + .seconds(14) + .milliseconds(200)))
    #expect(!monitor.isInterrupted(at: start + .seconds(16)))
    #expect(monitor.isInterrupted(at: start + .seconds(16) + .milliseconds(1)))
}

@Test func theLimitAlsoRunsWhenNothingFollowsTheAnnouncement() {
    var monitor = LivenessMonitor()
    monitor.hostAnnounced(.heartbeat, at: start)
    #expect(!monitor.isInterrupted(at: start + .seconds(6)))
    #expect(monitor.isInterrupted(at: start + .seconds(7)))
}

@Test func anyReceiveCountsNotOnlyHeartbeats() {
    var monitor = LivenessMonitor()
    monitor.hostAnnounced(.heartbeat, at: start)
    monitor.received(at: start + .seconds(5))
    monitor.received(at: start + .seconds(10))
    #expect(!monitor.isInterrupted(at: start + .seconds(15)))
}
