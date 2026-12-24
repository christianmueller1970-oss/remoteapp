import Foundation

/// Regelt Bitrate und Bildrate des Host nach dem Zustand der Leitung – reine Logik ohne Netz.
///
/// Messgrösse ist der Rückstau: Bytes, die der Host dem Socket übergeben hat, die das System aber noch nicht
/// angenommen hat. Bleibt er über zwei Takte stehen, kommt die Leitung nicht nach. Wie viel sie trägt, zeigt
/// dann das, was in dieser Zeit trotzdem abgeflossen ist.
///
/// Verhalten: rasch herunter (deutlich unter die geschätzte Leistung, damit der Stau abfliesst), langsam
/// hinauf. Die Rate, bei der es zuletzt staute, wird gemerkt; darüber hinaus wird nur selten probiert, und
/// nach jedem Fehlversuch seltener – sonst pendelte das Bild dauernd zwischen scharf und unscharf.
public struct RateController: Sendable {
    /// Messwerte eines Takts.
    public struct Sample: Sendable {
        /// Rückstau am Ende des Takts.
        public var pendingBytes: Int
        /// Im Takt vom System angenommen.
        public var sentBytes: Int
        /// Im Takt vom Encoder geliefert und dem Socket übergeben.
        public var queuedBytes: Int

        public init(pendingBytes: Int, sentBytes: Int, queuedBytes: Int) {
            self.pendingBytes = pendingBytes
            self.sentBytes = sentBytes
            self.queuedBytes = queuedBytes
        }
    }

    public struct Rate: Equatable, Sendable {
        /// Mittlere Bitrate des Bildes in bit/s.
        public var bitRate: Int
        public var frameRate: Int

        public init(bitRate: Int, frameRate: Int) {
            self.bitRate = bitRate
            self.frameRate = frameRate
        }
    }

    /// So oft erwartet die Regelung einen Messwert.
    public static let ticksPerSecond = 2
    /// Darunter geht die Bitrate nie: Das Bild ist dann unscharf, aber Maus und Tastatur bleiben bedienbar.
    public static let minimumBitRate = 300_000

    /// Obergrenze, unter der die Regelung bleibt (vom Viewer gewählt oder der Ausgangswert).
    public private(set) var ceiling: Int
    public private(set) var bitRate: Int

    /// Die letzten Takte, jüngster zuletzt – für die Schätzung der Leitung und der erzeugten Datenrate.
    private var history: [Sample] = []
    private static let historyTicks = 6 * ticksPerSecond
    /// Nach einer Senkung so lange zusehen, bevor über eine weitere entschieden wird.
    private static let decreaseHoldTicks = 3 * ticksPerSecond
    private var congestedTicks = 0
    /// Takte seit Beginn des laufenden Staus (der erste gestaute Takt nach einer ruhigen Phase), 0 ohne Stau.
    private var episodeTicks = 0
    private var cleanTicks = 0
    /// Takte, in denen nach einer Änderung nichts weiter geschieht: Die Wirkung soll sich erst zeigen.
    private var holdTicks = 0
    /// Rückstau beim letzten Senken. Fällt er seither, wirkt die Senkung und es braucht keine weitere.
    private var pendingAtDecrease: Int?
    /// Bei dieser Rate staute es zuletzt. `nil`: seit Beginn (oder seit einem geglückten Versuch) nie.
    private var congestedAt: Int?
    /// Wartezeit in Takten ohne Rückstau, bevor über `congestedAt` hinaus probiert wird.
    private var probeWait = RateController.firstProbeWait
    /// Takte seit dem letzten Versuch über `congestedAt` hinaus; `nil`, wenn keiner läuft.
    private var ticksSinceProbe: Int?

    private static let firstProbeWait = 10 * ticksPerSecond
    private static let longestProbeWait = 120 * ticksPerSecond

    /// Stammen die Messwerte aus Empfangsbestätigungen des Viewers? Dann ist «abgeflossen» das, was wirklich
    /// ankam, und ein Stau zeigt sich nach Bruchteilen einer Sekunde. Ohne sie (älterer Viewer) sieht der Host
    /// nur den eigenen Socket: Ein Stau zeigt sich erst nach Sekunden, also geht es viel vorsichtiger hinauf.
    public var deliveryIsConfirmed = false

    /// So lange muss ein Versuch ohne Rückstau laufen, bis er als geglückt gilt.
    private var probeSettledTicks: Int { (deliveryIsConfirmed ? 10 : 30) * Self.ticksPerSecond }
    private var stepUpWait: Int { (deliveryIsConfirmed ? 3 : 10) * Self.ticksPerSecond }

    public init(ceiling: Int) {
        self.ceiling = max(ceiling, Self.minimumBitRate)
        bitRate = self.ceiling
    }

