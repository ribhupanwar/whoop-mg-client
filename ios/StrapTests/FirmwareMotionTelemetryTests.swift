import XCTest
@testable import Strap

final class FirmwareMotionTelemetryTests: XCTestCase {
    private func sample(
        _ unix: Int,
        gx: Double = 0.0,
        gy: Double = 0.0,
        gz: Double = 1.0,
        dyn: Double = 0.01,
        steps: Int = 0,
        cadence: Int = 0,
        gait: Int = 0,
        optQ: Int = 210,
        spectralBin: Int = 0,
        includesAuxiliary: Bool = true,
        swOverride: UInt8 = 0,
        psnrA: Int = 18,
        psnrB: Int = 20,
        status0: Int = 0x0000,
        status1: Int = 0x0001,
        status2: Int = 0x0002
    ) -> V18Sample {
        var inner = [UInt8](repeating: 0, count: 112)
        inner[0] = 0x2F
        inner[1] = 18
        inner[32] = UInt8(optQ)
        inner[56] = swOverride
        inner[97] = UInt8(spectralBin)
        inner[98] = 64
        inner[99] = 80
        let aux = V18AuxiliaryDiagnostics(inner: inner)
        return V18Sample(
            header: BandRecordHeader(
                version: 18, flags: 0x80, recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0
            ),
            heartRate: 62,
            rrIntervalsMS: [950],
            dynamicAccelG: dyn,
            gravityXG: gx,
            gravityYG: gy,
            gravityZG: gz,
            stepCounter: steps,
            stepCadence: cadence,
            activityClass: gait,
            skinTempC: 34.1,
            psnrB: psnrB,
            psnrA: psnrA,
            statusWord: status0,
            statusWord1: status1,
            statusWord2: status2,
            auxiliaryDiagnostics: includesAuxiliary ? aux : nil
        )
    }

    func testV18AuxiliaryExposesSpectralPeakOpticalQualityAndStepProvenance() throws {
        let s = sample(1_000, optQ: 198, spectralBin: 160, swOverride: 0x10)
        XCTAssertEqual(s.opticalQualityRaw, 198)
        XCTAssertEqual(s.spectralPeakBinRaw, 160)
        XCTAssertEqual(try XCTUnwrap(s.spectralPeakCPM), 160.0 * 25.0 / 2048.0 * 60.0, accuracy: 1e-6)
        XCTAssertEqual(s.stepSourceProvenance, .softwareMLP)

        let zeroSpectral = sample(1_001, spectralBin: 0, swOverride: 0)
        XCTAssertNil(zeroSpectral.spectralPeakCPM)
        XCTAssertEqual(zeroSpectral.stepSourceProvenance, .hardwareEDMP)
    }

    func testV22Tag6AccelerationScalingAndPeakJerk() throws {
        let xs = [Int16](repeating: 0, count: 25)
        let ys = [Int16](repeating: 0, count: 25)
        let zs = (0..<25).map { $0 % 2 == 0 ? Int16(4096) : Int16(5120) }
        let tag6 = Gen5V22Record.Tag6WireFields(
            prefixHalfwordRaw: 0,
            prefixByteRaw: 0,
            accelerationAxesRaw: [xs, ys, zs],
            axisActivityCountersRaw: [1, 2, 3],
            suffixByteRaw: 0,
            suffixHalfwordRaw: 0,
            opaqueTail: [0, 0]
        )
        let meanG = try XCTUnwrap(tag6.meanGravityG)
        XCTAssertEqual(meanG.z, (1.0 * 13.0 + 1.25 * 12.0) / 25.0, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(tag6.dynamicAccelPeakJerkG), 0.25, accuracy: 1e-4)
    }

