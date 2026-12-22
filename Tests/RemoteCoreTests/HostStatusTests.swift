import Foundation
import Testing
@testable import RemoteCore

@Test func hostStatusRoundTripsThroughFrame() throws {
    for status in HostStatus.allCases {
        var decoder = FrameDecoder()
        decoder.append(Frame(type: .hostStatus, payload: status.encoded()).encoded())
        let frame = try #require(try decoder.next())
        #expect(frame.type == .hostStatus)
        #expect(HostStatus(decoding: frame.payload) == status)
    }
}

@Test func unknownOrEmptyHostStatusIsIgnored() {
    #expect(HostStatus(decoding: Data()) == nil)
    #expect(HostStatus(decoding: Data([0])) == nil)
    #expect(HostStatus(decoding: Data([200])) == nil)
    // Spätere Fassungen dürfen Angaben anhängen.
    #expect(HostStatus(decoding: Data([2, 9, 9])) == .declined)
}

@Test func onlyWaitingKeepsTheConnectionOpen() {
    #expect(!HostStatus.awaitingConfirmation.isFinal)
    #expect(HostStatus.allCases.filter(\.isFinal) == [.declined, .noAnswer, .busy, .replaced])
    // Jeder Zustand hat einen eigenen Text.
    #expect(Set(HostStatus.allCases.map(\.viewerMessage)).count == HostStatus.allCases.count)
}
