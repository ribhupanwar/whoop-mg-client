import XCTest
@testable import Strap

final class NativeBandUtilizationTests: XCTestCase {
    func testBandCommandResultDecodesSuccessAndFailure() {
        let ackBytes: [UInt8] = [0x24, 0x05, 0x16, 0x04, 0x01]
        let ack = BandCommandResult.decode(ackBytes)
        XCTAssertNotNil(ack)
        XCTAssertEqual(ack?.commandOpcode, 0x16)
        XCTAssertEqual(ack?.commandName, "SEND_HISTORICAL_DATA")
        XCTAssertTrue(ack?.isSuccess ?? false)

        let nackBytes: [UInt8] = [0x26, 0x09, 0x42, 0x08, 0x00]
        let nack = BandCommandResult.decode(nackBytes)
        XCTAssertNotNil(nack)
        XCTAssertEqual(nack?.commandOpcode, 0x42)
        XCTAssertEqual(nack?.commandName, "SET_ALARM")
        XCTAssertFalse(nack?.isSuccess ?? true)
    }

    func testWhoopStatusPacketDecodesRealBatteryLevelAndConditionReport() {
        // Real hardware BATTERY_LEVEL (eid=3, len=32): 33.7%, 3776 mV, not charging.
        let hexBattery = "300303005c39fb6a856b14000251010000c00e00000000100505000801000000"
        let batteryBytes = stride(from: 0, to: hexBattery.count, by: 2).map {
            UInt8(hexBattery[hexBattery.index(hexBattery.startIndex, offsetBy: $0)..<hexBattery.index(hexBattery.startIndex, offsetBy: $0 + 2)], radix: 16)!
        }
        let batteryPacket = WhoopStatusPacket.decode(batteryBytes)
        XCTAssertEqual(batteryPacket?.batteryPercent, 33.7)
        XCTAssertEqual(batteryPacket?.batteryMV, 3776)
        XCTAssertEqual(batteryPacket?.isCharging, false)
        XCTAssertNil(batteryPacket?.wristStateRaw)
        XCTAssertEqual(batteryPacket?.contactState, .unknown)

        // Real hardware STRAP_CONDITION_REPORT (eid=29, len=24): 7 pages behind, 34.0%, wrist=1.
        let hexCond = "30021d005b39fb6ab85e0c0007000000000054010b000100"
        let condBytes = stride(from: 0, to: hexCond.count, by: 2).map {
            UInt8(hexCond[hexCond.index(hexCond.startIndex, offsetBy: $0)..<hexCond.index(hexCond.startIndex, offsetBy: $0 + 2)], radix: 16)!
        }
        let condPacket = WhoopStatusPacket.decode(condBytes)
        XCTAssertEqual(condPacket?.conditionPagesBehind, 7)
        XCTAssertEqual(condPacket?.batteryPercent, 34.0)
        XCTAssertEqual(condPacket?.isCharging, false)
        XCTAssertEqual(condPacket?.conditionWristStateRaw, 1)
    }