    func testOrientationTransitionsSuppressTimestampGaps() {
        let firstRun = (0..<5).map { sample($0, gx: 0.0, gy: 0.0, gz: 1.0) }
        let secondRun = (0..<6).map { sample(10 + $0, gx: 0.5, gy: 0.5, gz: 0.7) }
        let gapped = FirmwareMotionTelemetry.analyze(firstRun + secondRun)
        XCTAssertEqual(gapped.orientation.validGravitySeconds, 11)
        XCTAssertEqual(gapped.orientation.stationaryFlatSeconds, 5)
        XCTAssertEqual(gapped.orientation.evaluableFiveSecondPairs, 1)
        XCTAssertEqual(gapped.orientation.orientationChange5sCount, 0)

        let contiguous = firstRun + (0..<6).map { sample(5 + $0, gx: 0.35, gy: 0.0, gz: 0.93) }
        let shifted = FirmwareMotionTelemetry.analyze(contiguous)
        XCTAssertGreaterThan(shifted.orientation.orientationChange5sCount, 0)
    }

    func testStepProvenanceAndOpticalSaturationSummary() throws {
        let rows = [
            sample(100, steps: 10, gait: 1, spectralBin: 100, swOverride: 0, psnrA: -128),
            sample(101, steps: 22, gait: 1, spectralBin: 120, swOverride: 0, status0: 0x1000),
            sample(102, steps: 30, gait: 0, spectralBin: 0, swOverride: 0x10, psnrA: 14),
        ]
        let summary = FirmwareMotionTelemetry.analyze(rows)
        XCTAssertEqual(summary.steps.totalStepDelta, 20)
        XCTAssertEqual(summary.steps.hardwareEDMPStepDelta, 12)
        XCTAssertEqual(summary.steps.softwareMLPOverrideStepDelta, 8)
        XCTAssertEqual(summary.steps.walkGaitSeconds, 2)
        XCTAssertEqual(summary.optical.saturatedSeconds, 1)
        XCTAssertEqual(summary.optical.validPSNRASeconds, 2)
        XCTAssertEqual(try XCTUnwrap(summary.optical.medianPSNRA), 16.0, accuracy: 1e-4)
        XCTAssertEqual(summary.optical.nonzeroSpectralPeakSeconds, 2)
        XCTAssertEqual(try XCTUnwrap(summary.optical.medianSpectralPeakCPM), 110.0 * 0.732421875, accuracy: 1e-4)
    }

    func testSpectralCeilingIsSeparateFromOpticalAndNeverChangesLegacyMedian() throws {
        let rows = [
            sample(110, includesAuxiliary: false),
            sample(111, spectralBin: 0, status0: 0x1000),
            sample(112, spectralBin: 42),
            sample(113, spectralBin: 255),
            sample(113, spectralBin: 255),
            sample(114, spectralBin: 254)
        ]
        let summary = FirmwareMotionTelemetry.analyze(rows)
        let quality = summary.optical
        XCTAssertEqual(summary.uniqueSeconds, 5)
        XCTAssertEqual(quality.spectralAtCeilingSeconds, 1)
        XCTAssertEqual(quality.saturatedSeconds, 1)
        XCTAssertEqual(quality.nonzeroSpectralPeakSeconds, 3)
        XCTAssertEqual(try XCTUnwrap(quality.medianSpectralPeakCPM), 254 * 0.732421875, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(quality.p90SpectralPeakCPM), 254.8 * 0.732421875, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(quality.medianInteriorSpectralCoordinateCPM), 148 * 0.732421875, accuracy: 1e-8)
        XCTAssertTrue(quality.spectralReferenceDiagnosticLabel.contains("1 s at wire ceiling"))
        XCTAssertTrue(quality.spectralReferenceDiagnosticLabel.contains("Interior median"))
    }

