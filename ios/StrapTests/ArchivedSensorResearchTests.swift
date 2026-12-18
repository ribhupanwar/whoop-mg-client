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

extension ArchivedSensorResearchTests {
    func testSelectedWindowIncludesEveryRetainedRevisionExceptV18() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.sqlite")
        let db = try HistoryDatabase(url: url)
        let revisions: [UInt8] = [9, 10, 11, 12, 16, 17, 19, 20, 21, 22, 24, 25, 26]
        let frames = revisions.map { frame($0, second: 100) } + [
            frame(18, second: 100), frame(20, second: 99), frame(26, second: 102)
        ]
        XCTAssertEqual(try db.commitRevisionEvidence(source: "capture:a", frames: frames), frames.count)
        let reader = try HistoryDatabase(url: url, readOnly: true)
        let result = try ArchivedSensorResearch.runWindow(database: reader, startUnix: 100, endUnix: 102)
        XCTAssertTrue(result.archive.complete)
        XCTAssertEqual(result.startUnix, 100)
        XCTAssertEqual(result.endUnix, 102)
        XCTAssertEqual(result.archive.scannedRecords, revisions.count)
        XCTAssertEqual(Set(result.archive.captures.map(\.revision)), Set(revisions.map(Int.init)))
        XCTAssertTrue(result.archive.captures.allSatisfy { $0.firstUnix == 100 && $0.lastUnix == 100 })
        XCTAssertNil(result.motion, "Partial-axis V21 must not claim complete paired motion")
        XCTAssertNil(try db.metadata("last_history_chunk"))
        XCTAssertEqual(result, try JSONDecoder().decode(ArchivedSensorResearch.WindowReport.self,
            from: JSONEncoder().encode(result)))
    }

    func testSelectedMotionRejectsConflictsAndCrossWindowBlocksWithoutPoolingSources() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("test.sqlite"))
        func full(_ second: UInt8) -> [UInt8] {
            var bytes = frame(21, second: second)
            bytes[16] = 100
            bytes[622] = 100
            bytes[421] = 16
            return bytes
        }
        let competing = Array(full(101).prefix(13))
        var straddling = full(102)
        straddling[11] = 1
        _ = try db.commitRevisionEvidence(source: "capture:a", frames: [
            full(100), full(101), competing, straddling
        ])
        _ = try db.commitRevisionEvidence(source: "capture:b", frames: [
            full(100), full(101), full(101)
        ])
        let result = try ArchivedSensorResearch.runWindow(database: db, startUnix: 100, endUnix: 103)
        let motion = try XCTUnwrap(result.motion)
        XCTAssertEqual(motion.source, "capture:b")
        XCTAssertEqual(motion.observedSeconds, 2, "No duplicate or cross-capture coverage inflation")
        XCTAssertEqual(motion.startUnix, 100)
        XCTAssertEqual(motion.endUnix, 103)
        let a = try XCTUnwrap(result.archive.captures.first { $0.source == "capture:a" && $0.revision == 21 })
        XCTAssertEqual(a.conflictingSeconds, 1)
        let incomplete = try ArchivedSensorResearch.runWindow(database: db, startUnix: 100,
            endUnix: 103, recordLimit: 1)
        XCTAssertFalse(incomplete.archive.complete)
        XCTAssertNil(incomplete.motion)
        let cancelled = try ArchivedSensorResearch.runWindow(database: db, startUnix: 100,
            endUnix: 103, shouldContinue: { false })
        XCTAssertFalse(cancelled.archive.complete)
        XCTAssertNil(cancelled.motion)
        XCTAssertThrowsError(try ArchivedSensorResearch.runWindow(database: db, startUnix: 103, endUnix: 100))
    }
}

