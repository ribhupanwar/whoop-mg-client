import Foundation
import SQLite3
import XCTest
@testable import Strap

final class PhysiologicalIntelligenceMaxTests: XCTestCase {
    private var utc: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func writeLE16(_ value: UInt16, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private func writeLE32(_ value: UInt32, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private func makeV21Frame(unix: UInt32, seq: UInt32, accelZRaw: Int16 = 4096) -> [UInt8] {
        var v21 = [UInt8](repeating: 0, count: 1232)
        v21[0] = 0x2F
        v21[1] = 21
        v21[2] = 0x80
        writeLE32(seq, into: &v21, offset: 3)
        writeLE32(unix, into: &v21, offset: 7)
        v21[13] = 4
        writeLE16(100, into: &v21, offset: 14)
        writeLE16(100, into: &v21, offset: 16)
        v21[18] = 3
        writeLE16(100, into: &v21, offset: 620)
        writeLE16(100, into: &v21, offset: 622)
        v21[624] = 5; v21[625] = 2
        for i in 0..<100 {
            writeLE16(UInt16(bitPattern: accelZRaw), into: &v21, offset: 420 + i * 2)
        }
        return v21
    }

    private func makeSample(
        _ unix: Int,
        hr: Int = 62,
        rr: [Int] = [960],
        accel: Double = 0.01,
        gravity: (Double, Double, Double)? = (0, 0, 1),
        skinTempC: Double? = nil,
        sleepState: Int? = nil
    ) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18, flags: 0x80,
                recordIndex: UInt32(truncatingIfNeeded: unix),
                unix: UInt32(truncatingIfNeeded: unix), subsecQ15: 0
            ),
            heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: accel,
            gravityXG: gravity?.0, gravityYG: gravity?.1, gravityZG: gravity?.2,
            stepCounter: nil, stepCadence: nil, activityClass: 0,
            skinTempC: skinTempC, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: sleepState,
            cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }

    func testGymR21RunsKeepPacketTimesAndBreakAtGapsAndWarmup() {
        let base: UInt32 = 1_796_000_000
        func frame(_ sec: UInt32, _ seq: UInt32) -> [UInt8] {
            var bytes = makeV21Frame(unix: base + sec, seq: seq)
            writeLE16(8_192, into: &bytes, offset: 11)
            return bytes
        }
        let first = frame(0, 10)
        var transportCopy = first
        transportCopy[0] = 0x2B
        var warmup = frame(2, 12)
        writeLE16(0, into: &warmup, offset: 622)
        var conflict = frame(6, 16)
        conflict[20] ^= 1
        let frames = [frame(7, 17), first, transportCopy, frame(1, 11), warmup,
                      frame(5, 15), frame(6, 16), conflict]
        var counts: [Int] = []
        var starts: [Double] = []
        var covered: [Int64: Range<Int64>] = [:]
        PhysiologicalFeatureProvider.forEachGymR21Window(frames) {
            counts.append($0.blocks.count)
            starts.append($0.startUnix - Double(base))
            PhysiologicalFeatureProvider.recordGymCoverage($0.support, in: &covered)
        }
        XCTAssertEqual(counts, [2, 1, 1])
        XCTAssertEqual(starts, [0.25, 5.25, 7.25])
        XCTAssertEqual(covered.count, 3, "Missing packet time is not observed rest")
    }

    func testGymR21BoundedOverlapDoesNotHideConflictAtWindowEdge() {
        let base: UInt32 = 1_796_000_000
        let frames: [[UInt8]] = (0..<600).map {
            makeV21Frame(unix: base + UInt32($0), seq: UInt32($0))
        }
        var baseline: [Int] = []
        PhysiologicalFeatureProvider.forEachGymR21Window(frames) { baseline.append($0.blocks.count) }
        XCTAssertEqual(baseline, [300, 300, 120])

        var disputed = frames[299]
        disputed[20] ^= 1
        var counts: [Int] = []
        var spans: [Range<Int64>] = []
        // Place the conflicting copy far from the first occurrence in input order.
        PhysiologicalFeatureProvider.forEachGymR21Window([disputed] + Array(frames.reversed())) {
            counts.append($0.blocks.count)
            spans.append($0.coverage)
        }
        XCTAssertEqual(counts, [299, 300])
        XCTAssertFalse(spans[0].overlaps(spans[1]))
        XCTAssertEqual(spans[1].lowerBound - spans[0].upperBound, 32_768)
    }

    func testGymR21WindowActivityGateCountsUniqueBlocksAndRetainsOverlap() {
        let base: UInt32 = 1_796_000_000
        var frames = (0..<301).map {
            makeV21Frame(unix: base + UInt32($0), seq: UInt32($0))
        }
        var duplicate = frames[299]
        duplicate[0] = 0x2B
        frames.append(duplicate)
        let active: Set<Int> = [0, 1, 239, 240, 299, 300, 301]
        var gateCounts: [Int] = []
        PhysiologicalFeatureProvider.forEachGymR21Window(frames, isActive: { active.contains($0) }) {
            gateCounts.append($0.activeBlockCount)
        }
        XCTAssertEqual(gateCounts, [5, 3],
                       "Transport copies are not extra activity; observed overlap still counts in each window")
    }

    func testGymR21OverlappingTickRangesAcrossPhaseBreakCannotMergeSetsOrRest() {
        let base: UInt32 = 1_796_000_000
        let frames = (0..<620).map { second -> [UInt8] in
            var frame = makeV21Frame(unix: base + UInt32(second), seq: UInt32(second))
            writeLE16(second < 310 ? 24_576 : 0, into: &frame, offset: 11)
            return frame
        }
        var windows: [PhysiologicalFeatureProvider.GymR21Support] = []
        var observed: [Int64: Range<Int64>] = [:]
        PhysiologicalFeatureProvider.forEachGymR21Window(frames) { run in
            windows.append(run.support)
            PhysiologicalFeatureProvider.recordGymCoverage(run.support, in: &observed)
        }
        XCTAssertEqual(windows.count, 4)
        guard windows.count == 4 else { return }
        XCTAssertEqual(observed.count, 2)
        XCTAssertTrue(windows[0].sharesSamples(with: windows[1]), "Same run retains 60-block overlap")
        XCTAssertEqual(windows[0].coverage.upperBound - windows[1].coverage.lowerBound, 60 * 32_768)
        XCTAssertTrue(windows[1].coverage.overlaps(windows[2].coverage), "Subsecond shift overlaps nominal ranges")
        XCTAssertFalse(windows[1].sharesSamples(with: windows[2]), "Distinct runs do not share acquired samples")
        XCTAssertTrue(PhysiologicalFeatureProvider.isObservedGymRest(
            start: Double(base) + 295, end: Double(base) + 308,
            priorRun: windows[0].runStartTick, nextRun: windows[1].runStartTick, observed: observed
        ))
        XCTAssertFalse(PhysiologicalFeatureProvider.isObservedGymRest(
            start: Double(base) + 304, end: Double(base) + 316,
            priorRun: windows[1].runStartTick, nextRun: windows[2].runStartTick, observed: observed
        ))
    }

    // MARK: - Phase 2: Full-night V21 IMU Persistence & Hydration

    func testV21IMUSummariesPersistAtomicallyAndHydrateBeyond300FrameTail() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhysMax-V21-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("history.sqlite")
        let db = try HistoryDatabase(url: dbURL)
        let baseUnix: UInt32 = 1_796_000_000
        let frames = (0..<360).map { i in
            makeV21Frame(unix: baseUnix + UInt32(i), seq: UInt32(1000 + i), accelZRaw: 4096)
        }
        let inserted = try db.commitRevisionEvidenceBatched(source: "band-A", frames: frames)
        XCTAssertEqual(inserted, 360)