    func testSpectralSummaryCanDecodeOldReportsWithoutClaimingNoCeiling() throws {
        typealias Optical = FirmwareMotionTelemetry.OpticalAndSpectralQualitySummary
        let ceiling = FirmwareMotionTelemetry.analyze([sample(120, spectralBin: 255)]).optical
        XCTAssertEqual(ceiling.spectralReferenceDiagnosticLabel, "1 s at wire ceiling")
        XCTAssertNil(ceiling.medianInteriorSpectralCoordinateCPM)
        let encoded = try JSONEncoder().encode(ceiling)
        XCTAssertEqual(try JSONDecoder().decode(Optical.self, from: encoded), ceiling)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "spectralAtCeilingSeconds")
        legacy.removeValue(forKey: "medianInteriorSpectralCoordinateCPM")
        let old = try JSONDecoder().decode(Optical.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(old.medianSpectralPeakCPM, ceiling.medianSpectralPeakCPM)
        XCTAssertNil(old.spectralAtCeilingSeconds)
        XCTAssertEqual(old.spectralReferenceDiagnosticLabel, "Wire ceiling not checked")
        let noSpectrum = FirmwareMotionTelemetry.analyze([sample(121)]).optical
        XCTAssertEqual(noSpectrum.spectralAtCeilingSeconds, 0)
        XCTAssertEqual(noSpectrum.spectralReferenceDiagnosticLabel, "No qualified spectrum code")
    }

    func testR22Tag5DedupTag8OpacityAndDataQualityIntegration() throws {
        let header = BandRecordHeader(version: 22, flags: 0x80, recordIndex: 1, unix: 500, subsecQ15: 0)
        var tag5Body = [UInt8](repeating: 0, count: 163)
        tag5Body[0] = 5
        tag5Body[1] = 0
        let tag5 = Gen5V22Record(header: header, tag: 5, rawBody: tag5Body)
        var tag8Body = [UInt8](repeating: 0, count: 163)
        tag8Body[0] = 8
        let tag8 = Gen5V22Record(header: header, tag: 8, rawBody: tag8Body)
        XCTAssertTrue(tag5.isOpticalRingCopyOfR26)
        XCTAssertTrue(tag8.isUnsupportedOpaqueTag8)

        let xs = [Int16](repeating: 0, count: 25)
        let ys = [Int16](repeating: 0, count: 25)
        let zs = (0..<25).map { $0 % 2 == 0 ? Int16(4096) : Int16(5120) }
        let tag6 = Gen5V22Record.Tag6WireFields(
            prefixHalfwordRaw: 0, prefixByteRaw: 0,
            accelerationAxesRaw: [xs, ys, zs],
            axisActivityCountersRaw: [1, 2, 24],
            suffixByteRaw: 0, suffixHalfwordRaw: 0, opaqueTail: [0, 0]
        )
        let zc = try XCTUnwrap(tag6.axisZeroCrossings)
        XCTAssertEqual(zc.z, 24)
    }

    func testHistoryDatabasePersistsAndQueriesFirmwareSecondSummary() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("history.sqlite")
        let db = try HistoryDatabase(url: dbURL)

