import XCTest
import SQLite3
@testable import Strap

final class ClientIntelligencePhase2Tests: XCTestCase {
    private func waitUntil(timeout: TimeInterval = 5.0, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    private func writeU32(_ value: UInt32, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private func writeU16(_ value: UInt16, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private func makeV18Sample(unix: Int, index: UInt32, hr: Int = 60) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18,
                flags: 0x80,
                recordIndex: index,
                unix: UInt32(truncatingIfNeeded: unix),
                subsecQ15: 0
            ),
            heartRate: hr,
            rrIntervalsMS: [1000]
        )
    }

    func testECGPairedRevisionsRetainIndependentEvidenceAndDetectPayloadConflict() throws {
        let start = 1_769_800_000
        var raw = [UInt8](repeating: 0, count: 1572)
        raw[0] = 43; raw[1] = 16; raw[13] = 80; raw[14] = 8; raw[17] = 50
        raw[21] = 255; raw[22] = 255
        writeU32(1, into: &raw, offset: 3)
        writeU32(UInt32(start), into: &raw, offset: 7)
        writeU16(2, into: &raw, offset: 24)
        raw[31] = 1
        var filtered = [UInt8](repeating: 0, count: 228)
        filtered[0] = 43; filtered[1] = 17; filtered[13] = 81; filtered[14] = 8; filtered[17] = 50
        filtered[21] = 255; filtered[22] = 255
        writeU32(2, into: &filtered, offset: 3)
        writeU32(UInt32(start), into: &filtered, offset: 7)
        writeU16(2, into: &filtered, offset: 24)
        writeU16(10, into: &filtered, offset: 28)
        var archived = filtered
        archived[0] = 47
        func snapshot(_ frames: [[UInt8]]) -> PhysiologicalFeatureProvider.Snapshot {
            PhysiologicalFeatureProvider.build(deviceID: "BAND-ECG", archiveRevision: 1,
                hydrationGeneration: 1, samples: [], deepFrames: frames,
                now: Date(timeIntervalSince1970: Double(start + 2)))
        }
        let a = snapshot([raw, filtered, archived])
        let b = snapshot([archived, filtered, raw])
        XCTAssertEqual(a.rawECGByUnix, b.rawECGByUnix)
        XCTAssertEqual(a.filteredECGByUnix, b.filteredECGByUnix)
        XCTAssertEqual(a.ecgByUnix, b.ecgByUnix)
        XCTAssertEqual(a.rawECGByUnix[start]?.hasConflictingFrames, false)
        XCTAssertEqual(a.filteredECGByUnix[start]?.hasConflictingFrames, false)
        XCTAssertEqual(a.ecgByUnix[start]?.revision, 17)
        XCTAssertEqual(a.ecgByUnix[start]?.wireSignalShape, .varying)
        var conflict = filtered
        conflict[28] = 11
        let quarantined = snapshot([raw, filtered, conflict])
        XCTAssertEqual(quarantined.filteredECGByUnix[start]?.hasConflictingFrames, true)
        XCTAssertEqual(quarantined.rawECGByUnix[start]?.hasConflictingFrames, false)
        XCTAssertEqual(quarantined.ecgByUnix[start]?.revision, 16)
        let onlyConflict = snapshot([filtered, conflict]).querySleepEpoch(expectedDeviceID: "BAND-ECG",
            sleepSessionID: "ecg-conflict", epochStartUnix: start, epochEndUnixExclusive: start + 1)
        XCTAssertNil(onlyConflict.ecgQualityCode.value)
        XCTAssertEqual(onlyConflict.ecgQualityCode.coverageFraction, 0)
        XCTAssertNil(onlyConflict.ecgQualityCode.signalQuality)

        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(filtered))
        XCTAssertTrue(deep.ingest(raw))
        XCTAssertEqual(deep.ecgSummary?.revision, 17)
        XCTAssertEqual(deep.latestRawECGSummary?.sampleCount, 2)
        XCTAssertEqual(deep.latestFilteredECGSummary?.sampleCount, 2)
        XCTAssertNil(deep.latestFilteredECGSummary?.variabilityCandidateMatches)
    }

    func testExactPairedECGDoesNotHideVaryingRawBehindFilteredFlatline() throws {
        let start = 1_769_800_000
        var raw = [UInt8](repeating: 0, count: 1572)
        raw[0] = 43; raw[1] = 16; raw[13] = 80; raw[14] = 8
        raw[21] = 255; raw[22] = 255
        writeU32(1, into: &raw, offset: 3)
        writeU32(UInt32(start), into: &raw, offset: 7)
        writeU16(2, into: &raw, offset: 24)
        raw[31] = 1
        var filtered = [UInt8](repeating: 0, count: 228)
        filtered[0] = 43; filtered[1] = 17
        filtered.replaceSubrange(3..<24, with: raw[3..<24])
        writeU16(2, into: &filtered, offset: 24)
        func snapshot(_ frames: [[UInt8]]) -> PhysiologicalFeatureProvider.Snapshot {
            PhysiologicalFeatureProvider.build(deviceID: "BAND-ECG",
                archiveRevision: 1, hydrationGeneration: 1, samples: [], deepFrames: frames,
                now: Date(timeIntervalSince1970: Double(start + 2)))
        }
        let a = snapshot([raw, filtered])
        XCTAssertEqual(a.ecgByUnix, snapshot([filtered, raw]).ecgByUnix)
        XCTAssertEqual(a.rawECGByUnix[start]?.wireSignalShape, .varying)
        XCTAssertEqual(a.filteredECGByUnix[start]?.wireSignalShape, .flatline)
        XCTAssertEqual(a.ecgByUnix[start]?.revision, 16)
        let query = a.querySleepEpoch(expectedDeviceID: "BAND-ECG",
            sleepSessionID: "paired", epochStartUnix: start, epochEndUnixExclusive: start + 1)
        XCTAssertEqual(query.ecgQualityCode.revision, .v16RawECG)
        XCTAssertEqual(query.ecgQualityCode.artifactStatus, .clean)
        XCTAssertNil(query.ecgQualityCode.signalQuality)
        var varying = filtered; varying[28] = 1
        XCTAssertEqual(snapshot([raw, varying]).ecgByUnix[start]?.revision, 17)
        var otherIdentity = filtered; otherIdentity[3] = 2
        XCTAssertEqual(snapshot([raw, otherIdentity]).ecgByUnix[start]?.revision, 17)
        var otherStatus = filtered; otherStatus[14] = 0
        XCTAssertEqual(snapshot([raw, otherStatus]).ecgByUnix[start]?.revision, 17)
        var conflictingRaw = raw; conflictingRaw[31] = 2
        XCTAssertEqual(snapshot([raw, conflictingRaw, filtered]).ecgByUnix[start]?.revision, 17)
        var empty = filtered; empty[24] = 0
        XCTAssertEqual(snapshot([raw, empty]).ecgByUnix[start]?.revision, 16)
    }

    func testECGLiveEvidenceRejectsHistoricalStaleFutureAndUnreliableClock() throws {
        let start = 1_769_800_000
        var frame = [UInt8](repeating: 0, count: 228)
        frame[0] = 43; frame[1] = 17; frame[14] = 8
        frame[17] = 50; frame[21] = 42
        writeU32(UInt32(start), into: &frame, offset: 7)
        func summary(_ bytes: [UInt8]) throws -> NativeDeepTelemetry.ECGSummary {
            var deep = NativeDeepTelemetry()
            XCTAssertTrue(deep.ingest(bytes))
            return try XCTUnwrap(deep.ecgSummary)
        }
        let live = try summary(frame)
        XCTAssertEqual(live.wireSignalShape, .empty)
        let provider = PhysiologicalFeatureProvider.build(deviceID: "BAND-ECG", archiveRevision: 1,
            hydrationGeneration: 1, samples: [], deepFrames: [frame],
            now: Date(timeIntervalSince1970: Double(start + 30)))
        let fresh = provider.queryLiveMeasurement(expectedDeviceID: "BAND-ECG", nowUnix: start + 1, ecgSummary: live)
        XCTAssertEqual(fresh.electrodeContact.value, true)
        XCTAssertEqual(fresh.ecgVariabilityRaw.value, 42)
        XCTAssertNil(fresh.ecgVariabilityRaw.signalQuality)
        let epoch = provider.querySleepEpoch(expectedDeviceID: "BAND-ECG",
            sleepSessionID: "status-only", epochStartUnix: start, epochEndUnixExclusive: start + 1)
        XCTAssertEqual(epoch.ecgQualityCode.artifactStatus, .missingData)
        XCTAssertNil(epoch.ecgQualityCode.signalQuality)
        var historical = frame
        historical[0] = 47
        let historic = try summary(historical)
        let unreliable = PhysiologicalFeatureProvider.build(deviceID: "BAND-ECG", archiveRevision: 1,
            hydrationGeneration: 1, samples: [], deepFrames: [], clockReliable: false,
            now: Date(timeIntervalSince1970: Double(start + 1)))
        for result in [
            provider.queryLiveMeasurement(expectedDeviceID: "BAND-ECG", nowUnix: start + 16, ecgSummary: live),
            provider.queryLiveMeasurement(expectedDeviceID: "BAND-ECG", nowUnix: start - 1, ecgSummary: live),
            provider.queryLiveMeasurement(expectedDeviceID: "BAND-ECG", nowUnix: start + 1, ecgSummary: historic),
            unreliable.queryLiveMeasurement(expectedDeviceID: "BAND-ECG", nowUnix: start + 1, ecgSummary: live)
        ] {
            XCTAssertNil(result.electrodeContact.value)
            XCTAssertNil(result.ecgVariabilityRaw.value)
            XCTAssertEqual(result.electrodeContact.coverageFraction, 0)
            XCTAssertEqual(result.ecgVariabilityRaw.confidence, .unavailable)
        }
    }

    // MARK: - 1. Phase 1 Sensor Pipeline Completion: R16, R17, V20, V22, V26 Decoded Fields

    func testNativeDeepTelemetryPreservesDecodedR16R17V20V22AndV26MetadataWithoutInventingMetrics() throws {
        var deep = NativeDeepTelemetry()

        // R16 Raw ECG (1572 bytes) with status header, lead I/Q slots, and 24-bit sample codes.
        var r16 = [UInt8](repeating: 0, count: 1572)
        r16[0] = 0x2F
        r16[1] = 16
        writeU32(1_769_000_010, into: &r16, offset: 7)
        r16[13] = 88   // qualityCode
        r16[14] = 0x08 // electrode presence bit
        r16[15] = 0x02 // classifierCode
        r16[16] = 0x02 // classifierState (terminal)
        r16[17] = 100  // progressRaw (complete)
        r16[18] = 0x00 // unreadable flags clean
        r16[19] = 64   // avg HR
        r16[20] = 66   // live HR
        r16[21] = 0x34; r16[22] = 0x12 // raw variability word (uncalibrated)
        r16[23] = 42   // heartKeyStressRaw
        r16[24] = 2    // 2 raw samples
        r16[1526] = 1  // 1 lead I/Q word
        XCTAssertTrue(deep.ingest(r16))
        XCTAssertEqual(deep.rawECGFrames, 1)
        XCTAssertEqual(deep.ecgSummary?.revision, 16)
        XCTAssertEqual(deep.ecgSummary?.unix, 1_769_000_010)
        XCTAssertEqual(deep.ecgSummary?.qualityCode, 88)
        XCTAssertEqual(deep.ecgSummary?.electrodePresent, true)
        XCTAssertEqual(deep.ecgSummary?.hasCompletedProgress, true)
        XCTAssertEqual(deep.ecgSummary?.hasCandidateRhythmVerdict, true)
        XCTAssertEqual(deep.ecgSummary?.averageHR, 64)
        XCTAssertNil(deep.ecgSummary?.liveHR)
        XCTAssertEqual(deep.ecgSummary?.statusByte20Raw, 66)
        XCTAssertEqual(deep.ecgSummary?.heartKeyStressRaw, 42)
        XCTAssertEqual(deep.ecgSummary?.variabilityRaw, 0x1234)
        XCTAssertEqual(deep.ecgSummary?.leadSlotCount, 1)

        // Newer R17 Filtered ECG (228 bytes) with unreadable flag bit 0x02 ("significant_noise").
        var r17 = [UInt8](repeating: 0, count: 228)
        r17[0] = 0x2F
        r17[1] = 17
        writeU32(1_769_000_020, into: &r17, offset: 7)
        r17[13] = 55
        r17[14] = 0x00
        r17[15] = 0x01
        r17[16] = 0x02
        r17[17] = 100
        r17[18] = 0x02
        r17[19] = 68
        r17[20] = 70
        r17[21] = 0xFF; r17[22] = 0xFF // sentinel -> variabilityRaw == nil
        r17[24] = 30
        for j in 0..<30 {
            let v = Int16(j * 10)
            writeU16(UInt16(bitPattern: v), into: &r17, offset: 26 + j * 2)
        }
        XCTAssertTrue(deep.ingest(r17))
        XCTAssertEqual(deep.filteredECGFrames, 1)
        XCTAssertEqual(deep.ecgSummary?.revision, 17)
        XCTAssertEqual(deep.ecgSummary?.electrodePresent, false)
        XCTAssertEqual(deep.ecgSummary?.hasCandidateRhythmVerdict, false)
        XCTAssertEqual(deep.ecgSummary?.unreadableReasons, ["significant_noise"])
        XCTAssertNil(deep.ecgSummary?.variabilityRaw)

        // V20 Optical (2128 bytes): 25 Hz rate + 2 active blocks with distinct emitter configs.
        var v20 = [UInt8](repeating: 0, count: 2128)
        v20[0] = 0x2F
        v20[1] = 20
        writeU32(1_769_000_030, into: &v20, offset: 7)
        writeU16(25, into: &v20, offset: 15)
        v20[18] = 25; v20[19] = 1; writeU16(200, into: &v20, offset: 20)
        v20[18 + 422] = 25; v20[18 + 422 + 1] = 2; writeU16(300, into: &v20, offset: 18 + 422 + 2)
        XCTAssertTrue(deep.ingest(v20))
        XCTAssertEqual(deep.optical?.sampleRateHz, 25)
        XCTAssertEqual(deep.optical?.activeBlockCount, 2)
        XCTAssertEqual(deep.optical?.distinctEmitterConfigs, 2)

        // V22 Tag 5 (176 bytes): motionDeltaRaw float, channelStateRaw, primaryFlagsRaw, embeddedUnix.
        var v22Tag5 = [UInt8](repeating: 0, count: 176)
        v22Tag5[0] = 0x2F
        v22Tag5[1] = 22
        writeU32(1_769_000_040, into: &v22Tag5, offset: 7)
        v22Tag5[13] = 5
        v22Tag5[14] = 0
        writeU32(1_769_000_005, into: &v22Tag5, offset: 15)
        writeU32(Float(0.25).bitPattern, into: &v22Tag5, offset: 75)
        writeU16(0x0307, into: &v22Tag5, offset: 79)
        v22Tag5[81] = 0x5A
        XCTAssertTrue(deep.ingest(v22Tag5))
        XCTAssertEqual(deep.tagged?.channelStateRaw, 0x0307)
        XCTAssertEqual(deep.tagged?.primaryFlagsRaw, 0x5A)
        XCTAssertEqual(try XCTUnwrap(deep.tagged?.motionDeltaRaw), 0.25, accuracy: 0.0001)
        XCTAssertEqual(deep.tagged?.embeddedUnix, 1_769_000_005)

        // V22 Tag 6 (25 Hz 3-axis acceleration): alternating +0.5g / -0.5g on X -> centered RMS 0.5g.
        var v22Tag6 = [UInt8](repeating: 0, count: 176)
        v22Tag6[0] = 0x2F
        v22Tag6[1] = 22
        writeU32(1_769_000_045, into: &v22Tag6, offset: 7)
        v22Tag6[13] = 6
        v22Tag6[14] = 0
        for i in 0..<24 {
            let raw: Int16 = (i % 2 == 0) ? 2048 : -2048
            writeU16(UInt16(bitPattern: raw), into: &v22Tag6, offset: 18 + i * 2)
        }
        writeU16(0, into: &v22Tag6, offset: 18 + 24 * 2)
        XCTAssertTrue(deep.ingest(v22Tag6))
        XCTAssertNotNil(deep.tagged?.accelCenteredRMSG)
        XCTAssertGreaterThan(deep.tagged?.accelCenteredRMSG ?? 0, 0.45)

        // V26 50 Hz PIP frame (flags bit 7 == 0) must increment v26Non25HzFrames and keep PIP headers.
        var v26 = [UInt8](repeating: 0, count: 76)
        v26[0] = 0x2F
        v26[1] = 26
        v26[2] = 0x00 // flags bit7 clear -> 50 Hz
        writeU32(1_769_000_050, into: &v26, offset: 7)
        writeU16(91, into: &v26, offset: 13)   // pipStateCounter
        v26[15] = 100                          // anchor
        writeU16(0x0A0B, into: &v26, offset: 71) // channelStateWord
        v26[73] = 0x22                         // primaryFlagsByte
        v26[74] = 1                            // morphologyByte
        XCTAssertTrue(deep.ingest(v26))
        XCTAssertEqual(deep.v26Frames, 1)
        XCTAssertEqual(deep.v26Non25HzFrames, 1)
        XCTAssertEqual(deep.pip?.sampleRateHz, 50)
        XCTAssertEqual(deep.pip?.pipStateCounter, 91)
        XCTAssertEqual(deep.pip?.channelStateWord, 0x0A0B)
        XCTAssertEqual(deep.pip?.primaryFlagsByte, 0x22)
        XCTAssertEqual(deep.pip?.morphologyByte, 1)
    }

    // MARK: - 2. Phase 1 V21 (>240s Window) & V26 Relaunch Continuity in BandLink

    func testBandLinkRelaunchHydratesFull240sV21WindowAndRecomputesIMUAndRespirationDiagnostics() throws {
        try assertRelaunchHydratesSensorConsumers(ownerConfirmedLegacyReplay: false)
    }

    func testOwnerConfirmedWireBackfillReachesBandLinkSensorConsumersAfterRelaunch() throws {
        try assertRelaunchHydratesSensorConsumers(ownerConfirmedLegacyReplay: true)
    }

    private func assertRelaunchHydratesSensorConsumers(ownerConfirmedLegacyReplay: Bool) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BandLinkV21V26Relaunch-\(UUID().uuidString)")
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archiveURL = dir.appendingPathComponent("history.json")
        let sqliteURL = archiveURL.deletingPathExtension().appendingPathExtension("sqlite")

        let baseUnix = 1_769_100_000
        let v18Samples = (0..<260).map { offset in
            makeV18Sample(unix: baseUnix + offset, index: UInt32(100 + offset), hr: 56)
        }

        // Build 250 consecutive V21 frames (>= 240 required for a 5-min sleepAngleWindow!).
        var v21Frames: [[UInt8]] = []
        v21Frames.reserveCapacity(250)
        for offset in 0..<250 {
            var v21 = [UInt8](repeating: 0, count: 1232)
            v21[0] = 0x2F
            v21[1] = 21
            v21[2] = 0x80
            writeU32(UInt32(100 + offset), into: &v21, offset: 3)
            writeU32(UInt32(baseUnix + offset), into: &v21, offset: 7)
            v21[13] = 4
            writeU16(100, into: &v21, offset: 14)
            writeU16(100, into: &v21, offset: 16)
            v21[18] = 3
            writeU16(100, into: &v21, offset: 620)
            writeU16(offset < 10 ? 0 : 100, into: &v21, offset: 622)
            v21[624] = 5; v21[625] = 2
            // Z axis = 4096 (+1.0g resting flat) for every sample -> clean magnitude 1.0g & stable zAngle.
            for s in 0..<100 {
                writeU16(4096, into: &v21, offset: 420 + s * 2)
            }
            v21Frames.append(v21)
        }

        // Build one clean 40-second V26 respiratory burst aligned with the same night.
        var v26Frames: [[UInt8]] = []
        for s in 0..<40 {
            var v26 = [UInt8](repeating: 0, count: 76)
            v26[0] = 0x2F
            v26[1] = 26
            v26[2] = 0x80
            writeU32(UInt32(500 + s), into: &v26, offset: 3)
            writeU32(UInt32(baseUnix + s), into: &v26, offset: 7)
            let modulation = sin(2 * Double.pi * Double(s) / 4)
            let baseline = 5000 + 200 * modulation
            let amplitude = 1000 + 300 * modulation
            let codes = (0..<25).map { i -> Int32 in
                Int32((baseline + amplitude * sin(2 * Double.pi * Double(i) / 25)).rounded())
            }
            writeU32(UInt32(bitPattern: codes[0]), into: &v26, offset: 15)
            for j in 1..<codes.count {
                let d = Int16(codes[j] - codes[j - 1])
                writeU16(UInt16(bitPattern: d), into: &v26, offset: 19 + 2 * (j - 1))
            }
            writeU32(Float(0.01).bitPattern, into: &v26, offset: 67)
            v26[74] = 1
            v26Frames.append(v26)
        }

        let db = try HistoryDatabase(url: sqliteURL)
        _ = try db.commit(v18Samples, token: "seed-v18")
        let source = "BAND-RELAUNCH-IMU"
        if ownerConfirmedLegacyReplay {
            // Start with a legacy capture lacking a durable source registration.
            // Use real wire framing, not asserted JSON frame mirrors. The test
            // must go through the same native registration/replay as Diagnostics.
            let v20Frames = (0..<40).map { offset in
                makeV20Frame(unix: UInt32(baseUnix + offset), index: UInt32(900 + offset),
                             secondOffset: offset)
            }
            let filename = "capture-20261201-010203-\(UUID().uuidString).jsonl"
            let capture = captures.appendingPathComponent(filename)
            var wireRows = Data()
            for frame in v21Frames + v26Frames + v20Frames {
                let wire = Gen5Frame.build(frame)
                for start in stride(from: 0, to: wire.count, by: 180) {
                    let end = min(start + 180, wire.count)
                    let hex = wire[start..<end].map { String(format: "%02x", $0) }.joined()
                    wireRows.append(try JSONSerialization.data(withJSONObject: [
                        "uuid": BandUUID.data.uuidString, "chunk": hex
                    ]))
                    wireRows.append(0x0A)
                }
            }
            try wireRows.write(to: capture)
            try db.commitSyncCheckpoint(HistoryDatabase.SyncCheckpoint(
                lastToken: nil, deviceIdentifier: source, durableRecords: 0,
                recordEpoch: 0, lastRecordIndex: nil, newestUnix: nil, oldestUnix: nil,
                missingPackets: 0, sequenceGaps: 0, updatedUnix: 1796000000))
            XCTAssertTrue(try HistoricalCaptureRecovery.replayInto(
                directory: captures, database: db, sourceResolver: { _ in nil }))
            XCTAssertTrue(try db.revisionEvidenceCounts(source: source).isEmpty)
            XCTAssertEqual(try HistoricalCaptureRecovery.registerOwnerConfirmedLegacyCaptures(
                directory: captures, database: db, source: source,
                cutoff: Date().addingTimeInterval(60), registry: [:]), 1)
            let audit = try HistoricalCaptureRecovery.replayIntoAudited(
                directory: captures, database: db, sourceResolver: { _ in nil })
            XCTAssertTrue(audit.completed)
            XCTAssertEqual(audit.newlyInsertedRevisionRecords, 330)
            XCTAssertEqual(try db.revisionEvidenceCounts(source: source), [20: 40, 21: 250, 26: 40])
            XCTAssertEqual(try db.ownerLegacyBackfillProgress(source: source).insertedRecords, 330)
            let repeated = try HistoricalCaptureRecovery.replayIntoAudited(
                directory: captures, database: db, sourceResolver: { _ in nil })
            XCTAssertEqual(repeated.newlyInsertedRevisionRecords, 0)
        } else {
            try db.commitRevisionEvidenceBatched(source: source, frames: v21Frames + v26Frames)
        }

        let sleepSession = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: baseUnix,
            startUnix: baseUnix,
            endUnix: baseUnix + 300,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false
        )

        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("BAND-RELAUNCH-IMU")
        band.setHistorySamplesForTesting(v18Samples, sleepSessions: [sleepSession])
        band.hydrateRevisionEvidenceIfNeeded()

        XCTAssertTrue(waitUntil(timeout: 6.0) {
            band.durableRevisionFrameCounts[21] == 250
                && band.nativeIMUClassifierReport != nil
                && band.opticalRRComparison != nil
        })
        XCTAssertGreaterThanOrEqual(band.nativeIMUClassifierReport?.sleepAngleWindows ?? 0, 1,
            "Hydrating >= 240 V21 frames must restore complete 5-minute sleepAngleWindows after relaunch")
        XCTAssertEqual(band.nativeIMUClassifierReport?.sleepPairedSeconds, 250)
        XCTAssertEqual(band.nativeIMUClassifierReport?.pairedGyroSeconds, 240,
            "Gyro warmup must not erase independently qualified acceleration after relaunch")
        XCTAssertEqual(band.opticalRRComparison?.opticalRPM ?? 0, 15.0, accuracy: 0.2)
        if ownerConfirmedLegacyReplay {
            XCTAssertEqual(band.durableRevisionFrameCounts[20], 40)
            XCTAssertEqual(band.durableRevisionFrameCounts[26], 40)
            XCTAssertTrue(waitUntil(timeout: 6.0) {
                !band.completedV20OpticalBursts.isEmpty
            }, "Recovered V20 must reach the native optical evidence pipeline")
        }
    }

    // MARK: - 3. Phase 2 Production SQLite Corruption Quarantine & Capture Replay Recovery

    func testHistoricalArchiveWriterQuarantinesCorruptSQLiteAndRecoversV18AndRevisionEvidenceFromCaptures() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveSelfHeal-\(UUID().uuidString)")
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archiveURL = dir.appendingPathComponent("strap-history-v18.json")
        let sqliteURL = archiveURL.deletingPathExtension().appendingPathExtension("sqlite")

        let baseUnix = 1_769_200_000
        var v18Frame = [UInt8](repeating: 0, count: 112)
        v18Frame[0] = 0x2F
        v18Frame[1] = 18
        v18Frame[2] = 0x80
        writeU32(1, into: &v18Frame, offset: 3)
        writeU32(UInt32(baseUnix), into: &v18Frame, offset: 7)
        v18Frame[14] = 62 // HR = 62

        var v20Frame = [UInt8](repeating: 0, count: 2128)
        v20Frame[0] = 0x2F
        v20Frame[1] = 20
        writeU32(UInt32(baseUnix + 1), into: &v20Frame, offset: 7)

        let capWriter = try XCTUnwrap(CaptureWriter(directory: captures, prefix: "capture-selfheal"))
        CaptureSourceRegistry.register(filename: capWriter.url.lastPathComponent, source: "BAND-SELFHEAL")
        capWriter.frame(v18Frame, uuid: BandUUID.data.uuidString)
        capWriter.frame(v20Frame, uuid: BandUUID.data.uuidString)
        let flushed = expectation(description: "capture flushed")
        capWriter.flushToDisk { ok in
            XCTAssertTrue(ok)
            flushed.fulfill()
        }
        wait(for: [flushed], timeout: 5)
        capWriter.close()

        // Corrupt the SQLite store directly on disk.
        try Data("CORRUPT_SQLITE_HEADER_BYTES_FOR_PRODUCTION_TEST".utf8).write(to: sqliteURL)

        let writer = HistoricalArchiveWriter(url: archiveURL, captureDirectory: captures)
        let mergeDone = expectation(description: "self-healing archive open & merge")
        var mergedResult: Result<[V18Sample], Error>?
        writer.merge([]) { result in
            mergedResult = result
            mergeDone.fulfill()
        }
        wait(for: [mergeDone], timeout: 10)

        let samples = try XCTUnwrap(mergedResult).get()
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples.first?.unix, baseUnix)
        XCTAssertEqual(samples.first?.heartRate, 62)

        if case .recovered(let quarantinedURL, let restoredRows) = writer.lastRecoveryOutcome {
            XCTAssertTrue(FileManager.default.fileExists(atPath: quarantinedURL.path), "Corrupted SQLite must be quarantined cleanly")
            XCTAssertEqual(restoredRows, 1)
        } else {
            XCTFail("Expected HistoricalArchiveWriter.open() to trigger safe corruption quarantine & recovery")
        }

        // Verify source-tagged V20 revision evidence was also restored into the replacement DB.
        let reopened = try HistoryDatabase(url: sqliteURL)
        XCTAssertEqual(try reopened.revisionEvidenceCounts(source: "BAND-SELFHEAL"), [20: 1])
    }

    // MARK: - 4. Phase 3 Power Budget Policy Enforcement & DataRange Fallback Activation

    func testPowerBudgetCriticalThermalAndLowPowerPoliciesDeferOpportunisticPollingWithoutBlockingUrgentSync() {
        let thermalCritical = StrapPowerBudgetPolicy.evaluate(
            isForeground: true,
            isLowPowerModeEnabled: false,
            thermalState: .critical,
            batteryLevel: 0.80,
            isCharging: false,
            hasCriticalSensorLease: false
        )
        XCTAssertTrue(thermalCritical.deferNonUrgentHistoryPolling)
        XCTAssertFalse(thermalCritical.allowOpportunisticBackgroundMaintenance)

        // Critical workout/stress lease overrides non-urgent deferral even when thermal critical.
        let workoutUnderCriticalThermal = StrapPowerBudgetPolicy.evaluate(
            isForeground: true,
            isLowPowerModeEnabled: true,
            thermalState: .critical,
            batteryLevel: 0.15,
            isCharging: false,
            hasCriticalSensorLease: true
        )
        XCTAssertTrue(workoutUnderCriticalThermal.tier == .thermalConstrained)

        let band = BandLink(restoreIdentifier: nil)
        XCTAssertFalse(band.fallbackDatingActive)
        let validRange = DataRangeResponse(
            revision: 1,
            rawOldPage: 0,
            readPage: 0,
            writePage: 5,
            trimPage: 0,
            wrapCount: 0,
            totalPages: 100,
            usedRecords: 500,
            freeRecords: 500,
            oldestUnix: 1_769_000_000,
            trimUnix: 1_769_000_000,
            currentReadUnix: 1_769_000_000,
            newestUnix: 1_769_003_600
        )
        band.simulateDataRangeResponseForTesting(validRange)
        band.handleHistoryClockLossForTesting()
        band.handleHistoryClockLossForTesting()
        XCTAssertFalse(band.fallbackDatingActive, "Two failures must not prematurely engage fallback dating (< 3 retries)")
        band.handleHistoryClockLossForTesting()
        XCTAssertTrue(band.fallbackDatingActive, "Third RTC failure with valid DataRange span must engage DataRangeFallbackDater")
    }

    // MARK: - 5. Centralized PhysiologicalFeatureProvider, V20 25Hz Optical Respiration & Scoping

    private func makeV20Frame(unix: UInt32, index: UInt32, sampleRateHz: UInt16 = 25, secondOffset: Int = 0, blockConfigs: Int = 2, saturated: Bool = false) -> [UInt8] {
        var v20 = [UInt8](repeating: 0, count: 2128)
        v20[0] = 0x2F
        v20[1] = 20
        v20[2] = sampleRateHz == 25 ? 0x80 : 0x00
        writeU32(index, into: &v20, offset: 3)
        writeU32(unix, into: &v20, offset: 7)
        writeU16(sampleRateHz, into: &v20, offset: 15)

        let modulation = sin(2.0 * Double.pi * Double(secondOffset) / 4.0) // 15 rpm
        let dc = 50_000.0 + 3_000.0 * modulation
        let amp = 8_000.0 + 2_500.0 * modulation

        for block in 0..<min(5, blockConfigs) {
            let base = 18 + block * 422
            v20[base] = 25
            v20[base + 1] = UInt8(block + 1)
            writeU16(UInt16(200 + block * 50), into: &v20, offset: base + 2)
            v20[base + 4] = UInt8(block + 10)
            writeU16(UInt16(150 + block * 25), into: &v20, offset: base + 5)
            // Detector A and Detector B metadata + 25 non-flatline samples each
            for s in 0..<25 {
                let rawA: Int32 = (saturated && s == 0)
                    ? 524_287
                    : Int32((dc + amp * sin(2.0 * Double.pi * Double(s) / 25.0)).rounded())
                let rawB: Int32 = (saturated && s == 0)
                    ? 524_287
                    : Int32((dc + (amp * 0.85) * sin(2.0 * Double.pi * Double(s) / 25.0 + 0.3)).rounded())
                writeU32(UInt32(bitPattern: rawA), into: &v20, offset: base + 21 + s * 4)
                writeU32(UInt32(bitPattern: rawB), into: &v20, offset: base + 221 + s * 4)
            }
        }
        return v20
    }

    func testPhysiologicalFeatureProviderScopingV20RespirationAndMissingness() {
        let baseUnix = 1_769_300_000
        var frames: [[UInt8]] = []
        var samples: [V18Sample] = []

        // Build 40s contiguous 25 Hz V20 frames modulated at 15 rpm, plus one invalid 50 Hz frame after.
        for s in 0..<40 {
            frames.append(makeV20Frame(unix: UInt32(baseUnix + s), index: UInt32(10 + s), sampleRateHz: 25, secondOffset: s, blockConfigs: 2))
            samples.append(makeV18Sample(unix: baseUnix + s, index: UInt32(10 + s), hr: 58))
        }
        frames.append(makeV20Frame(unix: UInt32(baseUnix + 40), index: 50, sampleRateHz: 50, secondOffset: 40, blockConfigs: 1))

        let snapshot = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-A",
            archiveRevision: 7,
            hydrationGeneration: 3,
            samples: samples,
            deepFrames: frames
        )
        XCTAssertEqual(snapshot.v20RespiratoryBursts.count, 1)
        XCTAssertEqual(snapshot.v20RespiratoryBursts.first?.breathsPerMinute ?? 0, 15.0, accuracy: 0.1)

        // Query missing seconds -> value must remain nil, never zero.
        let emptyEpoch = snapshot.querySleepEpoch(
            expectedDeviceID: "BAND-A",
            sleepSessionID: "SLEEP-1",
            epochStartUnix: baseUnix + 500,
            epochEndUnixExclusive: baseUnix + 530,
            minArchiveRevision: 7
        )
        XCTAssertFalse(emptyEpoch.staleOrMismatched)
        XCTAssertNil(emptyEpoch.hrBPM.value)
        XCTAssertEqual(emptyEpoch.hrBPM.artifactStatus, .missingData)
        XCTAssertEqual(emptyEpoch.hrBPM.confidence, .unavailable)

        // Cross-device and stale revision queries must be rejected cleanly.
        let wrongDevice = snapshot.querySleepEpoch(
            expectedDeviceID: "BAND-B",
            sleepSessionID: "SLEEP-1",
            epochStartUnix: baseUnix,
            epochEndUnixExclusive: baseUnix + 30
        )
        XCTAssertTrue(wrongDevice.staleOrMismatched)
        XCTAssertNil(wrongDevice.hrBPM.value)

        let staleRevision = snapshot.querySleepEpoch(
            expectedDeviceID: "BAND-A",
            sleepSessionID: "SLEEP-1",
            epochStartUnix: baseUnix,
            epochEndUnixExclusive: baseUnix + 30,
            minArchiveRevision: 8
        )
        XCTAssertTrue(staleRevision.staleOrMismatched)
    }

    // MARK: - 6. Sleep Shadow Handoff, Respiratory Agreement, SpO2 Assessment & Activity Motion

    func testSleepShadowRespiratoryAgreementSpO2BlockerAndActivityMotionReports() {
        let baseUnix = 1_769_400_000
        var samples: [V18Sample] = []
        var frames: [[UInt8]] = []

        // 120 seconds of quiescent sleep + V20 25Hz optical burst + quiet V21 IMU
        for s in 0..<120 {
            let hr = s < 60 ? 54 : 78 // second minute elevates +12 bpm over session median (66) while still
            samples.append(V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(100 + s), unix: UInt32(baseUnix + s), subsecQ15: 0),
                heartRate: hr,
                rrIntervalsMS: [Int(60_000 / hr)],
                dynamicAccelG: 0.005,
                spo2CandidateRaw: 98,
                spo2CandidatePct: 98,
                spo2CandidateKind: .pct,
                psnrA: 42
            ))

            var v21 = [UInt8](repeating: 0, count: 1232)
            v21[0] = 0x2F; v21[1] = 21; v21[2] = 0x80
            writeU32(UInt32(100 + s), into: &v21, offset: 3)
            writeU32(UInt32(baseUnix + s), into: &v21, offset: 7)
            writeU16(25, into: &v21, offset: 16)
            writeU16(25, into: &v21, offset: 622)
            for idx in 0..<25 {
                writeU16(4096, into: &v21, offset: 420 + idx * 2) // 1g stationary gravity Z
            }
            frames.append(v21)
            frames.append(makeV20Frame(unix: UInt32(baseUnix + s), index: UInt32(100 + s), sampleRateHz: 25, secondOffset: s, blockConfigs: 2))
        }

        // Also build an active workout segment afterwards with high IMU motion.
        let workoutStart = baseUnix + 200
        for s in 0..<60 {
            samples.append(V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(300 + s), unix: UInt32(workoutStart + s), subsecQ15: 0),
                heartRate: 145,
                rrIntervalsMS: [414],
                dynamicAccelG: 0.25
            ))
            var v21 = [UInt8](repeating: 0, count: 1232)
            v21[0] = 0x2F; v21[1] = 21; v21[2] = 0x80
            writeU32(UInt32(300 + s), into: &v21, offset: 3)
            writeU32(UInt32(workoutStart + s), into: &v21, offset: 7)
            writeU16(25, into: &v21, offset: 16)
            writeU16(25, into: &v21, offset: 622)
            for idx in 0..<25 {
                let xVal: Int16 = (idx % 2 == 0) ? 1024 : -1024 // +/-0.25g dynamic motion
                writeU16(UInt16(bitPattern: xVal), into: &v21, offset: 20 + idx * 2)
                writeU16(4096, into: &v21, offset: 420 + idx * 2)
            }
            frames.append(v21)
        }

        let provider = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-MULTIMODAL",
            archiveRevision: 12,
            hydrationGeneration: 1,
            samples: samples,
            deepFrames: frames
        )

        let sleepSession = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: baseUnix,
            startUnix: baseUnix,
            endUnix: baseUnix + 120,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false
        )
        let activity = ActivitySession(
            startUnix: workoutStart,
            endUnix: workoutStart + 59,
            kind: "run",
            steps: 100,
            meanHR: 145,
            walkTicks: 0,
            runTicks: 60,
            maxHR: 150,
            strain: nil
        )

        let sleepShadow = SleepStager.evaluateMultimodalShadow(provider: provider, deviceID: "BAND-MULTIMODAL", session: sleepSession)
        XCTAssertEqual(sleepShadow?.totalEpochs, 4)
        XCTAssertEqual(sleepShadow?.epochsWithV21IMU, 4)
        XCTAssertEqual(sleepShadow?.quiescentEpochCount, 4)
        XCTAssertGreaterThanOrEqual(sleepShadow?.quietWakeCandidateCount ?? 0, 1)

        let oxy = OxygenPipelineAssessment.assess(day: nil, session: sleepSession, samples: samples, provider: provider, deviceID: "BAND-MULTIMODAL")
        XCTAssertEqual(oxy.v20DistinctEmitterConfigs, 2)
        XCTAssertEqual(oxy.calibrationProvenance, .multipleEmitterConfigsUnverifiedWavelengths)
        XCTAssertFalse(oxy.wavelengthMappingVerified)

        // An ambient channel is not an illuminated configuration. A second
        // driven configuration at a different, unobserved-wear second cannot
        // establish a quiet multi-emitter observation either.
        var oneDriven = makeV20Frame(unix: UInt32(baseUnix), index: 100)
        writeU16(0, into: &oneDriven, offset: 18 + 422 + 2)
        writeU16(0, into: &oneDriven, offset: 18 + 422 + 5)
        var darkOnly = oneDriven
        writeU16(0, into: &darkOnly, offset: 18 + 2)
        writeU16(0, into: &darkOnly, offset: 18 + 5)
        let oneQuietSample = [samples[0]]
        let twoDrivenLater = makeV20Frame(unix: UInt32(baseUnix + 1), index: 101)
        for (framesToAssess, expectedConfigs, expectedQuiet) in [
            ([oneDriven], 1, 1),
            ([darkOnly], 0, 0),
            ([oneDriven, twoDrivenLater], 2, 1)
        ] {
            let partialProvider = PhysiologicalFeatureProvider.build(
                deviceID: "BAND-MULTIMODAL", archiveRevision: 1, hydrationGeneration: 1,
                samples: oneQuietSample, deepFrames: framesToAssess
            )
            let partial = OxygenPipelineAssessment.assess(
                day: nil, session: sleepSession, samples: oneQuietSample,
                provider: partialProvider, deviceID: "BAND-MULTIMODAL"
            )
            XCTAssertEqual(partial.v20DistinctEmitterConfigs, expectedConfigs)
            XCTAssertEqual(partial.quietContactConfirmedSeconds, expectedQuiet)
            XCTAssertNotEqual(partial.calibrationProvenance, .multipleEmitterConfigsUnverifiedWavelengths)
            XCTAssertFalse(partial.wavelengthMappingVerified)
        }

        let respSummary = RespiratoryEvidenceSummary.evaluate(provider: provider, deviceID: "BAND-MULTIMODAL", samples: samples, session: sleepSession)
        XCTAssertEqual(respSummary?.sleepSessionID, sleepSession.lifecycleID)
        XCTAssertEqual(respSummary?.v20ValidBursts, 3)
        XCTAssertEqual(try XCTUnwrap(respSummary?.v20OpticalRPM), 15.0, accuracy: 0.2)

        let actReport = ActivityMotionIntelligence.evaluate(
            provider: provider,
            deviceID: "BAND-MULTIMODAL",
            activities: [activity],
            sleepSessions: [sleepSession]
        )
        XCTAssertEqual(actReport?.assessedActivities.count, 1)
        XCTAssertEqual(actReport?.assessedActivities.first?.profile, .highDynamicLocomotion)
        XCTAssertEqual(actReport?.assessedActivities.first?.confidence, .high)
    }

    func testOxygenAssessmentRejectsUnscopedClockAndCrossDeviceEvidence() throws {
        let start = 1_769_800_000
        let session = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: start + 6,
            staging: .unavailable, heartRate: [], movementBouts: 0, isEdited: false)
        let rows = (0..<6).map { offset in
            V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
                recordIndex: UInt32(offset), unix: UInt32(start + offset), subsecQ15: 0),
                heartRate: 60, dynamicAccelG: 0.01,
                spo2CandidateRaw: 98, spo2CandidatePct: 98, spo2CandidateKind: .pct, psnrA: 42)
        }
        func provider(_ reliable: Bool) -> PhysiologicalFeatureProvider.Snapshot {
            PhysiologicalFeatureProvider.build(deviceID: "BAND-OXY", archiveRevision: 3,
                hydrationGeneration: 1, samples: rows, deepFrames: [],
                clockReliable: reliable, now: Date(timeIntervalSince1970: Double(start + 6)))
        }
        let valid = OxygenPipelineAssessment.assess(day: nil, session: session,
            samples: rows + [rows[0]], provider: provider(true), deviceID: "BAND-OXY")
        XCTAssertEqual(valid.v18CandidatePct, 98)
        XCTAssertEqual(valid.v18QualifiedSeconds, 6)
        XCTAssertEqual(valid.evidenceCounts?.v18ObservedRaw98Seconds, 6)
        XCTAssertEqual(valid.evidenceCounts?.v18AcceptedWindows, 1)
        XCTAssertEqual(valid.calibrationProvenance, .hardwareDerivedCandidate)
        XCTAssertFalse(valid.wavelengthMappingVerified)
        let blocked = [
            OxygenPipelineAssessment.assess(day: nil, session: session, samples: rows,
                provider: provider(false), deviceID: "BAND-OXY"),
            OxygenPipelineAssessment.assess(day: nil, session: session, samples: rows,
                provider: provider(true), deviceID: "OTHER-BAND"),
            OxygenPipelineAssessment.assess(day: nil, session: session, samples: rows,
                provider: provider(true), deviceID: nil),
            OxygenPipelineAssessment.assess(day: nil, session: nil, samples: rows,
                provider: provider(true), deviceID: "BAND-OXY")
        ]
        for item in blocked {
            XCTAssertNil(item.v18CandidatePct)
            XCTAssertEqual(item.v18QualifiedSeconds, 0)
            XCTAssertNil(item.evidenceCounts)
            XCTAssertEqual(item.calibrationProvenance, .blockedNoQualifiedOpticalSignal)
            XCTAssertEqual(item.confidence, .unavailable)
        }
        XCTAssertNotEqual(blocked[0].blocker, blocked[1].blocker)
        let reopened = try JSONDecoder().decode(OxygenPipelineAssessment.self,
            from: JSONEncoder().encode(valid))
        XCTAssertEqual(reopened, valid)
        var legacy = valid
        legacy.evidenceCounts = nil
        XCTAssertNil(try JSONDecoder().decode(OxygenPipelineAssessment.self,
            from: JSONEncoder().encode(legacy)).evidenceCounts)
    }

    func testOxygenAssessmentSeparatesReceivedOpticalFromQualifiedSameSecondSupport() throws {
        let start = 1_769_800_000
        let session = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: start + 10,
            staging: .unavailable, heartRate: [], movementBouts: 0, isEdited: false)
        let rows = (0..<9).map { offset in
            V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
                recordIndex: UInt32(offset), unix: UInt32(start + offset), subsecQ15: 0),
                heartRate: 60, dynamicAccelG: 0.01)
        }
        func row(_ offset: Int, rate: UInt16 = 25, configs: Int = 2, fraction: Double? = 1,
                 saturated: Int = 0, flat: Int = 0, conflict: Bool = false)
                -> PhysiologicalFeatureProvider.V20SecondSummary {
            .init(unix: start + offset, sampleRateHz: rate, activeBlockCount: 2,
                distinctEmitterConfigs: configs, validFraction: fraction,
                saturatedSamples: saturated, flatlineSlots: flat,
                hasClean25HzChannel: true, hasConflictingFrames: conflict)
        }
        let optical = [
            row(0), row(1, configs: 1), row(2, rate: 50), row(3, fraction: 0.89),
            row(4, fraction: nil), row(5, saturated: 1), row(6, flat: 1),
            row(7, conflict: true), row(8, configs: 0), row(9)
        ]
        let v26 = PhysiologicalFeatureProvider.V26SecondSummary(unix: start + 1,
            sampleRateHz: 25, pipStateCounter: 0, deltaRMSADC: 10,
            outOfRangeCount: 0, hasAmbiguousDeltas: false, accelDeltaG: 0.01,
                structuralWaveformQualified: true, morphologyRaw: 1,
                railCodeCount: 0, isFlatline: false, completeNonRailCodes: true)
        let provider = PhysiologicalFeatureProvider.Snapshot(deviceID: "BAND-OXY",
            archiveRevision: 3, hydrationGeneration: 1, builtAtUnix: start + 10,
            clockReliable: true, droppedImplausibleClockRecords: 0,
            v18ByUnix: Dictionary(uniqueKeysWithValues: rows.map { ($0.unix, $0) }),
            imuByUnix: [:], v20ByUnix: Dictionary(uniqueKeysWithValues: optical.map { ($0.unix, $0) }),
            v22ByUnix: [:], v26ByUnix: [v26.unix: v26], ecgByUnix: [:],
            v20RespiratoryBursts: [], v26RespiratoryBursts: [])
        let assessment = OxygenPipelineAssessment.assess(day: nil, session: session,
            samples: rows, provider: provider, deviceID: "BAND-OXY")
        let evidence = try XCTUnwrap(assessment.evidenceCounts)
        XCTAssertEqual(assessment.v20ActiveSeconds, 10)
        XCTAssertEqual(evidence.v20QualifiedSeconds, 3)
        XCTAssertEqual(assessment.quietContactConfirmedSeconds, 2)
        XCTAssertEqual(evidence.quietMultiConfigSeconds, 1)
        XCTAssertEqual(assessment.v20SaturatedOrFlatlineSeconds, 3)
        XCTAssertEqual(evidence.v26Structural25HzSeconds, 1)
        XCTAssertNil(assessment.v18CandidatePct)
        XCTAssertEqual(assessment.calibrationProvenance, .multipleEmitterConfigsUnverifiedWavelengths)
        XCTAssertFalse(assessment.wavelengthMappingVerified)
    }

    // MARK: - 7. Database Self-Healing Safety Edge Cases: Partial, Untagged, Gaps, LiveRR & Locks

    func testDatabaseRecoveryHandlesPartialUntaggedGapCapturesAndPreservesLiveRR() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveAuditEdge-\(UUID().uuidString)")
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archiveURL = dir.appendingPathComponent("strap-history-v18.json")
        let sqliteURL = archiveURL.deletingPathExtension().appendingPathExtension("sqlite")

        let baseUnix = 1_769_500_000
        func makeV18Bytes(unix: Int, idx: UInt32) -> [UInt8] {
            var b = [UInt8](repeating: 0, count: 112)
            b[0] = 0x2F; b[1] = 18; b[2] = 0x80
            writeU32(idx, into: &b, offset: 3)
            writeU32(UInt32(unix), into: &b, offset: 7)
            b[14] = 61
            return b
        }
        // Tagged capture with an internal 5-second gap + truncated trailing partial JSON line
        let taggedURL = captures.appendingPathComponent("tagged-cap.jsonl")
        let line1 = "{\"frame\":{\"inner\":\"" + makeV18Bytes(unix: baseUnix, idx: 1).map { String(format: "%02x", $0) }.joined() + "\"}}\n"
        let line2 = "{\"frame\":{\"inner\":\"" + makeV18Bytes(unix: baseUnix + 6, idx: 7).map { String(format: "%02x", $0) }.joined() + "\"}}\n"
        let partialTrailing = "{\"frame\":{\"inner\":\"2f1280"
        try (line1 + line2 + partialTrailing).write(to: taggedURL, atomically: true, encoding: .utf8)
        CaptureSourceRegistry.register(filename: "tagged-cap.jsonl", source: "BAND-ISOLATED-A")

        // Untagged file containing a valid V20 revision frame -> must NOT be attributed to another device!
        let untaggedURL = captures.appendingPathComponent("untagged-cap.jsonl")
        let v20Hex = makeV20Frame(unix: UInt32(baseUnix + 10), index: 11).map { String(format: "%02x", $0) }.joined()
        try ("{\"frame\":{\"inner\":\"" + v20Hex + "\"}}\n").write(to: untaggedURL, atomically: true, encoding: .utf8)

        // Corrupt SQLite DB directly on disk BEFORE writer opens so open() performs full audit + LiveRR preservation.
        try Data("BROKEN_SQLITE".utf8).write(to: sqliteURL)
        let writer = HistoricalArchiveWriter(url: archiveURL, captureDirectory: captures)
        let liveRR = LiveRRRecord.received(
            LiveSample(unix: baseUnix + 3, heartRate: 65, rrIntervalsMS: [915]),
            source: "BAND-ISOLATED-A",
            at: Date()
        )
        let recoverDone = expectation(description: "recover audit finished")
        writer.persistLiveRR([liveRR]) { _ in recoverDone.fulfill() }
        wait(for: [recoverDone], timeout: 10)

        let audit = try XCTUnwrap(writer.lastRecoveryAudit)
        XCTAssertTrue(audit.incomplete, "Partial + untagged captures must surface incomplete recovery")
        XCTAssertTrue(audit.partialCaptureFiles.contains("tagged-cap.jsonl"))
        XCTAssertTrue(audit.skippedUntaggedFiles.contains("untagged-cap.jsonl"))
        XCTAssertGreaterThanOrEqual(audit.internalGapCount, 1)
        XCTAssertEqual(audit.recoveredLiveRR, 1, "In-flight pending live RR records must be preserved across recovery")

        let db = try HistoryDatabase(url: sqliteURL)
        XCTAssertEqual(try db.revisionEvidenceCounts(source: "BAND-ISOLATED-A"), [:], "Untagged V20 must never leak into BAND-ISOLATED-A")
    }

    // MARK: - 8. Stale Async Protection Across Device Switch & Power/Quarantine Recovery

    func testStaleAsyncDeepReportRejectedOnDeviceSwitchAndQuarantineRecovers() {
        let baseUnix = 1_769_600_000
        let sample = makeV18Sample(unix: baseUnix, index: 1, hr: 60)
        let v20 = makeV20Frame(unix: UInt32(baseUnix), index: 1, blockConfigs: 2)

        let band = BandLink(restoreIdentifier: nil)
        let sleepSession = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: baseUnix,
            startUnix: baseUnix,
            endUnix: baseUnix + 60,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false
        )
        // Enqueue background computation for BAND-OLD, then immediately switch preferredBandID -> BAND-NEW.
        band.setRetainedDeepFramesForTesting([v20], deviceID: "BAND-OLD", samples: [sample], sleepSessions: [sleepSession])
        band.setPreferredBandIDForTesting("BAND-NEW")

        // Drain main runloop briefly so async utility block completes and checks generation/device guard.
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        XCTAssertNil(band.featureProviderSnapshot, "Stale async report from BAND-OLD must be rejected after device switch")
        XCTAssertNil(band.oxygenPipelineAssessment)

        // Verify constraint-clearing transition does not crash when disconnected & evaluates clean policy.
        let deferred = band.simulatePowerBudgetChangeForTesting(isLowPowerModeEnabled: true, thermalState: .critical)
        XCTAssertTrue(deferred.deferNonUrgentHistoryPolling)
        let recovered = band.simulatePowerBudgetChangeForTesting(isLowPowerModeEnabled: false, thermalState: .nominal)
        XCTAssertFalse(recovered.deferNonUrgentHistoryPolling)

        // Verify quarantine engages on cap and clears on clean pass.
        let quarantine = IngestQuarantineLedger(quarantineFramesPerPassCap: 3)
        XCTAssertFalse(quarantine.recordUndecodedFrame(reason: .corruptFrames))
        XCTAssertFalse(quarantine.recordUndecodedFrame(reason: .corruptFrames))
        XCTAssertTrue(quarantine.recordUndecodedFrame(reason: .corruptFrames))
        XCTAssertTrue(quarantine.shouldRefuseBackfill)
        // First notePassCompleted sees quarantinedFramesInPass == 3 (keeps quarantine active for dirty pass);
        // the subsequent clean pass clears the quarantine stamp cleanly.
        quarantine.notePassCompleted(validRecordCount: 10)
        XCTAssertTrue(quarantine.shouldRefuseBackfill)
        quarantine.notePassCompleted(validRecordCount: 10)
        XCTAssertFalse(quarantine.shouldRefuseBackfill)
    }

    // MARK: - 9. Health Monitor Stale Assessment Rejection Across Device, Archive Revision & Session

    func testStaleHealthMonitorAssessmentsRejectedUnlessDeviceRevisionAndSessionMatch() throws {
        // 01:00 UTC on 2026-01-29 so SleepSession.classification is deterministically .overnight on all runners.
        let baseUnix = 1_769_648_400
        let session1 = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: baseUnix,
            startUnix: baseUnix,
            endUnix: baseUnix + 120,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            timezoneIdentifier: "UTC"
        )
        let session2 = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: baseUnix + 500,
            startUnix: baseUnix + 500,
            endUnix: baseUnix + 620,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            timezoneIdentifier: "UTC"
        )

        var samples: [V18Sample] = []
        var frames: [[UInt8]] = []
        for s in 0..<120 {
            samples.append(V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(s + 1), unix: UInt32(baseUnix + s), subsecQ15: 0),
                heartRate: 56,
                dynamicAccelG: 0.005,
                spo2CandidateRaw: 98,
                spo2CandidatePct: 98,
                spo2CandidateKind: .pct,
                psnrA: 42
            ))
            frames.append(makeV20Frame(unix: UInt32(baseUnix + s), index: UInt32(s + 1), sampleRateHz: 25, secondOffset: s, blockConfigs: 2))
        }

        let provider = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-HM-1",
            archiveRevision: 4,
            hydrationGeneration: 1,
            samples: samples,
            deepFrames: frames
        )
        let oxy = OxygenPipelineAssessment.assess(day: nil, session: session1, samples: samples, provider: provider, deviceID: "BAND-HM-1")
        let resp = try XCTUnwrap(RespiratoryEvidenceSummary.evaluate(provider: provider, deviceID: "BAND-HM-1", samples: samples, session: session1))

        var summary = CaptureSummary.empty
        summary.sleepSessions = [session1]
        summary.confirmedOnsetSessionID = session1.lifecycleID
        summary.confirmedWakeSessionID = session1.lifecycleID

        // Matching identity attaches both assessments.
        let validSnapshot = AppStore.healthMonitorSnapshot(
            days: [],
            summary: summary,
            analyzing: false,
            immediateRecoveryDay: nil,
            oxygenAssessment: oxy,
            respiratoryAssessment: resp,
            expectedDeviceID: "BAND-HM-1",
            expectedArchiveRevision: 4
        )
        XCTAssertNotNil(validSnapshot.oxygenAssessment)
        XCTAssertNotNil(validSnapshot.respiratoryAssessment)

        // Wrong device, wrong archive revision, wrong sleep session, or analyzing=true MUST reject both.
        let wrongDevice = AppStore.healthMonitorSnapshot(
            days: [], summary: summary, analyzing: false, immediateRecoveryDay: nil,
            oxygenAssessment: oxy, respiratoryAssessment: resp,
            expectedDeviceID: "BAND-HM-OTHER", expectedArchiveRevision: 4
        )
        XCTAssertNil(wrongDevice.oxygenAssessment)
        XCTAssertNil(wrongDevice.respiratoryAssessment)

        let wrongRevision = AppStore.healthMonitorSnapshot(
            days: [], summary: summary, analyzing: false, immediateRecoveryDay: nil,
            oxygenAssessment: oxy, respiratoryAssessment: resp,
            expectedDeviceID: "BAND-HM-1", expectedArchiveRevision: 5
        )
        XCTAssertNil(wrongRevision.oxygenAssessment)
        XCTAssertNil(wrongRevision.respiratoryAssessment)

        var switchedSessionSummary = CaptureSummary.empty
        switchedSessionSummary.sleepSessions = [session2]
        switchedSessionSummary.confirmedOnsetSessionID = session2.lifecycleID
        switchedSessionSummary.confirmedWakeSessionID = session2.lifecycleID
        let wrongSession = AppStore.healthMonitorSnapshot(
            days: [], summary: switchedSessionSummary, analyzing: false, immediateRecoveryDay: nil,
            oxygenAssessment: oxy, respiratoryAssessment: resp,
            expectedDeviceID: "BAND-HM-1", expectedArchiveRevision: 4
        )
        XCTAssertNil(wrongSession.oxygenAssessment)
        XCTAssertNil(wrongSession.respiratoryAssessment)

        let whileAnalyzing = AppStore.healthMonitorSnapshot(
            days: [], summary: summary, analyzing: true, immediateRecoveryDay: nil,
            oxygenAssessment: oxy, respiratoryAssessment: resp,
            expectedDeviceID: "BAND-HM-1", expectedArchiveRevision: 4
        )
        XCTAssertNil(whileAnalyzing.oxygenAssessment)
        XCTAssertNil(whileAnalyzing.respiratoryAssessment)
    }

    // MARK: - 10. Positive Wear & Motion Gates + Burst Boundaries for Respiration and SpO2

    func testMissingMotionOrWearNeverQualifiesOpticalRespirationOrSpO2AndBurstBoundsEnforced() throws {
        let baseUnix = 1_769_800_000
        let session = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: baseUnix,
            startUnix: baseUnix,
            endUnix: baseUnix + 80,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false
        )

        // Scenario A: V20 optical 15rpm burst present across 40s, V18 HR present, BUT dynamicAccelG == nil & no V21/V22!
        var noMotionSamples: [V18Sample] = []
        var noMotionFrames: [[UInt8]] = []
        for s in 0..<40 {
            noMotionSamples.append(makeV18Sample(unix: baseUnix + s, index: UInt32(s + 1), hr: 58))
            noMotionFrames.append(makeV20Frame(unix: UInt32(baseUnix + s), index: UInt32(s + 1), sampleRateHz: 25, secondOffset: s, blockConfigs: 2))
        }
        let noMotionProvider = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-NOMOTION",
            archiveRevision: 1,
            hydrationGeneration: 1,
            samples: noMotionSamples,
            deepFrames: noMotionFrames
        )
        let respNoMotion = try XCTUnwrap(RespiratoryEvidenceSummary.evaluate(
            provider: noMotionProvider, deviceID: "BAND-NOMOTION", samples: noMotionSamples, session: session
        ))
        XCTAssertEqual(respNoMotion.v20ValidBursts, 0, "Missing motion must never qualify a 40s optical respiration burst")

        let oxyNoMotion = OxygenPipelineAssessment.assess(
            day: nil, session: session, samples: noMotionSamples, provider: noMotionProvider, deviceID: "BAND-NOMOTION"
        )
        XCTAssertEqual(oxyNoMotion.quietContactConfirmedSeconds, 0, "Missing motion must never count as quiet contact seconds")
        XCTAssertNotEqual(oxyNoMotion.calibrationProvenance, .multipleEmitterConfigsUnverifiedWavelengths)

        // Scenario B: 40s burst whose start lies BEFORE session.startUnix must be rejected on boundary check.
        let shiftedSession = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: baseUnix + 10,
            startUnix: baseUnix + 10,
            endUnix: baseUnix + 80,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false
        )
        let withMotionSamples = (0..<40).map { s in
            V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(s + 1), unix: UInt32(baseUnix + s), subsecQ15: 0),
                heartRate: 58,
                rrIntervalsMS: [1034],
                dynamicAccelG: 0.005
            )
        }
        let clippedProvider = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-BOUND",
            archiveRevision: 1,
            hydrationGeneration: 1,
            samples: withMotionSamples,
            deepFrames: noMotionFrames
        )
        let clippedQuery = clippedProvider.querySleepSession(expectedDeviceID: "BAND-BOUND", session: shiftedSession)
        XCTAssertTrue(clippedQuery.v20RespiratoryBursts.isEmpty, "Burst starting before session.startUnix must be excluded")
    }

    func testV26SnapshotStructuralCoverageRejectsWireArtifacts() throws {
        let start = 1_769_800_000
        func frame(_ second: Int, anchor: Int32 = 0, delta: Int16 = 1,
                   morphology: UInt8 = 1, flags: UInt8 = 0x80) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 76)
            bytes[0] = 0x2F; bytes[1] = 26; bytes[2] = flags
            writeU32(UInt32(second), into: &bytes, offset: 3)
            writeU32(UInt32(start + second), into: &bytes, offset: 7)
            writeU32(UInt32(bitPattern: anchor), into: &bytes, offset: 15)
            for i in 0..<24 { writeU16(UInt16(bitPattern: delta), into: &bytes, offset: 19 + i * 2) }
            bytes[74] = morphology
            return bytes
        }
        let frames = [frame(0), frame(1, anchor: -524_288), frame(2, delta: 0),
                      frame(3, morphology: 0), frame(4, flags: 0),
                      frame(5, delta: Int16.max), frame(6, anchor: 524_280),
                      frame(7, morphology: 2)]
        let snapshot = PhysiologicalFeatureProvider.build(deviceID: "BAND-V26",
            archiveRevision: 1, hydrationGeneration: 1, samples: [], deepFrames: frames,
            now: Date(timeIntervalSince1970: Double(start + 10)))
        XCTAssertEqual(snapshot.v26ByUnix.count, frames.count)
        XCTAssertEqual(snapshot.v26ByUnix.values.filter { $0.isClean25Hz }.map { $0.unix }, [start])
        XCTAssertEqual(snapshot.v26ByUnix.values.filter { $0.isStructural25Hz }.map { $0.unix }.sorted(),
                       [start, start + 3, start + 7])
        XCTAssertEqual(snapshot.v26ByUnix[start + 3]?.morphologyRaw, 0)
        XCTAssertEqual(snapshot.v26ByUnix[start + 7]?.morphologyRaw, 2)
        let session = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: start + 8,
            staging: .unavailable, heartRate: [], movementBouts: 0, isEdited: false)
        let coverage = snapshot.querySleepSession(expectedDeviceID: "BAND-V26", session: session)
        XCTAssertEqual(coverage.v26Structural25HzCoverageFraction, 3.0 / 8)
        XCTAssertEqual(coverage.v26Valid25HzCoverageFraction, 1.0 / 8)
        let oxygen = OxygenPipelineAssessment.assess(day: nil, session: session,
            samples: [], provider: snapshot, deviceID: "BAND-V26")
        XCTAssertEqual(oxygen.evidenceCounts?.v26Structural25HzSeconds, 3)
        XCTAssertEqual(oxygen.evidenceCounts?.v26MorphologyEligible25HzSeconds, 1)
        var deep = NativeDeepTelemetry()
        for item in frames { XCTAssertTrue(deep.ingest(item)) }
        XCTAssertEqual(deep.v26AcquisitionReadiness.structuralFrames, 3)
        XCTAssertEqual(deep.v26AcquisitionReadiness.morphologyEligibleFrames, 1)
        XCTAssertEqual(deep.v26AcquisitionReadiness.observedFrames, frames.count)
        let conflict = PhysiologicalFeatureProvider.build(deviceID: "BAND-V26",
            archiveRevision: 1, hydrationGeneration: 1, samples: [],
            deepFrames: [frame(0), frame(0, delta: 2)],
            now: Date(timeIntervalSince1970: Double(start + 10)))
        XCTAssertEqual(conflict.v26ByUnix[start]?.hasConflictingFrames, true)
        XCTAssertEqual(conflict.v26ByUnix[start]?.isClean25Hz, false)
        XCTAssertEqual(conflict.v26ByUnix[start]?.isStructural25Hz, false)
    }

    func testOpticalRespirationSummaryCountsV26CoverageAndRejectsMotionInMissingWearSeconds() throws {
        let start = 1_769_800_000
        let session = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: start + 40,
            staging: .unavailable, heartRate: [], movementBouts: 0, isEdited: false)
        let rows = (0..<32).map { offset in
            V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
                recordIndex: UInt32(offset), unix: UInt32(start + offset), subsecQ15: 0),
                heartRate: 60, rrIntervalsMS: [], dynamicAccelG: 0.01)
        }
        let v18 = Dictionary(uniqueKeysWithValues: rows.map { ($0.unix, $0) })
        let v26 = Dictionary(uniqueKeysWithValues: (start..<(start + 40)).map { unix in
            (unix, PhysiologicalFeatureProvider.V26SecondSummary(unix: unix,
                sampleRateHz: 25, pipStateCounter: 0, deltaRMSADC: 10,
                outOfRangeCount: 0, hasAmbiguousDeltas: false, accelDeltaG: 0.01,
                structuralWaveformQualified: true, morphologyRaw: 1,
                railCodeCount: 0, isFlatline: false, completeNonRailCodes: true))
        })
        let candidate = V26RespiratoryEvidence.Candidate(endUnix: UInt32(start + 39),
            breathsPerMinute: 15, intensityConcentration: 0.9, amplitudeConcentration: 0.9)
        let motionSecond = start + 35
        let moving = PhysiologicalFeatureProvider.V21SecondSummary(unix: motionSecond,
            centeredAccelerationRMSG: 0.2, angularVelocityRMSDPS: 10,
            magnitudeVariationG: nil, adjacentChangeRMSG: nil,
            meanGravityXG: nil, meanGravityYG: nil, meanGravityZG: nil,
            accelSampleCount: 100, gyroSampleCount: 100,
            gyroRailSampleCount: 0, accelRailSampleCount: 0)
        XCTAssertEqual(moving.qualifiedCenteredAccelerationRMSG, 0.2)
        func assess(_ imu: [Int: PhysiologicalFeatureProvider.V21SecondSummary],
                    _ v22: [Int: PhysiologicalFeatureProvider.V22SecondSummary] = [:]) throws -> RespiratoryEvidenceSummary {
            let provider = PhysiologicalFeatureProvider.Snapshot(deviceID: "BAND-RESP-SUMMARY",
                archiveRevision: 1, hydrationGeneration: 1, builtAtUnix: start + 40,
                clockReliable: true, droppedImplausibleClockRecords: 0,
                v18ByUnix: v18, imuByUnix: imu, v20ByUnix: [:], v22ByUnix: v22,
                v26ByUnix: v26, ecgByUnix: [:], v20RespiratoryBursts: [],
                v26RespiratoryBursts: [candidate])
            return try XCTUnwrap(RespiratoryEvidenceSummary.evaluate(provider: provider,
                deviceID: "BAND-RESP-SUMMARY", samples: rows, session: session))
        }
        let clean = try assess([:])
        XCTAssertEqual(clean.coverageFraction, 1, accuracy: 1e-9)
        XCTAssertEqual(clean.v26ValidBursts, 1)
        XCTAssertEqual(clean.v26OpticalRPM, 15)
        XCTAssertNil(clean.v18ProductionRPM)
        let rejected = try assess([motionSecond: moving])
        XCTAssertEqual(rejected.v26ValidBursts, 0)
        XCTAssertNil(rejected.v26OpticalRPM)
        XCTAssertEqual(rejected.motionArtifactRejectedWindows, 1)
        let movingV22 = PhysiologicalFeatureProvider.V22SecondSummary(unix: motionSecond,
            tag: 6, hasKnownLayout: true, hasOpticalWindow: false,
            ambiguousOpticalWindows: 0, accelCenteredRMSG: 0.2, motionDeltaRaw: nil,
            channelStateRaw: nil, primaryFlagsRaw: nil)
        XCTAssertEqual(try assess([:], [motionSecond: movingV22]).v26ValidBursts, 0)
    }

    func testOpticalRespirationSummaryDoesNotInflateOverlappingOrDiscordantEvidence() throws {
        let start = 1_769_800_000
        let session = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: start + 120,
            staging: .unavailable, heartRate: [], movementBouts: 0, isEdited: false)
        let rows = (0..<120).map { offset in
            V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
                recordIndex: UInt32(offset), unix: UInt32(start + offset), subsecQ15: 0),
                heartRate: 60, rrIntervalsMS: [], dynamicAccelG: 0.01)
        }
        let range = start..<(start + 120)
        let v18 = Dictionary(uniqueKeysWithValues: rows.map { ($0.unix, $0) })
        let v20 = Dictionary(uniqueKeysWithValues: range.map { unix in
            (unix, PhysiologicalFeatureProvider.V20SecondSummary(unix: unix,
                sampleRateHz: 25, activeBlockCount: 2, distinctEmitterConfigs: 2,
                validFraction: 1, saturatedSamples: 0, flatlineSlots: 0, hasClean25HzChannel: true))
        })
        let v26 = Dictionary(uniqueKeysWithValues: range.map { unix in
            (unix, PhysiologicalFeatureProvider.V26SecondSummary(unix: unix,
                sampleRateHz: 25, pipStateCounter: 0, deltaRMSADC: 10,
                outOfRangeCount: 0, hasAmbiguousDeltas: false, accelDeltaG: 0.01,
                structuralWaveformQualified: true, morphologyRaw: 1,
                railCodeCount: 0, isFlatline: false, completeNonRailCodes: true))
        })
        func assess(v20Ends: [Int], v26Ends: [Int], v26Rate: Double) throws -> RespiratoryEvidenceSummary {
            let a = v20Ends.map { end in
                V20OpticalRespiratoryEvidence.Candidate(endUnix: UInt32(start + end),
                    breathsPerMinute: 15, agreeingSlots: 4, agreeingBlocks: 2,
                    intensityConcentration: 0.9, amplitudeConcentration: 0.9)
            }
            let b = v26Ends.map { end in
                V26RespiratoryEvidence.Candidate(endUnix: UInt32(start + end),
                    breathsPerMinute: v26Rate, intensityConcentration: 0.9, amplitudeConcentration: 0.9)
            }
            let provider = PhysiologicalFeatureProvider.Snapshot(deviceID: "BAND-RESP-OVERLAP",
                archiveRevision: 1, hydrationGeneration: 1, builtAtUnix: start + 120,
                clockReliable: true, droppedImplausibleClockRecords: 0,
                v18ByUnix: v18, imuByUnix: [:], v20ByUnix: v20, v22ByUnix: [:],
                v26ByUnix: v26, ecgByUnix: [:], v20RespiratoryBursts: a,
                v26RespiratoryBursts: b)
            return try XCTUnwrap(RespiratoryEvidenceSummary.evaluate(provider: provider,
                deviceID: "BAND-RESP-OVERLAP", samples: rows, session: session))
        }
        let overlapping = try assess(v20Ends: [39, 79], v26Ends: [39, 79], v26Rate: 15)
        XCTAssertEqual(overlapping.v20ValidBursts, 2)
        XCTAssertEqual(overlapping.v26ValidBursts, 2)
        XCTAssertEqual(overlapping.agreement, .singleSourceOptical)
        XCTAssertEqual(overlapping.confidence, .low)
        let independent = try assess(v20Ends: [39, 79], v26Ends: [119], v26Rate: 15)
        XCTAssertEqual(independent.confidence, .moderate)
        let discordant = try assess(v20Ends: [39, 79], v26Ends: [119], v26Rate: 21)
        XCTAssertEqual(discordant.agreement, .discordant)
        XCTAssertEqual(discordant.confidence, .low)
        XCTAssertNil(discordant.v18ProductionRPM)
        XCTAssertEqual(discordant.safeFallbackReason,
            "V20 and V26 optical estimates differ >1.5 rpm; no corroborated respiratory estimate")
    }

    // MARK: - 11. Large Multi-Day Archive Bounded Memory & 72h Retention Overhead

    func testLargeMultiDayArchiveBoundedOverheadAnd72HourRetention() {
        let totalSeconds = 80 * 3600 // 288,000 samples (> 72h retention limit of 259,200)
        let startUnix = 1_769_000_000
        var samples: [V18Sample] = []
        samples.reserveCapacity(totalSeconds)
        let baseHeaderTime = UInt32(startUnix)
        for offset in 0..<totalSeconds {
            samples.append(V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(offset), unix: baseHeaderTime &+ UInt32(offset), subsecQ15: 0),
                heartRate: 60,
                dynamicAccelG: 0.01
            ))
        }
        // Include one very old V20 frame (>72h behind horizon) that must be pruned without decoding/retaining.
        let staleOldV20 = makeV20Frame(unix: UInt32(startUnix), index: 0, blockConfigs: 2)
        let recentV20 = makeV20Frame(unix: UInt32(startUnix + totalSeconds - 10), index: 99, blockConfigs: 2)

        let started = Date()
        let snapshot = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-LARGE",
            archiveRevision: 9,
            hydrationGeneration: 1,
            samples: samples,
            deepFrames: [staleOldV20, recentV20]
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertLessThanOrEqual(snapshot.v18ByUnix.count, PhysiologicalFeatureProvider.maxRetainedSeconds + 1)
        XCTAssertNil(snapshot.v18ByUnix[startUnix], "Samples older than 72h horizon must be evicted upfront")
        XCTAssertNil(snapshot.v20ByUnix[startUnix], "Deep frames older than 72h horizon must be skipped upfront")
        XCTAssertNotNil(snapshot.v20ByUnix[startUnix + totalSeconds - 10])
        XCTAssertLessThan(elapsed, 10.0, "Single-pass 80-hour feature index must remain bounded and responsive")
    }

    // MARK: - 12. Corrupt Populated Database With Zero Captures Surfaces Incomplete Recovery

    func testCorruptPopulatedDatabaseWithZeroLocalCapturesFlagsRecoveryIncomplete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveEmptyRecover-\(UUID().uuidString)")
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archiveURL = dir.appendingPathComponent("strap-history-v18.json")
        let sqliteURL = archiveURL.deletingPathExtension().appendingPathExtension("sqlite")

        // A large unreadable source is not proof that a predecessor had no
        // step receipts or revision conflicts. Never promote an empty DB or
        // imply successful salvage when its schema cannot be verified.
        let original = Data(repeating: 0xAA, count: 24_576)
        try original.write(to: sqliteURL)
        let writer = HistoricalArchiveWriter(url: archiveURL, captureDirectory: captures)
        let done = expectation(description: "merge on corrupt populated DB without captures")
        var blockedReason: String?
        writer.merge([]) { result in
            switch result {
            case .success: XCTFail("Unknown source authority must not publish an empty recovery")
            case .failure(let error):
                XCTAssertTrue(error is HistoryCorruptionRecovery.AuthorityBlocked, String(describing: error))
                blockedReason = (error as? HistoryCorruptionRecovery.AuthorityBlocked)?.errorDescription
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 10)

        let audit = try XCTUnwrap(writer.lastRecoveryAudit)
        XCTAssertEqual(audit.outcome, .authorityBlocked)
        XCTAssertEqual(writer.lastRecoveryOutcome, .authorityBlocked)
        XCTAssertEqual(audit.recoveredSamples, 0)
        XCTAssertEqual(audit.recoveredRevisionFrames, 0)
        XCTAssertEqual(audit.recoveredLiveRR, 0)
        XCTAssertTrue(audit.incomplete, "Unverified source authority must flag incomplete recovery")
        XCTAssertNotNil(blockedReason)
        XCTAssertEqual(audit.reason, blockedReason)
        let markerURL = HistoryCorruptionRecovery.markerURL(for: sqliteURL)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(sqliteURL))
        let marker = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: markerURL)) as? [String: Any])
        XCTAssertEqual(marker["phase"] as? String, "building")
        XCTAssertNil(marker["authoritySeal"])
        let names = try XCTUnwrap(marker["evidence"] as? [String])
        XCTAssertEqual(names.count, 1)
        let evidence = HistoryCorruptionEvidence.quarantineDirectory(for: sqliteURL)
            .appendingPathComponent(try XCTUnwrap(names.first))
        XCTAssertEqual(try Data(contentsOf: sqliteURL), original)
        XCTAssertEqual(try Data(contentsOf: evidence), original)
        try HistoryCorruptionEvidence.verifyPreservedPair(at: evidence, evidenceName: evidence.lastPathComponent,
                                                         databaseName: sqliteURL.lastPathComponent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("recovering-" + sqliteURL.lastPathComponent).path))
        // Relaunch must repeat the truthful hold, never erase the known
        // unverified original or mistake an empty staged DB for completion.
        let reopened = HistoricalArchiveWriter(url: archiveURL, captureDirectory: captures)
        let retry = expectation(description: "authority hold after writer relaunch")
        reopened.merge([]) { result in
            if case .failure(let error) = result {
                XCTAssertTrue(error is HistoryCorruptionRecovery.AuthorityBlocked, String(describing: error))
            } else { XCTFail("Pending authority cannot become success on relaunch") }
            retry.fulfill()
        }
        wait(for: [retry], timeout: 10)
        let retryAudit = try XCTUnwrap(reopened.lastRecoveryAudit)
        XCTAssertEqual(retryAudit.outcome, .authorityBlocked)
        XCTAssertTrue(retryAudit.incomplete)
        XCTAssertTrue(HistoryCorruptionRecovery.isPending(sqliteURL))
        XCTAssertEqual(try Data(contentsOf: sqliteURL), original)
        XCTAssertEqual(try Data(contentsOf: evidence), original)
    }

    // MARK: - 13. Claude Audit Fixes: PFP-1..3, Temporal Overlap, RR-4 Full-Night Burst Persistence & Reset Counters

    func testAuditFixesMeasuredOpticalQualityDistinctBurstsFullNightPersistenceConflictsClockAndResetCounters() throws {
        // A. PFP-1 + Temporal overlap: one 40s burst spanning [base+10...base+49] overlaps two 30s epochs,
        //    must yield distinctOpticalRespiratoryBursts == 1 and never use hardcoded 0.75/0.85 quality.
        let baseUnix = 1_769_648_400 // 01:00 UTC overnight
        var v26Frames: [[UInt8]] = []
        var samples: [V18Sample] = []
        for s in 0..<60 {
            let hr = 56
            samples.append(V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(s + 1), unix: UInt32(baseUnix + s), subsecQ15: 0),
                heartRate: hr,
                rrIntervalsMS: [1071],
                dynamicAccelG: s >= 30 ? 0.005 : nil // entire epoch 0 [0..<30) lacks motion evidence
            ))
            if (10..<50).contains(s) {
                var v26 = [UInt8](repeating: 0, count: 76)
                v26[0] = 0x2F; v26[1] = 26; v26[2] = 0x80
                writeU32(UInt32(200 + s), into: &v26, offset: 3)
                writeU32(UInt32(baseUnix + s), into: &v26, offset: 7)
                let mod = sin(2.0 * Double.pi * Double(s - 10) / 4.0)
                let baseline = 5000.0 + 200.0 * mod
                let amplitude = 1000.0 + 300.0 * mod
                let codes = (0..<25).map { i -> Int32 in
                    Int32((baseline + amplitude * sin(2.0 * Double.pi * Double(i) / 25.0)).rounded())
                }
                writeU32(UInt32(bitPattern: codes[0]), into: &v26, offset: 15)
                for j in 1..<25 {
                    writeU16(UInt16(bitPattern: Int16(codes[j] - codes[j - 1])), into: &v26, offset: 19 + 2 * (j - 1))
                }
                writeU32(Float(0.01).bitPattern, into: &v26, offset: 67)
                v26[74] = 1
                v26Frames.append(v26)
            }
        }
        let sleepSession = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: baseUnix,
            startUnix: baseUnix,
            endUnix: baseUnix + 60,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            timezoneIdentifier: "UTC"
        )
        let snap = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-AUD",
            archiveRevision: 1,
            hydrationGeneration: 1,
            samples: samples,
            deepFrames: v26Frames
        )
        let ep0 = snap.querySleepEpoch(expectedDeviceID: "BAND-AUD", sleepSessionID: sleepSession.lifecycleID, epochStartUnix: baseUnix, epochEndUnixExclusive: baseUnix + 30)
        // Epoch 0 lacks motion evidence across 0..<30 -> must NOT report .clean unconditionally, nor hardcoded 0.75/0.85!
        XCTAssertEqual(ep0.opticalRespiratoryRPM.artifactStatus, .missingData)
        if let q0 = ep0.opticalRespiratoryRPM.signalQuality {
            XCTAssertNotEqual(q0, 0.75, accuracy: 0.0001)
            XCTAssertNotEqual(q0, 0.85, accuracy: 0.0001)
        }
        let shadow = try XCTUnwrap(SleepStager.evaluateMultimodalShadow(provider: snap, deviceID: "BAND-AUD", session: sleepSession))
        XCTAssertEqual(shadow.epochsWithOpticalRespiration, 2, "Burst overlaps both 30s epochs")
        XCTAssertEqual(shadow.distinctOpticalRespiratoryBursts, 1, "Same 40s burst must never count as 2 independent bursts")

        // B. PFP-2: Conflicting V20 frames at identical unix must resolve deterministically regardless of input order.
        let cleanV20 = makeV20Frame(unix: UInt32(baseUnix), index: 1, sampleRateHz: 25, secondOffset: 0, blockConfigs: 2, saturated: false)
        let satV20 = makeV20Frame(unix: UInt32(baseUnix), index: 1, sampleRateHz: 25, secondOffset: 0, blockConfigs: 1, saturated: true)
        let snapOrderA = PhysiologicalFeatureProvider.build(deviceID: "BAND-CONF", archiveRevision: 1, hydrationGeneration: 1, samples: [], deepFrames: [cleanV20, satV20])
        let snapOrderB = PhysiologicalFeatureProvider.build(deviceID: "BAND-CONF", archiveRevision: 1, hydrationGeneration: 1, samples: [], deepFrames: [satV20, cleanV20])
        XCTAssertEqual(snapOrderA.v20ByUnix[baseUnix], snapOrderB.v20ByUnix[baseUnix])
        XCTAssertEqual(snapOrderA.v20ByUnix[baseUnix]?.hasConflictingFrames, true)
        XCTAssertEqual(snapOrderA.v20ByUnix[baseUnix]?.isConflictFreeClean25Hz, false)

        // Two different waveforms may have identical quality summaries.
        var differentV20 = cleanV20
        differentV20[39] ^= 1
        for frames in [[cleanV20, differentV20], [differentV20, cleanV20]] {
            let conflicting = PhysiologicalFeatureProvider.build(
                deviceID: "BAND-CONF", archiveRevision: 1, hydrationGeneration: 1,
                samples: [], deepFrames: frames
            )
            XCTAssertEqual(conflicting.v20ByUnix[baseUnix]?.hasConflictingFrames, true)
            XCTAssertEqual(conflicting.v20ByUnix[baseUnix]?.isConflictFreeClean25Hz, false)
        }
        let repeated = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-CONF", archiveRevision: 1, hydrationGeneration: 1,
            samples: [], deepFrames: [cleanV20, cleanV20]
        )
        XCTAssertEqual(repeated.v20ByUnix[baseUnix]?.hasConflictingFrames, false)
        var differentV26 = v26Frames[20]
        differentV26[71] ^= 1 // channel state changes, delta RMS is identical
        for frames in [v26Frames + [differentV26], [differentV26] + v26Frames] {
            let conflicting = PhysiologicalFeatureProvider.build(
                deviceID: "BAND-AUD", archiveRevision: 1, hydrationGeneration: 1,
                samples: samples, deepFrames: frames
            )
            XCTAssertEqual(conflicting.v26ByUnix[baseUnix + 30]?.hasConflictingFrames, true)
            XCTAssertTrue(conflicting.v26RespiratoryBursts.isEmpty)
        }

        // C. PFP-3: Clock reliability & future-dated record dropping
        let futureSample = makeV18Sample(unix: Int(Date().timeIntervalSince1970) + 10_000, index: 999, hr: 72)
        let unreliableSnap = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-CLK",
            archiveRevision: 1,
            hydrationGeneration: 1,
            samples: samples + [futureSample],
            deepFrames: v26Frames,
            clockReliable: false
        )
        XCTAssertGreaterThanOrEqual(unreliableSnap.droppedImplausibleClockRecords, 1)
        let epClk = unreliableSnap.querySleepEpoch(expectedDeviceID: "BAND-CLK", sleepSessionID: sleepSession.lifecycleID, epochStartUnix: baseUnix, epochEndUnixExclusive: baseUnix + 30)
        XCTAssertNil(epClk.hrBPM.value)
        XCTAssertEqual(epClk.hrBPM.artifactStatus, .clockUnreliable)

        // D. Reset counters on V26 & V20 (timestamp gap, recordIndex discontinuity, subsecond, sample-rate, channel change)
        var v26Reset = V26RespiratoryEvidence()
        v26Reset.ingest(Gen5V26Record.decode(v26Frames[0])!) // baseUnix+10, idx=210
        var gapFrame = v26Frames[1]; writeU32(UInt32(baseUnix + 25), into: &gapFrame, offset: 7) // +15s jump
        v26Reset.ingest(Gen5V26Record.decode(gapFrame)!)
        XCTAssertEqual(v26Reset.resetCounters.timestampGapResets, 1)
        v26Reset.ingest(Gen5V26Record.decode(v26Frames[2])!) // non-monotonic drop
        XCTAssertEqual(v26Reset.resetCounters.nonMonotonicTimestampDrops, 1)
        var rate50Frame = v26Frames[3]; writeU32(UInt32(baseUnix + 26), into: &rate50Frame, offset: 7); writeU32(212, into: &rate50Frame, offset: 3); rate50Frame[2] = 0x00 // 50 Hz
        v26Reset.ingest(Gen5V26Record.decode(rate50Frame)!)
        XCTAssertEqual(v26Reset.resetCounters.sampleRateResets, 1)
        // Re-arm active buffer, then trigger recordIndex + subsecond + channel change together
        var seedFrame = v26Frames[4]; writeU32(UInt32(baseUnix + 30), into: &seedFrame, offset: 7); writeU32(500, into: &seedFrame, offset: 3)
        v26Reset.ingest(Gen5V26Record.decode(seedFrame)!)
        var stepFrame = v26Frames[5]; writeU32(UInt32(baseUnix + 31), into: &stepFrame, offset: 7); writeU32(999, into: &stepFrame, offset: 3); writeU16(123, into: &stepFrame, offset: 11); stepFrame[71] = 0x55
        v26Reset.ingest(Gen5V26Record.decode(stepFrame)!)
        XCTAssertEqual(v26Reset.resetCounters.recordIndexDiscontinuityResets, 1)
        XCTAssertEqual(v26Reset.resetCounters.subsecondMismatchResets, 1)
        XCTAssertEqual(v26Reset.resetCounters.channelOrConfigChangeResets, 1)

        // E. RR-4: Full-night burst persistence across relaunch (>300 frames must NOT truncate earlier bursts!)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("RR4FullNight-\(UUID().uuidString)")
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archiveURL = dir.appendingPathComponent("history.json")
        let sqliteURL = archiveURL.deletingPathExtension().appendingPathExtension("sqlite")
        let db = try HistoryDatabase(url: sqliteURL)
        let earlyBurst = V26RespiratoryEvidence.Candidate(endUnix: UInt32(baseUnix + 39), breathsPerMinute: 14.5, intensityConcentration: 0.81, amplitudeConcentration: 0.79, morphology: nil)
        let lateBurst = V26RespiratoryEvidence.Candidate(endUnix: UInt32(baseUnix + 10_039), breathsPerMinute: 15.0, intensityConcentration: 0.84, amplitudeConcentration: 0.80, morphology: nil)
        try db.commitOpticalRespiratoryBursts(source: "BAND-RR4", v26: [earlyBurst, lateBurst], v20: [])

        let bandRR4 = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archiveURL)
        bandRR4.setPreferredBandIDForTesting("BAND-RR4")
        bandRR4.hydrateRevisionEvidenceIfNeeded()
        XCTAssertTrue(waitUntil(timeout: 5.0) { bandRR4.completedOpticalBursts.count == 2 })
        XCTAssertEqual(bandRR4.completedOpticalBursts.first?.endUnix, earlyBurst.endUnix)
        XCTAssertEqual(bandRR4.completedOpticalBursts.last?.endUnix, lateBurst.endUnix)

        // F. Shifted 40s phase in bounded local recentFrames must NOT discard valid persisted bursts.
        var contiguous80V26: [[UInt8]] = []
        for s in 0..<80 {
            var v26 = [UInt8](repeating: 0, count: 76)
            v26[0] = 0x2F; v26[1] = 26; v26[2] = 0x80
            writeU32(UInt32(1000 + s), into: &v26, offset: 3)
            writeU32(UInt32(baseUnix + s), into: &v26, offset: 7)
            let mod = sin(2.0 * Double.pi * Double(s) / 4.0)
            let baseline = 5000.0 + 200.0 * mod
            let amplitude = 1000.0 + 300.0 * mod
            let codes = (0..<25).map { i -> Int32 in
                Int32((baseline + amplitude * sin(2.0 * Double.pi * Double(i) / 25.0)).rounded())
            }
            writeU32(UInt32(bitPattern: codes[0]), into: &v26, offset: 15)
            for j in 1..<25 {
                writeU16(UInt16(bitPattern: Int16(codes[j] - codes[j - 1])), into: &v26, offset: 19 + 2 * (j - 1))
            }
            writeU32(Float(0.01).bitPattern, into: &v26, offset: 67)
            v26[74] = 1
            contiguous80V26.append(v26)
        }
        var canonicalResp = V26RespiratoryEvidence()
        for f in contiguous80V26 { canonicalResp.ingest(Gen5V26Record.decode(f)!) }
        XCTAssertEqual(canonicalResp.acceptedBursts.map(\.endUnix), [UInt32(baseUnix + 39), UInt32(baseUnix + 79)])
        // Shifted recentFrames starts mid-window at offset +16 (so local replay peaks at +55 instead of +39/+79).
        let shiftedRecent = Array(contiguous80V26[16..<80])
        let phaseSnap = PhysiologicalFeatureProvider.build(
            deviceID: "BAND-PHASE",
            archiveRevision: 1,
            hydrationGeneration: 1,
            samples: [],
            deepFrames: shiftedRecent,
            persistedV26Bursts: canonicalResp.acceptedBursts
        )
        XCTAssertEqual(phaseSnap.v26RespiratoryBursts.map(\.endUnix),
                       [UInt32(baseUnix + 39), UInt32(baseUnix + 79)],
                       "Persisted bursts must survive bounded local replay starting on a different 40s phase")

        // G. BandLink generation-safe reconciliation prunes removed/empty snapshots while keeping newer live bursts.
        var ledger = BandLink.OpticalBurstReconciliationLedger()
        let b1 = V26RespiratoryEvidence.Candidate(endUnix: UInt32(baseUnix + 39), breathsPerMinute: 15.0, intensityConcentration: 0.80, amplitudeConcentration: 0.78, morphology: nil)
        let b2 = V26RespiratoryEvidence.Candidate(endUnix: UInt32(baseUnix + 79), breathsPerMinute: 15.0, intensityConcentration: 0.80, amplitudeConcentration: 0.78, morphology: nil)
        let b3 = V26RespiratoryEvidence.Candidate(endUnix: UInt32(baseUnix + 119), breathsPerMinute: 16.0, intensityConcentration: 0.82, amplitudeConcentration: 0.79, morphology: nil)
        ledger.recordLive(v26: [b1, b2])
        let preSnapshotEpoch = ledger.currentEpoch
        // Empty authoritative snapshot with no newer live arrivals clears stale bursts cleanly.
        let cleared = ledger.reconcile(authoritativeV26: [], authoritativeV20: [], minLiveEpochExclusive: preSnapshotEpoch)
        XCTAssertTrue(cleared.v26.isEmpty)

        // Newer live arrival after snapshot capture survives authoritative replacement of older stale items.
        ledger.recordLive(v26: [b1, b2])
        let readEpoch = ledger.currentEpoch
        ledger.recordLive(v26: [b3])
        let reconciled = ledger.reconcile(authoritativeV26: [b1], authoritativeV20: [], minLiveEpochExclusive: readEpoch)
        XCTAssertEqual(reconciled.v26.map(\.endUnix), [b1.endUnix, b3.endUnix])

        // H. BandLink end-to-end failed rebuild clears stale published bursts rather than leaving them active.
        _ = try db.commitRevisionEvidenceBatched(source: "BAND-RR4", frames: Array(contiguous80V26[0..<40]))
        var triggerDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(sqliteURL.path, &triggerDB, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(triggerDB, "CREATE TRIGGER fail_burst_rebuild BEFORE INSERT ON optical_respiratory_burst BEGIN SELECT RAISE(ABORT, 'injected rebuild failure'); END;", nil, nil, nil),
            SQLITE_OK
        )
        sqlite3_close(triggerDB)

        bandRR4.forceHydrateRevisionEvidenceForTesting()
        XCTAssertTrue(waitUntil(timeout: 5.0) { bandRR4.completedOpticalBursts.isEmpty })
        XCTAssertNil(bandRR4.respiratoryEvidenceSummary)

        var recoverDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(sqliteURL.path, &recoverDB, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(recoverDB, "DROP TRIGGER IF EXISTS fail_burst_rebuild;", nil, nil, nil), SQLITE_OK)
        sqlite3_close(recoverDB)

        bandRR4.forceHydrateRevisionEvidenceForTesting()
        XCTAssertTrue(waitUntil(timeout: 5.0) {
            bandRR4.completedOpticalBursts.map(\.endUnix) == [UInt32(baseUnix + 39), lateBurst.endUnix]
        })
    }
}
