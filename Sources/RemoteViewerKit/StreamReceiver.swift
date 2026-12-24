import CoreMedia
import Foundation
import Network
import RemoteCore

/// Empfängt den Strom des Hosts und baut daraus dekodierbare `CMSampleBuffer`.
/// Zustand wird nur auf `queue` angefasst; die Callbacks laufen ebenfalls dort.
public final class StreamReceiver: @unchecked Sendable {
    public struct Stats: Sendable {
        public var frames = 0
        public var keyframes = 0
        public var bytes = 0
        /// Empfangene Lebenszeichen des Host.
        public var heartbeats = 0
        /// Grösster Abstand zwischen zwei Empfängen, die in diesen Zeitraum fielen.
        public var longestGap: Duration = .zero
        /// Zeit seit dem letzten Empfang, gemessen beim Ablesen; `nil`, solange noch nichts angekommen ist.
        public var quietFor: Duration?
    }

    private let queue = DispatchQueue(label: "net.funkwelt.remoteapp.viewer")
    private let connection: NWConnection
    private var decoder = FrameDecoder()
    private var format: CMVideoFormatDescription?
    private var stats = Stats()
    /// Zeitpunkt des letzten Empfangs, gleich welcher Art.
    private var lastReceived: ContinuousClock.Instant?
    /// Wertet Stille als Unterbruch, sobald der Host ein Lebenszeichen angekündigt hat.
    private var liveness = LivenessMonitor()
    private var livenessTimer: DispatchSourceTimer?
    /// Das Ende ist gemeldet. Was das System danach noch über die Verbindung sagt, zählt nicht ein zweites Mal.
    private var ended = false

    public var onFormat: (@Sendable (CMVideoDimensions) -> Void)?
    public var onSample: (@Sendable (CMSampleBuffer) -> Void)?
    /// Endgültiges Ende dieser Verbindung, genau einmal: die Art des Endes (für die Frage «neu versuchen?»)
    /// und der Text dazu.
    public var onEnd: (@Sendable (ConnectionEnd, String) -> Void)?
    /// Vorübergehender Wartezustand (z. B. Netz weg); die Verbindung kann von selbst wieder zustande kommen.
    public var onWaiting: (@Sendable (String) -> Void)?
    /// Der Host teilt mit, warum (noch) kein Bild kommt.
    public var onHostStatus: (@Sendable (HostStatus) -> Void)?
    /// Der Host sagt, was er dieser Gegenstelle über Bild und Eingabe hinaus anbietet. Bleibt die Mitteilung
    /// aus, ist der Host eine ältere Fassung.
    public var onCapabilities: (@Sendable (HostCapabilities) -> Void)?
    /// Messwerte des Hosts zum laufenden Bild, etwa einmal je Sekunde; nur von Hosts, die sie anbieten.
    public var onStats: (@Sendable (StreamStats) -> Void)?
    /// Fortschritt und Ergebnis gesendeter Dateien.
    public var onFileEvent: (@Sendable (FileUploader.Event) -> Void)?
    /// Was das System über den Zustand der Verbindung meldet (Pfad, Tragfähigkeit) – nur zum Messen und
    /// Protokollieren, englisch wie alle Protokollzeilen.
    public var onDiagnostic: (@Sendable (String) -> Void)?
    private var capabilities: HostCapabilities = []
    /// Gewählte Obergrenze für die Datenrate; geht an den Host, sobald er sagt, dass er sie beachtet.
    private var rateLimit = RateLimit.unlimited
    /// Dateien lesen läuft neben der Sitzung: Liegt die Quelle auf einem trägen Netzlaufwerk, dürfen weder Bild
    /// noch Eingabe noch der Abbruch hängen bleiben. `uploader` wird nur auf dieser Queue benutzt.
    private let fileQueue = DispatchQueue(label: "net.funkwelt.remoteapp.viewer.files")
    private let uploader: FileUploader
    /// Teilt dieser Mac mit dem Host die Zwischenablage? Der Abgleich beginnt erst, wenn auch der Host es anbietet.
    private let sharesClipboard: Bool
    private var clipboard: ClipboardBridge?
    /// Hat das Viewer-Fenster den Fokus? Nur dann geht die Zwischenablage hinaus und wird Empfangenes übernommen.
    private var clipboardActive = false
    /// Nach dem Ende der Verbindung beginnt kein Abgleich mehr, auch wenn noch ein Rahmen nachkommt.
    private var extrasEnded = false
    /// Letzte Absage des Host; erklärt das folgende Ende der Verbindung.
    private var dismissal: HostStatus?

    private let credential: PairingCredential
    /// Wahr, sobald der Host das erste Bildformat geschickt hat – ab dann sind Eingaben zugelassen.
    private var streamStarted = false

