import AppKit
import Foundation

/// Verbindet die Zwischenablage dieses Mac mit dem Abgleich (`ClipboardSync`): liest sie im Takt ab und schreibt,
/// was von der Gegenseite kommt. Die einzige Stelle in `RemoteCore`, die AppKit braucht.
///
/// Aufrufbar von jeder Queue; gearbeitet wird auf dem Hauptthread, wo auch der gesamte Zustand liegt.
public final class ClipboardBridge: @unchecked Sendable {
    private static let interval: TimeInterval = 0.5

    private let send: @Sendable (Data) -> Void
    private let sendsExisting: Bool
    private var sync = ClipboardSync()
    private var active: Bool
    private var timer: Timer?

    /// - Parameters:
    ///   - sendsExisting: Auch senden, was beim Start schon in der Zwischenablage liegt (Viewer), oder nur,
    ///     was danach kopiert wird (Host).
    ///   - active: Am Viewer, ob das Fenster den Fokus hat; am Host immer `true`.
    ///   - send: Nutzdaten für einen Rahmen `clipboard` an die Gegenseite.
    public init(sendsExisting: Bool, active: Bool, send: @escaping @Sendable (Data) -> Void) {
        self.sendsExisting = sendsExisting
        self.active = active
        self.send = send
    }

    public func start() {
        DispatchQueue.main.async {
            guard self.timer == nil else { return }
            self.sync = ClipboardSync(initialChangeCount: self.sendsExisting ? nil : NSPasteboard.general.changeCount)
            self.timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
                self?.poll()
            }
            self.poll()
        }
    }

    public func stop() {
        DispatchQueue.main.async {
            self.timer?.invalidate()
            self.timer = nil
        }
    }

    public func setActive(_ active: Bool) {
        DispatchQueue.main.async {
            self.active = active
            guard active, self.isRunning else { return }
            // Erst ablesen: Lokal neu Kopiertes hat Vorrang vor dem, was im Hintergrund ankam.
            self.poll()
            if let text = self.sync.takePending() {
                self.write(text)
            }
        }
    }

    /// Nutzdaten eines Rahmens `clipboard` von der Gegenseite.
    public func receive(_ payload: Data) {
        DispatchQueue.main.async {
            guard self.isRunning, Self.isAllowed, let text = self.sync.receive(payload, active: self.active) else { return }
            self.write(text)
        }
    }

    // MARK: - Hauptthread

    private var isRunning: Bool { timer != nil }

    /// macOS kann Apps fragen lassen, bevor sie die Zwischenablage ohne Einfügen-Befehl lesen. Abgeglichen wird
    /// nur, wenn das ohne Rückfrage geht – am unbeaufsichtigten Host soll nichts aufspringen.
    private static var isAllowed: Bool {
        NSPasteboard.general.accessBehavior == .alwaysAllow
    }

    private func poll() {
        guard isRunning, Self.isAllowed else { return }
        let board = NSPasteboard.general
        let count = board.changeCount
        guard sync.wantsSnapshot(changeCount: count, active: active) else { return }
        let confidential = Clipboard.isConfidential(types: board.types?.map(\.rawValue) ?? [])
        // Vertrauliches wird gar nicht erst gelesen.
        let text = confidential ? nil : board.string(forType: .string)
        // Andere Apps können jederzeit kopieren, auch zwischen den beiden Lesezugriffen. Hat sich der Stand
        // geändert, passt die Prüfung auf Vertraulichkeit vielleicht nicht mehr zum Text: verwerfen, der nächste
        // Takt liest neu.
        guard board.changeCount == count,
              confidential || !Clipboard.isConfidential(types: board.types?.map(\.rawValue) ?? [])
        else { return }
        let snapshot = ClipboardSnapshot(changeCount: count, text: text, isConfidential: confidential)
        if let payload = sync.observe(snapshot, active: active) {
            send(payload)
        }
    }

    private func write(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        sync.wrote(changeCount: board.changeCount)
    }
}
