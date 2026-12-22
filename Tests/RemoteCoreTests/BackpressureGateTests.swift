import Testing
@testable import RemoteCore

@Test func gatePassesItemsWithoutBacklog() {
    var gate = BackpressureGate<Int>(limit: 100)
    #expect(gate.offer(1) == 1)
    gate.didQueue(bytes: 99)
    #expect(gate.offer(2) == 2)
    #expect(gate.didSend(bytes: 99) == nil)
}

@Test func gateDeliversNewestDeferredItemOnceBacklogClears() {
    var gate = BackpressureGate<Int>(limit: 100)
    gate.didQueue(bytes: 60)
    gate.didQueue(bytes: 60)
    #expect(gate.offer(1) == nil)
    #expect(gate.offer(2) == nil)
    // Erster Abschluss baut den Rückstau ab: das neueste Element kommt, das ältere nie.
    #expect(gate.didSend(bytes: 60) == 2)
    #expect(gate.didSend(bytes: 60) == nil)
    #expect(gate.pendingBytes == 0)
}

@Test func gateKeepsDeferredItemWhileStillBlocked() {
    var gate = BackpressureGate<Int>(limit: 100)
    gate.didQueue(bytes: 150)
    gate.didQueue(bytes: 100)
    #expect(gate.offer(7) == nil)
    #expect(gate.didSend(bytes: 100) == nil)  // 150 offen: weiterhin blockiert
    #expect(gate.didSend(bytes: 150) == 7)
}

@Test func gateDropsDeferredItemWhenNewerOnePasses() {
    var gate = BackpressureGate<Int>(limit: 100)
    gate.didQueue(bytes: 100)
    #expect(gate.offer(1) == nil)
    gate.reset()
    #expect(gate.offer(2) == 2)
    #expect(gate.didSend(bytes: 0) == nil)
}
