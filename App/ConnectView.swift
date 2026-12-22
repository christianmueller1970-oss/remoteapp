import RemoteCore
import SwiftUI

/// Eingabe der Adresse und Wahl der Gegenstelle (also des Schlüssels). `onConnect` liefert eine Fehlermeldung
/// oder `nil` bei Erfolg; es kann kurz dauern, weil ein Gerätename erst aufgelöst wird.
struct ConnectView: View {
    @State private var text: String
    @State private var peerID: String
    @State private var error: String?
    @State private var isConnecting = false
    /// Die anderen Macs im Tailnet; leer, solange noch geladen wird oder Tailscale nichts liefert.
    @State private var devices: [TailscaleDevice] = []
    private let peers: [PeerRecord]
    private let loadDevices: () async -> [TailscaleDevice]
    private let onConnect: (String, String) async -> String?

    init(initialText: String, peers: [PeerRecord], initialPeerID: String?, initialError: String? = nil,
         loadDevices: @escaping () async -> [TailscaleDevice] = { [] },
         onConnect: @escaping (String, String) async -> String?) {
        _text = State(initialValue: initialText)
        _error = State(initialValue: initialError)
        _peerID = State(initialValue: initialPeerID ?? peers.first?.id ?? "")
        self.peers = peers
        self.loadDevices = loadDevices
        self.onConnect = onConnect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Adresse oder Tailscale-Gerätename des anderen Mac")
            TextField("z. B. 100.64.0.2 oder mac-studio", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(connect)
            if !devices.isEmpty {
                deviceList
            }
            if peers.count > 1 {
                Picker("Gegenstelle", selection: $peerID) {
                    ForEach(peers) { peer in
                        Text(peer.name).tag(peer.id)
                    }
                }
            }
            if peers.isEmpty {
                Text("Noch keine Gegenstelle eingerichtet – zuerst unter «Pairing …» anlegen oder übernehmen.")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                Text(error)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Verbinden", action: connect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isConnecting || peers.isEmpty || text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .task { devices = await loadDevices() }
    }

    /// Ein Klick füllt nur das Adressfeld; verbunden wird wie bisher über «Verbinden».
    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Macs in Tailscale")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(devices) { device in
                        Button {
                            text = device.connectText
                            error = nil
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(device.isOnline ? Color.green : Color.secondary.opacity(0.5))
                                    .frame(width: 8, height: 8)
                                Text(device.name)
                                Spacer()
                                Text(device.isOnline ? device.address : "offline")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(device.isOnline ? .primary : .secondary)
                        .accessibilityLabel("\(device.name), \(device.isOnline ? "online" : "offline")")
                    }
                }
            }
            // Wenige Geräte ohne Leerraum zeigen, viele rollen statt das Fenster wachsen zu lassen.
            .frame(height: min(CGFloat(devices.count) * 26, 130))
        }
    }

    private func connect() {
        guard !isConnecting, !peers.isEmpty else { return }
        isConnecting = true
        error = nil
        Task {
            error = await onConnect(text, peerID)
            isConnecting = false
        }
    }
}