        var inner = [UInt8](repeating: 0, count: 176)
        inner[0] = 0x2F
        inner[1] = 22
        inner[7] = 0xE8; inner[8] = 0x03  // unix = 1000
        inner[13] = 6  // tag 6
        inner[14] = 0  // sub 0
        // Set first Z sample at offset 13+105 = 118 to 4096 and second to 5120
        inner[118] = 0x00; inner[119] = 0x10
        inner[120] = 0x00; inner[121] = 0x14
        inner[13 + 157] = 19  // Z axis zero crossing counter
        _ = try db.commitRevisionEvidence(source: "band-test", frames: [inner])
        let summaries = try db.queryFirmwareSecondSummaries(source: "band-test")
        XCTAssertEqual(summaries.count, 1)
        XCTAssertTrue(summaries[0].hasTag6Accel)
        XCTAssertEqual(summaries[0].tag6AxisZeroCrossings?.last, 19)
    }

    func testActivityFeatureQuerySelectsR22FallbackAndDataQualitySurfacesTelemetry() {
        let rows = [
            sample(100, gx: 0.0, gy: 0.0, steps: 10, gait: 1, spectralBin: 100, swOverride: 0),
            sample(101, gx: 0.0, gy: 0.0, steps: 20, gait: 1, spectralBin: 255, swOverride: 0x10),
        ]
        var inner = [UInt8](repeating: 0, count: 176)
        inner[0] = 0x2F; inner[1] = 22
        inner[7] = 100; inner[13] = 6; inner[14] = 0
        inner[13 + 105] = 0x00; inner[13 + 106] = 0x10  // Z=4096
        inner[13 + 107] = 0x00; inner[13 + 108] = 0x14  // Z=5120
        let tag6Rec = Gen5V22Record.decode(inner)!
        let snapshot = PhysiologicalFeatureProvider.Snapshot(
            deviceID: "band-test",
            archiveRevision: 1,
            hydrationGeneration: 1,
            builtAtUnix: 200,
            clockReliable: true,
            droppedImplausibleClockRecords: 0,
            v18ByUnix: Dictionary(uniqueKeysWithValues: rows.map { ($0.unix, $0) }),
            imuByUnix: [:],
            v20ByUnix: [:],
            v22ByUnix: [100: PhysiologicalFeatureProvider.V22SecondSummary(
                unix: 100, tag: 6, hasKnownLayout: true, hasOpticalWindow: false,
                ambiguousOpticalWindows: 0, accelCenteredRMSG: tag6Rec.tag6WireFields?.dynamicAccelPeakJerkG,
                motionDeltaRaw: nil, channelStateRaw: nil, primaryFlagsRaw: nil
            )],
            v26ByUnix: [:],
            ecgByUnix: [:],
            v20RespiratoryBursts: [],
            v26RespiratoryBursts: []
        )
        let activity = ActivitySession(
            startUnix: 100, endUnix: 101, kind: "walk", steps: 10, meanHR: 62, walkTicks: 2, runTicks: 0
        )
        let query = snapshot.queryActivity(expectedDeviceID: "band-test", session: activity)
        XCTAssertEqual(query.motionSourceProvenance, FirmwareMotionTelemetry.MotionSourceProvenance.r22Tag6Fallback)
        XCTAssertNotNil(query.selectedMovementG)
        XCTAssertNotNil(query.softwareMLPStepOverrideFraction)
        XCTAssertNotNil(query.spectralHarmonicMedianCPM)

        let captureSummary = CaptureSummary(
            sampleCount: 2, wearingCount: 2, firstUnix: 100, lastUnix: 101, spanSeconds: 2,
            lastHeartRate: 62, heartRateMin: 62, heartRateMax: 62, heartRateMean: 62,
            heartRateSeries: [62], restingHeartRate: nil,
            hrv: .empty, hrvWindowSeconds: 0,
            respiration: RespRate(breathsPerMinute: nil, reason: "insufficient", beats: 2, windows: 0),
            spo2: Spo2Summary(pct: nil, readings: 0, saturated: 0, diagnostic: 0, reason: nil),
            sleepPeriods: [], sleepStaging: nil, activities: [], awakeStress: nil, outsideWorkoutStress: nil,
            stressSeries: nil, stressEngineV2: nil,
            skinTempMean: nil, skinTempMin: nil, skinTempMax: nil, motionMeanG: nil, steps: 10, strain: 0
        )
        let qualityItems = DataQuality.inspect(captureSummary, snapshot: snapshot)
        XCTAssertTrue(qualityItems.contains { $0.name == "Motion source provenance" })
        XCTAssertTrue(qualityItems.contains {
            $0.name == "R18 motion spectrum (inner[97])"
                && $0.reason.contains("1 s at wire ceiling")
                && $0.reason.contains("not step cadence")
        })
        XCTAssertTrue(qualityItems.contains { $0.name.contains("Respiration") })
        XCTAssertTrue(qualityItems.contains { $0.name.contains("SpO₂") })
    }
}
