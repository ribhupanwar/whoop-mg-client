import XCTest
@testable import Strap

final class ArchivedSensorResearchTests: XCTestCase {
    private func frame(_ revision: UInt8, second: UInt8, index: UInt8 = 1) -> [UInt8] {
        let size: Int
        switch revision {
        case 16: size = 1572
        case 17: size = 228
        case 20: size = 2128
        case 21: size = 1232
        case 22: size = 176
        default: size = 76
        }
        var bytes = [UInt8](repeating: 0, count: size)
        bytes[0] = 0x2f; bytes[1] = revision; bytes[2] = 0x80
        bytes[3] = index; bytes[7] = second
        if revision == 21 { bytes[16] = 25 } // acceleration only, gyro absent
        if revision == 22 { bytes[13] = 6 } // three 25-sample acceleration axes
        if revision == 26 { bytes[74] = 1 }
        return bytes
    }

    func testArchivedFeaturesRemainSeparateAndRereadPreviouslyIndexedData() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("test.sqlite"))
        var conflicting = frame(26, second: 102, index: 2)
        conflicting[15] = 4
        let frames = [frame(20, second: 100), frame(21, second: 100),
                      frame(22, second: 100), frame(26, second: 101),
                      frame(26, second: 102), conflicting]
        XCTAssertEqual(try db.commitResearchRevisionEvidence(source: "capture:a", frames: frames), 6)
        XCTAssertEqual(try db.commitResearchRevisionEvidence(source: "capture:b", frames: [frame(26, second: 101)]), 1)
        let report = try ArchivedSensorResearch.run(database: db)
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.scannedRecords, 7)
        XCTAssertEqual(report.captures.count, 5)
        let imu = try XCTUnwrap(report.captures.first { $0.revision == 21 })
        XCTAssertEqual(imu.accelerationSamplesPerAxis, 25)
        XCTAssertEqual(imu.gyroSamplesPerAxis, 0)
        XCTAssertNil(imu.angularSpeedDPS.mean)
        let v22 = try XCTUnwrap(report.captures.first { $0.revision == 22 })
        XCTAssertEqual(v22.accelerationSamplesPerAxis, 25)
        XCTAssertEqual(v22.v22TagCounts[6], 1)
        let v26 = try XCTUnwrap(report.captures.first { $0.source == "capture:a" && $0.revision == 26 })
        XCTAssertEqual(v26.conflictingSeconds, 1)
        XCTAssertEqual(v26.decoded, 1)
        XCTAssertEqual(v26.declaredOpticalSamples, 25)
        XCTAssertEqual(v26.pulseCandidatesBPM.count, 0)
        XCTAssertNil(v26.pulseCandidatesBPM.mean)
        XCTAssertEqual(report, try ArchivedSensorResearch.run(database: db))
        XCTAssertTrue(try db.samples(from: 0, through: 1000).isEmpty)
        XCTAssertNil(try db.metadata("last_history_chunk"))
        let encoded = try JSONEncoder().encode(report)
        XCTAssertEqual(try JSONDecoder().decode(ArchivedSensorResearch.Report.self, from: encoded), report)
    }

    func testECGAndOpaqueHistoricalRevisionsRemainDistinct() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("test.sqlite"))
        var raw = frame(16, second: 100)
        raw[24] = 1
        raw[1526] = 1
        var filtered = frame(17, second: 100)
        filtered[24] = 2
        filtered[28] = 12
        var filtered2 = filtered
        filtered2[3] = 2
        let opaque: [UInt8] = [9,10,11,12,19,24,25]
        _ = try db.commitResearchRevisionEvidence(source: "capture:a", frames:
            [raw, filtered, filtered2] + opaque.map { frame($0, second: 100) })
        let report = try ArchivedSensorResearch.run(database: db)
        XCTAssertEqual(report.scannedRecords, 10)
        XCTAssertNil(try db.revisionEvidenceLatest(source: "capture:a", revision: 16))
        XCTAssertEqual(try db.researchRevisionEvidenceLatest(source: "capture:a", revision: 16), 100)
        XCTAssertEqual(report.decodedRecords, 3)
        XCTAssertEqual(report.ecgSamples, 5)
        XCTAssertEqual(report.opaqueRecords, 7)
        XCTAssertEqual(report.captures.first(where: { $0.revision == 16 })?.ecgLeadPairs, 1)
        XCTAssertEqual(report.captures.first(where: { $0.revision == 17 })?.decoded, 2)
        XCTAssertEqual(report.captures.first(where: { $0.revision == 24 })?.packetLengths[76], 1)
        XCTAssertTrue(try db.samples(from: 0, through: 1000).isEmpty)
    }

    func testBudgetAndCancellationDoNotPromoteAnUnfinishedSecond() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("test.sqlite"))
        _ = try db.commitResearchRevisionEvidence(source: "capture:a", frames: [
            frame(26, second: 100), frame(26, second: 100, index: 2), frame(26, second: 101)])
        let partial = try ArchivedSensorResearch.run(database: db, recordLimit: 1)
        XCTAssertFalse(partial.complete)
        XCTAssertEqual(partial.scannedRecords, 1)
        XCTAssertEqual(partial.decodedRecords, 0)
        let cancelled = try ArchivedSensorResearch.run(database: db, shouldContinue: { false })
        XCTAssertFalse(cancelled.complete)
        XCTAssertEqual(cancelled.scannedRecords, 0)
    }
}
