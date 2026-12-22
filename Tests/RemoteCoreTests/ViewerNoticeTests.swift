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

// MARK: - Unterbruch über einem stehenden Bild

@Test func interruptionDimsThePictureAndClearsWhenItReturns() {
    var notice = ViewerNotice()
    notice.pictureStarted()
    #expect(!notice.dimsPicture)
    notice.interrupted()
    #expect(notice.dimsPicture)
    #expect(notice.text?.isEmpty == false)
    #expect(!notice.offersRetry)
    notice.pictureStarted()
    #expect(notice.text == nil)
    #expect(!notice.dimsPicture)
}

@Test func beforeTheFirstPictureThereIsNothingToDim() {
    var notice = ViewerNotice()
    notice.hostStatus(.awaitingConfirmation)
    notice.interrupted()
    notice.gaveUp()
    #expect(notice.text == HostStatus.awaitingConfirmation.viewerMessage)
    #expect(!notice.dimsPicture)
    #expect(!notice.offersRetry)
}

@Test func givingUpOffersTheRetryAndARetryTakesItAway() {
    var notice = ViewerNotice()
    notice.pictureStarted()
    notice.interrupted()
    let retrying = notice.text
    notice.gaveUp()
    #expect(notice.offersRetry)
    #expect(notice.dimsPicture)
    #expect(notice.text != retrying)
    // «Erneut verbinden» gewählt.
    notice.interrupted()
    #expect(!notice.offersRetry)
    #expect(notice.text == retrying)
    notice.pictureStarted()
    #expect(notice.text == nil)
    #expect(!notice.dimsPicture)
}

@Test func duringARetryTheHostsPromptShowsOverTheDimmedPicture() {
    var notice = ViewerNotice()
    notice.pictureStarted()
    notice.interrupted()
    notice.hostStatus(.awaitingConfirmation)
    #expect(notice.text == HostStatus.awaitingConfirmation.viewerMessage)
    #expect(notice.dimsPicture)
}

@Test func aDismissalDuringARetryReplacesTheNoticeForGood() {
    var notice = ViewerNotice()
    notice.pictureStarted()
    notice.interrupted()
    notice.hostStatus(.noAnswer)
    notice.connectionEnded(reason: HostStatus.noAnswer.viewerMessage)
    #expect(notice.text == HostStatus.noAnswer.viewerMessage)
    #expect(notice.dimsPicture)
    #expect(!notice.offersRetry)
    // Danach ändert nichts mehr den Endgrund.
    notice.interrupted()
    notice.gaveUp()
    notice.pictureStarted()
    #expect(notice.text == HostStatus.noAnswer.viewerMessage)
    #expect(!notice.offersRetry)
}
