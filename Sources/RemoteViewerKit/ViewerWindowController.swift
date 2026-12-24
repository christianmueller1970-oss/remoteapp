import AppKit
import AVFoundation
import CoreMedia
import RemoteCore

/// Zeigt das entfernte Bild (ganz oder als Ausschnitt) und greift Mauseingaben ab.
final class VideoView: NSView {
    /// Dekodiert und zeigt die kodierten Bilder. Liegt als Unterlayer in der Ansicht, damit es grösser sein
    /// kann als das Fenster (Zoom) – die Ansicht schneidet ab.
    let displayLayer = AVSampleBufferDisplayLayer()
    private(set) var viewport = Viewport()
    var onInput: ((InputEvent) -> Void)?
    /// Die Zwei-Finger-Geste verlangt die nächste Zoomstufe; umgestellt wird über die Fenstersteuerung,
    /// damit Auswahl, Fenstergrösse und gemerkte Einstellung mitziehen.
    var onZoomStep: ((_ larger: Bool) -> Void)?
    /// Vergrösserung oder Ausschnitt haben sich geändert.
    var onViewportChange: (() -> Void)?
    /// Dateien schweben über dem Fenster: Dürfen sie hier abgelegt werden?
    var onFileDrag: (() -> Bool)?
    /// Dateien wurden auf das Fenster gezogen.
    var onFileDrop: (([URL]) -> Void)?

    /// Breite des Randstreifens, in dem der Ausschnitt mitwandert, und Schrittweite je Takt direkt am Rand.
    private static let edgeMargin: CGFloat = 36
    private static let edgeStep: CGFloat = 28
    private var panTimer: Timer?
    private var pinch: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        // Die Lage bestimmt `viewport`; das Seitenverhältnis stimmt dadurch bereits.
        displayLayer.videoGravity = .resize
        layer?.addSublayer(displayLayer)
        registerForDraggedTypes([.fileURL])
    }

    // MARK: - Dateien ablegen

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onFileDrag?() == true ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let objects = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        guard let urls = objects as? [URL], !urls.isEmpty else { return false }
        onFileDrop?(urls)
        return true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not supported")
    }

    override func layout() {
        super.layout()
        viewport.viewSize = bounds.size
        applyViewport()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            panTimer?.invalidate()
            panTimer = nil
        }
    }

    // MARK: - Ausschnitt

    func setVideoSize(_ size: CGSize) {
        viewport.videoSize = size
        applyViewport()
    }

    /// `nil` = einpassen. Die Bildstelle unter dem Mauszeiger bleibt stehen, wenn er über der Ansicht ist.
    func setZoom(_ zoom: Double?) {
        viewport.setZoom(zoom, anchor: pointerLocation())
        applyViewport()
    }

    func stepZoom(larger: Bool) {
        setZoom(viewport.steppedZoom(larger: larger))
    }

    private func applyViewport() {
        moveLayer()
        updatePanTimer()
        onViewportChange?()
    }

    private func moveLayer() {
        let frame = viewport.videoFrame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // `viewport` rechnet von oben, der Layer von unten.
        displayLayer.frame = CGRect(
            x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height)
        CATransaction.commit()
    }

    /// Mausposition in der Ansicht, Ursprung oben links; `nil`, wenn der Zeiger nicht darüber ist.
    private func pointerLocation() -> CGPoint? {
        guard let window else { return nil }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) || point.x == bounds.maxX || point.y == bounds.maxY else { return nil }
        return CGPoint(x: point.x, y: bounds.height - point.y)
    }

    /// Solange nur ein Ausschnitt zu sehen ist, wandert er mit, wenn der Zeiger am Rand steht –
    /// auch wenn die Maus dort ruht, deshalb ein Takt statt der Mausereignisse.
    private func updatePanTimer() {
        if viewport.isCropped, window != nil {
            guard panTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.panTick() }
            }
            // Läuft auch, während eine Maustaste gehalten wird (Ziehen über den Rand hinaus).
            RunLoop.main.add(timer, forMode: .common)
            panTimer = timer
        } else {
            panTimer?.invalidate()
            panTimer = nil
        }
    }

    private func panTick() {
        guard window?.isKeyWindow == true, let pointer = pointerLocation() else { return }
        let step = viewport.edgePan(pointer: pointer, margin: Self.edgeMargin, maxStep: Self.edgeStep)
        guard step != .zero else { return }
        pan(dx: step.dx, dy: step.dy, pointer: pointer)
    }

    private func pan(dx: CGFloat, dy: CGFloat, pointer: CGPoint?) {
        guard viewport.pan(dx: dx, dy: dy) else { return }
        moveLayer()
        onViewportChange?()
        // Der Zeiger steht still, das Bild darunter hat sich bewegt: dem Host die neue Stelle melden.
        if let pointer, let position = viewport.normalized(pointer) {
            onInput?(.mouseMove(x: position.x, y: position.y))
        }
    }

    /// Zwei-Finger-Zoom auf dem Trackpad schaltet stufenweise.
    override func magnify(with event: NSEvent) {
        if event.phase == .began { pinch = 0 }
        pinch += event.magnification
        if pinch > 0.25 {
            pinch = 0
            onZoomStep?(true)
        } else if pinch < -0.25 {
            pinch = 0
            onZoomStep?(false)
        }
    }

    // MARK: - Maus

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// Mausposition normiert auf das entfernte Bild, (0,0) oben links.
    private func normalizedPosition(_ event: NSEvent) -> (x: Double, y: Double)? {
        let point = convert(event.locationInWindow, from: nil)
        guard let position = viewport.normalized(CGPoint(x: point.x, y: bounds.height - point.y)) else { return nil }
        return (position.x, position.y)
    }

    private func sendMove(_ event: NSEvent) {
        guard let position = normalizedPosition(event) else { return }
        onInput?(.mouseMove(x: position.x, y: position.y))
    }

    private func sendButton(_ event: NSEvent, isDown: Bool) {
        guard let position = normalizedPosition(event) else { return }
        onInput?(.mouseButton(
            button: UInt8(clamping: event.buttonNumber), isDown: isDown,
            clickCount: UInt8(clamping: event.clickCount), x: position.x, y: position.y))
    }

    override func mouseMoved(with event: NSEvent) { sendMove(event) }
    override func mouseDragged(with event: NSEvent) { sendMove(event) }
    override func rightMouseDragged(with event: NSEvent) { sendMove(event) }
    override func otherMouseDragged(with event: NSEvent) { sendMove(event) }
    override func mouseDown(with event: NSEvent) { sendButton(event, isDown: true) }
    override func mouseUp(with event: NSEvent) { sendButton(event, isDown: false) }
    override func rightMouseDown(with event: NSEvent) { sendButton(event, isDown: true) }
    override func rightMouseUp(with event: NSEvent) { sendButton(event, isDown: false) }
    override func otherMouseDown(with event: NSEvent) { sendButton(event, isDown: true) }
    override func otherMouseUp(with event: NSEvent) { sendButton(event, isDown: false) }

    override func scrollWheel(with event: NSEvent) {
        // Mit gehaltener Wahltaste verschiebt das Scrollen den Ausschnitt statt den Inhalt am Host.
        if event.modifierFlags.contains(.option), viewport.isCropped {
            let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            pan(dx: -event.scrollingDeltaX * factor, dy: -event.scrollingDeltaY * factor, pointer: pointerLocation())
            return
        }
        // Mausräder liefern Zeilen, Trackpads Pixel.
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let deltaX = Int32(clamping: Int((event.scrollingDeltaX * factor).rounded()))
        let deltaY = Int32(clamping: Int((event.scrollingDeltaY * factor).rounded()))
        guard deltaX != 0 || deltaY != 0 else { return }
        onInput?(.scroll(deltaX: deltaX, deltaY: deltaY))
    }
}