    public var rate: Rate {
        Rate(bitRate: bitRate, frameRate: Self.frameRate(forBitRate: bitRate))
    }

    /// Die Bildrate folgt der Bitrate in Bändern: Bei wenig Bitrate sind weniger, dafür lesbare Bilder besser.
    public static func frameRate(forBitRate bitRate: Int) -> Int {
        switch bitRate {
        case 3_000_000...: 30
        case 1_200_000...: 20
        case 500_000...: 15
        default: 10
        }
    }

    /// Mehr als das darf nicht unversendet liegen, sonst hält der Host Bilder zurück: rund eine Sekunde Bild.
    /// Ein fester Wert wäre an einer langsamen Leitung viele Sekunden Verzug.
    public var backlogLimit: Int {
        min(max(bitRate / 8, 128 * 1024), 2 * 1024 * 1024)
    }

    /// Was der Encoder zuletzt wirklich geliefert hat, höchstens die gestellte Bitrate. Ein ruhiges Bild
    /// braucht viel weniger, als es dürfte; dann ist das hier das Mass, nicht die gestellte Zahl.
    private var producedBitRate: Int {
        guard !history.isEmpty else { return bitRate }
        let produced = history.reduce(0) { $0 + $1.queuedBytes } * 8 * Self.ticksPerSecond / history.count
        return min(bitRate, produced)
    }

    /// Ab diesem Rückstau gilt ein Takt als gestaut: eine Viertelsekunde Bild, in festen Grenzen.
    var congestionThreshold: Int {
        min(max(producedBitRate / 8 / 4, 24 * 1024), 150 * 1024)
    }

    /// Neue Obergrenze. Senken wirkt sofort. Heben wirkt sofort, solange es nie gestaut hat; sonst tastet sich
    /// die Regelung wie üblich hinauf.
    public mutating func setCeiling(_ newCeiling: Int) -> Rate {
        let wasAtCeiling = bitRate >= ceiling
        ceiling = max(newCeiling, Self.minimumBitRate)
        if bitRate > ceiling || (wasAtCeiling && congestedAt == nil) {
            bitRate = ceiling
        }
        return rate
    }

    /// Erste Schätzung der Leitung, bevor es gestaut hat – etwa aus der Laufzeit des ersten Bildes. Senkt die
    /// Rate knapp darunter; nach einem Stau gilt nur noch, was die Regelung selbst gemessen hat.
    public mutating func seed(linkBitRate: Int) -> Rate {
        guard congestedAt == nil, linkBitRate < bitRate else { return rate }
        congestedAt = max(linkBitRate, Self.minimumBitRate)
        bitRate = max(Self.minimumBitRate, linkBitRate * 3 / 4)
        holdTicks = Self.decreaseHoldTicks
        cleanTicks = 0
        return rate
    }

    /// Einmal pro Takt aufrufen. Liefert die Rate, die ab jetzt gelten soll.
    public mutating func update(_ sample: Sample) -> Rate {
        history.append(sample)
        if history.count > Self.historyTicks {
            history.removeFirst()
        }
        let threshold = congestionThreshold
        congestedTicks = sample.pendingBytes >= threshold ? congestedTicks + 1 : 0
        cleanTicks = sample.pendingBytes < threshold / 4 ? cleanTicks + 1 : 0
        if cleanTicks >= 2 {
            episodeTicks = 0
        } else if episodeTicks > 0 || sample.pendingBytes >= threshold / 4 {
            episodeTicks += 1
        }
        if holdTicks > 0 {
            holdTicks -= 1
        }
        if let ticks = ticksSinceProbe {
            ticksSinceProbe = ticks + 1
            if ticks + 1 >= probeSettledTicks, congestedTicks == 0 {
                // Der Versuch ist geglückt: Die Leitung trägt jetzt mehr als beim letzten Stau.
                congestedAt = nil
                probeWait = Self.firstProbeWait
                ticksSinceProbe = nil
            }
        }

        // Zwei gestaute Takte in Folge. Ohne Empfangsbestätigung genügt einer, in dem der Rückstau schon ein
        // Mehrfaches der Schwelle ist: Dort zeigt sich ein Stau ohnehin erst spät. Mit Bestätigung nicht – ein
        // Schub nach ruhigem Bild ist für einen Takt überfällig und an einer Leitung mit schwankender Laufzeit
        // (Mobilfunk, Relais) gleich darauf angekommen. Gemessen am 2026-12-24: 10 Mbit/s → 390 kbit/s an einer
        // Leitung, die in derselben Sekunde 1,7 Mbit/s lieferte.
        if congestedTicks >= 2 || (!deliveryIsConfirmed && sample.pendingBytes >= threshold * 3) {
            decreaseIfNeeded(pendingBytes: sample.pendingBytes)
        } else if cleanTicks >= stepUpWait, holdTicks == 0 {
            increaseIfPossible()
        }
        return rate
    }

