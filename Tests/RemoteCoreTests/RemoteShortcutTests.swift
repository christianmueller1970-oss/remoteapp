import Foundation
import Testing
@testable import RemoteCore

@Suite struct RemoteShortcutTests {
    private static let command: UInt64 = 1 << 20

    @Test func appSwitcherIsCommandTab() {
        #expect(RemoteShortcut.appSwitcher.events == [
            .key(keyCode: 55, isDown: true, modifierFlags: Self.command),
            .key(keyCode: 48, isDown: true, modifierFlags: Self.command),
            .key(keyCode: 48, isDown: false, modifierFlags: Self.command),
            .key(keyCode: 55, isDown: false, modifierFlags: 0),
        ])
    }

    @Test func everyShortcutLeavesNothingPressed() {
        for shortcut in RemoteShortcut.allCases {
            var pressed: Set<UInt16> = []
            var lastFlags: UInt64 = 1
            for event in shortcut.events {
                guard case .key(let keyCode, let isDown, let flags) = event else {
                    Issue.record("\(shortcut): kein Tastenereignis")
                    continue
                }
                if isDown {
                    let inserted = pressed.insert(keyCode).inserted
                    #expect(inserted, "\(shortcut): Taste doppelt gedrückt")
                } else {
                    let removed = pressed.remove(keyCode) != nil
                    #expect(removed, "\(shortcut): Taste losgelassen, die nicht gedrückt war")
                }
                lastFlags = flags
            }
            #expect(pressed.isEmpty, "\(shortcut): bleibt gedrückt")
            #expect(lastFlags == 0, "\(shortcut): Sondertasten bleiben gesetzt")
        }
    }

    @Test func arrowShortcutsCarryTheArrowFlags() {
        guard case .key(let keyCode, true, let flags) = RemoteShortcut.missionControl.events[1] else {
            Issue.record("unerwartete Folge")
            return
        }
        #expect(keyCode == 126)
        #expect(flags == 1 << 18 | 1 << 21 | 1 << 23)
    }
}

@Suite struct HeldMouseButtonsTests {
    /// `#expect` verträgt keine mutierenden Aufrufe: Ergebnis erst holen, dann prüfen.
    private func sends(_ buttons: inout HeldMouseButtons, _ event: InputEvent) -> Bool {
        buttons.shouldSend(event)
    }

    private func release(_ buttons: inout HeldMouseButtons) -> [InputEvent] {
        buttons.releaseAll()
    }

    @Test func releasesWhatIsHeldAtTheLastPosition() {
        var buttons = HeldMouseButtons()
        do { let sent = sends(&buttons, .mouseButton(button: 0, isDown: true, clickCount: 1, x: 0.1, y: 0.2)); #expect(sent) }
        do { let sent = sends(&buttons, .mouseMove(x: 0.6, y: 0.7)); #expect(sent) }
        do { let sent = sends(&buttons, .mouseButton(button: 1, isDown: true, clickCount: 1, x: 0.6, y: 0.7)); #expect(sent) }
        let released = release(&buttons)
        #expect(released == [
            .mouseButton(button: 0, isDown: false, clickCount: 1, x: 0.6, y: 0.7),
            .mouseButton(button: 1, isDown: false, clickCount: 1, x: 0.6, y: 0.7),
        ])
        #expect(buttons.isEmpty)
        let again = release(&buttons)
        #expect(again.isEmpty)
    }

    @Test func aLateReleaseIsNotSentTwice() {
        var buttons = HeldMouseButtons()
        _ = buttons.shouldSend(.mouseButton(button: 0, isDown: true, clickCount: 1, x: 0.5, y: 0.5))
        _ = buttons.releaseAll()
        // Das echte «losgelassen» trifft nach dem Fokusverlust doch noch ein.
        do { let sent = sends(&buttons, .mouseButton(button: 0, isDown: false, clickCount: 1, x: 0.5, y: 0.5)); #expect(!sent) }
        // Der nächste Klick geht wieder normal durch.
        do { let sent = sends(&buttons, .mouseButton(button: 0, isDown: true, clickCount: 1, x: 0.5, y: 0.5)); #expect(sent) }
        do { let sent = sends(&buttons, .mouseButton(button: 0, isDown: false, clickCount: 1, x: 0.5, y: 0.5)); #expect(sent) }
    }

    @Test func ordinaryClicksAndOtherEventsPassThrough() {
        var buttons = HeldMouseButtons()
        do { let sent = sends(&buttons, .scroll(deltaX: 0, deltaY: 5)); #expect(sent) }
        do { let sent = sends(&buttons, .key(keyCode: 0, isDown: true, modifierFlags: 0)); #expect(sent) }
        do { let sent = sends(&buttons, .mouseButton(button: 0, isDown: true, clickCount: 2, x: 0, y: 0)); #expect(sent) }
        do { let sent = sends(&buttons, .mouseButton(button: 0, isDown: false, clickCount: 2, x: 0, y: 0)); #expect(sent) }
        #expect(buttons.isEmpty)
    }

    @Test func resetForgetsWithoutSending() {
        var buttons = HeldMouseButtons()
        _ = buttons.shouldSend(.mouseButton(button: 0, isDown: true, clickCount: 1, x: 0, y: 0))
        buttons.reset()
        let released = release(&buttons)
        #expect(released.isEmpty)
    }
}
