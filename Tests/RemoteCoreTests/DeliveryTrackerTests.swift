import Foundation
import Testing
@testable import RemoteCore

@Test func videoReceiptRoundTripsThroughFrame() throws {
    var decoder = FrameDecoder()
    let receipt = VideoReceipt(ptsNanoseconds: 0x0102_0304_0506_0708)
    decoder.append(Frame(type: .videoReceipt, payload: receipt.encoded()).encoded())
    let frame = try #require(try decoder.next())
    #expect(frame.type == .videoReceipt)
    #expect(VideoReceipt(decoding: frame.payload) == receipt)
    #expect(frame.encoded() == Data([16, 0, 0, 0, 8, 1, 2, 3, 4, 5, 6, 7, 8]))
    #expect(VideoReceipt(decoding: VideoReceipt(ptsNanoseconds: -5).encoded())?.ptsNanoseconds == -5)
}

@Test func shortVideoReceiptIsIgnoredAndLongerOneIsRead() {
    #expect(VideoReceipt(decoding: Data()) == nil)
    #expect(VideoReceipt(decoding: Data([1, 2, 3, 4, 5, 6, 7])) == nil)
    // Eine spätere Fassung darf anhängen.
    #expect(VideoReceipt(decoding: Data([0, 0, 0, 0, 0, 0, 0, 9, 77]))?.ptsNanoseconds == 9)
}

@Test func capabilitiesCarryTheDeliveryReportBit() {
    #expect(HostCapabilities.deliveryReport.encoded() == Data([16]))
    #expect(HostCapabilities(decoding: Data([16])).contains(.deliveryReport))
    // Ein Host mit Version 0.7.0 kündigt sie nicht an.
    #expect(!HostCapabilities(decoding: HostCapabilities([.clipboard, .fileTransfer, .heartbeat]).encoded())
        .contains(.deliveryReport))
}

@Test func trackerWithoutReceiptsReportsNothing() {
    var tracker = DeliveryTracker()
    tracker.queued(pts: 1, bytes: 1000, at: 0)
    // Ein älterer Viewer bestätigt nie: dann gibt es weder Überfälliges noch Geliefertes.
    #expect(!tracker.isReporting)
    #expect(tracker.overdueBytes(at: 100) == 0)
    #expect(tracker.takeDeliveredBytes() == 0)
}

@Test func confirmedPicturesCountAsDelivered() {
    var tracker = DeliveryTracker()
    tracker.queued(pts: 1, bytes: 1000, at: 0.00)
    tracker.queued(pts: 2, bytes: 2000, at: 0.03)
    tracker.queued(pts: 3, bytes: 4000, at: 0.06)
    // Eine Bestätigung gilt auch für alle Bilder davor.
    tracker.received(pts: 2, at: 0.08)
    #expect(tracker.isReporting)
    #expect(tracker.takeDeliveredBytes() == 3000)
    #expect(tracker.takeDeliveredBytes() == 0)
    tracker.received(pts: 3, at: 0.11)
    #expect(tracker.takeDeliveredBytes() == 4000)
    #expect(tracker.delay(at: 1) == 0)
}

@Test func unknownOrRepeatedReceiptIsIgnored() {
    var tracker = DeliveryTracker()
    tracker.queued(pts: 10, bytes: 1000, at: 0)
    tracker.received(pts: 99, at: 0.1)
    #expect(!tracker.isReporting)
    tracker.received(pts: 10, at: 0.1)
    tracker.received(pts: 10, at: 0.2)
    #expect(tracker.takeDeliveredBytes() == 1000)
}

@Test func healthyLineHasNothingOverdue() {
    var tracker = DeliveryTracker()
    // 30 Bilder pro Sekunde, jedes nach 50 ms bestätigt.
    for index in 0..<300 {
        let time = Double(index) / 30
        tracker.queued(pts: Int64(index), bytes: 10_000, at: time)
        if index >= 2 {
            tracker.received(pts: Int64(index - 2), at: time)
        }
        #expect(tracker.overdueBytes(at: time) == 0)
    }
}