@MainActor
/// Ein Viewer-Fenster samt Verbindung zu einem Host. Pro Verbindung eine Instanz; nach dem Schliessen verworfen.
public final class ViewerWindowController: NSObject, NSWindowDelegate {
    /// Wird aufgerufen, nachdem das Fenster geschlossen und die Verbindung beendet wurde.
    public var onClose: (() -> Void)?
    /// Keycodes der Modifier-Tasten und das Bit, das sie in den Flags setzen.
    private static let modifierMasks: [UInt16: NSEvent.ModifierFlags] = [
        56: .shift, 60: .shift, 59: .control, 62: .control, 58: .option, 61: .option,
        55: .command, 54: .command, 57: .capsLock, 63: .function,
    ]

    /// Die laufende Verbindung. Nach einem Unterbruch wird sie ersetzt; das Fenster bleibt.
    private var receiver: StreamReceiver
    private let makeReceiver: () -> StreamReceiver
    /// Zählt die Verbindungen dieses Fensters. Was eine frühere noch meldet, wird übergangen.
    private var generation = 0
    /// Verbindet das Fenster nach einem Unterbruch von selbst neu?
    private let reconnects: Bool
    private var policy = ReconnectPolicy()
    /// Zwischen zwei Verbindungen oder während eines Neuversuchs: Das Bild steht, es lebt nicht.
    private var interrupted = false
    /// Hat der Host auf den laufenden Neuversuch schon geantwortet?
    private var attemptAnswered = false
    private var retryWork: DispatchWorkItem?
    private var attemptTimeout: DispatchWorkItem?
    /// Das erste Bild einer neuen Verbindung beginnt den Dekoder frisch; bis dahin bleibt das alte Bild stehen.
    private var flushBeforeNextPicture = false
    private let title: String
    private var window: NSWindow?
    private let videoView = VideoView(frame: NSRect(x: 0, y: 0, width: 960, height: 600))
    private var dimensions: CMVideoDimensions?
    private var waitingForKeyframe = false
    /// Bremst die Bitten um ein Schlüsselbild, solange der Decoder wartet.
    private var keyframeRequests = KeyframeRequestLimiter()
    private var pressedKeys: Set<UInt16> = []
    /// Maustasten, die am Host gedrückt sind; bei Fokusverlust werden sie losgelassen.
    private var heldButtons = HeldMouseButtons()
    /// Kürzel, die macOS hier abfängt, auf Wunsch an den Host schicken.
    private let shortcutPopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private var keyMonitor: Any?
    private var statsTimer: Timer?
    private var ended = false
    /// Dem Dekoder übergebene Bilder; ob er sie wirklich darstellt, zeigt nur sein Fehlerzustand.
    private var enqueuedFrames = 0
    private var lastRendererError: String?
    private let zoomPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// Die gewählte Darstellung wird je Gegenstelle gemerkt: Ein grosser Monitor braucht Zoom, ein kleiner nicht.
    private let zoomDefaultsKey: String
    /// Auswahl der Obergrenze für die Datenrate; sichtbar nur, wenn der Host sie beachtet.
    private let ratePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rateAccessory = NSTitlebarAccessoryViewController()
    /// Auch die Obergrenze wird je Gegenstelle gemerkt: Unterwegs gewählt, gilt sie beim nächsten Verbinden wieder.
    private let rateDefaultsKey: String
    private var rateLimit: RateLimit
    /// Messwerte des Hosts in der Titelleiste; eingeschaltet über den letzten Eintrag der Auswahl daneben.
    private let statsLabel = NSTextField(labelWithString: "")
    private let statsAccessory = NSTitlebarAccessoryViewController()
    /// Gilt für alle Gegenstellen: Wer messen will, will es überall.
    private static let statsDefaultsKey = "viewerShowsStats"
    private var showsStats = UserDefaults.standard.bool(forKey: ViewerWindowController.statsDefaultsKey)
    private var statsItem: NSMenuItem?
    private var latestStats: StreamStats?
    /// Adresse der Gegenstelle für das Protokoll, etwa «100.64.0.1:7444».
    private var peerTag: String { String(rateDefaultsKey.dropFirst("viewerRateLimit.".count)) }
    /// Tasten für die Darstellung, die nicht an den Host gehen: ctrl-alt-cmd mit Pfeil hoch/runter.
    private static let zoomModifiers: NSEvent.ModifierFlags = [.control, .option, .command]
    private var shortcutFilter = ViewerShortcutFilter()
    /// Mitteilung des Host mittig im Fenster, solange kein Bild kommt.
    private let notice = NSTextField(wrappingLabelWithString: "")
    private var noticeState = ViewerNotice() { didSet { showNotice() } }
    /// Dunkelt das stehende Bild ab, solange die Verbindung unterbrochen ist.
    private let dimView = NSView()
    private let retryButton = NSButton(title: "", target: nil, action: nil)
    /// Was der Host anbietet; `nil`, solange er nichts dazu gesagt hat (ältere Fassung).
    private var hostCapabilities: HostCapabilities?
    /// Leiste unten im Fenster: Fortschritt und Ergebnis gesendeter Dateien.
    private let transferBar = NSStackView()
    private let transferLabel = NSTextField(labelWithString: "")
    private let transferCancel = NSButton(title: "", target: nil, action: nil)
    private var transferHide: DispatchWorkItem?

