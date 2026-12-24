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
        let edit = NSMenu(title: String(localized: "Edit"))
        edit.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let editItem = NSMenuItem(title: String(localized: "Edit"), action: nil, keyEquivalent: "")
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
            (name, description) = ("display", String(localized: "RemoteApp – host off"))
        case .starting, .listening:
            (name, description) = ("display.and.arrow.down", String(localized: "RemoteApp – host active"))
        case .viewerConnected:
            (name, description) = ("dot.radiowaves.left.and.right", String(localized: "RemoteApp – this Mac is being controlled"))
        case .waiting:
            (name, description) = ("display.trianglebadge.exclamationmark", String(localized: "RemoteApp – host waiting"))
        case .failed:
            (name, description) = ("exclamationmark.triangle", String(localized: "RemoteApp – host error"))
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
        if peers.loadProblem {
            menu.addItem(disabled("⚠︎ " + String(localized: "The saved peers could not be read. Set them up again under \"Pairing …\".")))
        }
        if let file = host.lastReceivedFile {
            menu.addItem(item(String(localized: "Received: \(file)"), #selector(showReceivedFile)))
        }
        let toggle = item(String(localized: "Host active"), #selector(toggleHost))
        toggle.state = host.state.isOn ? .on : .off
        menu.addItem(toggle)

        // Fehlende Rechte nur zeigen, wenn die Host-Rolle sie auch braucht.
        if host.state.isOn {
            if !HostPermissions.hasScreenCaptureAccess() {
                menu.addItem(item(String(localized: "Grant \"Screen Recording\" permission …"), #selector(openScreenCaptureSettings)))
            }
            if !HostPermissions.isAccessibilityTrusted(prompt: false) {
                menu.addItem(item(String(localized: "Grant \"Accessibility\" permission …"), #selector(openAccessibilitySettings)))
            }
        }

        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Connect to …"), #selector(showConnectWindow), key: "n"))
        for peer in settings.recentPeers.peers {
            let recent = item(peer.displayText, #selector(connectToRecent(_:)))
            recent.representedObject = peer.displayText
            recent.indentationLevel = 1
            menu.addItem(recent)
        }

        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Pairing …"), #selector(showPairingWindow)))
        let loginItem = item(String(localized: "Start at login"), #selector(toggleLoginItem))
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
                menu.addItem(item(String(localized: "Install update now"), #selector(installUpdateNow)))
            } else if updates.canCheck {
                menu.addItem(item(String(localized: "Check for updates …"), #selector(checkForUpdates)))
            } else {
                menu.addItem(disabled(String(localized: "Check for updates …")))
            }
            let preReleases = item(String(localized: "Load pre-release versions"), #selector(togglePreReleases))
            preReleases.state = updates.loadsPreReleases ? .on : .off
            menu.addItem(preReleases)
        }

        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Quit RemoteApp"), #selector(quit), key: "q"))
    }

    private var statusText: String {
        switch host.state {
        case .off: String(localized: "Host off – this Mac cannot be controlled remotely")
        case .starting: String(localized: "Host starting …")
        case .listening(let address): String(localized: "Host listening on \(address)")
        case .viewerConnected(let endpoint, let peer, _): String(localized: "Controlled by \(peer ?? String(localized: "an unknown peer")) (\(endpoint))")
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
        alert.messageText = String(localized: "\(request.peerName ?? String(localized: "A peer")) wants to control this Mac")
        alert.informativeText = String(localized:
            "Connection from \(request.endpoint). Screen, mouse and keyboard will be shared. Without an answer, the request is declined in \(HostConfirmation.timeoutSeconds) seconds.")
        alert.addButton(withTitle: String(localized: "Decline"))
        alert.addButton(withTitle: String(localized: "Allow"))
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
            loginItemError = String(localized: "Login item could not be changed: \(error.localizedDescription)")
        }
    }

    @objc private func openScreenCaptureSettings() {
        openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    /// Zeigt die zuletzt empfangene Datei im Finder; ist sie inzwischen verschoben, den Ordner «Downloads».
    @objc private func showReceivedFile() {
        guard let name = host.lastReceivedFile,
              let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        else { return }
        let file = downloads.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            NSWorkspace.shared.open(downloads)
        }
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
            title: String(localized: "Connect to …"),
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
            return String(localized: "That is not a valid address (expected: address or device name, optionally \":port\").")
        }
        // Auch der eigene Gerätename darf nicht durchrutschen: Namen auflösen und mit den eigenen Adressen
        // vergleichen. Die Auflösung kann blockieren, deshalb nicht auf dem Main-Thread.
        let peerHost = peer.host
        let (own, resolved) = await Task.detached {
            (ListenAddress.localIPv4Addresses(), PeerResolver.ipv4Addresses(for: peerHost))
        }.value
        guard !peer.isLocal(ownAddresses: own, resolvedAddresses: resolved) else {
            return String(localized: "That is this Mac itself.")
        }
        guard !peer.needsMissingTailscale(ownAddresses: own, resolvedAddresses: resolved) else {
            return String(localized:
                "Tailscale is not connected on this Mac – \"\(peer.host)\" cannot be reached this way. Turn Tailscale on and connect again.")
        }
        let credential: PairingCredential
        do {
            guard let stored = try peers.credential(for: peerID) else {
                return String(localized: "There is no key for this peer – create or import one under \"Pairing …\".")
            }
            credential = stored
        } catch {
            return String(localized: "Keychain error: \(String(describing: error))")
        }

        let controller = ViewerWindowController(
            host: peer.host, port: peer.port, credential: credential,
            peerName: peers.directory.record(id: peerID)?.name,
            sharesClipboard: peers.directory.record(id: peerID)?.sharesClipboard ?? false)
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
            pairingWindow = makeWindow(title: String(localized: "Pairing"), content: PairingView(store: peers))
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