@Test func stalledLineShowsOverdueBytesWithinAFractionOfASecond() {
    var tracker = DeliveryTracker()
    for index in 0..<30 {
        let time = Double(index) / 30
        tracker.queued(pts: Int64(index), bytes: 10_000, at: time)
        tracker.received(pts: Int64(index), at: time + 0.02)
    }
    // Ab jetzt kommt nichts mehr an.
    for index in 30..<60 {
        tracker.queued(pts: Int64(index), bytes: 10_000, at: Double(index) / 30)
    }
    #expect(tracker.overdueBytes(at: 1.0) == 0)
    #expect(tracker.overdueBytes(at: 1.5) > 80_000)
    #expect(tracker.overdueBytes(at: 3.0) == 300_000)
    #expect(abs(tracker.delay(at: 3.0) - 2.0) < 0.001)
}

@Test func longerPathBecomesTheNewBaseline() {
    var tracker = DeliveryTracker()
    var pts: Int64 = 0
    func run(_ tracker: inout DeliveryTracker, from start: Double, seconds: Double, transit: Double) {
        var time = start
        while time < start + seconds {
            tracker.queued(pts: pts, bytes: 10_000, at: time)
            tracker.received(pts: pts, at: time + transit)
            pts += 1
            time += 0.1
        }
    }
    run(&tracker, from: 0, seconds: 10, transit: 0.02)
    // Der Weg wird länger (etwa über ein Relais): Nach zwei Zeitfenstern gilt die neue Laufzeit als normal.
    run(&tracker, from: 10, seconds: 40, transit: 0.4)
    tracker.queued(pts: pts, bytes: 10_000, at: 50)
    tracker.queued(pts: pts + 1, bytes: 10_000, at: 50)
    #expect(tracker.overdueBytes(at: 50.3) == 0)
    #expect(tracker.overdueBytes(at: 50.6) == 20_000)
}

@Test func oneLargePictureInTransitIsNotCongestion() {
    var tracker = DeliveryTracker()
    tracker.queued(pts: 1, bytes: 1_000, at: 0)
    tracker.received(pts: 1, at: 0.02)
    // Ein einzelnes grosses Bild braucht an einer langsamen Leitung eine halbe Sekunde.
    tracker.queued(pts: 2, bytes: 100_000, at: 1)
    #expect(tracker.overdueBytes(at: 1.5) == 0)
    #expect(abs(tracker.delay(at: 1.5) - 0.5) < 0.001)
    // Wartet dahinter ein weiteres, staut es sich.
    tracker.queued(pts: 3, bytes: 100_000, at: 1.1)
    #expect(tracker.overdueBytes(at: 1.5) == 200_000)
}

@Test func listStaysBoundedWhenReceiptsStop() {
    var tracker = DeliveryTracker()
    tracker.queued(pts: -1, bytes: 1, at: 0)
    tracker.received(pts: -1, at: 0)
    for index in 0..<10_000 {
        tracker.queued(pts: Int64(index), bytes: 1, at: 1)
    }
    #expect(tracker.overdueBytes(at: 10) == 4096)
}

@Test func viewerCapabilitiesCarryTheDeliveryReportBit() {
    #expect(ViewerCapabilities.deliveryReport.encoded() == Data([2]))
    #expect(ViewerCapabilities(decoding: Data([3])).contains(.deliveryReport))
    #expect(!ViewerCapabilities(decoding: ViewerCapabilities.clipboard.encoded()).contains(.deliveryReport))
}