    private mutating func decreaseIfNeeded(pendingBytes: Int) {
        if let before = pendingAtDecrease {
            // Nach einer Senkung zuerst abwarten; fliesst der Stau ab, genügt sie.
            guard holdTicks == 0 else { return }
            guard pendingBytes * 10 >= before * 8 else {
                pendingAtDecrease = pendingBytes
                holdTicks = Self.decreaseHoldTicks
                return
            }
        }
        // Während des Staus ist das, was abfliesst, die Leistung der Leitung. Takte davor zählen nicht: Da war
        // die Leitung vielleicht noch schneller, oder es floss alles in die Puffer des Systems.
        var jammed = history.suffix(max(episodeTicks, 2))
        if deliveryIsConfirmed, episodeTicks >= 2 {
            // Der erste Takt des Staus zählt nicht: Er begann irgendwo in seiner Mitte, vielleicht nach ruhigem
            // Bild, und was in ihm ankam, sagt wenig darüber, was die Leitung trägt.
            jammed = history.suffix(min(episodeTicks, history.count)).dropFirst()
            if jammed.isEmpty { jammed = history.suffix(1) }
        }
        let link = jammed.reduce(0) { $0 + $1.sentBytes } * 8 * Self.ticksPerSecond / jammed.count
        let produced = producedBitRate
        let base: Int
        if deliveryIsConfirmed, link > 0, bitRate * 4 <= link * 3 {
            // Schon deutlich unter dem, was nachweislich ankommt: Tiefer zu gehen leert den Stau nicht schneller.
            pendingAtDecrease = pendingBytes
            holdTicks = Self.decreaseHoldTicks
            return
        }
        if deliveryIsConfirmed {
            // Bestätigte Ankünfte sind die Leitung. Massgebend ist die gestellte Rate, nicht der Ausstoss: Der
            // ist während des Staus klein, weil der Host selbst Bilder zurückhält.
            base = link > 0 ? min(bitRate, link) : min(bitRate, max(produced, Self.minimumBitRate * 2)) / 2
        } else {
            // Das System meldet Abfluss in Schüben, die Schätzung aus wenigen Takten kann danebenliegen: in
            // einem Schritt nie tiefer als ein Drittel dessen ansetzen, was bisher floss. Reicht das nicht,
            // folgt der nächste.
            base = max(min(produced, link), produced / 3)
        }
        if ticksSinceProbe != nil {
            // Fehlversuch: beim nächsten Mal länger warten.
            probeWait = min(probeWait * 2, Self.longestProbeWait)
            ticksSinceProbe = nil
        }
        // Gemerkt wird die Schätzung selbst, nicht der vorsichtige Ansatz für diesen Schritt.
        congestedAt = max(link > 0 ? min(deliveryIsConfirmed ? bitRate : produced, link) : base, Self.minimumBitRate)
        // So weit unter die Leitung, dass der sichtbare Stau in rund zwei Sekunden abfliesst – mindestens ein
        // Viertel darunter, weil auch in den Puffern des Systems noch etwas liegt, höchstens die Hälfte.
        let draining = base - pendingBytes * 8 / 2
        bitRate = max(Self.minimumBitRate, min(max(draining, base / 2), base * 3 / 4))
        pendingAtDecrease = pendingBytes
        holdTicks = Self.decreaseHoldTicks
        cleanTicks = 0
    }

    private mutating func increaseIfPossible() {
        pendingAtDecrease = nil
        guard bitRate < ceiling else { return }
        // Erzeugt der Encoder deutlich weniger, als er dürfte (ruhiges Bild), sagt ein Takt ohne Rückstau
        // nichts darüber, ob die Leitung mehr trüge.
        guard producedBitRate * 2 >= bitRate else { return }

        // Hat es nie gestaut (oder ist ein Versuch geglückt), geht es in grösseren Schritten hinauf.
        var next = min(ceiling, congestedAt == nil ? bitRate * 3 / 2 : bitRate * 5 / 4)
        if let limit = congestedAt {
            // Bis knapp unter die Rate des letzten Staus geht es zügig, darüber hinaus nur als seltener Versuch.
            let settled = min(ceiling, limit * 85 / 100)
            if bitRate < settled {
                next = min(next, settled)
            } else {
                guard cleanTicks >= probeWait else { return }
                ticksSinceProbe = 0
            }
        }
        bitRate = next
        holdTicks = stepUpWait
        cleanTicks = 0
    }
}