    /// Ursprünglicher gemeinsamer Schlüssel (Kommandozeile).
    public convenience init(host: String, port: UInt16, key: Data) {
        self.init(
            host: host, port: port,
            credential: PairingCredential(identity: PairingTransport.legacyIdentity, key: key))
    }

    public init(host: String, port: UInt16, credential: PairingCredential, sharesClipboard: Bool = false) {
        self.credential = credential
        self.sharesClipboard = sharesClipboard
        connection = NWConnection(
            host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 7444,
            using: PairingTransport.parameters(credentials: [credential]))
        let connection = connection
        let fileQueue = fileQueue
        uploader = FileUploader { frame, done in
            nonisolated(unsafe) let done = done
            connection.send(content: frame.encoded(), completion: .contentProcessed { error in
                // Nach einem Fehler endet die Verbindung ohnehin.
                if error == nil { fileQueue.async { done() } }
            })
        }
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.sendPeerProof()
            case .waiting(let error): self?.onWaiting?(localized("Host not reachable, waiting: \(String(describing: error))"))
            case .failed(let error):
                // Hat der Host vorher abgesagt, erklärt die Absage das Ende, nicht der Fehler danach.
                if let self, let dismissal = self.dismissal {
                    self.finish(.dismissed(dismissal), dismissal.viewerMessage)
                } else {
                    self?.finish(.lost, localized(
                        "Connection lost (wrong pairing key, or this peer may not control the Mac): \(String(describing: error))"))
                }
            default: break
            }
        }
        connection.viabilityUpdateHandler = { [weak self] viable in
            self?.onDiagnostic?("viable=\(viable)")
        }
        connection.betterPathUpdateHandler = { [weak self] better in
            self?.onDiagnostic?("betterPath=\(better)")
        }
        connection.pathUpdateHandler = { [weak self] path in
            let interfaces = path.availableInterfaces.map(\.name).joined(separator: ",")
            self?.onDiagnostic?("path=\(path.status) interfaces=\(interfaces)")
        }
        connection.start(queue: queue)
        receive()
    }

    /// Beendet die Verbindung; danach kommen keine Callbacks mehr, die etwas bewirken sollen.
    public func cancel() {
        queue.async {
            self.onFormat = nil
            self.onSample = nil
            self.onEnd = nil
            self.onWaiting = nil
            self.onHostStatus = nil
            self.onCapabilities = nil
            self.onFileEvent = nil
            self.onDiagnostic = nil
            self.stopLivenessTimer()
            self.endUploads()
            self.connection.cancel()
        }
    }

    /// Sagt einem Host, der das versteht, welche Gegenstelle hier verbindet – als erster Rahmen überhaupt.
    /// Ältere Hosts handeln das im Handshake nicht aus und bekommen den Rahmen nicht (er würde sie trennen).
    private func sendPeerProof() {
        guard PairingTransport.supportsPeerProof(connection),
              let secret = PairingTransport.sessionSecret(of: connection)
        else { return }
        let proof = PeerProof(credential: credential, sessionSecret: secret)
        let data = Frame(type: .peerProof, payload: proof.encoded()).encoded()
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    /// Eingaben gehen erst hinaus, wenn der Host Bild schickt. Vorher würden sie den Nachweis überholen
    /// (der Host erwartet ihn als ersten Rahmen) oder sich während einer Rückfrage am Host aufstauen und
    /// nach der Bestätigung auf einen Schlag ausgeführt.
    public func send(_ event: InputEvent) {
        queue.async {
            guard self.streamStarted else { return }
            let data = Frame(type: .input, payload: event.encoded()).encoded()
            self.connection.send(content: data, completion: .contentProcessed { _ in })
        }
    }

    /// Bittet den Host um ein Schlüsselbild, weil der Decoder ohne eines nichts mehr zeigen kann. Ältere Hosts
    /// bekommen den Rahmen nie; dort bleibt nur das Warten.
    public func requestKeyframe() {
        queue.async {
            guard self.streamStarted, !self.ended, self.capabilities.contains(.keyframeRequest) else { return }
            self.connection.send(
                content: Frame(type: .keyframeRequest, payload: Data()).encoded(),
                completion: .contentProcessed { _ in })
        }
    }

    /// Wählt die Obergrenze für die Datenrate des Bildes. Ältere Hosts bekommen den Rahmen nie.
    public func setRateLimit(_ limit: RateLimit) {
        queue.async {
            guard limit != self.rateLimit else { return }
            self.rateLimit = limit
            self.sendRateLimit()
        }
    }

    private func sendRateLimit() {
        guard capabilities.contains(.rateLimit), !ended else { return }
        connection.send(
            content: Frame(type: .rateLimit, payload: rateLimit.encoded()).encoded(),
            completion: .contentProcessed { _ in })
    }

    /// Schickt Dateien an den Host, eine nach der anderen. Wirkt nur, wenn der Host Bild schickt und dieser
    /// Gegenstelle Dateien erlaubt.
    public func sendFiles(_ urls: [URL]) {
        queue.async {
            guard self.streamStarted, self.capabilities.contains(.fileTransfer) else { return }
            self.fileQueue.async {
                // Meldungen gehen über die Sitzungs-Queue hinaus, wie alle anderen Callbacks.
                self.uploader.onEvent = { [weak self] event in
                    self?.queue.async { self?.onFileEvent?(event) }
                }
                self.uploader.enqueue(urls)
            }
        }
    }

    /// Bricht die laufende Datei ab und verwirft die wartenden.
    public func cancelFiles() {
        fileQueue.async { self.uploader.cancelAll() }
    }

    /// Das Viewer-Fenster hat den Fokus bekommen oder verloren.
    public func setClipboardActive(_ active: Bool) {
        queue.async {
            self.clipboardActive = active
            self.clipboard?.setActive(active)
        }
    }

    /// Verbindung zu Ende: keine Datei und keine Zwischenablage mehr.
    private func endUploads() {
        fileQueue.async { self.uploader.connectionEnded() }
        extrasEnded = true
        clipboard?.stop()
        clipboard = nil
    }

    /// Der Host bietet die Zwischenablage an und dieser Mac will sie teilen: zusagen und mit dem Abgleich beginnen.
    private func startClipboard() {
        guard sharesClipboard, clipboard == nil, !extrasEnded else { return }
        connection.send(
            content: Frame(type: .viewerCapabilities, payload: ViewerCapabilities.clipboard.encoded()).encoded(),
            completion: .contentProcessed { _ in })
        let bridge = ClipboardBridge(sendsExisting: true, active: clipboardActive) { [weak self] payload in
            self?.queue.async {
                guard let self, self.clipboard != nil else { return }
                self.connection.send(
                    content: Frame(type: .clipboard, payload: payload).encoded(),
                    completion: .contentProcessed { _ in })
            }
        }
        clipboard = bridge
        bridge.start()
    }

    /// Liefert die Zähler seit dem letzten Aufruf und setzt sie zurück.
    public func takeStats() -> Stats {
        queue.sync {
            defer { stats = Stats() }
            stats.quietFor = lastReceived.map { ContinuousClock.now - $0 }
            return stats
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self, !self.ended else { return }
            if let data {
                let now = ContinuousClock.now
                self.liveness.received(at: now)
                if let last = self.lastReceived {
                    self.stats.longestGap = max(self.stats.longestGap, now - last)
                }
                self.lastReceived = now
                self.stats.bytes += data.count
                self.decoder.append(data)
                do {
                    while let frame = try self.decoder.next() {
                        try self.handle(frame)
                    }
                } catch {
                    self.connection.cancel()
                    self.finish(.invalidStream, localized("Invalid data stream: \(String(describing: error))"))
                    return
                }
            }
            if let dismissal = self.dismissal, error != nil || isComplete {
                self.finish(.dismissed(dismissal), dismissal.viewerMessage)
            } else if let error {
                self.finish(.lost, localized("Connection lost: \(String(describing: error))"))
            } else if isComplete {
                self.finish(.closedByHost, localized("The host closed the connection"))
            } else {
                self.receive()
            }
        }
    }

    /// Prüft jede Sekunde, ob der Host noch von sich hören lässt. Das System meldet einen Netzausfall nicht;
    /// ohne diese Prüfung stünde das Bild einfach still.
    private func startLivenessTimer() {
        guard livenessTimer == nil, !extrasEnded else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self, self.liveness.isInterrupted(at: .now) else { return }
            self.connection.cancel()
            self.finish(.interrupted, localized("Connection interrupted: the host has stopped responding"))
        }
        livenessTimer = timer
        timer.resume()
    }

    /// Meldet das Ende genau einmal und räumt auf, was an der Verbindung hing.
    private func finish(_ end: ConnectionEnd, _ reason: String) {
        guard !ended else { return }
        ended = true
        stopLivenessTimer()
        endUploads()
        onEnd?(end, reason)
    }

    private func stopLivenessTimer() {
        livenessTimer?.cancel()
        livenessTimer = nil
    }

    private func handle(_ frame: Frame) throws {
        switch frame.type {
        case .videoConfig:
            let config = try VideoConfig(decoding: frame.payload)
            let newFormat = try Self.makeFormat(parameterSets: config.parameterSets)
            format = newFormat
            streamStarted = true
            onFormat?(CMVideoFormatDescriptionGetDimensions(newFormat))
        case .videoFrame:
            let payload = try VideoFramePayload(decoding: frame.payload)
            if capabilities.contains(.deliveryReport) {
                // Sofort bestätigen, noch vor dem Dekodieren: Der Host misst daran die Leitung.
                let receipt = VideoReceipt(ptsNanoseconds: payload.ptsNanoseconds)
                connection.send(
                    content: Frame(type: .videoReceipt, payload: receipt.encoded()).encoded(),
                    completion: .contentProcessed { _ in })
            }
            stats.frames += 1
            if payload.isKeyframe { stats.keyframes += 1 }
            guard let format, let onSample else { return }
            onSample(try Self.makeSampleBuffer(payload, format: format))
        case .hostStatus:
            // Unbekannte Zustände neuerer Fassungen übergehen.
            guard let status = HostStatus(decoding: frame.payload) else { return }
            if status.isFinal { dismissal = status }
            onHostStatus?(status)
        case .hostCapabilities:
            capabilities = HostCapabilities(decoding: frame.payload)
            liveness.hostAnnounced(capabilities, at: .now)
            if liveness.isWatching { startLivenessTimer() }
            sendRateLimit()
            if capabilities.contains(.deliveryReport) {
                // Ankündigen, dass jedes Bild bestätigt wird: Der Host wartet dann nach dem ersten Bild darauf.
                connection.send(
                    content: Frame(type: .viewerCapabilities, payload: ViewerCapabilities.deliveryReport.encoded())
                        .encoded(),
                    completion: .contentProcessed { _ in })
            }
            if capabilities.contains(.statistics) {
                connection.send(
                    content: Frame(type: .viewerCapabilities, payload: ViewerCapabilities.statistics.encoded())
                        .encoded(),
                    completion: .contentProcessed { _ in })
            }
            onCapabilities?(capabilities)
            if capabilities.contains(.clipboard) { startClipboard() }
        case .clipboard:
            // Ohne laufenden Abgleich (nicht eingeschaltet, nicht angeboten) wird der Inhalt verworfen.
            clipboard?.receive(frame.payload)
        case .fileReply:
            // Unlesbare Antworten übergehen.
            if let reply = try? FileReply(decoding: frame.payload) {
                fileQueue.async { self.uploader.handle(reply) }
            }
        case .heartbeat:
            stats.heartbeats += 1
        case .streamStats:
            // Unlesbare Messwerte übergehen.
            if let values = StreamStats(decoding: frame.payload) { onStats?(values) }
        case .rateLimit, .videoReceipt, .keyframeRequest:
            break  // Laufen nur Viewer → Host.
        case .input, .peerProof, .fileStart, .fileChunk, .fileEnd, .fileCancel, .viewerCapabilities:
            break  // Laufen nur Viewer → Host.
        }
    }

    private static func makeFormat(parameterSets: [Data]) throws -> CMVideoFormatDescription {
        guard !parameterSets.isEmpty else { throw ReceiverError.formatRejected(0) }
        let pointers = parameterSets.map { set -> UnsafePointer<UInt8> in
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(set.count, 1))
            set.copyBytes(to: buffer, count: set.count)
            return UnsafePointer(buffer)
        }
        defer { pointers.forEach { $0.deallocate() } }
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
            allocator: kCFAllocatorDefault, parameterSetCount: parameterSets.count,
            parameterSetPointers: pointers, parameterSetSizes: parameterSets.map(\.count),
            nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
        guard status == noErr, let format else { throw ReceiverError.formatRejected(status) }
        return format
    }

    private static func makeSampleBuffer(_ payload: VideoFramePayload, format: CMVideoFormatDescription) throws -> CMSampleBuffer {
        let length = payload.data.count
        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &blockBuffer)
        guard status == noErr, let blockBuffer else { throw ReceiverError.sampleRejected(status) }
        status = payload.data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(
                with: bytes.baseAddress!, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: length)
        }
        guard status == noErr else { throw ReceiverError.sampleRejected(status) }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: payload.ptsNanoseconds, timescale: 1_000_000_000),
            decodeTimeStamp: .invalid)
        var sampleSize = length
        var sampleBuffer: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuffer, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sampleBuffer)
        guard status == noErr, let sampleBuffer else { throw ReceiverError.sampleRejected(status) }

        // Kein Abspieltakt: jedes Bild sofort zeigen, P-Frames als abhängig markieren.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            func set(_ key: CFString, _ value: CFBoolean) {
                CFDictionarySetValue(
                    dictionary, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(value).toOpaque())
            }
            set(kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue)
            if !payload.isKeyframe {
                set(kCMSampleAttachmentKey_NotSync, kCFBooleanTrue)
            }
        }
        return sampleBuffer
    }
}

enum ReceiverError: Error {
    case formatRejected(OSStatus)
    case sampleRejected(OSStatus)
}
