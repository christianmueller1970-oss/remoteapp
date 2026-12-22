import AppKit
import ServiceManagement
import SwiftUI
import RemoteCore
import RemoteHostKit
import RemoteViewerKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = AppSettings()
    private let peers = PeerStore()
    private lazy var host = HostController(peers: peers)
    private var loginItemError: String?
    private let updates = UpdateController()
    private var statusItem: NSStatusItem?
    private var viewers: [ObjectIdentifier: ViewerWindowController] = [:]
    private var connectWindow: NSWindow?
    private var pairingWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        NSApp.mainMenu = makeMainMenu()
        host.onChange = { [weak self] in
            self?.updateIcon()
            self?.reportRemoteSessionState()
        }
        host.onConfirmation = { [weak self] request in self?.confirm(request) }
        peers.onChange = { [weak self] in self?.host.peersChanged() }
        if settings.hostEnabled {
            host.start()
        }
        updateIcon()
        updates.start()
    }

    /// Fenster schliessen beendet die App nicht – sie lebt in der Menüleiste.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        host.stop()
    }

    // MARK: - Menü

    /// Ohne Dock-Symbol ist das Hauptmenü nie sichtbar, aber seine Tastenkürzel wirken trotzdem:
    /// Erst damit funktionieren Cmd-V, Cmd-C, Cmd-X, Cmd-A und Cmd-Z in den Textfeldern.
    private func makeMainMenu() -> NSMenu {
        let edit = NSMenu(title: "Bearbeiten")
        edit.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Fenster schliessen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let editItem = NSMenuItem(title: "Bearbeiten", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        let main = NSMenu()
        main.addItem(editItem)
        return main
    }

    private func updateIcon() {
        let name: String
        let description: String
        switch host.state {
        case .off:
            (name, description) = ("display", "RemoteApp – Host aus")
        case .starting, .listening:
            (name, description) = ("display.and.arrow.down", "RemoteApp – Host aktiv")
        case .viewerConnected:
            (name, description) = ("dot.radiowaves.left.and.right", "RemoteApp – dieser Mac wird gesteuert")
        case .waiting:
            (name, description) = ("display.trianglebadge.exclamationmark", "RemoteApp – Host wartet")
        case .failed:
            (name, description) = ("exclamationmark.triangle", "RemoteApp – Host-Fehler")
        }
        statusItem?.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: description)
        statusItem?.button?.toolTip = description
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(disabled(statusText))
        if let warning = host.warning {
            menu.addItem(disabled("⚠︎ \(warning)"))
        }
        let toggle = item("Host aktiv", #selector(toggleHost))
        toggle.state = host.state.isOn ? .on : .off
        menu.addItem(toggle)

        // Fehlende Rechte nur zeigen, wenn die Host-Rolle sie auch braucht.
        if host.state.isOn {
            if !HostPermissions.hasScreenCaptureAccess() {
                menu.addItem(item("Recht «Bildschirmaufnahme» erteilen …", #selector(openScreenCaptureSettings)))
            }
            if !HostPermissions.isAccessibilityTrusted(prompt: false) {
                menu.addItem(item("Recht «Bedienungshilfen» erteilen …", #selector(openAccessibilitySettings)))
            }
        }

        menu.addItem(.separator())
        menu.addItem(item("Verbinden mit …", #selector(showConnectWindow), key: "n"))
        for peer in settings.recentPeers.peers {
            let recent = item(peer.displayText, #selector(connectToRecent(_:)))
            recent.representedObject = peer.displayText
            recent.indentationLevel = 1
            menu.addItem(recent)
        }

        menu.addItem(.separator())
        menu.addItem(item("Pairing …", #selector(showPairingWindow)))
        let loginItem = item("Bei der Anmeldung starten", #selector(toggleLoginItem))
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)
        if let loginItemError {
            menu.addItem(disabled("⚠︎ \(loginItemError)"))
        }

        menu.addItem(.separator())
        menu.addItem(disabled(updates.versionText))
        if let status = updates.statusText {
            menu.addItem(disabled(status))
        }
        if updates.availability == .ready {
            if updates.hasPendingUpdate {
                menu.addItem(item("Update jetzt installieren", #selector(installUpdateNow)))
            } else if updates.canCheck {
                menu.addItem(item("Nach Updates suchen …", #selector(checkForUpdates)))
            } else {
                menu.addItem(disabled("Nach Updates suchen …"))
            }
            let preReleases = item("Vorabversionen laden", #selector(togglePreReleases))
            preReleases.state = updates.loadsPreReleases ? .on : .off
            menu.addItem(preReleases)
        }

        menu.addItem(.separator())
        menu.addItem(item("RemoteApp beenden", #selector(quit), key: "q"))
    }

    private var statusText: String {
        switch host.state {
        case .off: "Host aus – dieser Mac ist nicht fernsteuerbar"
        case .starting: "Host startet …"
        case .listening(let address): "Host lauscht auf \(address)"
        case .viewerConnected(let endpoint, let peer, _): "Wird gesteuert von \(peer ?? "unbekannter Gegenstelle") (\(endpoint))"
        case .waiting(let reason): reason
        case .failed(let reason): reason
        }
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    // MARK: - Host

    @objc private func toggleHost() {
        if host.state.isOn {
            host.stop()
            settings.hostEnabled = false
        } else {
            settings.hostEnabled = true
            host.start()
        }
        updateIcon()
    }

    /// Rückfrage am Mac: Standard-Knopf und Zeitablauf lehnen ab.
    private func confirm(_ request: HostConfirmation) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(request.peerName ?? "Eine Gegenstelle") möchte diesen Mac steuern"
        alert.informativeText = "Verbindung von \(request.endpoint). Bildschirm, Maus und Tastatur werden freigegeben. "
            + "Ohne Antwort wird in \(HostConfirmation.timeoutSeconds) Sekunden abgelehnt."
        alert.addButton(withTitle: "Ablehnen")
        alert.addButton(withTitle: "Erlauben")
        let timeout = Timer(timeInterval: TimeInterval(HostConfirmation.timeoutSeconds), repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.abortModal() }
        }
        RunLoop.main.add(timeout, forMode: .common)
        // Die Rückfrage läuft nach kurzer Zeit ab und lehnt dann ab; sie darf nicht hinter anderen Fenstern liegen.
        alert.window.level = .floating
        let response = alert.runModal()
        timeout.invalidate()
        request.respond(response == .alertSecondButtonReturn)
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            loginItemError = nil
        } catch {
            loginItemError = "Anmeldeobjekt konnte nicht geändert werden: \(error.localizedDescription)"
        }
    }

    @objc private func openScreenCaptureSettings() {
        openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    @objc private func openAccessibilitySettings() {
        openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private func openSettings(_ address: String) {
        if let url = URL(string: address) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Updates

    @objc private func checkForUpdates() {
        updates.checkNow()
    }

    @objc private func installUpdateNow() {
        updates.installNow()
    }

    @objc private func togglePreReleases() {
        updates.loadsPreReleases.toggle()
    }

    /// Ein Update wird nur installiert, wenn gerade keine Fernsteuerung läuft – weder zu diesem Mac noch von ihm aus.
    private func reportRemoteSessionState() {
        let viewerConnected: Bool
        if case .viewerConnected = host.state {
            viewerConnected = true
        } else {
            viewerConnected = false
        }
        updates.setBusy(viewerConnected || !viewers.isEmpty)
    }

    // MARK: - Viewer

    @objc private func showConnectWindow() {
        // Immer neu aufbauen, damit die Liste der Gegenstellen stimmt.
        openConnectWindow(text: settings.recentPeers.peers.first?.displayText ?? "")
        present(connectWindow)
    }

    private func openConnectWindow(text: String, error: String? = nil) {
        connectWindow?.close()
        connectWindow = makeWindow(
            title: "Verbinden mit …",
            content: ConnectView(
                initialText: text, peers: peers.records, initialPeerID: knownPeerID(for: text), initialError: error,
                loadDevices: { await TailscaleQuery.devices() }
            ) { [weak self] text, peerID in
                await self?.connect(to: text, peerID: peerID)
            })
    }

    /// Mit welcher Gegenstelle zuletzt zu dieser Adresse verbunden wurde – oder die einzige, die es gibt.
    private func knownPeerID(for text: String) -> String? {
        if let remembered = settings.peerForAddress[text], peers.directory.record(id: remembered) != nil {
            return remembered
        }
        return peers.records.count == 1 ? peers.records.first?.id : nil
    }

    @objc private func connectToRecent(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        if let peerID = knownPeerID(for: text) {
            Task {
                // Scheitert es schon vor dem Viewer-Fenster, den Grund im Verbinden-Fenster zeigen statt zu schweigen.
                if let error = await connect(to: text, peerID: peerID) {
                    openConnectWindow(text: text, error: error)
                    present(connectWindow)
                }
            }
        } else {
            // Unklar, welcher Schlüssel gemeint ist: im Fenster wählen lassen.
            openConnectWindow(text: text)
            present(connectWindow)
        }
    }

    /// Liefert eine Fehlermeldung für das Verbinden-Fenster oder `nil`, wenn das Viewer-Fenster offen ist.
    @discardableResult
    private func connect(to text: String, peerID: String) async -> String? {
        guard let peer = PeerAddress(parsing: text) else {
            return "Das ist keine gültige Adresse (erwartet: Adresse oder Gerätename, optional «:Port»)."
        }
        // Auch der eigene Gerätename darf nicht durchrutschen: Namen auflösen und mit den eigenen Adressen
        // vergleichen. Die Auflösung kann blockieren, deshalb nicht auf dem Main-Thread.
        let peerHost = peer.host
        let (own, resolved) = await Task.detached {
            (ListenAddress.localIPv4Addresses(), PeerResolver.ipv4Addresses(for: peerHost))
        }.value
        guard !peer.isLocal(ownAddresses: own, resolvedAddresses: resolved) else {
            return "Das ist dieser Mac selbst."
        }
        guard !peer.needsMissingTailscale(ownAddresses: own, resolvedAddresses: resolved) else {
            return "Tailscale ist auf diesem Mac nicht verbunden – «\(peer.host)» ist so nicht erreichbar. "
                + "Tailscale einschalten und erneut verbinden."
        }
        let credential: PairingCredential
        do {
            guard let stored = try peers.credential(for: peerID) else {
                return "Für diese Gegenstelle liegt kein Schlüssel vor – unter «Pairing …» anlegen oder übernehmen."
            }
            credential = stored
        } catch {
            return "Schlüsselbund-Fehler: \(error)"
        }

        let controller = ViewerWindowController(
            host: peer.host, port: peer.port, credential: credential,
            peerName: peers.directory.record(id: peerID)?.name)
        let id = ObjectIdentifier(controller)
        controller.onClose = { [weak self] in
            // Erst nach dem laufenden Fenster-Callback freigeben.
            DispatchQueue.main.async {
                self?.viewers[id] = nil
                self?.reportRemoteSessionState()
            }
        }
        viewers[id] = controller
        reportRemoteSessionState()
        controller.show()

        var recent = settings.recentPeers
        recent.add(peer)
        settings.recentPeers = recent
        var remembered = settings.peerForAddress
        remembered[peer.displayText] = peerID
        settings.peerForAddress = remembered
        connectWindow?.close()
        connectWindow = nil
        return nil
    }

    // MARK: - Pairing

    @objc private func showPairingWindow() {
        if pairingWindow == nil {
            pairingWindow = makeWindow(title: "Pairing", content: PairingView(store: peers))
        }
        present(pairingWindow)
    }

    // MARK: - Fenster

    private func makeWindow(title: String, content: some View) -> NSWindow {
        let controller = NSHostingController(rootView: content)
        // Das Fenster folgt der Grösse des Inhalts, etwa wenn die Geräteliste nachgeladen ist.
        controller.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: controller)
        window.title = title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        // activate() ist nur eine Bitte: Als Menüleisten-App bekommt RemoteApp den Vordergrund nicht sicher,
        // wenn gerade eine andere App aktiv ist. Das Fenster soll trotzdem sichtbar vorn liegen.
        window?.orderFrontRegardless()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
