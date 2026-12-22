import Testing
@testable import RemoteCore

@Test func updateInstallsImmediatelyWhenIdle() {
    var gate = UpdateInstallGate()
    #expect(gate.offerUpdate() == true)
    #expect(gate.hasPendingUpdate)
}

@Test func updateWaitsWhileRemoteSessionRuns() {
    var gate = UpdateInstallGate()
    #expect(gate.setBusy(true) == false)
    #expect(gate.offerUpdate() == false)
    // Weiterhin beschäftigt: nichts auslösen.
    #expect(gate.setBusy(true) == false)
    // Sitzung beendet: jetzt installieren.
    #expect(gate.setBusy(false) == true)
}

@Test func idleChangesWithoutPendingUpdateDoNothing() {
    var gate = UpdateInstallGate()
    #expect(gate.setBusy(true) == false)
    #expect(gate.setBusy(false) == false)
    #expect(gate.setBusy(false) == false)
}

@Test func repeatedIdleReportsDoNotInstallTwice() {
    var gate = UpdateInstallGate()
    #expect(gate.setBusy(true) == false)
    #expect(gate.offerUpdate() == false)
    #expect(gate.setBusy(false) == true)
    // Gleicher Zustand nochmals gemeldet: keine zweite Auslösung.
    #expect(gate.setBusy(false) == false)
    // Neue Sitzung und wieder Ende: ein noch wartendes Update wird erneut fällig.
    #expect(gate.setBusy(true) == false)
    #expect(gate.setBusy(false) == true)
}

@Test func clearedUpdateIsNotInstalled() {
    var gate = UpdateInstallGate()
    #expect(gate.setBusy(true) == false)
    #expect(gate.offerUpdate() == false)
    gate.clear()
    #expect(gate.setBusy(false) == false)
}
