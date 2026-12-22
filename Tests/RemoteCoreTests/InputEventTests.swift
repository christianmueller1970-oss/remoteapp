import Foundation
import Testing
@testable import RemoteCore

@Test(arguments: [
    InputEvent.mouseMove(x: 0, y: 1),
    .mouseMove(x: 0.123456789, y: 0.987654321),
    .mouseButton(button: 0, isDown: true, clickCount: 2, x: 0.5, y: 0.25),
    .mouseButton(button: 1, isDown: false, clickCount: 1, x: 1, y: 0),
    .scroll(deltaX: -12, deltaY: 340),
    .scroll(deltaX: .min, deltaY: .max),
    .key(keyCode: 0x21, isDown: true, modifierFlags: 1 << 19),  // Option-ü auf CH-Layout → «[»-Taste
    .key(keyCode: 55, isDown: false, modifierFlags: 0),
])
func inputEventRoundTrip(event: InputEvent) throws {
    #expect(try InputEvent(decoding: event.encoded()) == event)
}

@Test func inputEventUnknownKind() {
    #expect(throws: PayloadError.unknownKind(99)) { try InputEvent(decoding: Data([99, 0, 0])) }
}

@Test func inputEventTruncated() {
    let bytes = InputEvent.key(keyCode: 1, isDown: true, modifierFlags: 0).encoded().dropLast()
    #expect(throws: PayloadError.truncated) { try InputEvent(decoding: Data(bytes)) }
    #expect(throws: PayloadError.truncated) { try InputEvent(decoding: Data()) }
}
