import Foundation
import Testing
@testable import RemoteCore

private func credential(_ identity: String) throws -> PairingCredential {
    PairingCredential(identity: identity, key: try PairingKeyStore.generate())
}

// MARK: - Nachweis

@Test func proofIsValidOnlyForItsKeyAndSession() throws {
    let bob = try credential("bob")
    let own = try credential("eigene")
    let session = Data(repeating: 7, count: 32)
    let proof = PeerProof(credential: bob, sessionSecret: session)
    #expect(proof.isValid(key: bob.key, sessionSecret: session))
    // Anderer Schlüssel: Der Nachweis gilt nicht.
    #expect(!proof.isValid(key: own.key, sessionSecret: session))
    // Andere Sitzung: Ein mitgeschnittener Nachweis ist wertlos.
    #expect(!proof.isValid(key: bob.key, sessionSecret: Data(repeating: 8, count: 32)))
}

@Test func proofWithClaimedIdentityOfAnotherPeerFails() throws {
    let bob = try credential("bob")
    let own = try credential("eigene")
    let session = Data(repeating: 1, count: 32)
    // Bobs Mac behauptet, «eigene» zu sein, kann aber nur mit dem eigenen Schlüssel rechnen.
    var forged = PeerProof(credential: bob, sessionSecret: session)
    forged.identity = own.identity
    #expect(!forged.isValid(key: own.key, sessionSecret: session))
}

@Test func proofRoundTripAndGarbage() throws {
    let proof = PeerProof(credential: try credential("a1b2"), sessionSecret: Data(repeating: 3, count: 32))
    #expect(try PeerProof(decoding: proof.encoded()) == proof)
    #expect(throws: PayloadError.self) { try PeerProof(decoding: Data()) }
    #expect(throws: PayloadError.self) { try PeerProof(decoding: proof.encoded().dropLast()) }
    #expect(throws: PayloadError.self) { try PeerProof(decoding: Data([9]) + proof.encoded().dropFirst()) }
    #expect(throws: PayloadError.self) { try PeerProof(decoding: proof.encoded() + Data([0])) }
}

// MARK: - Zulassung beim Host

@Test func provenPeerGetsItsOwnSetting() throws {
    let peers = [
        HostPeer(credential: try credential("eigene"), name: "Eigene Macs", requiresConfirmation: false),
        HostPeer(credential: try credential("alice"), name: "Alice", requiresConfirmation: true),
    ]
    #expect(HostAdmission.decide(provenIdentity: "eigene", peers: peers) == .accept(name: "Eigene Macs", requiresConfirmation: false))
    #expect(HostAdmission.decide(provenIdentity: "alice", peers: peers) == .accept(name: "Alice", requiresConfirmation: true))
    #expect(HostAdmission.decide(provenIdentity: "fremd", peers: peers) == .reject)
}

@Test func unprovenViewerGetsStrictestSetting() throws {
    let relaxed = HostPeer(credential: try credential("eigene"), name: "Eigene Macs", requiresConfirmation: false)
    let strict = HostPeer(credential: try credential("alice"), name: "Alice", requiresConfirmation: true)
    // Genau ein Schlüssel: Die Gegenstelle steht durch den Handshake fest.
    #expect(HostAdmission.decide(provenIdentity: nil, peers: [relaxed]) == .accept(name: "Eigene Macs", requiresConfirmation: false))
    #expect(HostAdmission.decide(provenIdentity: nil, peers: [strict]) == .accept(name: "Alice", requiresConfirmation: true))
    // Mehrere Schlüssel, kein Nachweis: Rückfrage, sobald eine Gegenstelle sie verlangt.
    #expect(HostAdmission.decide(provenIdentity: nil, peers: [relaxed, strict]) == .accept(name: nil, requiresConfirmation: true))
    #expect(HostAdmission.decide(provenIdentity: nil, peers: [relaxed, relaxed]) == .accept(name: nil, requiresConfirmation: false))
    #expect(HostAdmission.decide(provenIdentity: nil, peers: []) == .reject)
}

// MARK: - Verzeichnis und Übernahme

@Test func existingSharedKeyBecomesFirstPeerWithItsOldRights() {
    let directory = PeerDirectory.initial(hasLegacyKey: true)
    #expect(directory.records == [
        // Der Name folgt der Sprache des Mac; der Wortlaut wird in den Lokalisierungs-Tests geprüft.
        PeerRecord(id: PairingTransport.legacyIdentity, name: PeerDirectory.legacyName, mayControlThisMac: true, requiresConfirmation: false)
    ])
    #expect(PeerDirectory.initial(hasLegacyKey: false).records.isEmpty)
}

@Test func newPeersStartWithoutRights() {
    let record = PeerRecord.new(id: "abc", name: "Bob")
    #expect(!record.mayControlThisMac)
    #expect(record.requiresConfirmation)
}