        let summaries = try db.imuSecondSummaries(source: "band-A")
        XCTAssertEqual(summaries.count, 360, "All 360 persisted V21 seconds must hydrate beyond the 300-frame raw tail")
        XCTAssertEqual(summaries.first?.unix, Int(baseUnix))
        XCTAssertEqual(summaries.last?.unix, Int(baseUnix) + 359)
        XCTAssertTrue(try db.imuSecondSummaries(source: "band-B").isEmpty, "Device source isolation must hold")

        let provider = PhysiologicalFeatureProvider.build(
            deviceID: "band-A",
            archiveRevision: 1,
            hydrationGeneration: 1,
            samples: [],
            deepFrames: [],
            clockReliable: true,
            persistedIMUSummaries: summaries,
            now: Date(timeIntervalSince1970: Double(baseUnix) + 400)
        )
        XCTAssertEqual(provider.imuByUnix.count, 360)
        XCTAssertNotNil(provider.imuByUnix[Int(baseUnix)])
        XCTAssertNotNil(provider.imuByUnix[Int(baseUnix) + 359])
    }

    func testV21PartialUpgradeBackfillAndConflictingPostureAreNotCleanEvidence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhysMax-V21-Partial-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        let db = try HistoryDatabase(url: url)
        let source = "band-partial"
        let base: UInt32 = 1_796_000_000
        let frames = (0..<1100).map { makeV21Frame(unix: base + UInt32($0), seq: UInt32($0 + 1)) }
        _ = try db.commitRevisionEvidenceBatched(source: source, frames: frames)

        // Simulate legacy raw rows plus one summary already populated by new writes.
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(connection, "DELETE FROM imu_second_summary WHERE unix < 1796001099", nil, nil, nil), SQLITE_OK)
        sqlite3_close(connection)
        XCTAssertEqual(try db.imuSecondSummaries(source: source).count, 1024)
        XCTAssertTrue(try db.imuSummaryBackfillPending(source: source))
        let reopened = try HistoryDatabase(url: url)
        let recovered = try reopened.imuSecondSummaries(source: source)
        XCTAssertEqual(recovered.count, 1100)
        XCTAssertFalse(try reopened.imuSummaryBackfillPending(source: source))
        XCTAssertEqual(recovered.first?.unix, Int(base))
        // Same-identity divergent bytes must poison the derived second even
        // when the primary count and centered RMS do not change.
        let conflict = makeV21Frame(unix: base, seq: 1, accelZRaw: 2048)
        let outcome = try reopened.commitRevisionEvidenceBatchedAudited(source: source, frames: [conflict])
        XCTAssertEqual(outcome.conflictingPayloads, 1)
        XCTAssertEqual(try reopened.revisionEvidenceConflictCount(source: source), 1)
        let rows = try reopened.imuSecondSummaries(source: source)
        XCTAssertEqual(rows.first?.hasConflictingFrames, true)
        let provider = PhysiologicalFeatureProvider.build(
            deviceID: source, archiveRevision: 1, hydrationGeneration: 1,
            samples: [], deepFrames: [frames[0]], persistedIMUSummaries: rows,
            now: Date(timeIntervalSince1970: Double(base) + 1200))
        XCTAssertEqual(provider.imuByUnix[Int(base)]?.hasConflictingFrames, true)
        let query = provider.querySleepEpoch(expectedDeviceID: source, sleepSessionID: "conflict",
            epochStartUnix: Int(base), epochEndUnixExclusive: Int(base) + 1)
        XCTAssertNil(query.imuMovementIntensityG.value)
    }

    func testV21GyroQualityDistinguishesWarmupRailsAndMeasuredZero() throws {
        let base: UInt32 = 1_796_000_000
        let clean = makeV21Frame(unix: base, seq: 1)
        var warmup = makeV21Frame(unix: base + 1, seq: 2)
        writeLE16(0, into: &warmup, offset: 622)
        var rail = makeV21Frame(unix: base + 2, seq: 3)
        writeLE16(UInt16(bitPattern: Int16.min), into: &rail, offset: 632)
        writeLE16(UInt16(bitPattern: Int16.max), into: &rail, offset: 834)
        let cleanRecord = try XCTUnwrap(Gen5IMUBuffer.decode(clean))
        let warmupRecord = try XCTUnwrap(Gen5IMUBuffer.decode(warmup))
        let railRecord = try XCTUnwrap(Gen5IMUBuffer.decode(rail))
        XCTAssertEqual(cleanRecord.gyroRailSampleCount, 0)
        XCTAssertNil(warmupRecord.gyroRailSampleCount)
        XCTAssertEqual(railRecord.gyroRailSampleCount, 2)
        XCTAssertEqual(railRecord.angularVelocityDPS[0][0], -2000)
        XCTAssertEqual(NativeIMUClassifierEvidence.Second(cleanRecord)?.meanRotation, 0)
        XCTAssertNotNil(NativeIMUClassifierEvidence.Second(warmupRecord))
        XCTAssertNil(NativeIMUClassifierEvidence.Second(warmupRecord)?.meanRotation)
        XCTAssertNotNil(NativeIMUClassifierEvidence.Second(railRecord))
        XCTAssertNil(NativeIMUClassifierEvidence.Second(railRecord)?.meanRotation)
        let cleanMotion = NativeDeepTelemetry.Motion(cleanRecord)
        let warmupMotion = NativeDeepTelemetry.Motion(warmupRecord)
        let railMotion = NativeDeepTelemetry.Motion(railRecord)
        XCTAssertEqual(cleanMotion.qualifiedAngularVelocityRMSDPS, 0)
        XCTAssertNil(warmupMotion.qualifiedAngularVelocityRMSDPS)
        XCTAssertNil(railMotion.qualifiedAngularVelocityRMSDPS)
        XCTAssertEqual(railMotion.accelerationSamples, 100)
        let provider = PhysiologicalFeatureProvider.build(
            deviceID: "gyro-test", archiveRevision: 1, hydrationGeneration: 1,
            samples: [], deepFrames: [clean, warmup, rail], clockReliable: true,
            now: Date(timeIntervalSince1970: Double(base) + 3))
        let q = provider.querySleepEpoch(expectedDeviceID: "gyro-test", sleepSessionID: "s",
            epochStartUnix: Int(base), epochEndUnixExclusive: Int(base) + 3)
        XCTAssertEqual(q.imuMovementIntensityG.coverageFraction, 1)
        XCTAssertEqual(q.imuAngularVelocityDPS.value, 0)
        XCTAssertEqual(q.imuAngularVelocityDPS.coverageFraction, 1.0 / 3.0, accuracy: 1e-9)
        let missing = provider.querySleepEpoch(expectedDeviceID: "gyro-test", sleepSessionID: "s",
            epochStartUnix: Int(base) + 1, epochEndUnixExclusive: Int(base) + 3)
        XCTAssertNil(missing.imuAngularVelocityDPS.value)
        XCTAssertEqual(missing.imuAngularVelocityDPS.confidence, .unavailable)
        let live = provider.queryLiveMeasurement(expectedDeviceID: "gyro-test",
            nowUnix: Int(base) + 3, liveIMU: railMotion)
        XCTAssertNil(live.liveAngularVelocityDPS.value)
        XCTAssertEqual(live.liveAngularVelocityDPS.coverageFraction, 0)
        XCTAssertNotNil(live.liveMotionIntensityG.value)
    }

    func testV21RevisionIdentityAndMissingAccelerationDoNotInventStillness() throws {
        let base: UInt32 = 1_796_000_000
        let full = makeV21Frame(unix: base, seq: 1)
        for route: UInt8 in [0x2B, 0x2F] {
            var candidate = full
            candidate[0] = route
            XCTAssertNotNil(Gen5IMUBuffer.decode(candidate))
            for revision: UInt8 in [0, 20, 22, 24, 28, 255] {
                candidate[1] = revision
                let outcome = Gen5IMUBuffer.decodeWithReason(candidate)
                XCTAssertNil(outcome.record)
                XCTAssertEqual(outcome.reason, "v21_wrong_revision_\(revision)")
            }
        }
        var gyroOnly = makeV21Frame(unix: base + 1, seq: 2)
        writeLE16(0, into: &gyroOnly, offset: 16)
        var oneAccel = makeV21Frame(unix: base + 2, seq: 3)
        writeLE16(1, into: &oneAccel, offset: 16)
        let raw = try XCTUnwrap(Gen5IMUBuffer.decode(gyroOnly))
        let live = NativeDeepTelemetry.Motion(raw)
        XCTAssertNil(live.qualifiedCenteredAccelerationRMSG)
        XCTAssertEqual(live.qualifiedAngularVelocityRMSDPS, 0)
        let provider = PhysiologicalFeatureProvider.build(
            deviceID: "imu-independent", archiveRevision: 1, hydrationGeneration: 1,
            samples: [], deepFrames: [full, gyroOnly, oneAccel], clockReliable: true,
            now: Date(timeIntervalSince1970: Double(base) + 3))
        let query = provider.querySleepEpoch(expectedDeviceID: "imu-independent",
            sleepSessionID: "s", epochStartUnix: Int(base), epochEndUnixExclusive: Int(base) + 3)
        XCTAssertEqual(query.imuMovementIntensityG.value, 0)
        XCTAssertEqual(query.imuMovementIntensityG.coverageFraction, 1.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(query.imuAngularVelocityDPS.coverageFraction, 1)
        let missing = provider.querySleepEpoch(expectedDeviceID: "imu-independent",
            sleepSessionID: "s", epochStartUnix: Int(base) + 1, epochEndUnixExclusive: Int(base) + 3)
        XCTAssertNil(missing.imuMovementIntensityG.value)
        XCTAssertEqual(missing.imuMovementIntensityG.coverageFraction, 0)
        let liveQuery = provider.queryLiveMeasurement(expectedDeviceID: "imu-independent",
            nowUnix: Int(base) + 2, liveIMU: live)
        XCTAssertNil(liveQuery.liveMotionIntensityG.value)
        XCTAssertEqual(liveQuery.liveMotionIntensityG.coverageFraction, 0)
        XCTAssertEqual(liveQuery.liveAngularVelocityDPS.value, 0)
    }

    func testV21AccelerometerRailQualificationPersistsAndReplaysLegacyCache() throws {
        let base: UInt32 = 1_796_000_000
        let clean = makeV21Frame(unix: base, seq: 1)
        var clipped = makeV21Frame(unix: base + 1, seq: 2)
        writeLE16(0x8000, into: &clipped, offset: 20)
        writeLE16(0x7FFF, into: &clipped, offset: 220)
        writeLE16(0x7FFF, into: &clipped, offset: 22)
        let raw = try XCTUnwrap(Gen5IMUBuffer.decode(clipped))
        XCTAssertEqual(raw.accelRailSampleCount, 2)
        XCTAssertNil(NativeDeepTelemetry.Motion(raw).qualifiedCenteredAccelerationRMSG)
        XCTAssertNil(NativeDeepTelemetry.Motion(raw).features)
        XCTAssertEqual(NativeDeepTelemetry.Motion(raw).qualifiedAngularVelocityRMSDPS, 0)
        XCTAssertNil(NativeIMUClassifierEvidence.Second(raw))
        let summary = try XCTUnwrap(PhysiologicalFeatureProvider.V21SecondSummary.from(frame: clipped))
        XCTAssertEqual(summary.accelRailSampleCount, 2)
        XCTAssertNil(summary.qualifiedCenteredAccelerationRMSG)
        var legacy = summary
        legacy.accelRailSampleCount = nil
        let old = try JSONDecoder().decode(PhysiologicalFeatureProvider.V21SecondSummary.self,
            from: JSONEncoder().encode(legacy))
        XCTAssertNil(old.qualifiedCenteredAccelerationRMSG)
        XCTAssertEqual(PhysiologicalFeatureProvider.V21SecondSummary.merge(old, with: summary), summary)
        XCTAssertEqual(PhysiologicalFeatureProvider.V21SecondSummary.merge(summary, with: old), summary)
        var wrong = summary
        wrong.accelRailSampleCount = 0
        XCTAssertTrue(PhysiologicalFeatureProvider.V21SecondSummary.merge(wrong, with: summary).hasConflictingFrames)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))
        _ = try db.commitRevisionEvidenceBatched(source: "rail-test", frames: [clean, clipped])
        let rows = try db.imuSecondSummaries(source: "rail-test")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map(\.accelRailSampleCount), [0, 2])
        XCTAssertEqual(rows.first?.qualifiedCenteredAccelerationRMSG, 0)
        XCTAssertNil(rows.last?.qualifiedCenteredAccelerationRMSG)
        let provider = PhysiologicalFeatureProvider.build(deviceID: "rail-test", archiveRevision: 1,
            hydrationGeneration: 1, samples: [], deepFrames: [], clockReliable: true,
            persistedIMUSummaries: rows, now: Date(timeIntervalSince1970: Double(base) + 3))
        let query = provider.querySleepEpoch(expectedDeviceID: "rail-test", sleepSessionID: "rail",
            epochStartUnix: Int(base), epochEndUnixExclusive: Int(base) + 2)
        XCTAssertEqual(query.imuMovementIntensityG.value, 0)
        XCTAssertEqual(query.imuMovementIntensityG.coverageFraction, 0.5)
        XCTAssertEqual(query.imuAngularVelocityDPS.coverageFraction, 1)
    }

    func testV21LegacySummaryRequiresRawRequalificationWithoutFalseConflict() throws {
        let frame = makeV21Frame(unix: 1_796_000_000, seq: 1)
        let current = try XCTUnwrap(PhysiologicalFeatureProvider.V21SecondSummary.from(frame: frame))
        var legacy = current
        legacy.gyroRailSampleCount = nil
        legacy.accelRailSampleCount = nil
        // Encode an old cache shape; the optional quality field remains absent.
        let data = try JSONEncoder().encode(legacy)
        let reopened = try JSONDecoder().decode(PhysiologicalFeatureProvider.V21SecondSummary.self, from: data)
        XCTAssertNil(reopened.qualifiedAngularVelocityRMSDPS)
        XCTAssertNil(reopened.qualifiedCenteredAccelerationRMSG)
        let upgraded = PhysiologicalFeatureProvider.V21SecondSummary.merge(reopened, with: current)
        XCTAssertEqual(upgraded.gyroRailSampleCount, 0)
        XCTAssertEqual(upgraded.accelRailSampleCount, 0)
        XCTAssertEqual(upgraded.qualifiedCenteredAccelerationRMSG, 0)
        XCTAssertEqual(upgraded.qualifiedAngularVelocityRMSDPS, 0)
        XCTAssertFalse(upgraded.hasConflictingFrames)
        legacy.hasConflictingFrames = true
        let conflicted = PhysiologicalFeatureProvider.V21SecondSummary.merge(legacy, with: current)
        XCTAssertTrue(conflicted.hasConflictingFrames)
        XCTAssertNil(conflicted.qualifiedAngularVelocityRMSDPS)
    }

    func testV26QualifiedSleepCoverageMatchesWaveformEvidence() throws {
        let start: UInt32 = 1_796_000_000
        var frames: [[UInt8]] = []
        for i in 0..<6 {
            var b = [UInt8](repeating: 0, count: 76)
            b[0] = 0x2F; b[1] = 26; b[2] = 0x80
            writeLE32(UInt32(i), into: &b, offset: 3)
            writeLE32(start + UInt32(i), into: &b, offset: 7)
            writeLE32(100, into: &b, offset: 15)
            b[74] = 1
            for k in 0..<24 { writeLE16(1, into: &b, offset: 19 + k*2) }
            switch i {
            case 1: b[74] = 0
            case 2: b.replaceSubrange(19..<67, with: [UInt8](repeating: 0, count: 48))
            case 3: writeLE16(0x8000, into: &b, offset: 19)
            case 4:
                writeLE32(524287, into: &b, offset: 15)
                b.replaceSubrange(19..<67, with: [UInt8](repeating: 0, count: 48))
            case 5: b[2] = 0
            default: break
            }
            frames.append(b)
        }
        let provider = PhysiologicalFeatureProvider.build(deviceID: "v26-quality", archiveRevision: 1,
            hydrationGeneration: 1, samples: [], deepFrames: frames, clockReliable: true,
            now: Date(timeIntervalSince1970: Double(start) + 120))
        XCTAssertEqual(provider.v26ByUnix.count, 6)
        for (i, bytes) in frames.enumerated() {
            let record = try XCTUnwrap(Gen5V26Record.decode(bytes))
            let summary = try XCTUnwrap(provider.v26ByUnix[Int(start) + i])
            XCTAssertEqual(summary.isClean25Hz, record.isClean25HzWaveform)
            XCTAssertEqual(summary.isClean25Hz, i == 0)
        }
        let period = SleepPeriod(startUnix: Int(start), endUnix: Int(start) + 119,
            quietFraction: 1, meanHR: 60, wakeEvents: 0)
        let session = SleepSession.make(samples: [], period: period, timezoneIdentifier: "UTC")
        let query = provider.querySleepSession(expectedDeviceID: "v26-quality", session: session)
        XCTAssertEqual(query.v26Valid25HzCoverageFraction,
            1 / Double(session.endUnix - session.startUnix), accuracy: 1e-9)
    }

    func testV21RailOnlyCacheCanAcquireIndependentFeaturesWithoutFalseConflict() throws {
        let frame = makeV21Frame(unix: 1_796_000_000, seq: 1)
        let current = try XCTUnwrap(PhysiologicalFeatureProvider.V21SecondSummary.from(frame: frame))
        XCTAssertNotNil(current.qualifiedAccelerationFeatures)
        var railOnly = current
        railOnly.independentAccelerationFeatures = nil
        XCTAssertEqual(PhysiologicalFeatureProvider.V21SecondSummary.merge(railOnly, with: current), current)
        XCTAssertEqual(PhysiologicalFeatureProvider.V21SecondSummary.merge(current, with: railOnly), current)
        var unassessed = current
        unassessed.accelRailSampleCount = nil
        XCTAssertNil(unassessed.qualifiedCenteredAccelerationRMSG)
        XCTAssertNil(PhysiologicalFeatureProvider.V21SecondSummary.merge(unassessed, with: railOnly).qualifiedAccelerationFeatures)
        XCTAssertNil(PhysiologicalFeatureProvider.V21SecondSummary.merge(railOnly, with: unassessed).qualifiedAccelerationFeatures)
        var different = current
        different.independentAccelerationFeatures = Gen5IMUBuffer.AccelerationFeatures(
            magnitudeVariationG: 123, adjacentMagnitudeChangeRMSG: 456)
        XCTAssertTrue(PhysiologicalFeatureProvider.V21SecondSummary.merge(current, with: different).hasConflictingFrames)
    }

    func testV21IndependentAccelerationSurvivesGyroWarmupAndRejectsRailEvidence() throws {
        let base: UInt32 = 1_796_000_000
        var warmup = makeV21Frame(unix: base, seq: 1)
        writeLE16(0, into: &warmup, offset: 622)
        for i in 0..<100 {
            writeLE16(UInt16(i.isMultiple(of: 2) ? 4096 : 8192), into: &warmup, offset: 420 + 2 * i)
        }
        let record = try XCTUnwrap(Gen5IMUBuffer.decode(warmup))
        XCTAssertNil(record.blockFeatures)
        let evidence = try XCTUnwrap(record.accelerationFeatures)
        XCTAssertEqual(evidence.magnitudeVariationG, 0.5, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(evidence.adjacentMagnitudeChangeRMSG), 1, accuracy: 1e-12)
        let live = NativeDeepTelemetry.Motion(record)
        XCTAssertEqual(live.accelerationFeatures, evidence)
        XCTAssertNil(live.qualifiedAngularVelocityRMSDPS)
        XCTAssertNil(live.features)

        var rail = warmup
        writeLE16(UInt16(bitPattern: Int16.min), into: &rail, offset: 420)
        let clipped = try XCTUnwrap(Gen5IMUBuffer.decode(rail))
        XCTAssertEqual(clipped.accelRailSampleCount, 1)
        XCTAssertNil(clipped.accelerationFeatures)
        XCTAssertNil(NativeDeepTelemetry.Motion(clipped).accelerationFeatures)
        var one = warmup
        writeLE16(1, into: &one, offset: 16)
        XCTAssertNil(try XCTUnwrap(Gen5IMUBuffer.decode(one)).accelerationFeatures)

        let current = try XCTUnwrap(PhysiologicalFeatureProvider.V21SecondSummary.from(frame: warmup))
        XCTAssertEqual(current.qualifiedAccelerationFeatures, evidence)
        var legacy = current
        legacy.accelRailSampleCount = nil
        legacy.independentAccelerationFeatures = nil
        let decodedLegacy = try JSONDecoder().decode(PhysiologicalFeatureProvider.V21SecondSummary.self,
            from: JSONEncoder().encode(legacy))
        XCTAssertNil(decodedLegacy.qualifiedAccelerationFeatures)
        let upgraded = PhysiologicalFeatureProvider.V21SecondSummary.merge(decodedLegacy, with: current)
        XCTAssertEqual(upgraded.qualifiedAccelerationFeatures, evidence)
        XCTAssertFalse(upgraded.hasConflictingFrames)
        var conflicting = current
        conflicting.accelRailSampleCount = 1
        conflicting.independentAccelerationFeatures = nil
        let conflict = PhysiologicalFeatureProvider.V21SecondSummary.merge(current, with: conflicting)
        XCTAssertTrue(conflict.hasConflictingFrames)
        XCTAssertNil(conflict.qualifiedAccelerationFeatures)
    }

    func testConstantAccelerationRailCannotMasqueradeAsMeasuredStillness() throws {
        let base: UInt32 = 1_796_000_000
        let clippedFrame = makeV21Frame(unix: base, seq: 1, accelZRaw: Int16.min)
        let record = try XCTUnwrap(Gen5IMUBuffer.decode(clippedFrame))
        let motion = NativeDeepTelemetry.Motion(record)
        XCTAssertEqual(motion.accelRailSampleCount, 100)
        XCTAssertEqual(motion.centeredAccelerationRMSG, 0)
        XCTAssertNil(motion.qualifiedCenteredAccelerationRMSG)
        XCTAssertNil(motion.accelerationFeatures)
        XCTAssertNil(motion.features)
        XCTAssertEqual(motion.qualifiedAngularVelocityRMSDPS, 0)

        let summary = try XCTUnwrap(PhysiologicalFeatureProvider.V21SecondSummary.from(frame: clippedFrame))
        XCTAssertEqual(summary.accelRailSampleCount, 100)
        XCTAssertEqual(summary.centeredAccelerationRMSG, 0)
        XCTAssertNil(summary.qualifiedCenteredAccelerationRMSG)
        XCTAssertNil(summary.qualifiedAccelerationFeatures)
        let provider = PhysiologicalFeatureProvider.build(deviceID: "rail-proof", archiveRevision: 1,
            hydrationGeneration: 1, samples: [], deepFrames: [clippedFrame],
            now: Date(timeIntervalSince1970: Double(base) + 1))
        let epoch = provider.querySleepEpoch(expectedDeviceID: "rail-proof",
            sleepSessionID: "rail", epochStartUnix: Int(base), epochEndUnixExclusive: Int(base) + 1)
        XCTAssertNil(epoch.imuMovementIntensityG.value)
        XCTAssertEqual(epoch.imuMovementIntensityG.coverageFraction, 0)
        let live = provider.queryLiveMeasurement(expectedDeviceID: "rail-proof",
            nowUnix: Int(base) + 1, liveIMU: motion)
        XCTAssertNil(live.liveMotionIntensityG.value)
        XCTAssertEqual(live.liveAngularVelocityDPS.value, 0)
    }

    func testLiveIMUClockGateAndObservationTimestamp() throws {
        let base: UInt32 = 1_796_000_000
        let frame = makeV21Frame(unix: base, seq: 1)
        let motion = NativeDeepTelemetry.Motion(try XCTUnwrap(Gen5IMUBuffer.decode(frame)))
        func snapshot(_ reliable: Bool) -> PhysiologicalFeatureProvider.Snapshot {
            PhysiologicalFeatureProvider.build(deviceID: "clock-proof", archiveRevision: 1,
                hydrationGeneration: 1, samples: [], deepFrames: [], clockReliable: reliable,
                now: Date(timeIntervalSince1970: Double(base) + 20))
        }
        let fresh = snapshot(true).queryLiveMeasurement(expectedDeviceID: "clock-proof",
            nowUnix: Int(base) + 1, liveIMU: motion)
        XCTAssertEqual(fresh.liveMotionIntensityG.value, 0)
        XCTAssertEqual(fresh.observedAtUnix, Int(base))
        let stale = snapshot(true).queryLiveMeasurement(expectedDeviceID: "clock-proof",
            nowUnix: Int(base) + 16, liveIMU: motion)
        XCTAssertNil(stale.liveMotionIntensityG.value)
        XCTAssertNil(stale.observedAtUnix)
        XCTAssertEqual(stale.liveMotionIntensityG.artifactStatus, .missingData)
        for blocked in [
            snapshot(false).queryLiveMeasurement(expectedDeviceID: "clock-proof",
                nowUnix: Int(base) + 1, liveIMU: motion),
            snapshot(true).queryLiveMeasurement(expectedDeviceID: "clock-proof",
                nowUnix: Int(base) - 1, liveIMU: motion)
        ] {
            XCTAssertNil(blocked.liveMotionIntensityG.value)
            XCTAssertNil(blocked.liveAngularVelocityDPS.value)
            XCTAssertNil(blocked.observedAtUnix)
            XCTAssertEqual(blocked.liveMotionIntensityG.artifactStatus, .clockUnreliable)
        }
    }

    func testV21V4BackfillUpgradesLegacyWarmupSummaryWithoutDeletingRawHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("V21Independent-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        let db = try HistoryDatabase(url: url)
        let source = "band-independent-v4"
        var warmup = makeV21Frame(unix: 1_796_000_000, seq: 1)
        writeLE16(0, into: &warmup, offset: 622)
        _ = try db.commitRevisionEvidenceBatched(source: source, frames: [warmup])
        var legacy = try XCTUnwrap(PhysiologicalFeatureProvider.V21SecondSummary.from(frame: warmup))
        legacy.accelRailSampleCount = nil
        legacy.independentAccelerationFeatures = nil
        let hex = try JSONEncoder().encode(legacy).map { String(format: "%02x", $0) }.joined()
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        guard let connection else { return XCTFail("Could not open fixture database") }
        XCTAssertEqual(sqlite3_exec(connection, "UPDATE imu_second_summary SET payload = X'\(hex)' WHERE source = 'band-independent-v4'; INSERT OR REPLACE INTO history_meta(key,value) VALUES ('imu_summary_backfill_v3:band-independent-v4','done'); DELETE FROM history_meta WHERE key = 'imu_summary_backfill_v4:band-independent-v4';", nil, nil, nil), SQLITE_OK)
        sqlite3_close(connection)
        XCTAssertTrue(try db.imuSummaryBackfillPending(source: source))
        let rows = try db.imuSecondSummaries(source: source)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.qualifiedAccelerationFeatures?.magnitudeVariationG, 0)
        XCTAssertFalse(try XCTUnwrap(rows.first).hasConflictingFrames)
        XCTAssertFalse(try db.imuSummaryBackfillPending(source: source))
        XCTAssertEqual(try db.revisionEvidenceCounts(source: source)[21], 1)
        XCTAssertTrue(try db.imuSecondSummaries(source: "other-band").isEmpty)
    }

    func testActivityMotionConfidenceRequiresSimultaneousWornHRAndIMU() throws {
        let start = 1_796_000_000
        let frames = (60..<120).map { makeV21Frame(unix: UInt32(start + $0), seq: UInt32($0)) }
        let activity = ActivitySession(startUnix: start, endUnix: start + 119, kind: "walk",
            steps: 0, meanHR: 90, walkTicks: 0, runTicks: 0)
        func assess(_ rows: [V18Sample]) throws -> ActivityMotionIntelligence.SessionMotionAssessment {
            let provider = PhysiologicalFeatureProvider.build(deviceID: "band-pairing", archiveRevision: 1,
                hydrationGeneration: 1, samples: rows, deepFrames: frames,
                now: Date(timeIntervalSince1970: Double(start + 120)))
            let report = try XCTUnwrap(ActivityMotionIntelligence.evaluate(provider: provider,
                deviceID: "band-pairing", activities: [activity], sleepSessions: []))
            return try XCTUnwrap(report.assessedActivities.first)
        }
        let early = (0..<60).map { makeSample(start + $0, hr: 90) }
        let offBody = (60..<120).map { makeSample(start + $0, hr: 0) }
        let disjoint = try assess(early + offBody)
        XCTAssertEqual(disjoint.imuPairedSeconds, 0)
        XCTAssertEqual(disjoint.confidence, .moderate)
        XCTAssertEqual(disjoint.v21QualifiedAccelerationSeconds, 60)
        XCTAssertEqual(disjoint.v21MagnitudeVariationG, 0)
        let aligned = try assess(early + (60..<120).map { makeSample(start + $0, hr: 90) })
        XCTAssertEqual(aligned.imuPairedSeconds, 60)
        XCTAssertEqual(aligned.confidence, .high)
    }

    func testSleepSessionOpticalQualitySeparatesReceivedAndQualifiedCoverage() {
        let start = 1_796_000_000
        let period = SleepPeriod(startUnix: start, endUnix: start + 119,
                                 quietFraction: 1, meanHR: 60, wakeEvents: 0)
        let session = SleepSession.make(samples: [], period: period, timezoneIdentifier: "UTC")
        func row(_ unix: Int, conflict: Bool = false, rate: UInt16 = 25) -> PhysiologicalFeatureProvider.V20SecondSummary {
            .init(unix: unix, sampleRateHz: rate, activeBlockCount: 1,
                  distinctEmitterConfigs: 1, validFraction: 1, saturatedSamples: 0,
                  flatlineSlots: 0, hasClean25HzChannel: true, hasConflictingFrames: conflict)
        }
        let provider = PhysiologicalFeatureProvider.Snapshot(
            deviceID: "optical-test", archiveRevision: 1, hydrationGeneration: 1,
            builtAtUnix: start + 120, clockReliable: true, droppedImplausibleClockRecords: 0,
            v18ByUnix: [:], imuByUnix: [:],
            v20ByUnix: [start: row(start), start + 1: row(start + 1, conflict: true),
                        start + 2: row(start + 2, rate: 50)],
            v22ByUnix: [:], v26ByUnix: [:], ecgByUnix: [:],
            v20RespiratoryBursts: [], v26RespiratoryBursts: [])
        let query = provider.querySleepSession(expectedDeviceID: "optical-test", session: session)
        let duration = Double(session.endUnix - session.startUnix)
        XCTAssertEqual(query.v20CoverageFraction, 3 / duration, accuracy: 1e-9)
        XCTAssertEqual(query.opticalSignalQuality.coverageFraction, 1 / duration, accuracy: 1e-9)
        XCTAssertEqual(query.opticalSignalQuality.value, 1)
        XCTAssertEqual(query.opticalSignalQuality.artifactStatus, .opticalSaturation)
        XCTAssertEqual(query.opticalSignalQuality.confidence, .low)
        XCTAssertEqual(query.opticalSignalQuality.observedAtUnix, start)
        let daily = provider.queryDailyWindow(expectedDeviceID: "optical-test",
            startUnix: session.startUnix, endUnixExclusive: session.endUnix)
        XCTAssertEqual(daily.opticalQuality, query.opticalSignalQuality)
        XCTAssertNil(daily.spo2CandidatePct.value)
        XCTAssertEqual(daily.spo2CandidatePct.confidence, .unavailable)
        let rejected = provider.queryDailyWindow(expectedDeviceID: "optical-test",
            startUnix: start + 1, endUnixExclusive: start + 3)
        XCTAssertNil(rejected.opticalQuality.value)
        XCTAssertEqual(rejected.opticalQuality.coverageFraction, 0)
        XCTAssertEqual(rejected.opticalQuality.confidence, .unavailable)
        XCTAssertNil(rejected.opticalQuality.observedAtUnix)
    }

    // MARK: - Phase 4: Sleep Staging V4 Shadow Qualification & Conservation

    func testSleepStagerV4CandidatesPreserveCanonicalV1AndDurationConservation() {
        let start = 1_796_000_000
        var samples: [V18Sample] = []
        for s in 0..<(3 * 3600) {
            let minute = s / 60
            let isDeep = minute >= 30 && minute < 90
            let isREM = minute >= 110 && minute < 155
            let hr = isDeep ? 54 : (isREM ? 66 + (s % 5) : 60)
            let rr = isDeep
                ? [1080 + (s.isMultiple(of: 2) ? -35 : 35)]
                : (isREM
                    ? [900 + Int(80.0 * sin(Double(s) / 15.0)) + (s.isMultiple(of: 2) ? -12 : 12)]
                    : [980 + (s.isMultiple(of: 2) ? -20 : 20)])
            samples.append(makeSample(start + s, hr: hr, rr: rr, accel: 0.01, sleepState: 2))
        }
        let period = SleepPeriod(startUnix: start, endUnix: start + 3 * 3600 - 1,
                                 quietFraction: 0.98, meanHR: 60, wakeEvents: 0)

        let v1 = SleepStager.stage(samples: samples, period: period)
        let v1Defaults = SleepStager.stage(samples: samples, period: period, decisionSink: nil, v2: SleepStager.V2Options())
        XCTAssertEqual(v1, v1Defaults, "Default V2Options must remain bit-for-bit identical to V1")

        let v4 = SleepStager.stage(samples: samples, period: period, decisionSink: nil, v2: .candidateV4)
        XCTAssertNil(v4.reason)
        XCTAssertEqual(v4.deepMinutes + v4.lightMinutes + v4.remMinutes + v4.wakeMinutes, 180.0, accuracy: 1e-6)

        let session = SleepSession.make(samples: samples, period: period)
        XCTAssertEqual(session.version, SleepSession.algorithmVersion)
        XCTAssertEqual(session.staging, v1, "Unqualified V4 must not replace canonical staging")
        let qualityGated = SleepStager.stage(samples: samples, period: period,
            decisionSink: nil, v2: .candidateV4QualityGated)
        XCTAssertTrue(SleepStagerReplay.conservationHolds(qualityGated, period: period))
        XCTAssertTrue(SleepStagerReplay.standardVariants.contains { $0.name == "candidate_v4_quality_gated" })

        var bad = SleepStager.V2Options.candidateV4
        bad.autonomicRatioWeight = .nan
        XCTAssertEqual(bad.sanitized().autonomicRatioWeight, 0.0)
        bad.autonomicRatioWeight = -5.0
        XCTAssertEqual(bad.sanitized().autonomicRatioWeight, 0.0)
    }

    // MARK: - Phase 5: SleepReport Gap-Aware Nocturnal Stress & SleepCoach Strain/Nap Need

    func testSleepReportStressSplitUsesGapAwareHRV() {
        let start = 1_796_100_000
        let baseline = Baseline(lnRMSSDMean: log(40.0), lnRMSSDSD: 0.25, rhrMean: 60, rhrSD: 4, days: 14)
        // Two 30-second contiguous bursts separated by a 60-second missing gap.
        // Inside each burst RR alternates by 20ms (RMSSD ~20ms), whereas bridging the jump (800 -> 1150ms)
        // would artificially inflate RMSSD under raw Hrv.fromRR.
        var samples: [V18Sample] = []
        for s in 0..<30 {
            samples.append(makeSample(start + s, hr: 75, rr: [800 + (s.isMultiple(of: 2) ? -10 : 10)]))
        }
        for s in 90..<120 {
            samples.append(makeSample(start + s, hr: 52, rr: [1150 + (s.isMultiple(of: 2) ? -10 : 10)]))
        }
        let period = SleepPeriod(startUnix: start, endUnix: start + 299, quietFraction: 1, meanHR: 64, wakeEvents: 0)
        let split = SleepReport.stressSplit(samples: samples, periods: [period], baseline: baseline)
        XCTAssertEqual(split.windows, 1)
        // True within-run RMSSD is 20ms (ln=3.0 vs baseline 3.69 -> > 2 SD -> high stress),
        // whereas gap-bridging would have jumped RMSSD above 50ms and misclassified as low stress.
        XCTAssertEqual(split.highPct ?? 0, 100.0, accuracy: 0.1)
    }

    func testSleepCoachScoredNightNeedAppliesPriorDayStrainAndNapCredit() {
        let wake = utc.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 7))!
        let prior = [
            RecordedNight(dateKey: "2026-12-07", neededHours: 8, actualHours: 7),
            RecordedNight(dateKey: "2026-12-08", neededHours: 8, actualHours: 7),
            RecordedNight(dateKey: "2026-12-09", neededHours: 8, actualHours: 7),
        ]
        let base = SleepCoach.scoredNightNeed(baseNeedHours: 8, priorNights: prior, wakeDate: wake, calendar: utc)
        XCTAssertEqual(base.appliedDebtHours, 2.0, accuracy: 1e-9)
        XCTAssertEqual(base.additionalHours, 0.0, accuracy: 1e-9)

        let withStrainAndNap = SleepCoach.scoredNightNeed(
            baseNeedHours: 8, priorNights: prior, wakeDate: wake,
            priorDayStrain: 21.0, priorDayNapHours: 1.5, calendar: utc
        )
        XCTAssertEqual(withStrainAndNap.appliedDebtHours, 1.5, accuracy: 1e-9, "3.0h raw debt minus 1.5h nap = 1.5h")
        XCTAssertEqual(withStrainAndNap.additionalHours, 0.75, accuracy: 1e-9, "21.0 strain adds 0.75h restorative need")
        XCTAssertEqual(withStrainAndNap.totalHours, 10.25, accuracy: 1e-9)
    }

    func testSharedSleepTargetDoesNotCreditRecordedNapTwice() {
        let wake = utc.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 7))!
        let end = Int(wake.timeIntervalSince1970)
        let start = end - 7 * 3600
        let period = SleepPeriod(startUnix: start, endUnix: end - 1, quietFraction: 1, meanHR: 60, wakeEvents: 0)
        let session = SleepSession.make(samples: [], period: period, timezoneIdentifier: "UTC")
        let priorDay = end - 86_400
        let napStart = priorDay + 5 * 3600
        let napEnd = napStart + 90 * 60
        let nap = SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: napStart,
            startUnix: napStart, endUnix: napEnd,
            staging: SleepStaging(segments: [SleepStageSegment(startUnix: napStart, endUnix: napEnd, stage: .light)],
                deepMinutes: 0, lightMinutes: 90, remMinutes: 0, wakeMinutes: 0, epochs: 180,
                hrCoverage: 1, reason: nil),
            heartRate: [], movementBouts: 0, isEdited: false, sourceEndUnix: napEnd,
            bandSleepConfirmed: true, timezoneIdentifier: "UTC")
        XCTAssertTrue(nap.classification == .nap)
        XCTAssertEqual(nap.asleepHours, 1.5)
        let days = (0..<3).map { i in
            let e = priorDay - i * 86_400
            return DayMetrics(dateKey: JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(e)), calendar: utc),
                state: "sleep", restingHR: 60, lnRMSSD: 4, hrvWindowSeconds: 300,
                sleepHours: 7, sleepStartUnix: e - 7 * 3600, sleepEndUnix: e - 1,
                strain: i == 0 ? 21 : nil, steps: nil, sleepDurationReliable: true)
        }
        let target = SleepCoach.scoredNightNeed(baseNeedHours: 8, days: days, sessions: [session, nap],
            imported: [:], corrections: [:], session: session, calendar: utc)
        XCTAssertEqual(target.appliedDebtHours, 2.0)
        XCTAssertEqual(target.additionalHours, 0.75)
        XCTAssertEqual(target.totalHours, 10.75)
    }

    // MARK: - Phase 6: Recovery Outlier-Resistant Baseline

    func testDailyAnalysisBaselineWinsorizesExtremeOutlierWithoutAlteringNormalHistory() throws {
        func makeDay(_ i: Int, rhr: Double, rmssd: Double) -> DayMetrics {
            DayMetrics(
                dateKey: String(format: "2026-11-%02d", i), state: "sleep",
                restingHR: rhr, lnRMSSD: log(rmssd), hrvWindowSeconds: 300,
                sleepHours: 7.5, sleepStartUnix: nil, sleepEndUnix: nil,
                strain: nil, steps: nil, sleepDurationReliable: true
            )
        }
        let normal = (1...10).map { i in makeDay(i, rhr: 62 + Double(i % 3), rmssd: 45 + Double(i % 4) * 2) }
        let normalBaseline = try XCTUnwrap(DailyAnalysis.baseline(from: normal))
        let unclipped = try XCTUnwrap(Baseline.fromDaily(lnRMSSD: normal.compactMap(\.lnRMSSD), rhr: normal.compactMap(\.restingHR)))
        XCTAssertEqual(normalBaseline.rhrMean, unclipped.rhrMean, accuracy: 1e-12)
        XCTAssertEqual(normalBaseline.rhrSD, unclipped.rhrSD, accuracy: 1e-12)

        let withOutlier = normal + [makeDay(11, rhr: 105, rmssd: 8)]
        let robust = try XCTUnwrap(DailyAnalysis.baseline(from: withOutlier))
        let raw = try XCTUnwrap(Baseline.fromDaily(lnRMSSD: withOutlier.compactMap(\.lnRMSSD), rhr: withOutlier.compactMap(\.restingHR)))
        XCTAssertLessThan(robust.rhrSD, raw.rhrSD, "Winsorization must prevent one sick night from exploding RHR SD")
        XCTAssertLessThan(robust.lnRMSSDSD, raw.lnRMSSDSD, "Winsorization must prevent one sick night from exploding HRV SD")
    }

    // MARK: - Phase 7: Strain Overnight RHR & Rolling-Tail Overwrite Protection

    func testDailyAnalysisUsesReliableOvernightRHRForStrainWhenAwakeRestingAbsent() throws {
        let dayStart = 1_796_256_000 // 2026-12-03 00:00:00 UTC
        var samples: [V18Sample] = []
        // 6 hours complete overnight sleep at 62 bpm
        for s in 0..<(6 * 3600) {
            samples.append(makeSample(dayStart + s, hr: 62, rr: [960], accel: 0.01, sleepState: 2))
        }
        // 45 minutes active daytime at 135 bpm (no 5-minute quiet awake stretch -> awakeResting == nil)
        for s in (7 * 3600)..<(7 * 3600 + 2700) {
            samples.append(makeSample(dayStart + s, hr: 135, rr: [444], accel: 0.35, sleepState: 0))
        }
        let days = DailyAnalysis.metrics(from: samples, sex: .male, maxHR: 185, calendar: utc)
        let day = try XCTUnwrap(days.first)
        XCTAssertEqual(day.sleepDurationReliable, true)
        XCTAssertNil(day.awakeRestingHR)
        XCTAssertNotNil(day.restingHR)
        XCTAssertGreaterThan(try XCTUnwrap(day.strain), 0, "Verified overnight RHR must compute daytime strain even when awakeRestingHR is nil")
    }

    func testMergeDayProtectsFullDayStrainAndZonesFromRollingWindowBedtimeTail() {
        let fullDay = DayMetrics(
            dateKey: "2026-11-25", state: "sleep", restingHR: 64.7, lnRMSSD: 3.78,
            hrvWindowSeconds: 22_000, sleepHours: 7.5,
            sleepStartUnix: 1_795_539_054, sleepEndUnix: 1_795_568_459,
            strain: 13.0, steps: 6083, sleepDurationReliable: true,
            zoneSeconds: [1800, 900, 300, 0, 0],
            zoneCoverageStartUnix: 1_795_568_460, zoneCoverageEndUnix: 1_795_627_831
        )
        // Rolling 72h window reaches left edge: only last 54 minutes before bedtime remain -> strain 0.0
        let bedtimeTail = DayMetrics(
            dateKey: "2026-11-25", state: "awake", restingHR: nil, lnRMSSD: nil,
            hrvWindowSeconds: 0, sleepHours: 0,
            sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 0.0, steps: 120, sleepDurationReliable: false,
            zoneSeconds: [0, 0, 0, 0, 0],
            zoneCoverageStartUnix: 1_795_624_584, zoneCoverageEndUnix: 1_795_627_831
        )
        let merged = DailyAnalysis.mergeDay(previous: fullDay, fresh: bedtimeTail, replacesSleep: false)
        XCTAssertEqual(merged.strain, 13.0, "54-minute bedtime tail must never erase 16-hour full-day strain")
        XCTAssertEqual(merged.zoneSeconds, [1800, 900, 300, 0, 0])
        XCTAssertEqual(merged.zoneCoverageStartUnix, fullDay.zoneCoverageStartUnix)

        let sleepReplacement = DailyAnalysis.mergeDay(previous: fullDay, fresh: bedtimeTail, replacesSleep: true)
        XCTAssertEqual(sleepReplacement.strain, 13.0)
        XCTAssertEqual(sleepReplacement.zoneSeconds, fullDay.zoneSeconds)

        // A full-day recomputation CAN replace an overestimated strain.
        let fullRecompute = DayMetrics(dateKey: fullDay.dateKey, state: fullDay.state,
            restingHR: fullDay.restingHR, lnRMSSD: fullDay.lnRMSSD,
            hrvWindowSeconds: fullDay.hrvWindowSeconds, sleepHours: fullDay.sleepHours,
            sleepStartUnix: fullDay.sleepStartUnix, sleepEndUnix: fullDay.sleepEndUnix,
            strain: 11.4, steps: fullDay.steps, sleepDurationReliable: fullDay.sleepDurationReliable,
            zoneSeconds: fullDay.zoneSeconds, zoneCoverageStartUnix: fullDay.zoneCoverageStartUnix,
            zoneCoverageEndUnix: fullDay.zoneCoverageEndUnix)
        var gapped = fullRecompute
        gapped.zoneSeconds = [0, 0, 0, 0, 0]
        let sparseReplacement = DailyAnalysis.mergeDay(previous: fullDay, fresh: gapped, replacesSleep: true)
        XCTAssertEqual(sparseReplacement.strain, fullDay.strain)
        XCTAssertEqual(sparseReplacement.zoneSeconds, fullDay.zoneSeconds)
        let replaced = DailyAnalysis.mergeDay(previous: fullDay, fresh: fullRecompute, replacesSleep: false)
        XCTAssertEqual(replaced.strain, 11.4)
    }

    // MARK: - Phase 9: Skin Temperature Backfill Repair (PR #546)

    func testMergeDayBackfillsSkinTemperatureFromStrongerEvidence() {
        let legacy = DayMetrics(
            dateKey: "2026-11-18", state: "sleep", restingHR: 65, lnRMSSD: 3.8,
            hrvWindowSeconds: 300, sleepHours: 6.5,
            sleepStartUnix: 1_794_940_544, sleepEndUnix: 1_794_964_499,
            strain: 5.5, steps: 2800, sleepDurationReliable: true,
            skinTemperatureC: nil, skinTemperatureSeconds: 0, skinTemperatureSource: nil
        )
        let fresh = DayMetrics(
            dateKey: "2026-11-18", state: "sleep", restingHR: 65, lnRMSSD: 3.8,
            hrvWindowSeconds: 300, sleepHours: 6.5,
            sleepStartUnix: 1_794_940_544, sleepEndUnix: 1_794_964_499,
            strain: 5.5, steps: 2800, sleepDurationReliable: true,
            skinTemperatureC: 33.7, skinTemperatureSeconds: 21_000,
            skinTemperatureSource: NightTemperature.source
        )
        let merged = DailyAnalysis.mergeDay(previous: legacy, fresh: fresh, replacesSleep: false, temperatureCoverageIsComplete: false)
        XCTAssertEqual(merged.skinTemperatureC, 33.7)
        XCTAssertEqual(merged.skinTemperatureSeconds, 21_000)
        XCTAssertEqual(merged.skinTemperatureSource, NightTemperature.source)

        // A partial refresh with zero temperature must NOT erase the valid candidate.
        let partialLoss = DailyAnalysis.mergeDay(previous: merged, fresh: legacy, replacesSleep: false, temperatureCoverageIsComplete: false)
        XCTAssertEqual(partialLoss.skinTemperatureC, 33.7)
    }

    // MARK: - Phase 8: Stress Engine V2 & V3 Calibration, Coverage, and Sleep Accuracy

    func testStressEngineV2NormalSleepNeverPeggedAtHighStressAndCoverageNeverExceeds100() throws {
        let base = 1_700_049_600
        var samples: [V18Sample] = []
        // 3 quiet-awake calibration days at HR=78, RMSSD~45ms (tightly similar across days -> tiny MAD!)
        for d in 0..<3 {
            let dayStart = base + d * 86_400
            for m in 0..<60 {
                for s in 0..<60 {
                    let u = dayStart + m * 60 + s
                    let rr = 770 + (s.isMultiple(of: 2) ? -22 : 22) // RMSSD ~ 44ms
                    // Inject a single 1-second wrist-flick motion spike at offset 0 on day 2
                    let accel = (d == 2 && s == 0) ? 0.25 : 0.01
                    samples.append(makeSample(u, hr: 78, rr: [rr], accel: accel))
                }
            }
        }
        // Add a normal restful sleep night on day 3: HR=64 bpm (below quiet-awake 78), RMSSD~40ms
        let sleepStart = base + 3 * 86_400
        let sleepEnd = sleepStart + 3600
        for s in 0..<3600 {
            let rr = 935 + (s.isMultiple(of: 2) ? -20 : 20) // RMSSD = 40ms (slightly below 44ms awake)
            samples.append(makeSample(sleepStart + s, hr: 64, rr: [rr], accel: 0.01))
        }
        let result = StressEngineV2.build(
            samples: samples,
            sleepWindows: [(start: sleepStart, end: sleepEnd)],
            nowUnix: sleepEnd,
            calendar: utc
        )
        XCTAssertNotNil(result.reference)
        // Before fix: tiny MAD (0.0046) floored at 0.01 pegged 91.4% of sleep at HIGH stress & coverage=142.6%!
        XCTAssertLessThanOrEqual(result.sleepSplit.coveragePct, 100.0)
        XCTAssertLessThanOrEqual(result.awakeSplit.coveragePct, 100.0)
        XCTAssertGreaterThan(try XCTUnwrap(result.sleepSplit.lowPct), 80.0, "Restful sleep at HR 64 vs 78 awake baseline must score LOW stress")
        XCTAssertEqual(try XCTUnwrap(result.sleepSplit.highPct), 0.0, accuracy: 0.1)
    }

    func testStressEngineV2AugmentsCalibrationFromPriorDaysOnBounded72hWindow() {
        let base = 1_700_049_600
        var samples: [V18Sample] = []
        // Only 2 days of raw samples (below 3-day threshold alone)
        for d in 0..<2 {
            let dayStart = base + d * 86_400
            for s in 0..<3600 {
                samples.append(makeSample(dayStart + s, hr: 76, rr: [790 + (s.isMultiple(of: 2) ? -20 : 20)], accel: 0.01))
            }
        }
        // Supply 5 prior days from persisted DayMetrics
        let priorDays = (1...5).map { offset -> DayMetrics in
            let date = Date(timeIntervalSince1970: Double(base - offset * 86_400))
            return DayMetrics(
                dateKey: utc.dateKey(for: date), state: "sleep",
                restingHR: 62, lnRMSSD: 3.8, hrvWindowSeconds: 300,
                sleepHours: 7.5, sleepStartUnix: nil, sleepEndUnix: nil,
                strain: 8.0, steps: 5000,
                awakeLnRMSSD: 3.75, awakeRestingHR: 75
            )
        }
        let now = base + 86_400 + 3600
        let withoutPrior = StressEngineV2.build(samples: samples, nowUnix: now, calendar: utc)
        XCTAssertNil(withoutPrior.reference)
        let withPrior = StressEngineV2.build(samples: samples, priorDays: priorDays, nowUnix: now, calendar: utc)
        XCTAssertNotNil(withPrior.reference)
        XCTAssertEqual(withPrior.reference?.calibrationDays, 7)
    }

    func testStressEngineV3BoundedCachedReferenceUnlocksScoringOn72hWindow() {
        let base = 1_700_000_000
        var fullHistory: [V18Sample] = []
        // 4 prior days (days 0..3) + current day 4 (1 hour of quiet-awake data per day)
        for d in 0..<5 {
            let dayStart = base + d * 86_400
            for s in 0..<3600 {
                fullHistory.append(makeSample(
                    dayStart + s,
                    hr: 74 + (d % 3) * 2,
                    rr: [800 + (s.isMultiple(of: 2) ? -20 : 20)],
                    accel: 0.01
                ))
            }
        }
        let now = base + 4 * 86_400 + 3600
        // Bounded 72h slice (days 2..4 only): without cached ref, V3 has < 3 prior days before cutoff
        let recentOnly = fullHistory.filter { $0.unix >= now - 2 * 86_400 }
        let uncalibrated = StressEngineV3.build(samples: recentOnly, sleep: [], workouts: [], nowUnix: now, calendar: utc)
        XCTAssertNil(uncalibrated.reference)
        XCTAssertTrue(uncalibrated.points.isEmpty)

        // Build bounded day-by-day reference and pass as cachedReference
        let ref = StressEngineV3.buildBoundedCalibrationReference(
            nowUnix: now, sleep: [], workouts: [], calendar: utc
        ) { startU, endU in
            fullHistory.filter { $0.unix >= startU && $0.unix <= endU }
        }
        XCTAssertNotNil(ref)
        let leaking = StressEngineV3.Reference(hr: Array(repeating: 70, count: 18),
            lnRMSSD: Array(repeating: 4, count: 18), days: 3, endUnix: now - 60)
        XCTAssertFalse(StressEngineV3.isValidCachedReference(leaking, nowUnix: now))
        let unlocked = StressEngineV3.build(
            samples: recentOnly, sleep: [], workouts: [],
            nowUnix: now, calendar: utc, cachedReference: ref
        )
        XCTAssertNotNil(unlocked.reference)
        XCTAssertFalse(unlocked.points.isEmpty, "Cached 14-day reference must unlock 24h V3 scoring on a 72h rolling window")
    }
}
