import Testing
@testable import RemoteCore

@Test func runningHostOnMainsIsKeptAwakeWhenSwitchedOn() {
    #expect(KeepAwake.shouldHold(enabled: true, host: .running, onACPower: true))
}

@Test func switchedOffNeverKeepsAwake() {
    for host in [KeepAwake.HostPhase.off, .running, .failed] {
        for onACPower in [true, false] {
            #expect(!KeepAwake.shouldHold(enabled: false, host: host, onACPower: onACPower))
        }
    }
}

@Test func batteryIsNeverDrainedForReachability() {
    for host in [KeepAwake.HostPhase.off, .running, .failed] {
        #expect(!KeepAwake.shouldHold(enabled: true, host: host, onACPower: false))
    }
}

@Test func hostThatIsOffOrCannotBeReachedDoesNotKeepAwake() {
    #expect(!KeepAwake.shouldHold(enabled: true, host: .off, onACPower: true))
    // Keine Gegenstelle eingerichtet: Es kann sich niemand verbinden.
    #expect(!KeepAwake.shouldHold(enabled: true, host: .failed, onACPower: true))
}
