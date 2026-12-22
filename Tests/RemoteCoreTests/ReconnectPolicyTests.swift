import Testing
@testable import RemoteCore

private let start = ContinuousClock.now

@Test func noRetryBeforeTheFirstPicture() {
    // Das Verbinden selbst ist gescheitert (Host aus, falscher Schlüssel): kein Aussetzer.
    var policy = ReconnectPolicy()
    #expect(policy.connectionEnded(.lost, at: start) == .stop)
    #expect(policy.connectionEnded(.closedByHost, at: start) == .stop)
    #expect(policy.connectionEnded(.interrupted, at: start) == .stop)
    #expect(!policy.isRetrying)
}

@Test func networkEndsAfterAPictureAreRetriedAtOnce() {
    for end in [ConnectionEnd.interrupted, .lost, .closedByHost] {
        var policy = ReconnectPolicy()
        policy.pictureStarted()
        #expect(policy.connectionEnded(end, at: start) == .retry(after: .zero))
        #expect(policy.isRetrying)
    }
}

@Test func aDismissalIsNeverRetried() {
    // «Abgelöst» gehört dazu: Sonst würfen sich zwei Macs mit demselben Schlüssel im Takt gegenseitig hinaus.
    for status in [HostStatus.declined, .noAnswer, .busy, .replaced] {
        var policy = ReconnectPolicy()
        policy.pictureStarted()
        #expect(policy.connectionEnded(.dismissed(status), at: start) == .stop)
        #expect(!policy.isRetrying)
    }
}

@Test func aDismissalDuringRetriesEndsThem() {
    // Der Neuversuch erreicht den Host, dort antwortet aber niemand auf die Rückfrage, oder ein Host 0.6.0
    // hält die alte Verbindung noch für aktiv und meldet «besetzt».
    var policy = ReconnectPolicy()
    policy.pictureStarted()
    #expect(policy.connectionEnded(.interrupted, at: start) == .retry(after: .zero))
    #expect(policy.connectionEnded(.dismissed(.noAnswer), at: start + .seconds(30)) == .stop)
    #expect(!policy.isRetrying)
    // Der Zähler ist zurückgesetzt: Eine spätere Sitzung beginnt wieder mit dem sofortigen Versuch.
    policy.pictureStarted()
    #expect(policy.connectionEnded(.lost, at: start + .seconds(300)) == .retry(after: .zero))
}

@Test func anInvalidStreamIsNotANetworkProblem() {
    var policy = ReconnectPolicy()
    policy.pictureStarted()
    #expect(policy.connectionEnded(.invalidStream, at: start) == .stop)
}

@Test func delaysGrowUpToTheCap() {
    var policy = ReconnectPolicy()
    policy.pictureStarted()
    var now = start
    var delays: [Duration] = []
    for _ in 0..<7 {
        guard case .retry(let delay) = policy.connectionEnded(.lost, at: now) else { break }
        delays.append(delay)
        now += delay
    }
    #expect(delays == [.zero, .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(8), .seconds(8)])
}

@Test func givesUpWhenTheNextAttemptWouldFallOutsideTheWindow() {
    var policy = ReconnectPolicy()
    policy.pictureStarted()
    var now = start
    var attempts = 0
    while case .retry(let delay) = policy.connectionEnded(.lost, at: now) {
        attempts += 1
        // Jeder Versuch scheitert erst nach der Frist für den Verbindungsaufbau.
        now += delay + ReconnectPolicy.connectTimeout
        #expect(now - start < ReconnectPolicy.window + ReconnectPolicy.connectTimeout)
    }
    // 0, 1, 2, 4, 8, 8 s Wartezeit plus je 5 s Versuch: Der siebte fiele hinter die Minute.
    #expect(attempts == 6)
    #expect(!policy.isRetrying)
}

@Test func theWindowCountsFromTheInterruptionNotFromTheLastAttempt() {
    var policy = ReconnectPolicy()
    policy.pictureStarted()
    #expect(policy.connectionEnded(.interrupted, at: start) == .retry(after: .zero))
    #expect(policy.connectionEnded(.lost, at: start + .seconds(58)) == .retry(after: .seconds(1)))
    #expect(policy.connectionEnded(.lost, at: start + .seconds(59)) == .giveUp)
}

@Test func aPictureEndsTheSequenceAndTheNextInterruptionStartsFresh() {
    var policy = ReconnectPolicy()
    policy.pictureStarted()
    #expect(policy.connectionEnded(.interrupted, at: start) == .retry(after: .zero))
    #expect(policy.connectionEnded(.lost, at: start + .seconds(5)) == .retry(after: .seconds(1)))
    policy.pictureStarted()
    #expect(!policy.isRetrying)
    // Stunden später: wieder sofort, wieder eine volle Minute.
    let later = start + .seconds(7200)
    #expect(policy.connectionEnded(.interrupted, at: later) == .retry(after: .zero))
    #expect(policy.connectionEnded(.lost, at: later + .seconds(50)) == .retry(after: .seconds(1)))
}

@Test func retryOnRequestStartsANewWindowAfterGivingUp() {
    var policy = ReconnectPolicy()
    policy.pictureStarted()
    #expect(policy.connectionEnded(.interrupted, at: start) == .retry(after: .zero))
    #expect(policy.connectionEnded(.lost, at: start + .seconds(60)) == .giveUp)
    let later = start + .seconds(600)
    policy.retryRequested(at: later)
    #expect(policy.isRetrying)
    // Der Versuch auf Knopfdruck lief sofort; scheitert er, geht es mit der zweiten Wartezeit weiter.
    #expect(policy.connectionEnded(.lost, at: later + .seconds(5)) == .retry(after: .seconds(1)))
    #expect(policy.connectionEnded(.lost, at: later + .seconds(60)) == .giveUp)
}

@Test func waitingForTheHostsPromptOutlastsTheHostsOwnTimeout() {
    // Der Host sagt nach 30 s selbst ab; die Frist des Viewers muss diese Absage noch abwarten.
    #expect(ReconnectPolicy.confirmationTimeout > .seconds(30))
    #expect(ReconnectPolicy.confirmationTimeout <= ReconnectPolicy.window)
}
