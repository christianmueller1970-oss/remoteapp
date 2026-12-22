import Testing
@testable import RemoteCore

@Test func pendingConnectionDoesNotBlockRealViewer() {
    var slot = ViewerSlot<Int>(maxPending: 4)
    #expect(slot.admit(1) == true)  // Port-Test ohne Handshake
    #expect(slot.admit(2) == true)  // echter Viewer
    #expect(slot.authenticate(2, canProve: true) == .viewer)
    #expect(slot.active == 2)
    #expect(slot.isPending(1))
}

@Test func secondAuthenticatedViewerIsRejected() {
    var slot = ViewerSlot<Int>(maxPending: 4)
    #expect(slot.admit(1) && slot.admit(2))
    #expect(slot.authenticate(1, canProve: true) == .viewer)
    #expect(slot.authenticate(2, canProve: true) == .rejected)
    #expect(slot.active == 1)
    #expect(!slot.isPending(2))
}

@Test func slotIsFreeAgainAfterViewerLeaves() {
    var slot = ViewerSlot<Int>(maxPending: 4)
    #expect(slot.admit(1) && slot.authenticate(1, canProve: true) == .viewer)
    #expect(slot.remove(1) == true)
    #expect(slot.active == nil)
    #expect(slot.admit(2) && slot.authenticate(2, canProve: true) == .viewer)
}

@Test func removingPendingConnectionKeepsViewer() {
    var slot = ViewerSlot<Int>(maxPending: 4)
    #expect(slot.admit(1) && slot.authenticate(1, canProve: true) == .viewer)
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
    #expect(slot.authenticate(9, canProve: true) == .rejected)
    #expect(slot.active == nil)
}

// MARK: - Ablösen

/// Ein Viewer mit Bild, ausgewiesen als `identity`, und eine zweite Verbindung nach geschafftem Handshake.
private func occupiedSlot(identity: String?) -> ViewerSlot<Int> {
    var slot = ViewerSlot<Int>(maxPending: 4)
    _ = slot.admit(1)
    _ = slot.authenticate(1, canProve: identity != nil)
    slot.activated(1, provenIdentity: identity)
    _ = slot.admit(2)
    return slot
}

@Test func theSamePeerReplacesItsOwnStaleConnection() {
    var slot = occupiedSlot(identity: "dev-mac")
    #expect(slot.authenticate(2, canProve: true) == .challenger(displacing: nil))
    // Bis zum Nachweis ändert sich nichts: Der alte Viewer bleibt.
    #expect(slot.active == 1)
    #expect(slot.resolveChallenge(2, provenIdentity: "dev-mac") == .replaced(1))
    #expect(slot.active == 2)
    #expect(slot.challenger == nil)
    // Das Ende der abgelösten Verbindung räumt den Platz nicht frei.
    #expect(slot.remove(1) == false)
    #expect(slot.active == 2)
}

@Test func anotherPeerStaysLockedOut() {
    var slot = occupiedSlot(identity: "dev-mac")
    #expect(slot.authenticate(2, canProve: true) == .challenger(displacing: nil))
    #expect(slot.resolveChallenge(2, provenIdentity: "anderer-mac") == .rejected)
    #expect(slot.active == 1)
    #expect(slot.activeIdentity == "dev-mac")
    #expect(slot.challenger == nil)
}

@Test func withoutProofNobodyReplacesAnybody() {
    // Die neue Verbindung beherrscht den Nachweis nicht.
    var slot = occupiedSlot(identity: "dev-mac")
    #expect(slot.authenticate(2, canProve: false) == .rejected)
    #expect(slot.active == 1)
    // Der aktive Viewer ist eine ältere Fassung ohne Nachweis: Wer er ist, steht nicht fest.
    var legacy = occupiedSlot(identity: nil)
    #expect(legacy.authenticate(2, canProve: true) == .rejected)
    #expect(legacy.active == 1)
}

@Test func aViewerStillWaitingForAdmissionCannotBeReplaced() {
    // Handshake geschafft, aber noch kein Bild (Nachweis oder Rückfrage am Host stehen aus).
    var slot = ViewerSlot<Int>(maxPending: 4)
    #expect(slot.admit(1) && slot.admit(2))
    #expect(slot.authenticate(1, canProve: true) == .viewer)
    #expect(slot.authenticate(2, canProve: true) == .rejected)
}

