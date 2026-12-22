import CoreMedia
import Foundation
import Network
import RemoteCore
import ScreenCaptureKit
import VideoToolbox

/// Nimmt genau einen Viewer an, nimmt den Hauptbildschirm auf und schickt ihn als HEVC-Strom.
/// Sämtlicher veränderlicher Zustand wird nur auf `queue` angefasst.
public final class HostSession: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Meldungen des Hosts; vor `start()` setzen. Wird auf einer internen Queue aufgerufen.
    public var onEvent: (@Sendable (HostEvent) -> Void)?
    /// Liegt mehr als das unversendet im Socket-Puffer, werden Bilder vor dem Kodieren verworfen.
    private static let maxPendingBytes = 2 * 1024 * 1024
    private static let frameRate: Int32 = 30
    private static let bitRate = 10_000_000

    private let queue = DispatchQueue(label: "net.funkwelt.remoteapp.host")
    private let listener: NWListener
    private var connection: NWConnection?
    /// Viewer mit gültigem Schlüssel, der noch auf Nachweis oder Bestätigung wartet. Bekommt weder Bild noch Eingabe.
    private var candidate: NWConnection?
    /// Verbindung mit gültigem Schlüssel, die bei besetztem Platz noch belegen muss, dass sie dieselbe
    /// Gegenstelle ist wie der verbundene Viewer. Bekommt weder Bild noch Eingabe.
    private var challenger: NWConnection?
    private var challengerIncoming = FrameDecoder()
    private var stream: SCStream?
    private var encoder: VTCompressionSession?
    /// Rückstau-Steuerung; hält bei vollem Socket das neueste Bild zurück statt es zu verlieren.
    private var gate = BackpressureGate<PendingImage>(limit: HostSession.maxPendingBytes)
    private var needsKeyframe = true
    /// `connection` ist immer der bestätigte Viewer; Verbindungen im Handshake warten hier.
    private var slot = ViewerSlot<ObjectIdentifier>(maxPending: 4)
    private var pendingConnections: [ObjectIdentifier: NWConnection] = [:]
    private var incoming = FrameDecoder()
    private let injector = InputInjector()

    /// Dateien schreiben läuft neben der Sitzung: Ein hängender Zugriff auf die Platte (oder die Rückfrage von
    /// macOS zum Ordner «Downloads») darf weder Bild noch Eingabe aufhalten.
    private let fileQueue = DispatchQueue(label: "net.funkwelt.remoteapp.host.files")
    /// Ablage des verbundenen Viewers; wird nur auf `fileQueue` benutzt.
    private var fileSink: FileSink?
    /// Empfangene, noch nicht geschriebene Bytes. Schreibt die Platte langsamer, als das Netz liefert, wird
    /// getrennt, statt den Rückstand im Speicher wachsen zu lassen.
    private var pendingFileBytes = 0
    private static let maxPendingFileBytes = 32 * 1024 * 1024
    private let filesDirectory: URL?
    /// Teilt der Host mit dem verbundenen Viewer die Zwischenablage? Der Abgleich beginnt erst, wenn auch der
    /// Viewer sie angekündigt hat.
    private var clipboardAllowed = false
    private var clipboard: ClipboardBridge?
    /// Schickt dem verbundenen Viewer das Lebenszeichen; läuft nur während einer Sitzung.
    private var heartbeat: DispatchSourceTimer?

    private let listenHost: String
    private let peers: [HostPeer]

    /// Ursprünglicher gemeinsamer Schlüssel ohne Rückfrage (Kommandozeile).
    public convenience init(listenHost: String, port: UInt16, key: Data) throws {
        let credential = PairingCredential(identity: PairingTransport.legacyIdentity, key: key)
        try self.init(
            listenHost: listenHost, port: port,
            peers: [HostPeer(credential: credential, name: PeerDirectory.legacyName, requiresConfirmation: false)])
    }

    /// `listenHost` ist eine konkrete IPv4-Adresse (Loopback oder Tailscale), nie «alle Schnittstellen».
    /// `peers`: genau die Gegenstellen, die diesen Mac steuern dürfen – andere Schlüssel scheitern im Handshake.
    /// `filesDirectory`: Zielordner für empfangene Dateien; ohne Angabe der Ordner «Downloads».
    public init(listenHost: String, port: UInt16, peers: [HostPeer], filesDirectory: URL? = nil) throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port), let address = IPv4Address(listenHost) else {
            throw HostError.invalidEndpoint
        }
        guard !peers.isEmpty else { throw HostError.noPeers }
        self.listenHost = listenHost
        self.peers = peers
        self.filesDirectory = filesDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        let parameters = PairingTransport.parameters(credentials: peers.map(\.credential), dropsDeadPeer: true)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: nwPort)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        super.init()
    }

    public func start() {
        injector.onBlocked = { [weak self] in self?.emit(.inputBlocked) }
        listener.stateUpdateHandler = { [weak self, listenHost] state in
            switch state {
            case .ready: self?.emit(.listening(address: listenHost))
            case .failed(let error): self?.emit(.listenerFailed("\(error)"))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
    }

    /// Beendet Lauschen, Verbindungen und Aufnahme. Danach ist diese Instanz verbraucht.
    public func stop() {
        queue.async {
            self.listener.cancel()
            for pending in self.pendingConnections.values {
                pending.cancel()
            }
            self.candidate?.cancel()
            self.challenger?.cancel()
            self.connection?.cancel()
            self.emit(.stopped)
        }
    }

    private func emit(_ event: HostEvent) {
        onEvent?(event)
    }

    private func log(_ message: String) {
        emit(.note(message))
    }

    // MARK: - Verbindung

    private func accept(_ newConnection: NWConnection) {
        let id = ObjectIdentifier(newConnection)
        guard slot.admit(id) else {
            self.log("Too many unconfirmed connections, rejected: \(newConnection.endpoint)")
            newConnection.cancel()
            return
        }
        pendingConnections[id] = newConnection
        newConnection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                // Erst jetzt ist der TLS-Handshake durch, die Gegenstelle kennt also den Pairing-Schlüssel.
                guard self.connection !== newConnection, self.candidate !== newConnection,
                      self.challenger !== newConnection
                else { return }
                self.pendingConnections[id] = nil
                switch self.slot.authenticate(id, canProve: PairingTransport.supportsPeerProof(newConnection)) {
                case .viewer:
                    break
                case .challenger:
                    // Eine frühere wartende Verbindung ist damit hinfällig; es ist die, die hier noch steht.
                    self.challenger?.cancel()
                    self.awaitChallengerProof(from: newConnection)
                    return
                case .rejected:
                    self.log("Second viewer rejected: \(newConnection.endpoint)")
                    self.dismiss(newConnection, with: .busy)
                    return
                }
                self.candidate = newConnection
                self.incoming = FrameDecoder()
                if PairingTransport.supportsPeerProof(newConnection) {
                    self.awaitProof(from: newConnection)
                } else {
                    // Ältere Gegenseite ohne Nachweis.
                    self.admit(newConnection, provenIdentity: nil)
                }
            case .failed(let error):
                if self.slot.isPending(id) {
                    self.log("Connection without a valid pairing key rejected: \(newConnection.endpoint) (\(error))")
                }
                self.connectionEnded(newConnection)
            case .cancelled:
                self.connectionEnded(newConnection)
            default: break
            }
        }
        newConnection.start(queue: queue)
        // Wer den Handshake nicht zügig schafft, wird wieder getrennt.
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.slot.isPending(id), self.pendingConnections[id] === newConnection else { return }
            self.log("Handshake timeout: \(newConnection.endpoint)")
            newConnection.cancel()
        }
    }

    // MARK: - Zulassung

    /// Wartet auf den ersten Rahmen des Viewers: den Nachweis, welche Gegenstelle er ist.
    private func awaitProof(from viewer: NWConnection) {
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.candidate === viewer, !self.awaitingConfirmation else { return }
            self.log("No peer proof received: \(viewer.endpoint)")
            viewer.cancel()
        }
        receiveProof(from: viewer)
    }

    /// Kennung aus dem ersten Rahmen eines Viewers – nur, wenn es ein gültiger Nachweis für genau diese
    /// TLS-Sitzung ist und die Gegenstelle diesen Mac steuern darf.
    private func provenIdentity(in frame: Frame, from viewer: NWConnection) -> String? {
        guard frame.type == .peerProof,
              let proof = try? PeerProof(decoding: frame.payload),
              let secret = PairingTransport.sessionSecret(of: viewer),
              let peer = peers.first(where: { $0.credential.identity == proof.identity }),
              proof.isValid(key: peer.credential.key, sessionSecret: secret)
        else { return nil }
        return proof.identity
    }

    private func receiveProof(from viewer: NWConnection) {
        viewer.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.candidate === viewer else { return }
            if let data {
                self.incoming.append(data)
                do {
                    if let frame = try self.incoming.next() {
                        guard let identity = self.provenIdentity(in: frame, from: viewer) else {
                            self.log("Invalid peer proof, rejected: \(viewer.endpoint)")
                            viewer.cancel()
                            return
                        }
                        self.admit(viewer, provenIdentity: identity)
                        return
                    }
                } catch {
                    self.log("Invalid data stream from viewer: \(error)")
                    viewer.cancel()
                    return
                }
            }
            if isComplete || error != nil {
                viewer.cancel()
            } else {
                self.receiveProof(from: viewer)
            }
        }
    }

    // MARK: - Ablösen

    /// Der Platz ist besetzt. Die neue Verbindung bekommt dieselbe kurze Frist für ihren Nachweis wie jede
    /// andere; bis dahin bleibt der verbundene Viewer unberührt.
    private func awaitChallengerProof(from viewer: NWConnection) {
        challenger = viewer
        challengerIncoming = FrameDecoder()
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.challenger === viewer else { return }
            self.log("No peer proof received: \(viewer.endpoint)")
            viewer.cancel()
        }
        receiveChallengerProof(from: viewer)
    }

    private func receiveChallengerProof(from viewer: NWConnection) {
        viewer.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.challenger === viewer else { return }
            if let data {
                self.challengerIncoming.append(data)
                do {
                    if let frame = try self.challengerIncoming.next() {
                        guard let identity = self.provenIdentity(in: frame, from: viewer) else {
                            self.log("Invalid peer proof, rejected: \(viewer.endpoint)")
                            viewer.cancel()
                            return
                        }
                        self.resolveChallenge(of: viewer, provenIdentity: identity)
                        return
                    }
                } catch {
                    self.log("Invalid data stream from viewer: \(error)")
                    viewer.cancel()
                    return
                }
            }
            if isComplete || error != nil {
                viewer.cancel()
            } else {
                self.receiveChallengerProof(from: viewer)
            }
        }
    }

    /// Dieselbe Gegenstelle löst ihre eigene, vermutlich hängengebliebene Verbindung ab; jede andere bekommt
    /// «besetzt». Die neue Verbindung durchläuft danach die Zulassung von vorn, samt einer allfälligen Rückfrage.
    private func resolveChallenge(of viewer: NWConnection, provenIdentity: String) {
        let id = ObjectIdentifier(viewer)
        challenger = nil
        switch slot.resolveChallenge(id, provenIdentity: provenIdentity) {
        case .rejected:
            log("Second viewer rejected: \(viewer.endpoint)")
            dismiss(viewer, with: .busy)
            return
        case .admitted:
            // Die alte Verbindung ist inzwischen von selbst zu Ende gegangen; es gibt nichts abzulösen.
            break
        case .replaced:
            if let displaced = connection {
                log("Same peer reconnected, replacing its previous connection: \(displaced.endpoint)")
                // Erst aufräumen (Tasten loslassen, Aufnahme stoppen), dann der alten Verbindung den Grund sagen.
                endSession()
                dismiss(displaced, with: .replaced)
            }
        }
        candidate = viewer
        incoming = challengerIncoming
        challengerIncoming = FrameDecoder()
        admit(viewer, provenIdentity: provenIdentity)
    }

    private var awaitingConfirmation = false

    private func admit(_ viewer: NWConnection, provenIdentity: String?) {
        guard candidate === viewer else { return }
        switch HostAdmission.decide(provenIdentity: provenIdentity, peers: peers) {
        case .reject:
            log("Peer not allowed: \(viewer.endpoint)")
            viewer.cancel()
        case .accept(let name, requiresConfirmation: false):
            activate(viewer, peerName: name, provenIdentity: provenIdentity)
        case .accept(let name, requiresConfirmation: true):
            awaitingConfirmation = true
            let request = HostConfirmation(peerName: name, endpoint: "\(viewer.endpoint)") { [weak self] allowed in
                self?.queue.async {
                    guard let self, self.candidate === viewer, self.awaitingConfirmation else { return }
                    self.awaitingConfirmation = false
                    if allowed {
                        self.activate(viewer, peerName: name, provenIdentity: provenIdentity)
                    } else {
                        self.log("Connection declined at the Mac: \(viewer.endpoint)")
                        self.dismiss(viewer, with: .declined)
                    }
                }
            }
            queue.asyncAfter(deadline: .now() + .seconds(HostConfirmation.timeoutSeconds)) { [weak self] in
                guard let self, self.candidate === viewer, self.awaitingConfirmation else { return }
                self.awaitingConfirmation = false
                self.log("No confirmation within \(HostConfirmation.timeoutSeconds) s, declined: \(viewer.endpoint)")
                self.dismiss(viewer, with: .noAnswer)
            }
            sendStatus(.awaitingConfirmation, to: viewer)
            emit(.confirmationRequested(request))
        }
    }

    /// Teilt dem Viewer mit, warum (noch) kein Bild kommt. Ältere Gegenseiten ohne ausgehandelten Nachweis
    /// kennen den Rahmentyp nicht und bekommen nichts.
    private func sendStatus(
        _ status: HostStatus, to viewer: NWConnection, completion: (@Sendable () -> Void)? = nil
    ) {
        guard PairingTransport.supportsPeerProof(viewer) else {
            completion?()
            return
        }
        let data = Frame(type: .hostStatus, payload: status.encoded()).encoded()
        viewer.send(content: data, completion: .contentProcessed { _ in completion?() })
    }

    /// Sagt dem Viewer den Grund und trennt danach. Die Absage soll noch ankommen, deshalb erst nach dem Senden.
    private func dismiss(_ viewer: NWConnection, with status: HostStatus) {
        sendStatus(status, to: viewer) { viewer.cancel() }
        // Falls das Senden hängt: trotzdem trennen.
        queue.asyncAfter(deadline: .now() + 2) { viewer.cancel() }
    }

    /// Erst hier bekommt der Viewer Bild und darf Eingaben schicken.
    private func activate(_ viewer: NWConnection, peerName: String?, provenIdentity: String?) {
        guard candidate === viewer else { return }
        candidate = nil
        connection = viewer
        slot.activated(ObjectIdentifier(viewer), provenIdentity: provenIdentity)
        gate.reset()
        needsKeyframe = true
        emit(.viewerConnected(endpoint: "\(viewer.endpoint)", peer: peerName))
        prepareExtras(
            for: viewer,
            filesAllowed: HostAdmission.maySendFiles(provenIdentity: provenIdentity, peers: peers),
            clipboardAllowed: HostAdmission.sharesClipboard(provenIdentity: provenIdentity, peers: peers))
        receiveInput(viewer)
        Task { await self.startCapture(for: viewer) }
    }

    // MARK: - Dateien

    /// Sagt dem Viewer, ob er Dateien senden darf und ob die Zwischenablage geteilt wird, und richtet die
    /// Dateiablage ein. Ältere Gegenseiten ohne ausgehandelten Nachweis kennen die Rahmen nicht und bekommen nichts.
    private func prepareExtras(for viewer: NWConnection, filesAllowed: Bool, clipboardAllowed: Bool) {
        pendingFileBytes = 0
        self.clipboardAllowed = false
        stopHeartbeat()
        guard PairingTransport.supportsPeerProof(viewer) else { return }
        self.clipboardAllowed = clipboardAllowed
        let directory = filesAllowed ? filesDirectory : nil
        let sink = FileSink(directory: directory)
        sink.onReceived = { [weak self] name in self?.emit(.fileReceived(name: name)) }
        sink.onNote = { [weak self] text in self?.log(text) }
        fileSink = sink
        if directory != nil {
            fileQueue.async { sink.removeLeftovers() }
        }
        var capabilities: HostCapabilities = directory != nil ? [.fileTransfer, .heartbeat] : [.heartbeat]
        if clipboardAllowed { capabilities.insert(.clipboard) }
        viewer.send(
            content: Frame(type: .hostCapabilities, payload: capabilities.encoded()).encoded(),
            completion: .contentProcessed { _ in })
        startHeartbeat(for: viewer)
    }

    /// Das Lebenszeichen geht am Rückstau vorbei: Es ist winzig und soll auch dann hinaus, wenn Bilder warten.
    private func startHeartbeat(for viewer: NWConnection) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(Heartbeat.interval), repeating: .seconds(Heartbeat.interval))
        let data = Heartbeat.frame.encoded()
        timer.setEventHandler { [weak self] in
            guard let self, self.connection === viewer else { return }
            viewer.send(content: data, completion: .contentProcessed { _ in })
        }
        heartbeat = timer
        timer.resume()
    }

    private func stopHeartbeat() {
        heartbeat?.cancel()
        heartbeat = nil
    }

    /// Der Viewer hat gesagt, was er mitmacht. Erst jetzt – beide Seiten wollen es – beginnt der Abgleich der
    /// Zwischenablage. Der Host schickt nur, was ab jetzt kopiert wird.
    private func viewerAnnounced(_ capabilities: ViewerCapabilities, viewer: NWConnection) {
        guard clipboardAllowed, clipboard == nil, capabilities.contains(.clipboard) else { return }
        let bridge = ClipboardBridge(sendsExisting: false, active: true) { [weak self] payload in
            self?.queue.async {
                guard let self, self.connection === viewer else { return }
                viewer.send(
                    content: Frame(type: .clipboard, payload: payload).encoded(),
                    completion: .contentProcessed { _ in })
            }
        }
        clipboard = bridge
        bridge.start()
    }

    /// Reicht einen Datei-Rahmen an die Ablage weiter und schickt deren Antworten zurück.
    private func receiveFile(_ frame: Frame, from viewer: NWConnection) {
        guard let sink = fileSink else { return }
        let size = frame.payload.count
        pendingFileBytes += size
        guard pendingFileBytes <= Self.maxPendingFileBytes else {
            log("File data arrives faster than it can be written, disconnecting: \(viewer.endpoint)")
            viewer.cancel()
            return
        }
        fileQueue.async {
            let replies = sink.handle(frame)
            self.queue.async {
                guard self.connection === viewer else { return }
                self.pendingFileBytes -= size
                for reply in replies {
                    viewer.send(
                        content: Frame(type: .fileReply, payload: reply.encoded()).encoded(),
                        completion: .contentProcessed { _ in })
                }
            }
        }
    }

    /// Rückkanal: der Viewer schickt Eingaben und, falls erlaubt, Dateien.
    private func receiveInput(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.connection === connection else { return }
            if let data {
                self.incoming.append(data)
                do {
                    while let frame = try self.incoming.next() {
                        switch frame.type {
                        case .input:
                            // Unbekannte Ereignisarten (neuerer Viewer) überspringen statt trennen.
                            if let event = try? InputEvent(decoding: frame.payload) {
                                self.injector.handle(event)
                            }
                        case .fileStart, .fileChunk, .fileEnd, .fileCancel:
                            self.receiveFile(frame, from: connection)
                        case .viewerCapabilities:
                            self.viewerAnnounced(ViewerCapabilities(decoding: frame.payload), viewer: connection)
                        case .clipboard:
                            // Ohne laufenden Abgleich (kein Recht, nicht angekündigt) wird der Inhalt verworfen.
                            self.clipboard?.receive(frame.payload)
                        case .videoConfig, .videoFrame, .peerProof, .hostStatus, .hostCapabilities, .fileReply, .heartbeat:
                            break  // Hat auf dem Rückkanal nichts verloren.
                        }
                    }
                } catch {
                    self.log("Invalid data stream from viewer: \(error)")
                    connection.cancel()
                    return
                }
            }
            if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receiveInput(connection)
            }
        }
    }

    private func connectionEnded(_ ended: NWConnection) {
        let id = ObjectIdentifier(ended)
        pendingConnections[id] = nil
        let wasViewer = slot.remove(id)
        if candidate === ended {
            candidate = nil
            awaitingConfirmation = false
        }
        if challenger === ended {
            challenger = nil
        }
        guard wasViewer, connection === ended else { return }
        endSession()
    }

    /// Beendet die laufende Sitzung: nichts bleibt gedrückt, nichts halb geschrieben, die Aufnahme stoppt.
    /// Die Verbindung selbst schliesst der Aufrufer.
    private func endSession() {
        guard connection != nil else { return }
        emit(.viewerDisconnected)
        connection = nil
        injector.releaseAll()
        // Eine halbe Datei bleibt nicht liegen.
        if let sink = fileSink {
            fileQueue.async { sink.connectionEnded() }
        }
        fileSink = nil
        pendingFileBytes = 0
        clipboard?.stop()
        clipboard = nil
        clipboardAllowed = false
        stopHeartbeat()
        gate.reset()
        let oldStream = stream
        stream = nil
        if let encoder {
            VTCompressionSessionInvalidate(encoder)
        }
        encoder = nil
        if let oldStream {
            Task { try? await oldStream.stopCapture() }
        }
    }

    // MARK: - Aufnahme

    private func startCapture(for viewer: NWConnection) async {
        do {
            let content = try await SCShareableContent.current
            guard let display = content.displays.first else {
                throw HostError.noDisplay
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let scale = CGFloat(filter.pointPixelScale)
            // HEVC braucht gerade Kantenlängen.
            let width = Int(filter.contentRect.width * scale) & ~1
            let height = Int(filter.contentRect.height * scale) & ~1

            let configuration = SCStreamConfiguration()
            configuration.width = width
            configuration.height = height
            configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: Self.frameRate)
            configuration.showsCursor = true
            configuration.queueDepth = 3

            let (newEncoder, warnings) = try Self.makeEncoder(width: width, height: height)
            warnings.forEach(log)
            let newStream = SCStream(filter: filter, configuration: configuration, delegate: self)
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)

            let displayBounds = CGDisplayBounds(display.displayID)
            let stillConnected = queue.sync { () -> Bool in
                // Der Viewer kann inzwischen weg (oder ein neuer da) sein: dann gehört diese Aufnahme niemandem.
                guard connection === viewer else { return false }
                injector.displayBounds = displayBounds
                encoder = newEncoder
                stream = newStream
                return true
            }
            guard stillConnected else {
                VTCompressionSessionInvalidate(newEncoder)
                return
            }
            try await newStream.startCapture()
            emit(.captureStarted(width: width, height: height))
        } catch {
            emit(.captureFailed("\(error)"))
            queue.async { if self.connection === viewer { viewer.cancel() } }
        }
    }

    private static func makeEncoder(width: Int, height: Int) throws -> (VTCompressionSession, warnings: [String]) {
        func create(lowLatency: Bool) -> VTCompressionSession? {
            let specification = lowLatency
                ? [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
                : nil
            var session: VTCompressionSession?
            let status = VTCompressionSessionCreate(
                allocator: nil, width: Int32(width), height: Int32(height),
                codecType: kCMVideoCodecType_HEVC, encoderSpecification: specification,
                imageBufferAttributes: nil, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &session)
            return status == noErr ? session : nil
        }
        guard let session = create(lowLatency: true) ?? create(lowLatency: false) else {
            throw HostError.encoderUnavailable
        }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_AverageBitRate: bitRate,
            kVTCompressionPropertyKey_ExpectedFrameRate: frameRate,
            // TCP verliert nichts: Keyframes braucht es nur beim Verbindungsaufbau, nicht periodisch.
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 3600,
        ]
        var warnings: [String] = []
        for (key, value) in properties {
            let status = VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
            if status != noErr {
                warnings.append("Encoder property \(key) not set (status \(status))")
            }
        }
        VTCompressionSessionPrepareToEncodeFrames(session)
        return (session, warnings)
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // Nachzügler eines bereits ersetzten Streams gehören nicht zur aktuellen Sitzung.
        guard stream === self.stream, type == .screen, sampleBuffer.isValid else { return }
        // Ohne Bildänderung liefert ScreenCaptureKit Rahmen mit Status «idle» und ohne Pixeldaten.
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer
        else { return }
        // Staut sich der Socket, wird vor dem Kodieren zurückgehalten – so bleibt der Strom dekodierbar.
        let image = PendingImage(pixelBuffer: pixelBuffer, presentationTime: sampleBuffer.presentationTimeStamp)
        if let ready = gate.offer(image) {
            encode(ready)
        }
    }

    private func encode(_ image: PendingImage) {
        guard let encoder, let viewer = connection else { return }
        let frameProperties = needsKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            : nil
        needsKeyframe = false
        let status = VTCompressionSessionEncodeFrame(
            encoder, imageBuffer: image.pixelBuffer,
            presentationTimeStamp: image.presentationTime,
            duration: .invalid, frameProperties: frameProperties, infoFlagsOut: nil
        ) { [weak self] status, _, encoded in
            guard status == noErr, let encoded, let self else { return }
            let frames = Self.frames(from: encoded)
            // `viewer` bindet das Ergebnis an die Sitzung, für die kodiert wurde.
            self.queue.async { self.send(frames, to: viewer) }
        }
        if status != noErr {
            self.log("Encoding failed (status \(status))")
            needsKeyframe = true
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let stopped = ObjectIdentifier(stream)
        queue.async {
            // Ein verspäteter Stopp des alten Streams darf die neue Sitzung nicht beenden.
            guard let current = self.stream, ObjectIdentifier(current) == stopped else { return }
            self.log("Capture stopped: \(error)")
            self.connection?.cancel()
        }
    }

    // MARK: - Versand

    private static func frames(from sampleBuffer: CMSampleBuffer) -> [Frame] {
        guard let blockBuffer = sampleBuffer.dataBuffer,
              let format = sampleBuffer.formatDescription
        else { return [] }

        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[CFString: Any]]
        let isKeyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)

        var frames: [Frame] = []
        if isKeyframe {
            var count = 0
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                format, parameterSetIndex: 0, parameterSetPointerOut: nil,
                parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            var sets: [Data] = []
            for index in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                guard status == noErr, let pointer else { return [] }
                sets.append(Data(bytes: pointer, count: size))
            }
            frames.append(Frame(type: .videoConfig, payload: VideoConfig(parameterSets: sets).encoded()))
        }

        let length = CMBlockBufferGetDataLength(blockBuffer)
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { buffer in
            CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: buffer.baseAddress!)
        }
        guard status == noErr else { return [] }
        let pts = CMTimeConvertScale(sampleBuffer.presentationTimeStamp, timescale: 1_000_000_000, method: .default)
        let payload = VideoFramePayload(ptsNanoseconds: pts.value, isKeyframe: isKeyframe, data: data)
        frames.append(Frame(type: .videoFrame, payload: payload.encoded()))
        return frames
    }

    private func send(_ frames: [Frame], to viewer: NWConnection) {
        // Ergebnisse einer früheren Sitzung würden den Strom des neuen Viewers beschädigen.
        guard connection === viewer else { return }
        for frame in frames {
            let data = frame.encoded()
            gate.didQueue(bytes: data.count)
            viewer.send(content: data, completion: .contentProcessed { [weak self] _ in
                guard let self, self.connection === viewer else { return }
                if let deferred = self.gate.didSend(bytes: data.count) {
                    self.encode(deferred)
                }
            })
        }
    }
}

/// Ein aufgenommenes, noch nicht kodiertes Bild.
struct PendingImage {
    let pixelBuffer: CVPixelBuffer
    let presentationTime: CMTime
}

public enum HostError: Error {
    case invalidEndpoint
    /// Keine Gegenstelle darf diesen Mac steuern.
    case noPeers
    case noDisplay
    case encoderUnavailable
}