@Test func announcedViewerIsAwaitedAfterTheFirstPicture() {
    var tracker = DeliveryTracker()
    // Ohne Ankündigung (älterer Viewer) wird nie gewartet.
    tracker.queued(pts: 1, bytes: 400_000, at: 0)
    #expect(!tracker.awaitsFirstReceipt(at: 1))
    tracker.expectsReceipts = true
    #expect(tracker.isReporting)
    #expect(tracker.awaitsFirstReceipt(at: 1))
    tracker.queued(pts: 2, bytes: 20_000, at: 0.03)
    // Das erste Bild war 6,4 s unterwegs: 400 kB in 6,4 s sind 500 kbit/s.
    tracker.received(pts: 1, at: 6.4)
    #expect(!tracker.awaitsFirstReceipt(at: 6.5))
    #expect(tracker.firstDelivery?.bytes == 400_000)
    #expect(tracker.firstDelivery?.seconds == 6.4)
    tracker.received(pts: 2, at: 6.7)
    #expect(tracker.firstDelivery?.bytes == 400_000)
}

@Test func waitingForTheFirstReceiptEndsAfterAWhile() {
    var tracker = DeliveryTracker()
    tracker.expectsReceipts = true
    #expect(!tracker.awaitsFirstReceipt(at: 0))
    tracker.queued(pts: 1, bytes: 1_000, at: 10)
    #expect(tracker.awaitsFirstReceipt(at: 24))
    // Bestätigt ein Viewer trotz Ankündigung nie, geht es ohne ihn weiter.
    #expect(!tracker.awaitsFirstReceipt(at: 25))
}

@Test func picturesAreHeldWhileTheViewerLagsFarBehind() {
    var tracker = DeliveryTracker()
    tracker.queued(pts: 1, bytes: 1_000, at: 0)
    tracker.received(pts: 1, at: 0.02)
    tracker.queued(pts: 2, bytes: 1_000, at: 1)
    do { let holds = tracker.holdsPictures(at: 1.9, held: false); #expect(!holds) }
    do { let holds = tracker.holdsPictures(at: 2.1, held: false); #expect(holds) }
    // Einmal gesperrt, bleibt es dabei, bis der Stau fast abgeflossen ist.
    tracker.queued(pts: 3, bytes: 1_000, at: 2.0)
    tracker.received(pts: 2, at: 2.5)
    do { let holds = tracker.holdsPictures(at: 2.5, held: true); #expect(holds) }
    do { let holds = tracker.holdsPictures(at: 2.5, held: false); #expect(!holds) }
    tracker.received(pts: 3, at: 2.6)
    do { let holds = tracker.holdsPictures(at: 2.6, held: true); #expect(!holds) }
}

@Test func missingFirstReceiptReleasesTheHoldForGood() {
    var tracker = DeliveryTracker()
    tracker.expectsReceipts = true
    tracker.queued(pts: 1, bytes: 400_000, at: 0)
    do { let holds = tracker.holdsPictures(at: 0.1, held: false); #expect(holds) }
    do { let holds = tracker.holdsPictures(at: 14.9, held: true); #expect(holds) }
    // Der Viewer hat angekündigt, bestätigt aber nie: Nach der Wartezeit fällt die Sperre und bleibt weg,
    // obwohl das erste Bild weiter unbestätigt ist. Gemessen wird wieder am eigenen Socket.
    do { let holds = tracker.holdsPictures(at: 15, held: true); #expect(!holds) }
    #expect(!tracker.isReporting)
    tracker.queued(pts: 2, bytes: 1_000, at: 16)
    do { let holds = tracker.holdsPictures(at: 60, held: false); #expect(!holds) }
    #expect(tracker.overdueBytes(at: 60) == 0)
    // Kommt doch noch eine Bestätigung, zählt sie wieder.
    tracker.received(pts: 2, at: 60)
    #expect(tracker.isReporting)
}

@Test func viewerWithoutReceiptsIsNeverHeld() {
    var tracker = DeliveryTracker()
    tracker.queued(pts: 1, bytes: 1_000, at: 0)
    do { let holds = tracker.holdsPictures(at: 30, held: false); #expect(!holds) }
}
