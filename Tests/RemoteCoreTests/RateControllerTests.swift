import Foundation
import Testing
@testable import RemoteCore

/// Nachgestellte Leitung: Der Encoder liefert, was das Bild hergibt (höchstens die gestellte Bitrate); die
/// Leitung nimmt pro Takt nur ab, was sie trägt, der Rest bleibt als Rückstau liegen.
private struct Line {
    var controller: RateController
    var pendingBytes = 0
    var rates: [RateController.Rate] = []
    /// Grösster Verzug in Sekunden, den der Rückstau bei der jeweiligen Leistung der Leitung bedeutet.
    var delays: [Double] = []

    init(ceiling: Int = 10_000_000, confirmed: Bool = true) {
        controller = RateController(ceiling: ceiling)
        controller.deliveryIsConfirmed = confirmed
    }

    /// `content`: Datenrate, die das Bild ohne Grenze ergäbe; `link`: Leistung der Leitung, beides in bit/s.
    mutating func run(seconds: Int, content: Int, link: (_ second: Int) -> Int) {
        run(ticks: seconds * RateController.ticksPerSecond, content: { _ in content }) {
            link($0 / RateController.ticksPerSecond)
        }
    }

    /// Wie oben, aber Takt für Takt. `burst`: Der Encoder hält sich an die gestellte Bitrate nur im Mittel; ein
    /// Schub nach ruhigem Bild geht ungekürzt hinaus.
    mutating func run(ticks: Int, burst: Bool = false, content: (_ tick: Int) -> Int, link: (_ tick: Int) -> Int) {
        for tick in 0..<ticks {
            let capacity = link(tick)
            let wanted = content(tick)
            let queued = (burst ? wanted : min(wanted, controller.bitRate)) / 8 / RateController.ticksPerSecond
            let sent = min(pendingBytes + queued, capacity / 8 / RateController.ticksPerSecond)
            pendingBytes += queued - sent
            rates.append(controller.update(.init(pendingBytes: pendingBytes, sentBytes: sent, queuedBytes: queued)))
            delays.append(Double(pendingBytes * 8) / Double(capacity))
        }
    }

    mutating func run(seconds: Int, content: Int, link: Int) {
        run(seconds: seconds, content: content) { _ in link }
    }

    func bitRates(fromSecond start: Int) -> [Int] {
        rates.dropFirst(start * RateController.ticksPerSecond).map(\.bitRate)
    }

    func changes(fromSecond start: Int) -> Int {
        let tail = bitRates(fromSecond: start)
        return zip(tail, tail.dropFirst()).count { $0 != $1 }
    }
}

@Test func goodLineStaysAtTheCeiling() {
    var line = Line()
    line.run(seconds: 120, content: 8_000_000, link: 100_000_000)
    #expect(line.rates.allSatisfy { $0 == .init(bitRate: 10_000_000, frameRate: 30) })
}

@Test func aSingleLargeFrameIsNotCongestion() {
    var controller = RateController(ceiling: 10_000_000)
    // Ein Keyframe liegt einen Takt lang im Socket und ist danach weg.
    _ = controller.update(.init(pendingBytes: 400_000, sentBytes: 0, queuedBytes: 400_000))
    let rate = controller.update(.init(pendingBytes: 0, sentBytes: 400_000, queuedBytes: 0))
    #expect(rate.bitRate == 10_000_000)
}

@Test func slowLineSettlesBelowItsCapacityWithinSeconds() {
    var line = Line()
    line.run(seconds: 40, content: 5_000_000, link: 1_500_000)
    // Nach wenigen Sekunden liegt die Rate unter der Leitung. Zuerst deutlich, damit der Stau abfliesst, dann
    // tastet sie sich bis knapp darunter; darüber hinaus geht nur der gelegentliche Versuch.
    #expect(line.bitRates(fromSecond: 2).prefix(10 * RateController.ticksPerSecond).allSatisfy { $0 < 1_500_000 })
    #expect(line.bitRates(fromSecond: 20).allSatisfy { (1_100_000...1_600_000).contains($0) })
    #expect(line.changes(fromSecond: 20) <= 6)
    // Der Stau ist abgeflossen, statt als Verzug stehen zu bleiben.
    #expect(line.delays.dropFirst(10 * RateController.ticksPerSecond).allSatisfy { $0 < 0.5 })
    #expect(line.delays.max()! < 3)
}

@Test func probingAboveTheLineBecomesRarer() {
    var line = Line()
    line.run(seconds: 600, content: 5_000_000, link: 1_500_000)
    // Über die Leitung hinaus wird nur selten probiert: in zehn Minuten wenige Versuche, jeder mit kurzem Stau.
    let above = line.bitRates(fromSecond: 10).count { $0 > 1_500_000 }
    #expect(above > 0)
    #expect(above < 60 * RateController.ticksPerSecond)
    #expect(line.changes(fromSecond: 10) <= 40)
    // Die Abstände wachsen: In der zweiten Hälfte wird seltener probiert als in der ersten.
    let early = line.bitRates(fromSecond: 10).prefix(290 * RateController.ticksPerSecond).count { $0 > 1_500_000 }
    let late = line.bitRates(fromSecond: 300).count { $0 > 1_500_000 }
    #expect(late < early)
    #expect(line.delays.dropFirst(10 * RateController.ticksPerSecond).allSatisfy { $0 < 1 })
}