extension ArchivedSensorResearchTests {
    func testOpticalPulseAlignmentRequiresSameSourceExactHeaderAndContainedWindows() throws {
        var evidence = ArchivedSensorResearch.OpticalAlignmentAccumulator(startUnix: 100, endUnix: 120)
        func header(_ version: Int, _ second: UInt32, index: UInt32 = 1, subsec: Int = 0) -> BandRecordHeader {
            BandRecordHeader(version: version, flags: 0x80, recordIndex: index,
                             unix: second, subsecQ15: subsec)
        }
        evidence.pulse(source: "a", header: header(20, 111), duration: 12, bpm: 70)
        evidence.pulse(source: "a", header: header(26, 111), duration: 8, bpm: 72)
        evidence.pulse(source: "a", header: header(20, 112), duration: 12, bpm: 70)
        evidence.pulse(source: "a", header: header(26, 112), duration: 8, bpm: 80)
        // Same second but different capture, sequence or phase must not pair.
        evidence.pulse(source: "b", header: header(26, 113), duration: 8, bpm: 70)
        evidence.pulse(source: "a", header: header(20, 113), duration: 12, bpm: 70)
        evidence.pulse(source: "a", header: header(20, 114), duration: 12, bpm: 70)
        evidence.pulse(source: "a", header: header(26, 114, index: 2), duration: 8, bpm: 70)
        evidence.pulse(source: "a", header: header(20, 115), duration: 12, bpm: 70)
        evidence.pulse(source: "a", header: header(26, 115, subsec: 1), duration: 8, bpm: 70)
        // The 12-second and fractional last-second windows cross a boundary.
        evidence.pulse(source: "a", header: header(20, 110), duration: 12, bpm: 70)
        evidence.pulse(source: "a", header: header(26, 110), duration: 8, bpm: 70)
        evidence.pulse(source: "a", header: header(20, 119, subsec: 1), duration: 12, bpm: 70)
        evidence.pulse(source: "a", header: header(26, 119, subsec: 1), duration: 8, bpm: 70)

        let result = try XCTUnwrap(evidence.finish().first { $0.source == "a" })
        XCTAssertEqual(result.pairedPulseWindows, 2)
        XCTAssertEqual(result.withinFiveBPM, 1)
        XCTAssertEqual(result.absolutePulseDifferenceBPM.count, 2)
        XCTAssertEqual(result.absolutePulseDifferenceBPM.mean, 6)
        XCTAssertEqual(evidence.finish().first { $0.source == "b" }?.pairedPulseWindows, 0)
    }

    func testEmbeddedV22PIPIsComparedAtEmbeddedTimeWithoutCountingExtraPulse() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("test.sqlite"))
        func carrier(_ embedded: UInt8, carrier: UInt8, copy: [UInt8], index: UInt8 = 1) -> [UInt8] {
            var bytes = frame(22, second: carrier, index: index)
            bytes[13] = 5
            bytes[15] = embedded
            bytes.replaceSubrange(21..<83, with: copy[13..<75])
            bytes[175] = 0xA5 // stale tail is not part of copied PIP
            return bytes
        }
        let pip100 = frame(26, second: 100)
        let pip101 = frame(26, second: 101)
        let pip102 = frame(26, second: 102)
        var different = pip101
        different[13] = 4
        var conflict = pip102
        conflict[13] = 5
        let a = [
            pip100, pip101, pip102, conflict,
            carrier(100, carrier: 110, copy: pip100),
            carrier(100, carrier: 111, copy: pip100),
            carrier(101, carrier: 112, copy: different),
            carrier(102, carrier: 113, copy: pip102),
            carrier(103, carrier: 114, copy: pip100)
        ]
        _ = try db.commitRevisionEvidence(source: "capture:a", frames: a)
        _ = try db.commitRevisionEvidence(source: "capture:b", frames: [frame(26, second: 103)])
        let result = try ArchivedSensorResearch.runWindow(database: db, startUnix: 100, endUnix: 120)
        let aligned = try XCTUnwrap(result.opticalAlignment?.first { $0.source == "capture:a" })
        XCTAssertEqual(aligned.embeddedPIPSeconds, 4)
        XCTAssertEqual(aligned.identicalPIPSeconds, 1)
        XCTAssertEqual(aligned.differentPIPSeconds, 1)
        XCTAssertEqual(aligned.ambiguousPIPSeconds, 1)
        XCTAssertEqual(aligned.missingPIPTwins, 1)
        XCTAssertEqual(aligned.pairedPulseWindows, 0)
        XCTAssertEqual(result.archive.pulseCandidates, 0)
        let partial = try ArchivedSensorResearch.runWindow(database: db, startUnix: 100,
            endUnix: 120, recordLimit: 2)
        XCTAssertNil(partial.opticalAlignment)
    }
}

