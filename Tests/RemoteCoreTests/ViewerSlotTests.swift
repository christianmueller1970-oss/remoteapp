import Testing
@testable import RemoteCore

@Test func pendingConnectionDoesNotBlockRealViewer() {
    var slot = ViewerSlot<Int>(maxPending: 4)
    #expect(slot.admit(1) == true)  // Port-Test ohne Handshake
    #expect(slot.admit(2) == true)  // echter Viewer
    #expect(slot.authenticate(2) == true)
    #expect(slot.active == 2)
    #expect(slot.isPending(1))
}

@Test func secondAuthenticatedViewerIsRejected() {
    var slot = ViewerSlot<Int>(maxPending: 4)
    #expect(slot.admit(1) && slot.admit(2))
    #expect(slot.authenticate(1) == true)
    #expect(slot.authenticate(2) == false)
    #expect(slot.active == 1)
    #expect(!slot.isPending(2))
}

@Test func slotIsFreeAgainAfterViewerLeaves() {
    var slot = ViewerSlot<Int>(maxPending: 4)
    #expect(slot.admit(1) && slot.authenticate(1))
    #expect(slot.remove(1) == true)
    #expect(slot.active == nil)
    #expect(slot.admit(2) && slot.authenticate(2))
}

@Test func removingPendingConnectionKeepsViewer() {
    var slot = ViewerSlot<Int>(maxPending: 4)
    #expect(slot.admit(1) && slot.authenticate(1))
    #expect(slot.admit(2) == true)
    #expect(slot.remove(2) == false)
    #expect(slot.active == 1)
}

@Test func pendingConnectionsAreLimited() {
    var slot = ViewerSlot<Int>(maxPending: 2)
    #expect(slot.admit(1) && slot.admit(2))
    #expect(slot.admit(3) == false)
    #expect(slot.remove(1) == false)
    #expect(slot.admit(3) == true)
}

@Test func unknownConnectionCannotAuthenticate() {
    var slot = ViewerSlot<Int>(maxPending: 2)
    #expect(slot.authenticate(9) == false)
    #expect(slot.active == nil)
}
