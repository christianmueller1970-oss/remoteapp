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
            Text("Jede Gegenstelle hat ihren eigenen Schlüssel. Beide Macs brauchen denselben Schlüssel; die Rechte stellt jeder Mac für sich ein.")
                .fixedSize(horizontal: false, vertical: true)

            if records.isEmpty {
                Text("Noch keine Gegenstelle eingerichtet.")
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

            GroupBox("Neue Gegenstelle") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name, z. B. MacBook im Büro", text: $newName)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Neuen Schlüssel erzeugen", action: createPeer)
                            .disabled(trimmedName.isEmpty)
                        Text("oder vorhandenen übernehmen:")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        SecureField("Schlüssel der Gegenstelle hier einfügen", text: $input)
                            .textFieldStyle(.roundedBorder)
                        Button("Übernehmen", action: importPeer)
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
            "«\(pendingRemoval?.name ?? "")» entfernen?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
        ) {
            Button("Entfernen", role: .destructive) {
                if let record = pendingRemoval { remove(record) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Der Schlüssel wird aus dem Schlüsselbund gelöscht. Diese Gegenstelle kann sich danach nicht mehr verbinden, und dieser Mac nicht mehr zu ihr.")
        }
    }

    private func peerBox(_ record: PeerRecord) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Name", text: nameBinding(record))
                        .textFieldStyle(.roundedBorder)
                    Button("Entfernen …") { pendingRemoval = record }
                }
                Toggle("Darf diesen Mac steuern", isOn: binding(record, \.mayControlThisMac))
                Toggle("Verbindung muss an diesem Mac bestätigt werden", isOn: binding(record, \.requiresConfirmation))
                    .disabled(!record.mayControlThisMac)
                HStack {
                    Text(revealed[record.id] ?? String(repeating: "•", count: 24))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(revealed[record.id] == nil ? "Anzeigen" : "Verbergen") { toggleReveal(record) }
                    Button("Schlüssel kopieren") { copy(record) }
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
                reload()
            })
    }

    private func reload() {
        records = store.records
    }

    private func code(_ record: PeerRecord) -> String? {
        do {
            guard let code = try store.code(for: record.id) else {
                show("Für «\(record.name)» liegt kein Schlüssel im Schlüsselbund.", isError: true)
                return nil
            }
            return code
        } catch {
            show("Schlüsselbund-Fehler: \(error)", isError: true)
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
        show("Schlüssel von «\(record.name)» kopiert. Nach dem Einfügen am anderen Mac etwas anderes kopieren.", isError: false)
    }

    private func createPeer() {
        do {
            let record = try store.create(name: trimmedName)
            newName = ""
            reload()
            show("«\(record.name)» angelegt, noch ohne Rechte. Schlüssel kopieren und am anderen Mac übernehmen.", isError: false)
        } catch {
            show("Schlüssel konnte nicht gespeichert werden: \(error)", isError: true)
        }
    }

    private func importPeer() {
        do {
            let record = try store.importCode(input, name: trimmedName)
            input = ""
            newName = ""
            revealed[record.id] = nil
            reload()
            show("Schlüssel für «\(record.name)» übernommen. Rechte bitte prüfen.", isError: false)
        } catch PairingKeyStore.StoreError.invalidKey {
            show("Das ist kein gültiger Pairing-Schlüssel.", isError: true)
        } catch PeerStore.ImportError.alreadyExists(let name) {
            show("Dieser Schlüssel gehört zu einer Gegenstelle, die es hier schon gibt: «\(name)». Zum Ersetzen zuerst dort «Entfernen …» wählen.", isError: true)
        } catch {
            show("Schlüssel konnte nicht gespeichert werden: \(error)", isError: true)
        }
    }

    private func remove(_ record: PeerRecord) {
        do {
            try store.remove(id: record.id)
            revealed[record.id] = nil
            reload()
            show("«\(record.name)» entfernt.", isError: false)
        } catch {
            show("Entfernen fehlgeschlagen: \(error)", isError: true)
        }
    }

    private func show(_ text: String, isError: Bool) {
        message = text
        messageIsError = isError
    }
}