    func testNativeSensorSnapshotTreatsMinus128PSNRAsUnavailableAndEnforcesFreshness() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let sample = V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: 1, unix: UInt32(now.timeIntervalSince1970), subsecQ15: 0),
            heartRate: 68,
            stepCadence: 112,
            activityClass: 1,
            skinTempC: 31.4,
            signalQualityLogVariance: 0.42,
            psnrB: -128,
            psnrA: 14
        )
        let status = WhoopStatusPacket(
            rawBatteryTenths: 800,
            batteryPercent: 80.0,
            isCharging: false,
            wristStateRaw: 0x0007,
            contactState: .onWrist
        )
        let snapshot = NativeSensorSnapshot.build(
            latestSample: sample,
            statusPacket: status,
            statusObservedAt: now,
            fallbackWristState: .unknown
        )
        XCTAssertNotNil(snapshot)
        XCTAssertNil(snapshot?.psnrB, "-128 pSNR sentinel must be unavailable, not low quality")
        XCTAssertEqual(snapshot?.psnrA, 14)
        XCTAssertEqual(snapshot?.stepCadenceSPM, 112)
        XCTAssertEqual(snapshot?.capacitiveTouch, true)
        XCTAssertEqual(snapshot?.opticalReflectance, true)
        XCTAssertEqual(snapshot?.onBodyPlacement, true)
        XCTAssertTrue(snapshot?.isFresh(at: now.addingTimeInterval(300)) ?? false)
        XCTAssertFalse(snapshot?.isFresh(at: now.addingTimeInterval(900)) ?? true)
    }

    func testNativeSensorSnapshotPrefersNewerFallbackWristObservationOverStaleStatusPacket() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = t1.addingTimeInterval(30)
        let staleStatus = WhoopStatusPacket(
            rawBatteryTenths: 800,
            batteryPercent: 80.0,
            isCharging: false,
            wristStateRaw: 0x0007,
            contactState: .onWrist
        )
        let snapshot = NativeSensorSnapshot.build(
            latestSample: nil,
            statusPacket: staleStatus,
            statusObservedAt: t1,
            fallbackWristState: .offWrist,
            fallbackWristObservedAt: t2
        )
        XCTAssertEqual(snapshot?.wristContact, .offWrist)
        XCTAssertNil(snapshot?.wristStateRaw)
        XCTAssertEqual(snapshot?.observedAt, t2)
    }

    func testFreshContactCannotRefreshHistoricalCadenceOrOpticalSample() throws {
        let measured = Date(timeIntervalSince1970: 1_700_000_000)
        let now = measured.addingTimeInterval(1200)
        let sample = V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: 1,
                                     unix: UInt32(measured.timeIntervalSince1970), subsecQ15: 0),
            heartRate: 140, stepCadence: 176, psnrA: 12)
        let snapshot = try XCTUnwrap(NativeSensorSnapshot.build(
            latestSample: sample, statusPacket: nil, statusObservedAt: nil,
            fallbackWristState: .onWrist, fallbackWristObservedAt: now))
        XCTAssertEqual(snapshot.sampleObservedAt, measured)
        XCTAssertEqual(snapshot.contactObservedAt, now)
        XCTAssertTrue(snapshot.isContactFresh(at: now))
        XCTAssertFalse(snapshot.isSampleFresh(at: now))
        XCTAssertNil(snapshot.recentStepCadence(at: now, connected: true))
        XCTAssertEqual(snapshot.recentStepCadence(at: measured.addingTimeInterval(15), connected: true), 176)
        XCTAssertNil(snapshot.recentStepCadence(at: measured.addingTimeInterval(16), connected: true))
        XCTAssertNil(snapshot.recentStepCadence(at: measured.addingTimeInterval(-1), connected: true))
        XCTAssertNil(snapshot.recentStepCadence(at: measured, connected: false))
        let offWrist = try XCTUnwrap(NativeSensorSnapshot.build(
            latestSample: sample, statusPacket: nil, statusObservedAt: nil,
            fallbackWristState: .offWrist, fallbackWristObservedAt: measured))
        XCTAssertNil(offWrist.recentStepCadence(at: measured, connected: true))
    }

    func testNativeCadenceRejectsOutOfRangeValues() {
        XCTAssertEqual(NativeSensorSnapshot.sanitizedCadence(0), 0)
        XCTAssertEqual(NativeSensorSnapshot.sanitizedCadence(180), 180)
        XCTAssertNil(NativeSensorSnapshot.sanitizedCadence(-1))
        XCTAssertNil(NativeSensorSnapshot.sanitizedCadence(255))
    }

    func testV18DecoderRejectsMinus5000SkinTemperatureSentinel() {
        var inner = [UInt8](repeating: 0, count: 110)
        inner[0] = 0x2F
        inner[1] = 18
        inner[2] = 0x80
        // unix = 1_700_000_000
        let unix: UInt32 = 1_700_000_000
        inner[7] = UInt8(unix & 0xFF)
        inner[8] = UInt8((unix >> 8) & 0xFF)
        inner[9] = UInt8((unix >> 16) & 0xFF)
        inner[10] = UInt8((unix >> 24) & 0xFF)
        inner[14] = 65 // HR
        // skinTemp at inner[65..66] = -5000 (0xEC78)
        let sentinel = UInt16(bitPattern: Int16(-5000))
        inner[65] = UInt8(sentinel & 0xFF)
        inner[66] = UInt8((sentinel >> 8) & 0xFF)

        let decoded = V18Decoder.decode(inner)
        XCTAssertNotNil(decoded)
        XCTAssertNil(decoded?.skinTempC, "-5000 (-50.00 C) sentinel must decode to nil")
    }

    func testNativeDeepTelemetryRoutesAllLayoutsWithoutInventingBiometrics() throws {
        func frame(_ version: UInt8, _ size: Int, unix: UInt8 = 100) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: size)
            bytes[0] = 0x2F
            bytes[1] = version
            bytes[7] = unix
            return bytes
        }
        var deep = NativeDeepTelemetry()
        let optical = frame(20, 2128)
        XCTAssertTrue(deep.ingest(optical))
        XCTAssertEqual(deep.optical?.bytes, 2115)
        XCTAssertTrue(deep.ingest(frame(20, 2128, unix: 90)))
        XCTAssertEqual(deep.optical?.unix, 100)
        XCTAssertEqual(deep.v20Frames, 2)

        var imu = frame(21, 1232)
        imu[16] = 2
        imu[622] = 1
        imu[21] = 0x10 // +1 g
        imu[23] = 0xF0 // -1 g
        imu[633] = 0x40 // +1000 dps
        XCTAssertTrue(deep.ingest(imu))
        let motion = try XCTUnwrap(deep.motion)
        XCTAssertEqual(motion.accelerationSamples, 2)
        XCTAssertEqual(motion.gyroSamples, 1)
        XCTAssertEqual(motion.centeredAccelerationRMSG, 1, accuracy: 0.000001)
        XCTAssertEqual(motion.angularVelocityRMSDPS, 1000, accuracy: 0.000001)
        var still = imu
        still[23] = 0x10
        XCTAssertTrue(deep.ingest(still))
        XCTAssertEqual(try XCTUnwrap(deep.motion).centeredAccelerationRMSG, 0, accuracy: 0.000001)

        var tagged = frame(22, 176)
        tagged[13] = 3
        XCTAssertTrue(deep.ingest(tagged))
        XCTAssertEqual(deep.tagged?.known, true)
        tagged[13] = 255
        XCTAssertTrue(deep.ingest(tagged))
        XCTAssertEqual(deep.tagged?.known, false)
        XCTAssertEqual(deep.unknownV22Frames, 1)

        var pip = frame(26, 76)
        pip[19] = 0xFF; pip[20] = 0xFF // -1 ADC delta
        XCTAssertTrue(deep.ingest(pip))
        XCTAssertEqual(deep.pip?.deltaCount, 24)
        XCTAssertEqual(try XCTUnwrap(deep.pip?.deltaRMSADC), sqrt(1.0 / 24), accuracy: 0.000001)
        for raw in [optical, imu, tagged, pip] {
            XCTAssertNil(V18Decoder.decode(raw))
        }
        XCTAssertFalse(deep.ingest(frame(18, 110)))
        XCTAssertFalse(deep.ingest(Array(imu.dropLast())))
        XCTAssertEqual(deep.imuFrames, 2)
        XCTAssertEqual(deep.v26Frames, 1)
    }

    func testDeepWaveformAndMotionFeatures() throws {
        var v26 = [UInt8](repeating: 0, count: 76)
        v26[0] = 0x2F; v26[1] = 26; v26[15] = 100
        v26[19] = 0xFF; v26[20] = 0x7F
        v26[21] = 0xFF; v26[22] = 0xFF
        let pip = try XCTUnwrap(Gen5V26Record.decode(v26)).reconstruction
        XCTAssertEqual(pip.codes.count, 25)
        XCTAssertEqual(Array(pip.codes.prefix(3)), [100, 32867, 32866])
        XCTAssertEqual(pip.firstAmbiguousIndex, 1)
        XCTAssertEqual(pip.outOfRangeCount, 0)
        v26[15] = 0xFF; v26[16] = 0xFF; v26[17] = 0x07
        XCTAssertGreaterThan(try XCTUnwrap(Gen5V26Record.decode(v26)).reconstruction.outOfRangeCount, 0)

        var v22 = [UInt8](repeating: 0, count: 176)
        v22[0] = 0x2F; v22[1] = 22; v22[13] = 9
        v22[27] = 0xFF; v22[28] = 0xFF // -1 from anchor zero
        v22[29] = 1 // wrap back to zero
        v22[31] = 0x00; v22[32] = 0x80 // negative rail
        v22[133] = 5
        let queued = try XCTUnwrap(Gen5V22Record.decode(v22)?.queuedOptical)
        XCTAssertEqual(queued.channel, 5)
        XCTAssertTrue(queued.isRetainedChannel)
        XCTAssertEqual(queued.sampleBits.count, 50)
        XCTAssertEqual(Array(queued.sampleBits.prefix(3)), [0, UInt32.max, 0])
        XCTAssertEqual(queued.firstAmbiguousIndex, 3)
        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(v22))
        XCTAssertEqual(deep.tagged?.queuedChannel, 5)
        XCTAssertEqual(deep.tagged?.queuedSampleCount, 50)
        v22[14] = 1
        XCTAssertNil(Gen5V22Record.decode(v22)?.queuedOptical)

        let imu = Gen5IMUBuffer(version: 21, recordIndex: 0, unix: 100, rawSubsecond: 0,
                                accelerationG: [[1, 2, 1], [0, 0, 0], [0, 0, 0]],
                                angularVelocityDPS: [[3], [4], [0]])
        let features = try XCTUnwrap(imu.blockFeatures)
        XCTAssertEqual(features.magnitudeVariationG, sqrt(2.0 / 9), accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(features.adjacentMagnitudeChangeRMSG), 1, accuracy: 0.000001)
        XCTAssertEqual(features.meanAngularSpeedDPS, 5, accuracy: 0.000001)
    }

    func testRawECGCountBoundsAndNativeStatus() throws {
        var bytes = [UInt8](repeating: 0, count: 1572)
        bytes[0] = 47; bytes[1] = 16; bytes[24] = 2
        bytes[21] = 0x34; bytes[22] = 0x12
        bytes[26] = 0xC2 // flags plus sign bit
        bytes[29] = 0x01; bytes[30] = 0xFF; bytes[31] = 0xFF
        bytes[1526] = 1
        bytes[1527] = 0xFF; bytes[1528] = 0xFF
        bytes[1549] = 0x02
        let raw = try XCTUnwrap(MGRawECGPacket.decodeVerifiedInner(bytes))
        XCTAssertEqual(raw.samples.map(\.code), [-131072, 131071])
        XCTAssertEqual(raw.samples[0].flagsAndReserved, 0xC0)
        XCTAssertEqual(raw.leadI, [-1])
        XCTAssertEqual(raw.leadQ, [2])
        XCTAssertEqual(raw.status.hrvRelatedRaw, 0x1234)
        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(bytes))
        XCTAssertEqual(deep.rawECGFrames, 1)
        XCTAssertEqual(deep.rawECGSampleCount, 2)
        bytes[1526] = 12
        XCTAssertNil(MGRawECGPacket.decodeVerifiedInner(bytes))
        bytes[1526] = 0; bytes[24] = 0xF5; bytes[25] = 1
        XCTAssertNil(MGRawECGPacket.decodeVerifiedInner(bytes))

        var filtered = [UInt8](repeating: 0, count: 228)
        filtered[0] = 43; filtered[1] = 17
        filtered[21] = 0x78; filtered[22] = 0x56
        XCTAssertEqual(MGEcgPacket.decodeVerifiedInner(filtered)?.status?.hrvRelatedRaw, 0x5678)
        XCTAssertEqual(MGEcgPacket.decodeVerifiedInner(filtered)?.status?.variabilityRaw, 0x5678)
        filtered[21] = 0xFF; filtered[22] = 0xFF
        XCTAssertNil(MGEcgPacket.decodeVerifiedInner(filtered)?.status?.variabilityRaw)
        XCTAssertEqual(MGEcgPacket.decodeVerifiedInner(filtered)?.status?.hrvRelatedRaw, UInt16.max)
        filtered[21] = 0; filtered[22] = 0
        XCTAssertEqual(MGEcgPacket.decodeVerifiedInner(filtered)?.status?.variabilityRaw, 0)
    }

    func testR22TagSpecificWindowsAndStaleTail() throws {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 47; bytes[1] = 22; bytes[13] = 3
        bytes[15] = 10; bytes[67] = 20
        bytes[19] = 0xFF; bytes[20] = 0x7F
        let dual = try XCTUnwrap(Gen5V22Record.decode(bytes)?.taggedFields)
        XCTAssertEqual(dual.windows.map(\.firstADC), [10, 20])
        XCTAssertEqual(dual.windows.map { $0.approximateCodes.count }, [25, 25])
        XCTAssertEqual(dual.windows[0].firstAmbiguousIndex, 1)
        bytes[13] = 5; bytes[15] = 42; bytes[23] = 8; bytes[81] = 1; bytes[143] = 99
        let pip = try XCTUnwrap(Gen5V22Record.decode(bytes)?.taggedFields)
        XCTAssertEqual(pip.embeddedUnix, 42)
        XCTAssertEqual(pip.windows.first?.firstADC, 8)
        XCTAssertEqual(pip.primaryFlagsRaw, 1)
        bytes[13] = 6
        bytes[18] = 0; bytes[19] = 0x10
        let axes = try XCTUnwrap(Gen5V22Record.decode(bytes)?.taggedFields)
        XCTAssertEqual(axes.accelerationAxesG.map(\.count), [25, 25, 25])
        XCTAssertEqual(axes.accelerationAxesG[0][0], 1)
        XCTAssertTrue(axes.windows.isEmpty)
        XCTAssertNil(axes.embeddedUnix)
        bytes[14] = 1
        XCTAssertNil(Gen5V22Record.decode(bytes)?.taggedFields)
    }

    func testIMURhythmNeedsContiguousFullBlocks() throws {
        func block(_ second: UInt32, still: Bool = false) -> Gen5IMUBuffer {
            let x = (0..<100).map { j -> Double in
                if still { return 1 }
                let tick = Double(second) + Double(j) / 100
                return 1 + 0.1 * sin(2 * Double.pi * 2 * tick)
            }
            let zero = Array(repeating: 0.0, count: 100)
            return Gen5IMUBuffer(version: 21, recordIndex: second, unix: second, rawSubsecond: 0,
                                 accelerationG: [x, zero, zero], angularVelocityDPS: [zero, zero, zero])
        }
        var rhythm = IMURhythmWindow()
        for second in 0..<5 { rhythm.ingest(block(UInt32(second))) }
        rhythm.ingest(block(4))
        XCTAssertNil(rhythm.candidate)
        rhythm.ingest(block(5))
        XCTAssertEqual(try XCTUnwrap(rhythm.candidate).frequencyHz, 2, accuracy: 0.1)
        rhythm.ingest(block(9))
        XCTAssertNil(rhythm.candidate)
        for second in 10...14 { rhythm.ingest(block(UInt32(second), still: true)) }
        // Reset before an all-still window.
        rhythm.ingest(block(20, still: true))
        for second in 21...25 { rhythm.ingest(block(UInt32(second), still: true)) }
        XCTAssertNil(rhythm.candidate)
    }

    func testV26ShadowPulseRequiresContinuousClean25HzBlocks() throws {
        func record(_ second: UInt32, flags: Int = 0x80, clipped: Bool = false) -> Gen5V26Record {
            let codes = (0..<25).map { i -> Int32 in
                let time = Double(second) + Double(i) / 25
                return Int32((1000 * sin(2 * Double.pi * 1.25 * time)).rounded())
            }
            var deltas: [Int16] = []
            for i in 1..<codes.count { deltas.append(Int16(codes[i] - codes[i - 1])) }
            if clipped { deltas[0] = Int16.max }
            return Gen5V26Record(header: BandRecordHeader(version: 26, flags: flags,
                recordIndex: second, unix: second, subsecQ15: 0), pipStateCounter: 0,
                firstSampleADC: codes[0], opticalDeltas: deltas,
                channelStateWord: 0, primaryFlagsByte: 0, morphologyByte: 1, alignedTailByte: 0)
        }
        var evidence = V26PulseEvidence()
        for i in 0..<7 { evidence.ingest(record(UInt32(i))) }
        XCTAssertNil(evidence.candidate)
        evidence.ingest(record(6))
        XCTAssertNil(evidence.candidate)
        evidence.ingest(record(7))
        XCTAssertEqual(try XCTUnwrap(evidence.candidate).bpm, 75, accuracy: 2)
        evidence.ingest(record(8, clipped: true))
        XCTAssertNil(evidence.candidate)
        for i in 9...16 { evidence.ingest(record(UInt32(i), flags: 0)) }
        XCTAssertNil(evidence.candidate)
    }

    func testV26RespiratoryEvidenceRequiresCleanFullBurst() throws {
        func block(_ second: UInt32, moving: Bool = false) -> Gen5V26Record {
            let modulation = sin(2 * Double.pi * Double(second) / 4)
            let baseline = 5000 + 200 * modulation
            let amplitude = 1000 + 300 * modulation
            let codes = (0..<25).map { i -> Int32 in
                let phase = 2 * Double.pi * Double(i) / 25
                return Int32((baseline + amplitude * sin(phase)).rounded())
            }
            var deltas: [Int16] = []
            for j in 1..<codes.count { deltas.append(Int16(codes[j] - codes[j - 1])) }
            return Gen5V26Record(header: BandRecordHeader(version: 26, flags: 0x80,
                recordIndex: second, unix: second, subsecQ15: 0), pipStateCounter: 0,
                firstSampleADC: codes[0], opticalDeltas: deltas, accelDeltaG: moving ? 1 : 0.01,
                channelStateWord: 0, primaryFlagsByte: 0, morphologyByte: 1, alignedTailByte: 0)
        }
        var evidence = V26RespiratoryEvidence()
        for i in 0..<39 { evidence.ingest(block(UInt32(i))) }
        evidence.ingest(block(38))
        XCTAssertNil(evidence.candidate)
        evidence.ingest(block(39))
        XCTAssertEqual(try XCTUnwrap(evidence.candidate).breathsPerMinute, 15, accuracy: 0.01)
        evidence.ingest(block(40, moving: true))
        XCTAssertNil(evidence.candidate)
        for i in 41..<79 { evidence.ingest(block(UInt32(i))) }
        evidence.ingest(block(80))
        XCTAssertNil(evidence.candidate)
    }

    func testDedicatedIMUCountsDoNotReadPaddingOrTrailer() throws {
        var inner = [UInt8](repeating: 0, count: 40)
        inner[0] = 52; inner[16] = 2; inner[18] = 1
        for j in 0..<9 { inner[20 + j * 2] = UInt8(j + 1) }
        inner[38] = 0xAB
        let verified = try XCTUnwrap(Gen5Frame.parse(Gen5Frame.build(inner)))
        let record = try XCTUnwrap(DedicatedIMURawRecord.decodeVerifiedInner(verified))
        XCTAssertEqual(record.accelerometer, [[1, 2], [3, 4], [5, 6]])
        XCTAssertEqual(record.gyroscope, [[7], [8], [9]])
        XCTAssertEqual(record.alignmentBytes, [0xAB, 0])
        inner[0] = 51
        XCTAssertNotNil(DedicatedIMURawRecord.decodeVerifiedInner(inner))
        inner[16] = 3
        XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedInner(inner))
        inner[16] = 2; inner[0] = 43
        XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedInner(inner))
    }

    func testDedicatedIMUType51And52FullFrameOffset28CRCMalformedCountsAndCrossType() throws {
        for pktType: UInt8 in [0x33, 0x34] {
            var inner = [UInt8](repeating: 0, count: 40) // 20 + 6*2 + 6*1 = 38 -> 40 aligned
            inner[0] = pktType
            inner[16] = 2; inner[17] = 0 // accel_count = 2 at full-frame offset 24
            inner[18] = 1; inner[19] = 0 // gyro_count = 1 at full-frame offset 26
            // Write raw u16 words incl. 0x8000 and 0xFFFF starting at inner[20] (full-frame offset 28)
            let rawWords: [UInt16] = [0x0001, 0x8000, 0x7FFF, 0xFFFF, 0x1234, 0xABCD, 0x8000, 0x0010, 0xFFFF]
            for (idx, w) in rawWords.enumerated() {
                inner[20 + 2 * idx] = UInt8(truncatingIfNeeded: w)
                inner[20 + 2 * idx + 1] = UInt8(truncatingIfNeeded: w >> 8)
            }

            let frame = Gen5Frame.build(inner)
            // Verify wire offsets 24/26 (counts) and 28 (raw u16 payload)
            XCTAssertEqual(UInt16(frame[24]) | (UInt16(frame[25]) << 8), 2)
            XCTAssertEqual(UInt16(frame[26]) | (UInt16(frame[27]) << 8), 1)
            XCTAssertEqual(UInt16(frame[28]) | (UInt16(frame[29]) << 8), 0x0001)

            let record = try XCTUnwrap(DedicatedIMURawRecord.decodeVerifiedFrame(frame))
            XCTAssertEqual(record.packetType, pktType)
            XCTAssertEqual(record.accelerometer, [[0x0001, 0x8000], [0x7FFF, 0xFFFF], [0x1234, 0xABCD]])
            XCTAssertEqual(record.gyroscope, [[0x8000], [0x0010], [0xFFFF]])

            // Truncated full frame and CRC16/CRC32 corruption rejected
            XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedFrame(Array(frame.dropLast())))
            var badCRC32 = frame; badCRC32[badCRC32.count - 1] ^= 0x01
            XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedFrame(badCRC32))
            var badCRC16 = frame; badCRC16[6] ^= 0x01
            XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedFrame(badCRC16))

            // Huge malformed count (0xFFFF) and zero/zero count rejected
            var huge = inner; huge[16] = 0xFF; huge[17] = 0xFF
            XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedInner(huge))
            var zero = inner; zero[16] = 0; zero[18] = 0
            XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedInner(zero))

            // Cross-type rejection: 1232-byte 0x33/0x34 never decodes as R21
            var v21Shaped = [UInt8](repeating: 0, count: 1232)
            v21Shaped[0] = pktType; v21Shaped[1] = 21; v21Shaped[16] = 1; v21Shaped[622] = 1
            XCTAssertNil(Gen5IMUBuffer.decode(v21Shaped))
        }
    }

    func testOxygenWindowMediansHaveEqualWeightAndIgnoreSentinels() {
        func row(_ unix: UInt32, _ raw: Int) -> V18Sample {
            V18Sample(header: BandRecordHeader(version: 18, flags: 128, recordIndex: unix, unix: unix, subsecQ15: 0),
                      heartRate: 60, spo2CandidateRaw: raw,
                      spo2CandidatePct: (70...100).contains(raw) ? raw : nil,
                      spo2CandidateKind: (70...100).contains(raw) ? .pct : .saturated)
        }
        let first = (0..<5).map { row(UInt32(100 + $0), 94) }
        let second = (0..<20).map { row(UInt32(200 + $0), 98) }
        let rows = first + second + [row(300, 93), row(301, 128)]
        let result = OxygenWindowEvidence.calculate(rows + rows)
        XCTAssertEqual(result.candidateMean, 96)
        XCTAssertEqual(result.observedWindows, 3)
        XCTAssertEqual(result.acceptedWindows, 2)
        XCTAssertEqual(result.acceptedSeconds, 25)
    }

    func testOxygenBurstRejectsConflictingValidSecondsAndKeepsStatusReplay() {
        func row(_ unix: UInt32, _ raw: Int) -> V18Sample {
            let decoded = V18Decoder.spo2Candidate(raw: raw)
            return V18Sample(header: BandRecordHeader(version: 18, flags: 128,
                recordIndex: unix, unix: unix, subsecQ15: 0), heartRate: 60,
                spo2CandidateRaw: raw, spo2CandidatePct: decoded.pct, spo2CandidateKind: decoded.kind)
        }
        let burst1 = (0..<6).map { row(UInt32(100 + $0), 94) }
        let burst2 = (0..<5).map { row(UInt32(200 + $0), 98) }
        let rows = burst1 + burst2 + [row(100, 91), row(200, 128)]
        let evidence = OxygenWindowEvidence.calculate(rows)
        XCTAssertEqual(evidence.acceptedSeconds, 10)
        XCTAssertEqual(evidence.acceptedWindows, 2)
        XCTAssertEqual(evidence.nightlySummary.displayEstimate, 96)
        XCTAssertEqual(OxygenWindowEvidence.calculate(Array(rows.reversed())), evidence)
        XCTAssertNil(OxygenWindowEvidence.calculate(burst1).nightlySummary.displayEstimate)
    }

    func testOxygenWindowNightMedianResistsAnOutlyingBurst() {
        func row(_ unix: UInt32, _ value: Int) -> V18Sample {
            V18Sample(header: BandRecordHeader(version: 18, flags: 128, recordIndex: unix, unix: unix, subsecQ15: 0),
                      heartRate: 60, spo2CandidateRaw: value,
                      spo2CandidatePct: value, spo2CandidateKind: .pct)
        }
        let burst1 = (0..<5).map { row(UInt32(100 + $0), 94) }
        let burst2 = (0..<5).map { row(UInt32(200 + $0), 96) }
        let outlier = (0..<5).map { row(UInt32(300 + $0), 80) }
        let evidence = OxygenWindowEvidence.calculate(burst1 + burst2 + outlier)
        XCTAssertEqual(evidence.candidateMean, 94)
        XCTAssertEqual(evidence.acceptedWindows, 3)
        XCTAssertEqual(evidence.acceptedSeconds, 15)
    }

    func testRespiratoryComparisonRejectsUnalignedRR() {
        let optical = V26RespiratoryEvidence.Candidate(endUnix: 2000, breathsPerMinute: 15,
            intensityConcentration: 0.9, amplitudeConcentration: 0.9)
        let rows = (1000..<1300).map { sec in
            V18Sample(header: BandRecordHeader(version: 18, flags: 128, recordIndex: UInt32(sec), unix: UInt32(sec), subsecQ15: 0),
                      heartRate: 60, rrIntervalsMS: [1000], dynamicAccelG: 0.01)
        }
        let result = OpticalRRRespirationComparison.compare(optical, samples: rows)
        XCTAssertNil(result.rrRPM)
        XCTAssertNil(result.agrees)
        XCTAssertEqual(result.overlappingRRSeconds, 0)
    }

    func testNativeIMUClassifierEvidenceRequiresExactPairedRecords() {
        var evidence = NativeIMUClassifierEvidence()
        let zero = Array(repeating: 0.0, count: 100)
        let one = Array(repeating: 1.0, count: 100)
        func block(_ unix: UInt32, index: UInt32? = nil) -> Gen5IMUBuffer {
            Gen5IMUBuffer(version: 21, recordIndex: index ?? unix, unix: unix, rawSubsecond: 0,
                          accelerationG: [one, zero, zero], angularVelocityDPS: [zero, zero, zero])
        }
        let samples = (100..<400).map { sec in
            V18Sample(header: BandRecordHeader(version: 18, flags: 128, recordIndex: UInt32(sec),
                unix: UInt32(sec), subsecQ15: 0), heartRate: 60, dynamicAccelG: 0)
        }
        for sec in 100..<400 { evidence.ingest(block(UInt32(sec))) }
        evidence.ingest(block(100))
        evidence.ingest(block(101, index: 999))
        let sleep = [SleepPeriod(startUnix: 100, endUnix: 399, quietFraction: 1, meanHR: 60, wakeEvents: 0)]
        let report = evidence.compare(samples: samples, sleep: sleep, activities: [])
        XCTAssertEqual(report?.pairedSeconds, 299)
        XCTAssertEqual(report?.sleepAngleWindows, 1)
        XCTAssertEqual(report?.inactiveSleepWindows, 1)
        XCTAssertEqual(report?.motionMeanAbsoluteDifferenceG, 0)
        XCTAssertEqual(evidence.compare(samples: [], sleep: sleep, activities: [])?.pairedSeconds, 0)
    }

    func testOpticalRRFusionNeedsDistinctAndConsistentWindows() {
        func row(_ end: UInt32, _ optical: Double, _ rr: Double?) -> OpticalRRRespirationComparison {
            OpticalRRRespirationComparison(endUnix: end, opticalRPM: optical, rrRPM: rr,
                                            overlappingRRSeconds: rr == nil ? 0 : 40)
        }
        let good = [row(1000, 15, 15), row(1300, 15, 16), row(1600, 15, 14)]
        XCTAssertEqual(OpticalRRFusionEvidence.aggregate(good).candidateRPM, 15)
        XCTAssertNil(OpticalRRFusionEvidence.aggregate([good[0], good[0], row(1010, 15, 15)]).candidateRPM)
        XCTAssertNil(OpticalRRFusionEvidence.aggregate(good + [row(1900, 15, nil), row(2200, 15, 23)]).candidateRPM)
        XCTAssertNil(OpticalRRFusionEvidence.aggregate([row(1000, 10, 10), row(1300, 16, 16), row(1600, 23, 23)]).candidateRPM)
    }

    func testGen5R10CandidateRequiresFullSourceDerivedShape() throws {
        var bytes = [UInt8](repeating: 0, count: 1932)
        bytes[0] = 0x28
        bytes[1] = 10
        // Timestamp at inner 7..10: 0x12345678 (LE: 0x78, 0x56, 0x34, 0x12)
        bytes[7] = 0x78
        bytes[8] = 0x56
        bytes[9] = 0x34
        bytes[10] = 0x12
        // Subsecond Q15 at inner 11..12: 0xABCD (LE: 0xCD, 0xAB)
        bytes[11] = 0xCD
        bytes[12] = 0xAB
        // HR at inner 17: 72
        bytes[17] = 72
        // Accel X sample 0 at inner 85..86: -1 (0xFFFF)
        bytes[85] = 0xFF
        bytes[86] = 0xFF
        // Gyro Z sample 0 at inner 1088..1089: 55
        bytes[1088] = 55
        let inner = try XCTUnwrap(Gen5Frame.parse(Gen5Frame.build(bytes)))
        let record = try XCTUnwrap(Gen5R10RawCandidate.decodeVerifiedInner(inner))
        XCTAssertEqual(record.packetType, 0x28)
        XCTAssertEqual(record.timestamp, 0x12345678)
        XCTAssertEqual(record.subsecondQ15, 0xABCD)
        XCTAssertEqual(record.rawHeartRate, 72)
        XCTAssertEqual(record.accelerometer.map(\.count), [100, 100, 100])
        XCTAssertEqual(record.gyroscope.map(\.count), [100, 100, 100])
        XCTAssertEqual(record.accelerometer[0][0], -1)
        XCTAssertEqual(record.gyroscope[2][0], 55)
        XCTAssertNil(Gen5R10RawCandidate.decodeVerifiedInner(Array(bytes.prefix(96))))
        XCTAssertNil(Gen5R10RawCandidate.decodeVerifiedInner(Array(bytes.prefix(1928))))
        bytes[0] = 0x2F
        XCTAssertNil(Gen5R10RawCandidate.decodeVerifiedInner(bytes))
        bytes[0] = 0x2B
        bytes[1] = 21
        XCTAssertNil(Gen5R10RawCandidate.decodeVerifiedInner(bytes))
    }

    func testGen5R10LayoutAndOffsetAlignment() throws {
        // Construct synthetic inner payload conforming to Ghidra Rev10 structure:
        // Outer packet offsets:
        //   Timestamp: 0x0B (11) -> Inner offset 7 (4 bytes LE)
        //   Subsecond: 0x0F (15) -> Inner offset 11 (2 bytes LE)
        //   HR: 0x15 (21) -> Inner offset 17 (1 byte)
        //   Accel X: 0x59 (89) -> Inner offset 85 (100 Int16 LE samples = 200 bytes)
        //   Accel Y: 0x121 (289) -> Inner offset 285 (100 Int16 LE samples = 200 bytes)
        //   Accel Z: 0x1E9 (489) -> Inner offset 485 (100 Int16 LE samples = 200 bytes)
        //   Gyro X: 0x2B4 (692) -> Inner offset 688 (100 Int16 LE samples = 200 bytes)
        //   Gyro Y: 0x37C (892) -> Inner offset 888 (100 Int16 LE samples = 200 bytes)
        //   Gyro Z: 0x444 (1092) -> Inner offset 1088 (100 Int16 LE samples = 200 bytes)
        var bytes = [UInt8](repeating: 0, count: 1932)
        bytes[0] = 0x2B // Also valid packet type 0x2B
        bytes[1] = 10   // Revision 10

        // Timestamp = 1,700,000,000 (0x65556700 -> LE: 0x00, 0x67, 0x55, 0x65)
        let expectedTs: UInt32 = 1_700_000_000
        bytes[7] = UInt8(expectedTs & 0xFF)
        bytes[8] = UInt8((expectedTs >> 8) & 0xFF)
        bytes[9] = UInt8((expectedTs >> 16) & 0xFF)
        bytes[10] = UInt8((expectedTs >> 24) & 0xFF)

        // Subsecond Q15 = 16384 (0x4000 -> LE: 0x00, 0x40 = 0.5s)
        let expectedSub: UInt16 = 16384
        bytes[11] = UInt8(expectedSub & 0xFF)
        bytes[12] = UInt8((expectedSub >> 8) & 0xFF)

        // Heart rate = 145
        bytes[17] = 145

        // Fill axes with known distinct boundary values:
        // Accel X (offset 85): sample 0 = Int16.min (-32768, 0x8000), sample 99 = Int16.max (32767, 0x7FFF)
        bytes[85] = 0x00
        bytes[86] = 0x80
        bytes[85 + 2 * 99] = 0xFF
        bytes[85 + 2 * 99 + 1] = 0x7F

        // Accel Y (offset 285): sample 0 = 500 (0x01F4), sample 99 = -500 (-500 as UInt16 = 0xFE0C)
        bytes[285] = 0xF4
        bytes[285 + 1] = 0x01
        bytes[285 + 2 * 99] = 0x0C
        bytes[285 + 2 * 99 + 1] = 0xFE

        // Accel Z (offset 485): sample 0 = 1000 (0x03E8)
        bytes[485] = 0xE8
        bytes[485 + 1] = 0x03

        // Gyro X (offset 688): sample 0 = -1 (0xFFFF), sample 99 = 256 (0x0100)
        bytes[688] = 0xFF
        bytes[688 + 1] = 0xFF
        bytes[688 + 2 * 99] = 0x00
        bytes[688 + 2 * 99 + 1] = 0x01

        // Gyro Y (offset 888): sample 0 = 128 (0x0080)
        bytes[888] = 0x80
        bytes[888 + 1] = 0x00

        // Gyro Z (offset 1088): sample 99 = -32768 (0x8000)
        bytes[1088 + 2 * 99] = 0x00
        bytes[1088 + 2 * 99 + 1] = 0x80

        let decoded = try XCTUnwrap(Gen5R10RawCandidate.decodeVerifiedInner(bytes))
        XCTAssertEqual(decoded.packetType, 0x2B)
        XCTAssertEqual(decoded.timestamp, expectedTs)
        XCTAssertEqual(decoded.subsecondQ15, expectedSub)
        XCTAssertEqual(decoded.rawHeartRate, 145)

        // Verify array lengths: exactly 3 axes with 100 samples each
        XCTAssertEqual(decoded.accelerometer.count, 3)
        XCTAssertEqual(decoded.gyroscope.count, 3)
        for axis in decoded.accelerometer {
            XCTAssertEqual(axis.count, 100)
        }
        for axis in decoded.gyroscope {
            XCTAssertEqual(axis.count, 100)
        }

        // Verify sample values
        XCTAssertEqual(decoded.accelerometer[0][0], Int16.min)
        XCTAssertEqual(decoded.accelerometer[0][99], Int16.max)
        XCTAssertEqual(decoded.accelerometer[1][0], 500)
        XCTAssertEqual(decoded.accelerometer[1][99], -500)
        XCTAssertEqual(decoded.accelerometer[2][0], 1000)
        XCTAssertEqual(decoded.gyroscope[0][0], -1)
        XCTAssertEqual(decoded.gyroscope[0][99], 256)
        XCTAssertEqual(decoded.gyroscope[1][0], 128)
        XCTAssertEqual(decoded.gyroscope[2][99], Int16.min)
    }

    func testGen5R10RejectionCases() {
        var base = [UInt8](repeating: 0, count: 1932)
        base[0] = 0x28
        base[1] = 10

        // Valid base check
        XCTAssertNotNil(Gen5R10RawCandidate.decodeVerifiedInner(base))

        // Truncated packet lengths
        let truncatedLengths = [0, 1, 2, 16, 85, 285, 485, 688, 888, 1088, 1288, 1931]
        for len in truncatedLengths {
            XCTAssertNil(Gen5R10RawCandidate.decodeVerifiedInner(Array(base.prefix(len))), "Expected nil for length \(len)")
        }

        // Oversized packet lengths
        XCTAssertNil(Gen5R10RawCandidate.decodeVerifiedInner(base + [0x00]))
        XCTAssertNil(Gen5R10RawCandidate.decodeVerifiedInner(base + [UInt8](repeating: 0, count: 116)))

        // Invalid revisions (only revision 10 allowed)
        let invalidRevisions: [UInt8] = [0, 1, 9, 11, 18, 20, 21, 22, 26, 255]
        for rev in invalidRevisions {
            var mutated = base
            mutated[1] = rev
            XCTAssertNil(Gen5R10RawCandidate.decodeVerifiedInner(mutated), "Expected nil for revision \(rev)")
        }

        // Invalid packet types (only 0x28 and 0x2B allowed)
        let invalidTypes: [UInt8] = [0x00, 0x10, 0x24, 0x27, 0x29, 0x2A, 0x2C, 0x2F, 0x32, 0xFF]
        for pt in invalidTypes {
            var mutated = base
            mutated[0] = pt
            XCTAssertNil(Gen5R10RawCandidate.decodeVerifiedInner(mutated), "Expected nil for packet type \(pt)")
        }
    }

    func testBackgroundSyncSchedulerRequestConfiguration() {
        let request = BackgroundSyncScheduler.shared.makeRequest()
        XCTAssertEqual(request.identifier, BackgroundSyncScheduler.taskIdentifier)
        XCTAssertFalse(request.requiresNetworkConnectivity)
        XCTAssertFalse(request.requiresExternalPower)
    }
}