@Test func rateClimbsBackWhenTheLineRecovers() {
    var line = Line()
    line.run(seconds: 240, content: 12_000_000) { $0 < 60 ? 1_500_000 : 100_000_000 }
    // Solange die Leitung schwach ist, bleibt die Rate darunter – bis auf den seltenen Versuch knapp darüber.
    #expect(line.bitRates(fromSecond: 20).prefix(40 * RateController.ticksPerSecond).allSatisfy { $0 <= 1_500_000 * 5 / 4 })
    // Spätestens zwei Minuten nach der Erholung ist die Obergrenze wieder erreicht.
    #expect(line.bitRates(fromSecond: 180).allSatisfy { $0 == 10_000_000 })
    #expect(line.rates.last?.frameRate == 30)
}

@Test func fluctuatingLineDoesNotBuildUpDelay() {
    var line = Line()
    line.run(seconds: 300, content: 6_000_000) { ($0 / 10) % 2 == 0 ? 2_000_000 : 1_200_000 }
    #expect(line.delays.dropFirst(10 * RateController.ticksPerSecond).allSatisfy { $0 < 2 })
    // Nach einem geglückten Versuch geht es in grösseren Schritten hinauf; mehr als ein Schritt darüber nie.
    #expect(line.bitRates(fromSecond: 10).allSatisfy { $0 <= 2_000_000 * 3 / 2 })
    #expect(line.changes(fromSecond: 10) <= 60)
}

@Test func rateNeverDropsBelowTheMinimum() {
    var line = Line()
    line.run(seconds: 120, content: 5_000_000, link: 100_000)
    #expect(line.rates.allSatisfy { $0.bitRate >= RateController.minimumBitRate })
    #expect(line.rates.last == .init(bitRate: RateController.minimumBitRate, frameRate: 10))
}

@Test func hugeBacklogTriggersWithinOneTickWithoutReceipts() {
    var controller = RateController(ceiling: 10_000_000)
    let rate = controller.update(.init(pendingBytes: 600_000, sentBytes: 90_000, queuedBytes: 600_000))
    #expect(rate.bitRate < 10_000_000)
}

@Test func hugeOverdueWithReceiptsTriggersOnTheSecondTick() {
    var controller = RateController(ceiling: 10_000_000)
    controller.deliveryIsConfirmed = true
    // Ein Takt allein kann ein Schub sein, der gleich darauf ankommt.
    var rate = controller.update(.init(pendingBytes: 600_000, sentBytes: 90_000, queuedBytes: 690_000))
    #expect(rate.bitRate == 10_000_000)
    rate = controller.update(.init(pendingBytes: 800_000, sentBytes: 94_000, queuedBytes: 294_000))
    // Steht er auch im zweiten Takt, zählt, was in diesem ankam: rund 1,5 Mbit/s.
    #expect((700_000...1_200_000).contains(rate.bitRate))
}

/// Gemessen am 2026-12-24 über Mobilfunk: Nach ruhigem Bild ging ein Schub hinaus, die Leitung lieferte in
/// derselben Sekunde 1,7 Mbit/s, und die Regelung senkte von 10 Mbit/s auf 390 kbit/s.
@Test func aBurstAfterAQuietPictureDoesNotCollapseTheRate() {
    var line = Line()
    let ticks = RateController.ticksPerSecond
    // 10 s ruhiges Bild, ein Takt Schub mit 6 Mbit/s, danach Bewegung mit 1 Mbit/s; die Leitung trägt 2 Mbit/s.
    line.run(ticks: 40 * ticks, burst: true, content: { tick in
        tick < 10 * ticks ? 30_000 : tick == 10 * ticks ? 6_000_000 : 1_000_000
    }, link: { _ in 2_000_000 })
    // Der Schub fliesst in gut einer Sekunde ab. Gesenkt wird höchstens bis knapp unter das, was nachweislich
    // ankam – nicht auf einen Bruchteil davon.
    #expect(line.bitRates(fromSecond: 10).allSatisfy { $0 >= 1_200_000 })
    #expect(line.delays.max()! < 1.5)
    #expect(line.delays.suffix(20 * ticks).allSatisfy { $0 < 0.2 })
}

/// Derselbe Schub, den die Leitung binnen eines Takts abträgt, ist gar kein Stau.
@Test func aBurstTheLineClearsAtOnceChangesNothing() {
    var line = Line()
    let ticks = RateController.ticksPerSecond
    line.run(ticks: 30 * ticks, burst: true, content: { tick in
        tick < 10 * ticks ? 30_000 : tick == 10 * ticks ? 3_000_000 : 500_000
    }, link: { _ in 2_000_000 })
    #expect(line.rates.allSatisfy { $0.bitRate == 10_000_000 })
}