extension ArchivedSensorResearchTests {
    func testMotionAlignmentUsesAccelDuringGyroWarmupAndRequiresExactCanonicalIdentity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("test.sqlite"))

        func block(_ second: UInt8, index: UInt8 = 1, subsec: UInt8 = 0,
                   gyro: Bool = false, clipped: Bool = false) -> [UInt8] {
            var b = frame(21, second: second, index: index)
            b[11] = subsec
            b[16] = 100
            b[622] = gyro ? 100 : 0
            // z-axis, stationary 1 g; adjacent 0.25 g step in the middle.
            for i in 0..<100 {
                b[421 + 2*i] = i < 50 ? 16 : 20
            }
            if clipped { b[420] = 0; b[421] = 128 }
            return b
        }

        func sample(_ second: UInt32, index: UInt32 = 1, subsec: Int = 0,
                    hr: Int = 65, motion: Double? = 0.25) -> V18Sample {
            V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
                recordIndex: index, unix: second, subsecQ15: subsec),
                heartRate: hr, dynamicAccelG: motion)
        }
        _ = try db.commit([
            sample(100), sample(101), sample(102, index: 2), sample(103, hr: 0),
            sample(104), sample(105), sample(129, subsec: 1), sample(130, motion: nil)
        ])
        var conflict = block(105)
        conflict[420] = 1
        _ = try db.commitRevisionEvidence(source: "capture:a", frames: [
            block(100), block(100), block(101, gyro: true), block(102),
            block(103), block(104, clipped: true), block(105), conflict,
            block(106), block(129, subsec: 1), block(130), block(159, subsec: 1)
        ])
        _ = try db.commitRevisionEvidence(source: "capture:b", frames: [block(100)])
        let result = try ArchivedSensorResearch.runWindow(database: db, startUnix: 100, endUnix: 160)
        let a = try XCTUnwrap(result.motionAlignment?.first { $0.source == "capture:a" })
        XCTAssertEqual(a.fullAccelerationSeconds, 7)
        XCTAssertEqual(a.missingCanonicalSeconds, 1)
        XCTAssertEqual(a.mismatchedHeaderSeconds, 1)
        XCTAssertEqual(a.unusableCanonicalSeconds, 1)
        XCTAssertEqual(a.pairedSeconds, 4)
        XCTAssertEqual(a.v18AbsoluteDifferenceG.count, 3)
        XCTAssertEqual(a.v18AbsoluteDifferenceG.mean ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(a.epochs.count, 2)
        XCTAssertEqual(a.epochs[0].startUnix, 100)
        XCTAssertEqual(a.epochs[0].pairedSeconds, 2)
        XCTAssertEqual(a.epochs[0].angularSpeedDPS.count, 1)
        XCTAssertEqual(a.epochs[0].adjacentMagnitudeDeltaG.mean ?? -1, 0.25, accuracy: 0.0001)
        XCTAssertEqual(a.epochs[1].startUnix, 130)
        XCTAssertEqual(a.epochs[1].pairedSeconds, 1)
        XCTAssertEqual(a.epochs[1].v18AbsoluteDifferenceG.count, 0)
        XCTAssertEqual(a.epochs[1].angularSpeedDPS.count, 0)
        XCTAssertEqual(result.motionAlignment?.first { $0.source == "capture:b" }?.pairedSeconds, 1)
        XCTAssertEqual(result, try JSONDecoder().decode(ArchivedSensorResearch.WindowReport.self,
            from: JSONEncoder().encode(result)))
        let partial = try ArchivedSensorResearch.runWindow(database: db, startUnix: 100,
            endUnix: 160, recordLimit: 2)
        XCTAssertNil(partial.motionAlignment)
    }
}