@Test func directoryAddReplacesAndRemoves() throws {
    var directory = PeerDirectory()
    directory.add(.new(id: "a", name: "Eins"))
    directory.add(.new(id: "b", name: "Zwei"))
    directory.add(PeerRecord(id: "a", name: "Umbenannt", mayControlThisMac: true, requiresConfirmation: false))
    #expect(directory.records.map(\.name) == ["Umbenannt", "Zwei"])
    directory.remove(id: "a")
    #expect(directory.records.map(\.id) == ["b"])
    #expect(directory.record(id: "a") == nil)
    let decoded = try JSONDecoder().decode(PeerDirectory.self, from: JSONEncoder().encode(directory))
    #expect(decoded == directory)
}

// MARK: - Schlüsseltext und Schlüsselbund-Eintrag

@Test func pairingCodeRoundTrip() throws {
    let fresh = try credential(PeerIdentity.generate())
    let text = PairingCode.text(for: fresh)
    #expect(text.hasPrefix("ra1:\(fresh.identity):"))
    #expect(try PairingCode.credential(fromText: " \(text)\n") == fresh)
}

@Test func legacyKeyKeepsItsOldTextForm() throws {
    let legacy = try credential(PairingTransport.legacyIdentity)
    let text = PairingCode.text(for: legacy)
    // Ältere Fassungen lesen genau diese Form ein.
    #expect(try PairingKeyStore.key(fromText: text) == legacy.key)
    #expect(try PairingCode.credential(fromText: text) == legacy)
}

@Test func pairingCodeRejectsGarbage() {
    for text in ["", "ra1:abc", "ra2:abc:AAAA", "ra1::AAAA", "ra1:ABC DEF:AAAA", "ra1:abc:zu-kurz", "ra1:a:b:c"] {
        #expect(throws: PairingKeyStore.StoreError.invalidKey) { try PairingCode.credential(fromText: text) }
    }
}

@Test func generatedIdentitiesAreValidAndDistinct() {
    let first = PeerIdentity.generate()
    #expect(PeerIdentity.isValid(first))
    #expect(first.count == 16)
    #expect(first != PeerIdentity.generate())
    #expect(!PeerIdentity.isValid("mit leerzeichen"))
    #expect(!PeerIdentity.isValid(String(repeating: "a", count: 65)))
}

@Test func legacyKeyKeepsItsKeychainEntry() {
    #expect(PairingKeyStore.account(for: PairingTransport.legacyIdentity) == "pairing-key")
    #expect(PairingKeyStore.account(for: "a1b2") == "peer-a1b2")
}

// MARK: - Recht «Dateien senden»

@Test func sendingFilesIsASeparateRightAndOffByDefault() {
    #expect(!PeerRecord.new(id: "a", name: "Eins").maySendFilesToThisMac)
    #expect(!PeerRecord(id: "a", name: "Eins", mayControlThisMac: true, requiresConfirmation: false).maySendFilesToThisMac)
    #expect(!(PeerDirectory.initial(hasLegacyKey: true).records.first?.maySendFilesToThisMac ?? true))
}

@Test func recordsStoredBeforeFileTransferReadAsNotAllowed() throws {
    // So hat Version 0.4.5 eine Gegenstelle abgelegt.
    let stored = #"{"records":[{"id":"a","name":"Eins","mayControlThisMac":true,"requiresConfirmation":false}]}"#
    let directory = try JSONDecoder().decode(PeerDirectory.self, from: Data(stored.utf8))
    let record = try #require(directory.record(id: "a"))
    #expect(record.mayControlThisMac && !record.requiresConfirmation)
    #expect(!record.maySendFilesToThisMac)

    var changed = directory
    changed.add(PeerRecord(id: "a", name: "Eins", mayControlThisMac: true, requiresConfirmation: false, maySendFilesToThisMac: true))
    let reread = try JSONDecoder().decode(PeerDirectory.self, from: JSONEncoder().encode(changed))
    #expect(reread.record(id: "a")?.maySendFilesToThisMac == true)
}

@Test func filesAreOnlyAcceptedFromAProvenPeerWithTheRight() throws {
    let plain = HostPeer(credential: try credential("eigene"), name: "Eigene Macs", requiresConfirmation: false)
    let trusted = HostPeer(credential: try credential("alice"), name: "Alice", requiresConfirmation: true, maySendFiles: true)
    #expect(!plain.maySendFiles)
    #expect(HostAdmission.maySendFiles(provenIdentity: "alice", peers: [plain, trusted]))
    #expect(!HostAdmission.maySendFiles(provenIdentity: "eigene", peers: [plain, trusted]))
    #expect(!HostAdmission.maySendFiles(provenIdentity: "fremd", peers: [plain, trusted]))
    // Ohne Nachweis nie – auch wenn nur dieser eine Schlüssel in Frage kommt.
    #expect(!HostAdmission.maySendFiles(provenIdentity: nil, peers: [trusted]))
}
