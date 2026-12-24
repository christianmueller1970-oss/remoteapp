import Foundation
import Testing
@testable import RemoteCore

@Suite struct PeerDirectoryStartupTests {
    private func encoded(_ records: [PeerRecord]) throws -> Data {
        try JSONEncoder().encode(PeerDirectory(records: records))
    }

    @Test func firstStartTakesOverTheLegacyKeyWithItsOldRights() {
        let startup = PeerDirectory.startup(stored: nil, legacyTakeoverBlocked: false, hasLegacyKey: { true })
        #expect(startup.needsSave)
        #expect(!startup.isDamaged)
        let record = startup.directory.record(id: PairingTransport.legacyIdentity)
        #expect(record?.mayControlThisMac == true)
        #expect(record?.requiresConfirmation == false)
    }

    @Test func firstStartWithoutLegacyKeyIsEmptyAndSavesNothing() {
        let startup = PeerDirectory.startup(stored: nil, legacyTakeoverBlocked: false, hasLegacyKey: { false })
        #expect(startup == .init(directory: PeerDirectory(), needsSave: false, isDamaged: false))
    }

    @Test func storedDirectoryIsReadUnchanged() throws {
        let restricted = PeerRecord(
            id: PairingTransport.legacyIdentity, name: "alice", mayControlThisMac: false, requiresConfirmation: true)
        let other = PeerRecord.new(id: PeerIdentity.generate(), name: "bob")
        let startup = PeerDirectory.startup(
            stored: try encoded([restricted, other]), legacyTakeoverBlocked: false, hasLegacyKey: { true })
        #expect(startup.directory.records == [restricted, other])
        #expect(!startup.needsSave)
        #expect(!startup.isDamaged)
    }

    /// Der Fall, um den es geht: Unlesbares darf dem alten Schlüssel nicht wieder alle Rechte geben.
    @Test func damagedDirectoryGrantsNothingAndNeverAsksTheKeychain() {
        for stored in [Data("kein JSON".utf8), Data(), Data("{\"records\": 7}".utf8)] {
            var asked = false
            let startup = PeerDirectory.startup(stored: stored, legacyTakeoverBlocked: false, hasLegacyKey: {
                asked = true
                return true
            })
            #expect(startup.isDamaged)
            #expect(startup.directory.records.isEmpty)
            #expect(!startup.needsSave)
            #expect(!asked)
        }
    }

    /// Nach dem Neueinrichten ist das Verzeichnis wieder lesbar, der alte Schlüssel liegt aber noch im
    /// Schlüsselbund: Er wird nicht hinterrücks beim nächsten Start übernommen.
    @Test func afterDamageTheLegacyKeyIsNeverTakenOverAgain() throws {
        let fresh = PeerRecord.new(id: PeerIdentity.generate(), name: "alice")
        let startup = PeerDirectory.startup(
            stored: try encoded([fresh]), legacyTakeoverBlocked: true, hasLegacyKey: { true })
        #expect(startup.directory.records == [fresh])
        #expect(!startup.needsSave)
        let empty = PeerDirectory.startup(stored: nil, legacyTakeoverBlocked: true, hasLegacyKey: { true })
        #expect(empty.directory.records.isEmpty)
    }

    @Test func legacyKeyIsStillTakenOverIntoAReadableDirectoryThatLacksIt() throws {
        let other = PeerRecord.new(id: PeerIdentity.generate(), name: "bob")
        let startup = PeerDirectory.startup(
            stored: try encoded([other]), legacyTakeoverBlocked: false, hasLegacyKey: { true })
        #expect(startup.needsSave)
        #expect(startup.directory.records.count == 2)
    }
}