extension NativeBandUtilizationTests {
    func testApp583DedicatedIMUUsesRevisionOneAndTwentyFourByteHeader() throws {
        for type: UInt8 in [51, 52] {
            var inner = [UInt8](repeating: 0, count: 44)
            inner[0] = type; inner[1] = 1; inner[2] = 0x80; inner[3] = 7
            inner[4..<10] = [0x78, 0x56, 0x34, 0x12, 0x34, 0x12]
            inner[10..<16] = [0xEF, 0xCD, 0xAB, 0x89, 0x21, 0x43]
            inner[16] = 8; inner[17] = 2
            inner[18] = 100
            inner[20] = 2; inner[22] = 1
            let words: [UInt16] = [0x0001, 0x8000, 0x7FFF, 0xFFFF,
                                   0x1234, 0xABCD, 0x8000, 0x0010, 0xFFFF]
            for (i, value) in words.enumerated() {
                inner[24 + 2*i] = UInt8(truncatingIfNeeded: value)
                inner[25 + 2*i] = UInt8(truncatingIfNeeded: value >> 8)
            }
            let frame = Gen5Frame.build(inner)
            let decoded = try XCTUnwrap(App583DedicatedIMUEvidence.decodeVerifiedFrame(frame))
            XCTAssertEqual(decoded.packetType, type)
            XCTAssertEqual(decoded.revision, 1)
            XCTAssertEqual(decoded.flags, 0x80)
            XCTAssertEqual(decoded.reserved, 7)
            XCTAssertEqual(decoded.epochSecondsRaw, 0x12345678)
            XCTAssertEqual(decoded.epochSubsecondsRaw, 0x1234)
            XCTAssertEqual(decoded.timestampSeconds, Double(0x12345678) + Double(0x1234) / 32768.0, accuracy: 0.000001)
            var carry = inner
            carry[8] = 0; carry[9] = 0x80
            let carried = try XCTUnwrap(DedicatedIMURawRecord.decodeVerifiedInner(carry)?.revisionOne)
            XCTAssertEqual(carried.timestampSeconds, Double(0x12345678) + 1, accuracy: 0.000001)
            XCTAssertEqual(decoded.metricSequence, 0x89ABCDEF)
            XCTAssertEqual(decoded.subSequence, 0x4321)
            XCTAssertEqual(decoded.accelerationRangeRaw, 8)
            XCTAssertEqual(decoded.gyroRangeRaw, 2)
            XCTAssertEqual(decoded.sampleRateRaw, 100)
            XCTAssertEqual(decoded.acceleration, [[1, -32768], [32767, -1], [4660, -21555]])
            XCTAssertEqual(decoded.gyroscope, [[-32768], [16], [-1]])
            XCTAssertEqual(decoded.padding, [0, 0])
            // Exercise the exact decoder used by BandLink, not just the
            // isolated ValueBlueprint parser.
            let routed = try XCTUnwrap(DedicatedIMURawRecord.decodeVerifiedFrame(frame))
            XCTAssertEqual(routed.revisionOne, decoded)
            XCTAssertEqual(routed.accelerometer, [[1, 32768], [32767, 65535], [4660, 43981]])
            XCTAssertEqual(routed.gyroscope, [[32768], [16], [65535]])
            var summary = SupplementalRoutes.Summary()
            summary.observe(inner)
            XCTAssertEqual(summary.decodedByType[Int(type)], 1)
            XCTAssertEqual(summary.app583IMUFrames, 1)
            XCTAssertEqual(summary.app583SignedAccelSamplesPerAxis, 2)
            XCTAssertEqual(summary.app583SignedGyroSamplesPerAxis, 1)
            XCTAssertEqual(summary.app583SampleRateWords?[100], 1)
            XCTAssertEqual(summary.accelerationSamplesPerAxis, 0)
            var bad = frame; bad[bad.count - 1] ^= 1
            XCTAssertNil(App583DedicatedIMUEvidence.decodeVerifiedFrame(bad))
            var unsupported = inner; unsupported[1] = 2
            XCTAssertNil(App583DedicatedIMUEvidence.decodeVerifiedInner(unsupported))
            var wrongType = inner; wrongType[0] = 43
            XCTAssertNil(App583DedicatedIMUEvidence.decodeVerifiedInner(wrongType))
            var malformed = inner; malformed[20] = 255
            XCTAssertNil(App583DedicatedIMUEvidence.decodeVerifiedInner(malformed))
            var padding = inner; padding[43] = 1
            XCTAssertNil(App583DedicatedIMUEvidence.decodeVerifiedInner(padding))
            XCTAssertNil(App583DedicatedIMUEvidence.decodeVerifiedInner(Array(inner.dropLast())))
            XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedFrame(bad))
            XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedInner(malformed))
            XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedInner(padding))
            // A valid legacy shape mislabeled revision one cannot be accepted.
            var legacy = [UInt8](repeating: 0, count: 28)
            legacy[0] = type; legacy[16] = 1
            XCTAssertNotNil(DedicatedIMURawRecord.decodeVerifiedInner(legacy))
            legacy[1] = 1
            XCTAssertNil(DedicatedIMURawRecord.decodeVerifiedInner(legacy))
            var rejected = SupplementalRoutes.Summary()
            rejected.observe(legacy)
            XCTAssertEqual(rejected.opaqueRecords, 1)
            XCTAssertNil(rejected.decodedByType[Int(type)])
        }
    }
}