    /// Ursprünglicher gemeinsamer Schlüssel (Kommandozeile). Verbindet nach einem Unterbruch nicht von selbst neu.
    public convenience init(host: String, port: UInt16, key: Data) {
        self.init(
            host: host, port: port,
            credential: PairingCredential(identity: PairingTransport.legacyIdentity, key: key),
            reconnects: false)
    }

    /// `sharesClipboard`: Dieser Mac teilt mit dieser Gegenstelle die Zwischenablage (wirkt nur, wenn der Host
    /// es ebenfalls tut). `reconnects`: Nach einem Unterbruch stellt das Fenster die Verbindung selbst wieder her.
    public init(
        host: String, port: UInt16, credential: PairingCredential, peerName: String? = nil,
        sharesClipboard: Bool = false, reconnects: Bool = true
    ) {
        makeReceiver = {
            StreamReceiver(host: host, port: port, credential: credential, sharesClipboard: sharesClipboard)
        }
        receiver = makeReceiver()
        self.reconnects = reconnects
        title = peerName.map { "RemoteViewer – \($0) (\(host):\(port))" } ?? "RemoteViewer – \(host):\(port)"
        zoomDefaultsKey = "viewerZoom.\(host):\(port)"
        rateDefaultsKey = "viewerRateLimit.\(host):\(port)"
        // Ohne gemerkten Wert liefert `integer` 0, also «unbegrenzt»; ein unbekannter Wert zählt ebenso.
        rateLimit = RateLimit(rawValue: UInt8(clamping: UserDefaults.standard.integer(forKey: rateDefaultsKey))) ?? .unlimited
    }

