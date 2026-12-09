import XCTest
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
        XCTAssertEqual(deep.ecgSummary?.liveHR, 66)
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
            writeU16(100, into: &v21, offset: 16)
            writeU16(100, into: &v21, offset: 622)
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
        try db.commitRevisionEvidenceBatched(source: "BAND-RELAUNCH-IMU", frames: v21Frames + v26Frames)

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
        XCTAssertEqual(band.opticalRRComparison?.opticalRPM ?? 0, 15.0, accuracy: 0.2)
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
}