@Test func aNewerChallengerDisplacesAStaleOne() {
    // Ein Neuversuch blieb mitten im Aufbau hängen (Netz wieder weg); der nächste darf nicht an ihm scheitern.
    var slot = occupiedSlot(identity: "dev-mac")
    #expect(slot.admit(3) == true)
    #expect(slot.authenticate(2, canProve: true) == .challenger(displacing: nil))
    #expect(slot.authenticate(3, canProve: true) == .challenger(displacing: 2))
    #expect(slot.challenger == 3)
    // Der verdrängte kann nichts mehr ablösen, auch nicht mit der richtigen Kennung.
    #expect(slot.resolveChallenge(2, provenIdentity: "dev-mac") == .rejected)
    #expect(slot.active == 1)
    #expect(slot.resolveChallenge(3, provenIdentity: "dev-mac") == .replaced(1))
}

@Test func onlyTheChallengerCanResolveAndOnlyOnce() {
    var slot = occupiedSlot(identity: "dev-mac")
    // Ohne den Weg über `authenticate` gibt es kein Ablösen – auch nicht mit der richtigen Kennung.
    #expect(slot.resolveChallenge(2, provenIdentity: "dev-mac") == .rejected)
    #expect(slot.authenticate(2, canProve: true) == .challenger(displacing: nil))
    #expect(slot.resolveChallenge(9, provenIdentity: "dev-mac") == .rejected)
    #expect(slot.resolveChallenge(2, provenIdentity: "dev-mac") == .replaced(1))
    #expect(slot.resolveChallenge(2, provenIdentity: "dev-mac") == .rejected)
}

@Test func afterReplacingTheNewViewerMustBeActivatedBeforeItCanBeReplaced() {
    var slot = occupiedSlot(identity: "dev-mac")
    _ = slot.authenticate(2, canProve: true)
    _ = slot.resolveChallenge(2, provenIdentity: "dev-mac")
    #expect(slot.activeIdentity == nil)
    #expect(slot.admit(3) == true)
    #expect(slot.authenticate(3, canProve: true) == .rejected)
    slot.activated(2, provenIdentity: "dev-mac")
    #expect(slot.admit(4) == true)
    #expect(slot.authenticate(4, canProve: true) == .challenger(displacing: nil))
}

@Test func leavingClearsTheIdentity() {
    var slot = occupiedSlot(identity: "dev-mac")
    #expect(slot.remove(1) == true)
    #expect(slot.activeIdentity == nil)
    #expect(slot.authenticate(2, canProve: true) == .viewer)
}

@Test func aSlotThatBecameFreeGoesToTheWaitingConnection() {
    // Der Host hat die alte Verbindung selbst aufgegeben, während der Neuversuch noch seinen Nachweis schickte.
    var slot = occupiedSlot(identity: "dev-mac")
    #expect(slot.authenticate(2, canProve: true) == .challenger(displacing: nil))
    #expect(slot.remove(1) == true)
    #expect(slot.challenger == 2)
    #expect(slot.resolveChallenge(2, provenIdentity: "dev-mac") == .admitted)
    #expect(slot.active == 2)
    // Wie nach jeder ersten Verbindung: ablösbar erst, wenn sie Bild bekommt.
    #expect(slot.activeIdentity == nil)
}

@Test func aFreeSlotAlsoAdmitsAnotherPeer() {
    // Ist niemand mehr verbunden, gibt es keinen Grund für «besetzt» – wer es ist, prüft die Zulassung danach.
    var slot = occupiedSlot(identity: "dev-mac")
    _ = slot.authenticate(2, canProve: true)
    _ = slot.remove(1)
    #expect(slot.resolveChallenge(2, provenIdentity: "anderer-mac") == .admitted)
    #expect(slot.active == 2)
}

@Test func aSlotTakenAgainInTheMeantimeStaysTaken() {
    var slot = occupiedSlot(identity: "dev-mac")
    _ = slot.authenticate(2, canProve: true)
    _ = slot.remove(1)
    #expect(slot.admit(3) == true)
    #expect(slot.authenticate(3, canProve: true) == .viewer)
    #expect(slot.resolveChallenge(2, provenIdentity: "dev-mac") == .rejected)
    #expect(slot.active == 3)
}
