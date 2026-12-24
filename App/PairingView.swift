import AppKit
import RemoteCore
import SwiftUI

/// Verwaltet die Gegenstellen dieses Mac. Jede hat ihren eigenen Schlüssel; er liegt nur im Schlüsselbund
/// und wird hier erst nach «Anzeigen» sichtbar.
struct PairingView: View {
    let store: PeerStore

    @State private var records: [PeerRecord] = []
    @State private var revealed: [String: String] = [:]
    @State private var newName = ""
    @State private var input = ""
    @State private var message: String?
    @State private var messageIsError = false
    @State private var pendingRemoval: PeerRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Each peer has its own key. Both Macs need the same key; each Mac sets the permissions for itself.")
                .fixedSize(horizontal: false, vertical: true)

            if records.isEmpty {
                Text("No peer set up yet.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(records) { record in
                            peerBox(record)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }

            GroupBox("New peer") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name, e.g. MacBook at the office", text: $newName)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Generate new key", action: createPeer)
                            .disabled(trimmedName.isEmpty)
                        Text("or import an existing one:")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        SecureField("Paste the peer's key here", text: $input)
                            .textFieldStyle(.roundedBorder)
                        Button("Import", action: importPeer)
                            .disabled(trimmedName.isEmpty || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(6)
            }

            if let message {
                Text(message)
                    .foregroundStyle(messageIsError ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear(perform: reload)
        .confirmationDialog(
            "Remove \"\(pendingRemoval?.name ?? "")\"?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
        ) {
            Button("Remove", role: .destructive) {
                if let record = pendingRemoval { remove(record) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The key is deleted from the keychain. This peer can no longer connect afterwards, and this Mac can no longer connect to it.")
        }
    }

    private func peerBox(_ record: PeerRecord) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Name", text: nameBinding(record))
                        .textFieldStyle(.roundedBorder)
                    Button("Remove …") { pendingRemoval = record }
                }
                Toggle("May control this Mac", isOn: binding(record, \.mayControlThisMac))
                Toggle("Connection must be confirmed on this Mac", isOn: binding(record, \.requiresConfirmation))
                    .disabled(!record.mayControlThisMac)
                Toggle("May send files to this Mac", isOn: binding(record, \.maySendFilesToThisMac))
                    .disabled(!record.mayControlThisMac)
                    .help("Files dragged onto the viewer window on the other Mac are saved to the Downloads folder of this Mac.")
                Toggle("Share the clipboard with this peer", isOn: binding(record, \.sharesClipboard))
                    .help("Copied text is exchanged during a remote session, in both directions, if both Macs have turned this on. Passwords that a password manager marks as confidential are not sent.")
                HStack {
                    Text(revealed[record.id] ?? String(repeating: "•", count: 24))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(revealed[record.id] == nil ? String(localized: "Show") : String(localized: "Hide")) { toggleReveal(record) }
                    Button("Copy key") { copy(record) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var trimmedName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func nameBinding(_ record: PeerRecord) -> Binding<String> {
        Binding(
            get: { record.name },
            set: { name in
                var changed = record
                changed.name = name
                store.update(changed)
                reload()
            })
    }

    private func binding(_ record: PeerRecord, _ keyPath: WritableKeyPath<PeerRecord, Bool>) -> Binding<Bool> {
        Binding(
            get: { record[keyPath: keyPath] },
            set: { value in
                var changed = record
                changed[keyPath: keyPath] = value
                store.update(changed)
                if value, keyPath == \PeerRecord.maySendFilesToThisMac {
                    // macOS fragt beim ersten Zugriff auf «Downloads» nach. Besser jetzt, solange jemand am Mac
                    // sitzt, als später mitten in einer Fernsteuerung.
                    if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                        _ = try? FileManager.default.contentsOfDirectory(atPath: downloads.path)
                    }
                }
                reload()
            })
    }

    private func reload() {
        records = store.records
    }

    private func code(_ record: PeerRecord) -> String? {
        do {
            guard let code = try store.code(for: record.id) else {
                show(String(localized: "There is no key for \"\(record.name)\" in the keychain."), isError: true)
                return nil
            }
            return code
        } catch {
            show(String(localized: "Keychain error: \(String(describing: error))"), isError: true)
            return nil
        }
    }

    private func toggleReveal(_ record: PeerRecord) {
        if revealed[record.id] != nil {
            revealed[record.id] = nil
        } else if let code = code(record) {
            revealed[record.id] = code
        }
    }

    private func copy(_ record: PeerRecord) {
        guard let code = code(record) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        // Als vertraulich kennzeichnen (Konvention von nspasteboard.org, wie es Passwort-Manager tun): Die
        // gemeinsame Zwischenablage schickt den Schlüssel dann nicht an einen anderen Mac, und Verlaufs-Programme
        // merken ihn sich nicht. Einfügen geht wie gewohnt.
        NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        show(String(localized: "Key of \"\(record.name)\" copied. After pasting on the other Mac, copy something else."), isError: false)
    }

    private func createPeer() {
        do {
            let record = try store.create(name: trimmedName)
            newName = ""
            reload()
            show(String(localized: "\"\(record.name)\" created, without permissions for now. Copy the key and import it on the other Mac."), isError: false)
        } catch {
            show(String(localized: "Key could not be saved: \(String(describing: error))"), isError: true)
        }
    }

    private func importPeer() {
        do {
            let record = try store.importCode(input, name: trimmedName)
            input = ""
            newName = ""
            revealed[record.id] = nil
            reload()
            show(String(localized: "Key for \"\(record.name)\" imported. Please check the permissions."), isError: false)
        } catch PairingKeyStore.StoreError.invalidKey {
            show(String(localized: "That is not a valid pairing key."), isError: true)
        } catch PeerStore.ImportError.alreadyExists(let name) {
            show(String(localized: "This key belongs to a peer that already exists here: \"\(name)\". To replace it, choose \"Remove …\" there first."), isError: true)
        } catch {
            show(String(localized: "Key could not be saved: \(String(describing: error))"), isError: true)
        }
    }

    private func remove(_ record: PeerRecord) {
        do {
            try store.remove(id: record.id)
            revealed[record.id] = nil
            reload()
            show(String(localized: "\"\(record.name)\" removed."), isError: false)
        } catch {
            show(String(localized: "Removal failed: \(String(describing: error))"), isError: true)
        }
    }

    private func show(_ text: String, isError: Bool) {
        message = text
        messageIsError = isError
    }
}
