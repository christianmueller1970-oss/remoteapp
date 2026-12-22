import Foundation
import Testing
@testable import RemoteCore

@Test func videoConfigRoundTrip() throws {
    let config = VideoConfig(parameterSets: [Data([1, 2, 3]), Data(), Data(repeating: 7, count: 70_000)])
    #expect(try VideoConfig(decoding: config.encoded()) == config)
}

@Test func videoConfigTruncated() {
    let bytes = VideoConfig(parameterSets: [Data([1, 2, 3])]).encoded().dropLast()
    #expect(throws: PayloadError.truncated) { try VideoConfig(decoding: Data(bytes)) }
}

@Test func videoFrameRoundTrip() throws {
    for pts in [Int64(0), 1_234_567_890_123, -5] {
        let payload = VideoFramePayload(ptsNanoseconds: pts, isKeyframe: pts == 0, data: Data([0, 0, 0, 1, 0x40]))
        #expect(try VideoFramePayload(decoding: payload.encoded()) == payload)
    }
}

@Test func videoFrameDecodesFromSlice() throws {
    // Data-Slices haben einen startIndex ungleich 0 – der Reader darf das nicht voraussetzen.
    let payload = VideoFramePayload(ptsNanoseconds: 42, isKeyframe: true, data: Data([9, 8, 7]))
    let padded = Data([0xEE, 0xEE]) + payload.encoded()
    #expect(try VideoFramePayload(decoding: padded.dropFirst(2)) == payload)
}

@Test func videoFrameTruncatedHeader() {
    #expect(throws: PayloadError.truncated) { try VideoFramePayload(decoding: Data([0, 1, 2])) }
}
