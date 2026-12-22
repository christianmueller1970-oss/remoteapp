import Testing
@testable import RemoteCore

@Test func waitingNoticeDisappearsWhenPictureStarts() {
    var notice = ViewerNotice()
    #expect(notice.text == nil)
    notice.hostStatus(.awaitingConfirmation)
    #expect(notice.text == HostStatus.awaitingConfirmation.viewerMessage)
    notice.pictureStarted()
    #expect(notice.text == nil)
}

@Test func dismissalReplacesWaitingNoticeAndStays() {
    var notice = ViewerNotice()
    notice.hostStatus(.awaitingConfirmation)
    notice.hostStatus(.declined)
    notice.connectionEnded(reason: HostStatus.declined.viewerMessage)
    #expect(notice.text == HostStatus.declined.viewerMessage)
}

@Test func connectionLossWhileWaitingReplacesTheWaitingNotice() {
    var notice = ViewerNotice()
    notice.hostStatus(.awaitingConfirmation)
    notice.connectionEnded(reason: "Host hat die Verbindung beendet")
    #expect(notice.text == "Host hat die Verbindung beendet")
    // Danach ändert nichts mehr den Endgrund.
    notice.hostStatus(.awaitingConfirmation)
    notice.pictureStarted()
    notice.connectionEnded(reason: "anderer Grund")
    #expect(notice.text == "Host hat die Verbindung beendet")
}

@Test func endWithoutAnyStatusShowsReasonButNotOverAPicture() {
    var early = ViewerNotice()
    early.connectionEnded(reason: "Verbindung abgebrochen")
    #expect(early.text == "Verbindung abgebrochen")

    var running = ViewerNotice()
    running.pictureStarted()
    running.connectionEnded(reason: "Host hat die Verbindung beendet")
    #expect(running.text == nil)
    // Ein verspäteter Status überdeckt das Bild nicht.
    var late = ViewerNotice()
    late.pictureStarted()
    late.hostStatus(.busy)
    #expect(late.text == nil)
}