@Test func holdingPicturesBackDoesNotCollapseTheRate() {
    var controller = RateController(ceiling: 10_000_000)
    controller.deliveryIsConfirmed = true
    // Stau an einer Leitung mit 1,5 Mbit/s; der Host hält Bilder zurück, erzeugt also fast nichts mehr.
    var rate = controller.rate
    for _ in 0..<12 {
        rate = controller.update(.init(pendingBytes: 800_000, sentBytes: 93_750, queuedBytes: 0))
    }
    #expect((750_000...1_125_000).contains(rate.bitRate))
}

@Test func withoutReceiptsTheRateClimbsMuchMoreSlowly() {
    var confirmed = Line(confirmed: true)
    var blind = Line(confirmed: false)
    confirmed.run(seconds: 20, content: 12_000_000, link: 1_500_000)
    blind.run(seconds: 20, content: 12_000_000, link: 1_500_000)
    confirmed.run(seconds: 30, content: 12_000_000, link: 100_000_000)
    blind.run(seconds: 30, content: 12_000_000, link: 100_000_000)
    #expect(blind.controller.bitRate < confirmed.controller.bitRate)
}

@Test func oneStepNeverCutsDeeperThanToASixth() {
    var controller = RateController(ceiling: 9_000_000)
    // Stau, und in den beiden Takten floss (scheinbar) nichts ab.
    _ = controller.update(.init(pendingBytes: 500_000, sentBytes: 0, queuedBytes: 562_500))
    let rate = controller.update(.init(pendingBytes: 1_000_000, sentBytes: 0, queuedBytes: 562_500))
    #expect(rate.bitRate == 1_500_000)
}

@Test func quietPictureDoesNotRaiseTheRate() {
    var line = Line()
    line.run(seconds: 20, content: 5_000_000, link: 1_500_000)
    let settled = line.controller.bitRate
    // Ruhiges Bild: ohne Rückstau, aber auch ohne Aussage über die Leitung.
    line.run(seconds: 300, content: 200_000, link: 1_500_000)
    #expect(line.controller.bitRate == settled)
}

@Test func loweringTheCeilingAppliesAtOnce() {
    var controller = RateController(ceiling: 10_000_000)
    #expect(controller.setCeiling(1_000_000) == .init(bitRate: 1_000_000, frameRate: 15))
    var line = Line()
    line.controller = controller
    line.run(seconds: 120, content: 8_000_000, link: 100_000_000)
    #expect(line.rates.allSatisfy { $0.bitRate == 1_000_000 })
}

@Test func raisingTheCeilingAppliesAtOnceOnAGoodLine() {
    var controller = RateController(ceiling: 10_000_000)
    _ = controller.setCeiling(1_000_000)
    #expect(controller.setCeiling(10_000_000) == .init(bitRate: 10_000_000, frameRate: 30))
}

@Test func raisingTheCeilingOnASlowLineKeepsTheLearnedRate() {
    var line = Line(ceiling: 3_000_000)
    line.run(seconds: 20, content: 5_000_000, link: 1_500_000)
    let settled = line.controller.bitRate
    #expect(line.controller.setCeiling(10_000_000).bitRate == settled)
}

@Test func ceilingBelowTheMinimumIsRaisedToIt() {
    var controller = RateController(ceiling: 10_000_000)
    #expect(controller.setCeiling(1).bitRate == RateController.minimumBitRate)
}

@Test func frameRateFollowsTheBitRateInBands() {
    #expect(RateController.frameRate(forBitRate: 10_000_000) == 30)
    #expect(RateController.frameRate(forBitRate: 3_000_000) == 30)
    #expect(RateController.frameRate(forBitRate: 2_999_999) == 20)
    #expect(RateController.frameRate(forBitRate: 1_000_000) == 15)
    #expect(RateController.frameRate(forBitRate: 300_000) == 10)
}

@Test func backlogLimitIsAboutOneSecondOfPicture() {
    #expect(RateController(ceiling: 10_000_000).backlogLimit == 1_250_000)
    #expect(RateController(ceiling: 300_000).backlogLimit == 128 * 1024)
    #expect(RateController(ceiling: 100_000_000).backlogLimit == 2 * 1024 * 1024)
}

@Test func seedStartsBelowASlowLine() {
    var controller = RateController(ceiling: 10_000_000)
    #expect(controller.seed(linkBitRate: 500_000) == .init(bitRate: 375_000, frameRate: 10))
    // Eine Schätzung über der gestellten Rate ändert nichts.
    var fast = RateController(ceiling: 1_000_000)
    #expect(fast.seed(linkBitRate: 50_000_000).bitRate == 1_000_000)
}

@Test func seedDoesNotOverrideWhatTheControllerMeasured() {
    var line = Line()
    line.run(seconds: 20, content: 5_000_000, link: 1_500_000)
    let settled = line.controller.bitRate
    #expect(line.controller.seed(linkBitRate: 400_000).bitRate == settled)
}

@Test func seededRateClimbsWhenTheLineCarriesMore() {
    var line = Line()
    _ = line.controller.seed(linkBitRate: 500_000)
    line.run(seconds: 120, content: 8_000_000, link: 100_000_000)
    #expect(line.controller.bitRate == 10_000_000)
}
