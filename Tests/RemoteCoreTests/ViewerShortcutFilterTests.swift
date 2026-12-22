import Testing
@testable import RemoteCore

private let up = ViewerShortcutFilter.arrowUp
private let down = ViewerShortcutFilter.arrowDown

@Test func shortcutZoomsAndNeverReachesHost() {
    var filter = ViewerShortcutFilter()
    #expect(filter.decide(isDown: true, keyCode: up, shortcutModifiersHeld: true, heldAtHost: []) == .zoom(larger: true))
    // Tastenwiederholung zoomt nicht weiter und geht nicht an den Host.
    #expect(filter.decide(isDown: true, keyCode: up, shortcutModifiersHeld: true, heldAtHost: []) == .swallow)
    #expect(filter.decide(isDown: false, keyCode: up, shortcutModifiersHeld: true, heldAtHost: []) == .swallow)
    #expect(filter.decide(isDown: true, keyCode: down, shortcutModifiersHeld: true, heldAtHost: []) == .zoom(larger: false))
}

@Test func keyUpFollowsItsKeyDownToTheHost() {
    var filter = ViewerShortcutFilter()
    // Pfeil ohne Sondertasten gedrückt: geht an den Host.
    #expect(filter.decide(isDown: true, keyCode: up, shortcutModifiersHeld: false, heldAtHost: []) == .forward)
    // Sondertasten kommen dazu, Wiederholung und Loslassen gehören weiter dem Host.
    #expect(filter.decide(isDown: true, keyCode: up, shortcutModifiersHeld: true, heldAtHost: [up]) == .forward)
    #expect(filter.decide(isDown: false, keyCode: up, shortcutModifiersHeld: true, heldAtHost: [up]) == .forward)
}

@Test func keyUpOfLocalShortcutStaysLocalAfterModifiersReleased() {
    var filter = ViewerShortcutFilter()
    #expect(filter.decide(isDown: true, keyCode: up, shortcutModifiersHeld: true, heldAtHost: []) == .zoom(larger: true))
    // Sondertasten zuerst losgelassen: Wiederholung und Loslassen erreichen den Host trotzdem nicht.
    #expect(filter.decide(isDown: true, keyCode: up, shortcutModifiersHeld: false, heldAtHost: []) == .swallow)
    #expect(filter.decide(isDown: false, keyCode: up, shortcutModifiersHeld: false, heldAtHost: []) == .swallow)
    // Danach ist die Taste wieder normal.
    #expect(filter.decide(isDown: true, keyCode: up, shortcutModifiersHeld: false, heldAtHost: []) == .forward)
}

@Test func otherKeysAndResetAreForwarded() {
    var filter = ViewerShortcutFilter()
    #expect(filter.decide(isDown: true, keyCode: 0, shortcutModifiersHeld: true, heldAtHost: []) == .forward)
    #expect(filter.decide(isDown: true, keyCode: up, shortcutModifiersHeld: true, heldAtHost: []) == .zoom(larger: true))
    filter.reset()
    #expect(filter.decide(isDown: true, keyCode: up, shortcutModifiersHeld: false, heldAtHost: []) == .forward)
}