    /// Öffnet das Fenster und baut die Verbindung auf. Ein zweiter Aufruf holt das Fenster nur nach vorn.
    public func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            NSApp.activate()
            return
        }
        let window = NSWindow(
            contentRect: videoView.frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = title
        window.contentView = videoView
        window.collectionBehavior.insert(.fullScreenPrimary)
        addZoomControl(to: window)
        addRateControl(to: window)
        addShortcutControl(to: window)
        // Zuletzt eingehängt steht am weitesten links: Die Zahlen sollen nicht zwischen den Auswahlen stehen.
        addStatsLabel(to: window)
        MeasurementLog.shared.setEnabled(showsStats)
        videoView.onViewportChange = { [weak self] in self?.syncZoomControl() }
        videoView.onZoomStep = { [weak self] larger in self?.stepZoom(larger: larger) }
        addDimView()
        addNotice()
        addTransferBar()
        videoView.onFileDrag = { [weak self] in self?.acceptsFiles() ?? false }
        videoView.onFileDrop = { [weak self] urls in self?.receiver.sendFiles(urls) }
        // Das Fenster gehört diesem Objekt; AppKit soll es beim Schliessen nicht selbst freigeben.
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.makeFirstResponder(videoView)
        window.center()
        window.makeKeyAndOrderFront(nil)
        // Auch ohne Vordergrund sichtbar vorn: activate() ist für eine Menüleisten-App nur eine Bitte.
        window.orderFrontRegardless()
        self.window = window
        NSApp.activate()

        // Während eines Unterbruchs gehen keine Eingaben hinaus: Sie würden sich nicht aufstauen, aber auch
        // nichts bewirken, und nach dem Wiederverbinden soll nichts nachgeholt werden.
        videoView.onInput = { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, !self.interrupted else { return }
                guard self.heldButtons.shouldSend(event) else { return }
                self.receiver.send(event)
            }
        }
        // Ein lokaler Monitor sieht auch Tasten, die AppKit sonst verschluckt (z. B. keyUp bei gehaltenem Cmd).
        // Solange das Fenster aktiv ist, gehen alle Tasten an den Host. Systemkürzel wie Cmd-Tab
        // fängt macOS vorher ab; die erreichen den Host nicht.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let type = event.type
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            let handled = MainActor.assumeIsolated {
                self?.forwardKey(type: type, keyCode: keyCode, flags: flags) ?? false
            }
            return handled ? nil : event
        }
        // Einmal pro Sekunde: Messwerte in den Fenstertitel und Zustand des Dekoders ins Terminal.
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportStatus() }
        }
        viewerLog("Connecting to \(title) …")
        connect()
    }

    // MARK: - Verbindung

    /// Verdrahtet den aktuellen Empfänger mit dem Fenster und baut die Verbindung auf.
    private func connect() {
        generation += 1
        let generation = generation
        attemptAnswered = false
        /// Führt `body` auf dem Hauptthread aus – aber nur, solange diese Verbindung noch die aktuelle ist.
        let deliver: @Sendable (@escaping @MainActor @Sendable (ViewerWindowController) -> Void) -> Void = { [weak self] body in
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                body(self)
            }
        }
        receiver.onFormat = { dimensions in
            deliver { $0.apply(dimensions) }
        }
        receiver.onSample = { sampleBuffer in
            // Der Puffer wird nach der Übergabe vom Empfänger nicht mehr angefasst.
            nonisolated(unsafe) let sampleBuffer = sampleBuffer
            deliver { $0.show(sampleBuffer) }
        }
        receiver.onWaiting = { reason in
            // Kein Ende: Sobald wieder Bilder kommen, überschreibt die Statuszeile den Titel von selbst.
            deliver {
                $0.window?.title = "RemoteViewer – \(reason)"
                viewerLog(reason)
            }
        }
        receiver.onHostStatus = { status in
            deliver {
                $0.attemptAnswered = true
                // Während der Rückfrage am Host läuft noch keine Überwachung der Verbindung: Fällt das Netz
                // jetzt erneut aus, hinge der Neuversuch sonst ohne Ende.
                if status == .awaitingConfirmation, $0.interrupted {
                    $0.limitAttempt(to: ReconnectPolicy.confirmationTimeout, onlyIfUnanswered: false)
                }
                $0.noticeState.hostStatus(status)
                $0.window?.title = "RemoteViewer – \(status.viewerMessage)"
                viewerLog(status.viewerMessage)
            }
        }
        receiver.onCapabilities = { capabilities in
            deliver {
                $0.attemptAnswered = true
                $0.hostCapabilities = capabilities
                // Ein älterer Host kennt keine Obergrenze: Dann gibt es nichts zu wählen.
                $0.rateAccessory.isHidden = !capabilities.contains(.rateLimit)
            }
        }
        receiver.onStats = { stats in
            deliver { $0.showStats(stats) }
        }
        receiver.onFileEvent = { event in
            deliver { $0.showTransfer(event) }
        }
        receiver.onEnd = { end, reason in
            deliver { $0.connectionEnded(end, reason: reason) }
        }
        receiver.start()
        receiver.setClipboardActive(window?.isKeyWindow ?? false)
        // Jede Verbindung beginnt am Host ohne Grenze; die gemerkte Wahl geht hinaus, sobald er sie ankündigt.
        receiver.setRateLimit(rateLimit)
    }

    /// Die Verbindung – die erste oder ein Neuversuch – ist zu Ende: neu versuchen, aufgeben oder stehen bleiben.
    private func connectionEnded(_ end: ConnectionEnd, reason: String) {
        attemptTimeout?.cancel()
        attemptTimeout = nil
        // Was an der Verbindung hing, ist weg; der Host hat beim Ende alles losgelassen.
        hideTransfer()
        showStats(nil)
        hostCapabilities = nil
        pressedKeys = []
        heldButtons.reset()
        shortcutFilter.reset()
        viewerLog(reason)
        switch reconnects ? policy.connectionEnded(end, at: .now) : .stop {
        case .retry(let delay):
            interrupted = true
            noticeState.interrupted()
            window?.title = "\(title) – \(noticeState.text ?? reason)"
            viewerLog("Reconnecting in \(delay)")
            let work = DispatchWorkItem { [weak self] in self?.reconnect() }
            retryWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.seconds(delay), execute: work)
        case .giveUp:
            interrupted = true
            noticeState.gaveUp()
            window?.title = "\(title) – \(noticeState.text ?? reason)"
            viewerLog("Giving up reconnecting")
        case .stop:
            ended = true
            noticeState.connectionEnded(reason: reason)
            window?.title = "RemoteViewer – \(reason)"
        }
    }

    /// Ersetzt den Empfänger durch einen neuen und verbindet. Das Fenster und das letzte Bild bleiben.
    private func reconnect() {
        retryWork = nil
        guard !ended, window != nil else { return }
        receiver.cancel()
        receiver = makeReceiver()
        flushBeforeNextPicture = true
        viewerLog("Reconnecting to \(title) …")
        connect()
        // Über Tailscale meldet das System einen unerreichbaren Host nicht von selbst: Antwortet er nicht
        // innert der Frist, gilt der Versuch als gescheitert.
        limitAttempt(to: ReconnectPolicy.connectTimeout, onlyIfUnanswered: true)
    }

    /// Bricht den laufenden Neuversuch nach `duration` ab, falls bis dahin kein Bild da ist.
    /// `onlyIfUnanswered`: nur, wenn der Host bis dahin gar nichts von sich hören liess.
    private func limitAttempt(to duration: Duration, onlyIfUnanswered: Bool) {
        attemptTimeout?.cancel()
        let generation = generation
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.generation == generation, self.interrupted, !self.ended,
                  !(onlyIfUnanswered && self.attemptAnswered)
            else { return }
            self.receiver.cancel()
            // Was dieser Versuch noch melden könnte, zählt nicht mehr.
            self.generation += 1
            self.connectionEnded(.lost, reason: "No answer from the host, attempt abandoned")
        }
        attemptTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seconds(duration), execute: timeout)
    }

    /// «Erneut verbinden» nach dem Aufgeben: eine neue Folge von Versuchen, der erste sofort.
    @objc private func retryRequested() {
        guard !ended, noticeState.offersRetry else { return }
        policy.retryRequested(at: .now)
        noticeState.interrupted()
        window?.title = "\(title) – \(noticeState.text ?? "")"
        window?.makeFirstResponder(videoView)
        reconnect()
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private func reportStatus() {
        guard !ended, !interrupted else { return }
        let stats = receiver.takeStats()
        let renderer = videoView.displayLayer.sampleBufferRenderer
        let kilobits = stats.bytes * 8 / 1000
        // Solange nichts ankommt, bleibt eine Wartemeldung im Titel stehen.
        if stats.frames > 0 || dimensions != nil {
            let line = localized("\(stats.frames) frames/s received, \(enqueuedFrames) passed to decoder, \(kilobits) kbit/s")
            window?.title = "\(title) – \(line)"
        }
        // Das Protokoll bleibt englisch, unabhängig von der Sprache des Fensters.
        var status = "\(stats.frames) frames/s received, \(enqueuedFrames) passed to decoder, \(kilobits) kbit/s"
        enqueuedFrames = 0
        if dimensions == nil { status += " | no video format received yet" }
        if renderer.status == .failed {
            status += " | decoder failed: \(renderer.error.map { String(describing: $0) } ?? "unknown")"
        }
        if waitingForKeyframe { status += " | waiting for keyframe" }
        // Was der Host im selben Augenblick misst, in dieselbe Zeile: So lässt sich ein Verlauf auswerten.
        if let latestStats { status += " | host \(latestStats.summary) | limit \(rateLimit.maxBitRate / 1000)" }
        // Sind mehrere Fenster offen, schreiben alle in dasselbe Protokoll: Die Gegenstelle gehört in die Zeile.
        status += " | peer \(peerTag)"
        viewerLog(status)
    }

    // MARK: - Mitteilung des Host

    private func addDimView() {
        dimView.wantsLayer = true
        dimView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        dimView.isHidden = true
        dimView.translatesAutoresizingMaskIntoConstraints = false
        videoView.addSubview(dimView)
        NSLayoutConstraint.activate([
            dimView.leadingAnchor.constraint(equalTo: videoView.leadingAnchor),
            dimView.trailingAnchor.constraint(equalTo: videoView.trailingAnchor),
            dimView.topAnchor.constraint(equalTo: videoView.topAnchor),
            dimView.bottomAnchor.constraint(equalTo: videoView.bottomAnchor),
        ])
    }

    private func addNotice() {
        notice.font = .systemFont(ofSize: 17, weight: .medium)
        notice.textColor = .white
        notice.alignment = .center
        notice.isHidden = true
        notice.translatesAutoresizingMaskIntoConstraints = false
        videoView.addSubview(notice)
        NSLayoutConstraint.activate([
            notice.centerXAnchor.constraint(equalTo: videoView.centerXAnchor),
            notice.centerYAnchor.constraint(equalTo: videoView.centerYAnchor),
            notice.widthAnchor.constraint(lessThanOrEqualTo: videoView.widthAnchor, multiplier: 0.8),
        ])
        retryButton.title = localized("Reconnect")
        retryButton.bezelStyle = .rounded
        retryButton.target = self
        retryButton.action = #selector(retryRequested)
        // Der Fokus bleibt beim Bild, sonst gingen Tasten nicht mehr an den Host.
        retryButton.refusesFirstResponder = true
        retryButton.isHidden = true
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        videoView.addSubview(retryButton)
        NSLayoutConstraint.activate([
            retryButton.centerXAnchor.constraint(equalTo: videoView.centerXAnchor),
            retryButton.topAnchor.constraint(equalTo: notice.bottomAnchor, constant: 14),
        ])
    }

    private func showNotice() {
        notice.stringValue = noticeState.text ?? ""
        notice.isHidden = noticeState.text == nil
        dimView.isHidden = !noticeState.dimsPicture
        retryButton.isHidden = !noticeState.offersRetry
    }

    // MARK: - Dateien senden

    private func addTransferBar() {
        transferLabel.textColor = .white
        transferLabel.lineBreakMode = .byTruncatingMiddle
        transferLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        transferCancel.title = FileTransferText.cancel
        transferCancel.bezelStyle = .rounded
        transferCancel.controlSize = .small
        transferCancel.target = self
        transferCancel.action = #selector(cancelTransfer)
        // Der Fokus bleibt beim Bild, sonst gingen Tasten nicht mehr an den Host.
        transferCancel.refusesFirstResponder = true
        transferBar.orientation = .horizontal
        transferBar.spacing = 12
        transferBar.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        transferBar.addArrangedSubview(transferLabel)
        transferBar.addArrangedSubview(transferCancel)
        transferBar.wantsLayer = true
        transferBar.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        transferBar.layer?.cornerRadius = 8
        transferBar.isHidden = true
        transferBar.translatesAutoresizingMaskIntoConstraints = false
        videoView.addSubview(transferBar)
        NSLayoutConstraint.activate([
            transferBar.centerXAnchor.constraint(equalTo: videoView.centerXAnchor),
            transferBar.bottomAnchor.constraint(equalTo: videoView.bottomAnchor, constant: -16),
            transferBar.widthAnchor.constraint(lessThanOrEqualTo: videoView.widthAnchor, multiplier: 0.9),
        ])
    }

    /// Beim Hineinziehen: Geht es nicht, steht in der Leiste, warum.
    private func acceptsFiles() -> Bool {
        if ended || interrupted || dimensions == nil {
            showTransfer(text: FileTransferText.notConnected, running: false)
        } else if let hostCapabilities {
            if hostCapabilities.contains(.fileTransfer) { return true }
            showTransfer(text: FileTransferText.notAllowed, running: false)
        } else {
            showTransfer(text: FileTransferText.unsupported, running: false)
        }
        return false
    }

    private func showTransfer(_ event: FileUploader.Event) {
        guard !ended else { return }
        var running = false
        if case .progress = event { running = true }
        let text = FileTransferText.text(for: event)
        if !running { viewerLog(text) }
        showTransfer(text: text, running: running)
    }

    /// `running`: Eine Datei ist unterwegs – dann bleibt die Leiste stehen und bietet den Abbruch an.
    private func showTransfer(text: String, running: Bool) {
        transferHide?.cancel()
        transferHide = nil
        transferLabel.stringValue = text
        transferCancel.isHidden = !running
        transferBar.isHidden = false
        guard !running else { return }
        let hide = DispatchWorkItem { [weak self] in self?.hideTransfer() }
        transferHide = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: hide)
    }

    private func hideTransfer() {
        transferHide?.cancel()
        transferHide = nil
        transferBar.isHidden = true
    }

    @objc private func cancelTransfer() {
        receiver.cancelFiles()
    }

    // MARK: - Darstellung

    private func addZoomControl(to window: NSWindow) {
        zoomPopup.addItem(withTitle: localized("Fit"))
        for step in Viewport.zoomSteps {
            zoomPopup.addItem(withTitle: "\(Int((step * 100).rounded())) %")
        }
        zoomPopup.controlSize = .small
        zoomPopup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        zoomPopup.toolTip = localized(
            "Display of the remote screen. Zoom: the visible area follows the mouse pointer at the edge. Also via ctrl-alt-cmd-arrow up/down or two-finger zoom; Option + scrolling pans.")
        // Der Fokus bleibt beim Bild, sonst gingen Tasten nicht mehr an den Host.
        zoomPopup.refusesFirstResponder = true
        zoomPopup.target = self
        zoomPopup.action = #selector(zoomSelected(_:))
        zoomPopup.sizeToFit()
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = zoomPopup
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)
    }

    private func addRateControl(to window: NSWindow) {
        for limit in RateLimit.allCases {
            ratePopup.addItem(withTitle: limit.label)
        }
        // Kein Eintrag der Auswahl, sondern ein Schalter: Er bleibt nie gewählt stehen.
        ratePopup.menu?.addItem(.separator())
        let item = NSMenuItem(title: localized("Show measurements"), action: nil, keyEquivalent: "")
        item.state = showsStats ? .on : .off
        ratePopup.menu?.addItem(item)
        statsItem = item
        ratePopup.selectItem(at: RateLimit.allCases.firstIndex(of: rateLimit) ?? 0)
        ratePopup.controlSize = .small
        ratePopup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        ratePopup.toolTip = localized(
            "Upper limit for the data rate of the picture. The other Mac stays below it even if the connection could carry more. Remembered per peer.")
        // Der Fokus bleibt beim Bild, sonst gingen Tasten nicht mehr an den Host.
        ratePopup.refusesFirstResponder = true
        ratePopup.target = self
        ratePopup.action = #selector(rateSelected(_:))
        ratePopup.sizeToFit()
        rateAccessory.view = ratePopup
        rateAccessory.layoutAttribute = .trailing
        rateAccessory.isHidden = true
        window.addTitlebarAccessoryViewController(rateAccessory)
    }

    private static func label(for shortcut: RemoteShortcut) -> String {
        switch shortcut {
        case .appSwitcher: localized("Switch app (⌘⇥)")
        case .spotlight: localized("Spotlight (⌘Space)")
        case .missionControl: localized("Mission Control (⌃↑)")
        case .desktopLeft: localized("Desktop to the left (⌃←)")
        case .desktopRight: localized("Desktop to the right (⌃→)")
        }
    }

    private func addShortcutControl(to window: NSWindow) {
        // Bei einem Aufklappmenü ist der erste Eintrag die Beschriftung des Knopfs.
        shortcutPopup.addItem(withTitle: localized("Send keys"))
        for shortcut in RemoteShortcut.allCases {
            shortcutPopup.addItem(withTitle: Self.label(for: shortcut))
        }
        shortcutPopup.controlSize = .small
        shortcutPopup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        shortcutPopup.toolTip = localized(
            "Sends a shortcut to the other Mac that this Mac would otherwise handle itself. What it does there depends on the keyboard shortcuts set on the other Mac.")
        shortcutPopup.refusesFirstResponder = true
        shortcutPopup.target = self
        shortcutPopup.action = #selector(shortcutSelected(_:))
        shortcutPopup.sizeToFit()
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = shortcutPopup
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)
    }

    @objc private func shortcutSelected(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem - 1
        window?.makeFirstResponder(videoView)
        guard RemoteShortcut.allCases.indices.contains(index), !interrupted, !ended else { return }
        let shortcut = RemoteShortcut.allCases[index]
        for event in shortcut.events {
            receiver.send(event)
        }
        viewerLog("Shortcut sent: \(shortcut)")
    }

    private func addStatsLabel(to window: NSWindow) {
        statsLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        statsLabel.textColor = .secondaryLabelColor
        statsLabel.toolTip = localized(
            "Measured by the other Mac: data rate of the picture it produced / data rate it is set to, pictures per second, how far this window lags behind. ⏸ means it is holding pictures back until the line has caught up.")
        // Die Leiste richtet ihre Teile oben aus. Damit die Zeile auf der Höhe der Auswahlen sitzt, steckt sie
        // mittig in einem Rahmen von deren Höhe.
        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: ratePopup.frame.height))
        holder.addSubview(statsLabel)
        NSLayoutConstraint.activate([
            statsLabel.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            statsLabel.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
        ])
        statsAccessory.view = holder
        statsAccessory.layoutAttribute = .trailing
        statsAccessory.isHidden = true
        window.addTitlebarAccessoryViewController(statsAccessory)
    }

    /// Zeigt die jüngsten Messwerte; `nil` räumt die Anzeige ab (Verbindung weg).
    private func showStats(_ stats: StreamStats?) {
        latestStats = stats
        guard showsStats, let stats else {
            statsAccessory.isHidden = true
            return
        }
        statsLabel.stringValue = stats.summary
        // Breite nur ändern, wenn nötig: Sonst rutschen die Auswahlen daneben jede Sekunde.
        let width = (statsLabel.intrinsicContentSize.width + 10).rounded(.up)
        let holder = statsAccessory.view
        if abs(holder.frame.width - width) > 0.5 {
            holder.setFrameSize(NSSize(width: width, height: holder.frame.height))
        }
        statsAccessory.isHidden = false
    }

    private func toggleStats() {
        showsStats.toggle()
        UserDefaults.standard.set(showsStats, forKey: Self.statsDefaultsKey)
        MeasurementLog.shared.setEnabled(showsStats)
        statsItem?.state = showsStats ? .on : .off
        showStats(latestStats)
    }

    @objc private func rateSelected(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard RateLimit.allCases.indices.contains(index) else {
            // Der Schalter für die Messwerte: umschalten und die Auswahl auf die geltende Stufe zurückstellen.
            sender.selectItem(at: RateLimit.allCases.firstIndex(of: rateLimit) ?? 0)
            if sender.item(at: index) === statsItem { toggleStats() }
            window?.makeFirstResponder(videoView)
            return
        }
        rateLimit = RateLimit.allCases[index]
        UserDefaults.standard.set(Int(rateLimit.rawValue), forKey: rateDefaultsKey)
        receiver.setRateLimit(rateLimit)
        viewerLog("Rate limit chosen: \(rateLimit.maxBitRate / 1000) kbit/s")
        window?.makeFirstResponder(videoView)
    }

    @objc private func zoomSelected(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        setZoom(index <= 0 ? nil : Viewport.zoomSteps[index - 1])
        window?.makeFirstResponder(videoView)
    }

    private func setZoom(_ zoom: Double?) {
        videoView.setZoom(zoom)
        zoomChanged()
    }

    private func stepZoom(larger: Bool) {
        videoView.stepZoom(larger: larger)
        zoomChanged()
    }

    private func zoomChanged() {
        // 0 steht für «einpassen».
        UserDefaults.standard.set(videoView.viewport.zoom ?? 0, forKey: zoomDefaultsKey)
        sizeWindowForZoom(initial: false)
    }

    private func syncZoomControl() {
        let index = videoView.viewport.zoom.flatMap { zoom in
            Viewport.zoomSteps.firstIndex { abs($0 - zoom) < 0.001 }.map { $0 + 1 }
        } ?? 0
        if zoomPopup.indexOfSelectedItem != index {
            zoomPopup.selectItem(at: index)
        }
    }

    /// Passt Fenstergrösse und Seitenverhältnis an die Darstellung an.
    private func sizeWindowForZoom(initial: Bool) {
        guard let window, let dimensions else { return }
        let pixels = NSSize(width: Int(dimensions.width), height: Int(dimensions.height))
        let zoom = videoView.viewport.zoom
        if zoom == nil {
            window.contentAspectRatio = pixels
        } else {
            // Frei veränderbar: Das Fenster zeigt einen Ausschnitt.
            window.contentResizeIncrements = NSSize(width: 1, height: 1)
        }
        guard !window.styleMask.contains(.fullScreen) else { return }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame.size ?? pixels
        let limit = NSSize(width: visible.width * 0.92, height: visible.height * 0.9)
        var size: NSSize
        if let zoom {
            // So gross wie das vergrösserte Bild, höchstens so gross wie der Bildschirm.
            size = NSSize(width: min(pixels.width * zoom, limit.width), height: min(pixels.height * zoom, limit.height))
        } else if initial {
            // Start in halber Pixelgrösse, aber nie grösser als der sichtbare Bildschirm.
            size = NSSize(width: pixels.width / 2, height: pixels.height / 2)
            let fit = min(1, limit.width / size.width, limit.height / size.height)
            size = NSSize(width: size.width * fit, height: size.height * fit)
        } else {
            // Zurück zum Einpassen: Breite behalten, Höhe nach Seitenverhältnis.
            let width = window.contentLayoutRect.width
            size = NSSize(width: width, height: width * pixels.height / pixels.width)
        }
        window.setContentSize(size)
        if initial || zoom != nil {
            window.center()
        }
    }

    private func forwardKey(type: NSEvent.EventType, keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        guard window?.isKeyWindow == true else { return false }
        // Während eines Unterbruchs gehen Tasten weder an den Host noch an diesen Mac.
        guard !interrupted else { return true }
        // Darstellung umschalten: bleibt beim Viewer, geht nicht an den Host.
        if type != .flagsChanged {
            switch shortcutFilter.decide(
                isDown: type == .keyDown, keyCode: keyCode,
                shortcutModifiersHeld: flags.isSuperset(of: Self.zoomModifiers), heldAtHost: pressedKeys) {
            case .forward: break
            case .zoom(let larger):
                stepZoom(larger: larger)
                return true
            case .swallow:
                return true
            }
        }
        let isDown: Bool
        switch type {
        case .keyDown: isDown = true
        case .keyUp: isDown = false
        case .flagsChanged:
            guard let mask = Self.modifierMasks[keyCode] else { return false }
            // Bit gelöscht → sicher losgelassen. Bit gesetzt → gedrückt, ausser die Taste war es schon
            // (dann wurde sie losgelassen, während ihr Gegenstück links/rechts noch gehalten ist).
            isDown = flags.contains(mask) && !pressedKeys.contains(keyCode)
        default: return false
        }
        if isDown { pressedKeys.insert(keyCode) } else { pressedKeys.remove(keyCode) }
        let deviceIndependent = flags.intersection(.deviceIndependentFlagsMask)
        receiver.send(.key(keyCode: keyCode, isDown: isDown, modifierFlags: UInt64(deviceIndependent.rawValue)))
        return true
    }

    /// Verliert das Fenster den Fokus, kommen die keyUp-Ereignisse nicht mehr hier an: alles loslassen.
    public func windowDidBecomeKey(_ notification: Notification) {
        receiver.setClipboardActive(true)
    }

    public func windowDidResignKey(_ notification: Notification) {
        receiver.setClipboardActive(false)
        for keyCode in pressedKeys {
            receiver.send(.key(keyCode: keyCode, isDown: false, modifierFlags: 0))
        }
        pressedKeys = []
        // Auch Maustasten: Sonst zöge der Host weiter, wenn der Fokus mitten im Ziehen verloren geht.
        for event in heldButtons.releaseAll() {
            receiver.send(event)
        }
        shortcutFilter.reset()
    }

    public func windowWillClose(_ notification: Notification) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        statsTimer?.invalidate()
        statsTimer = nil
        retryWork?.cancel()
        retryWork = nil
        attemptTimeout?.cancel()
        attemptTimeout = nil
        ended = true
        videoView.onInput = nil
        // Trennen lässt den Host alles loslassen, was noch gedrückt war.
        receiver.cancel()
        videoView.displayLayer.sampleBufferRenderer.flush()
        onClose?()
    }

    private func apply(_ newDimensions: CMVideoDimensions) {
        guard let window, !ended else { return }
        // Der Host schickt Bild – zum ersten Mal oder wieder: Eine Folge von Neuversuchen ist damit zu Ende.
        attemptAnswered = true
        policy.pictureStarted()
        if interrupted {
            interrupted = false
            viewerLog("Picture is back")
        }
        if flushBeforeNextPicture {
            flushBeforeNextPicture = false
            videoView.displayLayer.sampleBufferRenderer.flush()
            waitingForKeyframe = false
            keyframeRequests.reset()
            lastRendererError = nil
        }
        noticeState.pictureStarted()
        guard dimensions?.width != newDimensions.width || dimensions?.height != newDimensions.height else { return }
        dimensions = newDimensions
        viewerLog("Video format received: \(newDimensions.width)×\(newDimensions.height) px")
        videoView.setVideoSize(CGSize(width: Int(newDimensions.width), height: Int(newDimensions.height)))
        // Zuletzt für diese Gegenstelle gewählte Darstellung; ohne Angabe: einpassen.
        let stored = UserDefaults.standard.double(forKey: zoomDefaultsKey)
        videoView.setZoom(Viewport.zoomSteps.first { abs($0 - stored) < 0.001 })
        _ = window
        sizeWindowForZoom(initial: true)
    }

    private func show(_ sampleBuffer: CMSampleBuffer) {
        let renderer = videoView.displayLayer.sampleBufferRenderer
        let isKeyframe = !Self.isNotSync(sampleBuffer)
        if renderer.status == .failed {
            let description = renderer.error.map { String(describing: $0) } ?? "unknown"
            if description != lastRendererError {
                lastRendererError = description
                viewerLog("Decoder reports an error: \(description)")
            }
            // Leeren und auf das nächste Schlüsselbild warten.
            renderer.flush()
            waitingForKeyframe = true
        }
        if waitingForKeyframe {
            guard isKeyframe else {
                // Von selbst käme es erst nach Minuten: den Host darum bitten, und wieder, falls es ausbleibt.
                if keyframeRequests.allow(at: ProcessInfo.processInfo.systemUptime) {
                    receiver.requestKeyframe()
                    viewerLog("Asked the host for a keyframe")
                }
                return
            }
            waitingForKeyframe = false
            keyframeRequests.reset()
        }
        renderer.enqueue(sampleBuffer)
        enqueuedFrames += 1
    }

    private static func isNotSync(_ sampleBuffer: CMSampleBuffer) -> Bool {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[CFString: Any]]
        return attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
    }
}

func viewerLog(_ message: String) {
    FileHandle.standardError.write(Data("[viewer] \(message)\n".utf8))
    MeasurementLog.shared.append(message)
}
