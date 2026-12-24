import Foundation
import Testing
@testable import RemoteViewerKit

@Suite struct MeasurementLogTests {
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("measurement-log-\(UUID().uuidString)")
    }

    @Test func writesNothingUntilEnabled() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = MeasurementLog(directory: directory)
        log.append("lost")
        log.flush()
        #expect(!FileManager.default.fileExists(atPath: log.file.path))
    }

    @Test func stampsEachLineInUTCAndStopsWhenDisabled() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = MeasurementLog(directory: directory, now: { Date(timeIntervalSince1970: 1_798_145_021) })
        log.setEnabled(true)
        log.append("first")
        log.append("second")
        log.setEnabled(false)
        log.append("after")
        log.flush()
        let text = try String(contentsOf: log.file, encoding: .utf8)
        #expect(text == "2026-12-24T20:43:41Z first\n2026-12-24T20:43:41Z second\n")
    }

    @Test func appendsAcrossSessionsAndRotatesWhenLarge() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = MeasurementLog(directory: directory)
        log.setEnabled(true)
        log.append("kept")
        log.setEnabled(false)
        log.setEnabled(true)
        log.append("added")
        log.setEnabled(false)
        #expect(try String(contentsOf: log.file, encoding: .utf8).split(separator: "\n").count == 2)

        try Data(count: MeasurementLog.maxBytes + 1).write(to: log.file)
        log.setEnabled(true)
        log.append("fresh")
        log.setEnabled(false)
        #expect(try String(contentsOf: log.file, encoding: .utf8).hasSuffix("fresh\n"))
        #expect(try String(contentsOf: log.file, encoding: .utf8).split(separator: "\n").count == 1)
        let old = directory.appendingPathComponent("measurements.old.log")
        #expect(try Data(contentsOf: old).count == MeasurementLog.maxBytes + 1)
    }
}
