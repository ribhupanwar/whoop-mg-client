import XCTest
@testable import Strap

final class NativeBandUtilizationTests: XCTestCase {

    func testBatteryOnlyStatusDoesNotReplaceContactOrRefreshItsAge() throws {
        let measured = Date(timeIntervalSince1970: 1_700_000_000)
        let offAt = measured.addingTimeInterval(2)
        let statusAt = measured.addingTimeInterval(4)
        let now = measured.addingTimeInterval(6)
        let sample = V18Sample(
            header: BandRecordHeader(version: 18, flags: 128, recordIndex: 1,
                unix: UInt32(measured.timeIntervalSince1970), subsecQ15: 0),
            heartRate: 100, stepCadence: 90)
        var battery = [UInt8](repeating: 0, count: 20)
        battery[0] = 2
        battery[1] = 238; battery[2] = 2 // 750 tenths, little-endian 32-bit
        battery[5] = 192; battery[6] = 14 // 3776 mV
        var condition = [UInt8](repeating: 0, count: 12)
        condition[6] = 238; condition[7] = 2
        condition[10] = 1 // retained raw condition value, not authoritative wear
        let packets: [(UInt8, [UInt8])] = [(3, battery), (29, condition)]
        for (eid, body) in packets {
            let bytes: [UInt8] = [0x30, 1, eid, 0, 0, 0, 0, 0, 0, 0, UInt8(body.count), 0] + body
            let status = try XCTUnwrap(WhoopStatusPacket.decode(bytes))
            XCTAssertEqual(status.contactState, .unknown)
            XCTAssertNil(status.wristStateRaw)
            if eid == 29 { XCTAssertEqual(status.conditionWristStateRaw, 1) }
            let snapshot = try XCTUnwrap(NativeSensorSnapshot.build(
                latestSample: sample, statusPacket: status, statusObservedAt: statusAt,
                fallbackWristState: .offWrist, fallbackWristObservedAt: offAt))
            XCTAssertEqual(snapshot.wristContact, .offWrist)
            XCTAssertEqual(snapshot.contactObservedAt, offAt)
            XCTAssertEqual(snapshot.sampleObservedAt, measured)
            XCTAssertEqual(snapshot.observedAt, statusAt)
            XCTAssertNil(snapshot.recentStepCadence(at: now, connected: true))
            XCTAssertEqual(snapshot.wristStateRaw, nil)
            let laterStatus = offAt.addingTimeInterval(700)
            let later = try XCTUnwrap(NativeSensorSnapshot.build(
                latestSample: sample, statusPacket: status, statusObservedAt: laterStatus,
                fallbackWristState: .offWrist, fallbackWristObservedAt: offAt))
            XCTAssertEqual(later.contactObservedAt, offAt)
            XCTAssertFalse(later.isContactFresh(at: laterStatus))
            XCTAssertTrue(later.isFresh(at: laterStatus))
            let statusOnly = try XCTUnwrap(NativeSensorSnapshot.build(
                latestSample: nil, statusPacket: status, statusObservedAt: statusAt,
                fallbackWristState: .unknown, fallbackWristObservedAt: nil))
            XCTAssertEqual(statusOnly.wristContact, .unknown)
            XCTAssertNil(statusOnly.contactObservedAt)
            XCTAssertFalse(statusOnly.isContactFresh(at: now))
        }
    }

    func testContactEventShadowPreservesRawSequenceAndScopesOrderEvidence() throws {
        typealias Verdict = ContactEventShadow.Verdict
        let peerA = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let peerB = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let received = Date(timeIntervalSince1970: 1_800_000_001)
        func event(_ seq: UInt8, _ id: UInt8, sub: UInt16 = 0,
                   unix: UInt32 = 1_800_000_000, body: [UInt8] = [], declared: UInt8? = nil) throws -> BandHardwareEventPacket {
            let u = (0..<4).map { UInt8(truncatingIfNeeded: unix >> (8 * $0)) }
            var inner: [UInt8] = [0x30, seq, id, 0]
            inner.append(contentsOf: u)
            inner.append(contentsOf: [UInt8(truncatingIfNeeded: sub), UInt8(truncatingIfNeeded: sub >> 8),
                                      declared ?? UInt8(body.count), 0])
            return try XCTUnwrap(BandHardwareEventPacket.decode(inner + body))
        }
        let off = try event(254, 10, sub: 4)
        let battery = try event(255, 3, sub: 5, body: Array(repeating: 0, count: 20))
        let on = try event(0, 9, sub: 6)
        XCTAssertEqual(off.sequenceRaw, 254)
        XCTAssertTrue(off.hasExactFramedEnvelope)
        XCTAssertEqual(on.sequenceRaw, 0)
        let differentSequence = try event(1, 9, sub: 6)
        XCTAssertNotEqual(on, differentSequence)
        let malformed = try event(5, 9, sub: 7, declared: 4)
        XCTAssertFalse(malformed.hasExactFramedEnvelope)
        XCTAssertEqual(malformed.sequenceRaw, 5)
        XCTAssertNil(BandHardwareEventPacket.decode([9])?.sequenceRaw)
        var shadow = ContactEventShadow()
        func observe(_ event: BandHardwareEventPacket, at time: Date? = nil, peer: UUID? = nil,
                     generation: UInt64 = 1, revision: Int = 0, available: Bool = true,
                     usePeer: Bool = true) -> Verdict? {
            shadow.observe(event, at: time ?? received, peer: usePeer ? peer ?? peerA : nil,
                           generation: generation, clockRevision: revision, clockAvailable: available)
        }
        XCTAssertEqual(observe(off), .first)
        XCTAssertNil(observe(battery))
        // Main's live envelope accepts trailing bytes; research evidence does not.
        let padded = try event(8, 9, sub: 6, body: [1], declared: 0)
        XCTAssertTrue(padded.envelopeComplete)
        XCTAssertTrue(padded.isValidLiveMutation)
        XCTAssertFalse(padded.hasExactFramedEnvelope)
        XCTAssertFalse(malformed.envelopeComplete)
        XCTAssertFalse(malformed.isValidLiveMutation)
        XCTAssertEqual(observe(padded), .incomparable)
        for id in [UInt8(13), 15, 16] {
            XCTAssertNil(try observe(event(7, id, declared: 4)))
            XCTAssertNil(try observe(event(7, id, body: [1], declared: 0)))
            XCTAssertEqual(try observe(event(8, 9, sub: 3)), .contradictorySourceRegression)
        }
        XCTAssertEqual(observe(on), .newer)
        XCTAssertEqual(observe(off, at: received.addingTimeInterval(1)), .contradictorySourceRegression)
        XCTAssertEqual(observe(on), .repeatCompatible)
        XCTAssertEqual(try observe(event(1, 10, sub: 6)), .sameTickConflict)
        XCTAssertEqual(observe(differentSequence), .sameTickCompatible)
        XCTAssertEqual(try observe(event(3, 9, sub: 32768)), .incomparable)
        XCTAssertEqual(try observe(event(4, 9, unix: 0)), .incomparable)
        XCTAssertEqual(observe(malformed), .incomparable)
        XCTAssertEqual(try observe(event(6, 10, sub: 7, body: [1])), .incomparable)
        XCTAssertEqual(try observe(event(7, 9, sub: 3)), .sourceTimeRegression)
        XCTAssertEqual(observe(off, peer: peerB), .first)
        XCTAssertEqual(observe(off, peer: peerB, generation: 2), .first)
        XCTAssertEqual(observe(on, peer: peerB, generation: 2, available: false), .incomparable)
        XCTAssertEqual(observe(off, peer: peerB, generation: 2), .first)
        XCTAssertNil(try observe(event(9, 16), peer: peerB, generation: 2))
        XCTAssertEqual(observe(on, peer: peerB, generation: 2), .first)
        XCTAssertEqual(observe(on, peer: peerB, generation: 2, revision: 1), .first)
        XCTAssertEqual(observe(on, usePeer: false), .incomparable)
        XCTAssertEqual(shadow.last?.sequenceRaw, 0)
        XCTAssertEqual(shadow.last?.receivedAt, received)

        // Shadow regression evidence does not suppress a real explicit OFF.
        let link = BandLink(restoreIdentifier: nil)
        link.handleHardwareEventPacket(on, innerType: 0x30, now: received)
        XCTAssertEqual(link.wristState, .onWrist)
        link.handleHardwareEventPacket(off, innerType: 0x30, now: received.addingTimeInterval(1))
        XCTAssertEqual(link.wristState, .offWrist)
        XCTAssertFalse(link.acceptsUnconfirmedWearHR)
    }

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
        XCTAssertEqual(snapshot?.stepCadenceSPM, 107)
        XCTAssertEqual(snapshot?.stepCadenceRaw, 112)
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
        XCTAssertEqual(snapshot.recentStepCadence(at: measured.addingTimeInterval(15), connected: true), 68)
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

    func testNativeCadenceConvertsQuarterSamplePeriodToSPM() throws {
        XCTAssertEqual(NativeSensorSnapshot.convertedCadenceSPM(fromRawPeriod: 100), 120)
        XCTAssertEqual(NativeSensorSnapshot.convertedCadenceSPM(fromRawPeriod: 150), 80)
        XCTAssertEqual(NativeSensorSnapshot.convertedCadenceSPM(fromRawPeriod: 67), 179)
        XCTAssertEqual(NativeSensorSnapshot.convertedCadenceSPM(fromRawPeriod: 112), 107)
        XCTAssertEqual(NativeSensorSnapshot.convertedCadenceSPM(fromRawPeriod: 176), 68)
        XCTAssertEqual(NativeSensorSnapshot.convertedCadenceSPM(fromRawPeriod: 250), 48)
        XCTAssertNil(NativeSensorSnapshot.convertedCadenceSPM(fromRawPeriod: 0))
        XCTAssertNil(NativeSensorSnapshot.convertedCadenceSPM(fromRawPeriod: 40))
        XCTAssertNil(NativeSensorSnapshot.convertedCadenceSPM(fromRawPeriod: -1))
        XCTAssertNil(NativeSensorSnapshot.convertedCadenceSPM(fromRawPeriod: 255))

        // Zero raw period preserves diagnostic raw byte while yielding nil SPM.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let zeroSample = V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: 2,
                                     unix: UInt32(now.timeIntervalSince1970), subsecQ15: 0),
            heartRate: 62, stepCadence: 0)
        let zeroSnapshot = try XCTUnwrap(NativeSensorSnapshot.build(
            latestSample: zeroSample, statusPacket: nil, statusObservedAt: nil,
            fallbackWristState: .onWrist, fallbackWristObservedAt: now))
        XCTAssertNil(zeroSnapshot.stepCadenceSPM)
        XCTAssertEqual(zeroSnapshot.stepCadenceRaw, 0)
        XCTAssertNil(zeroSnapshot.recentStepCadence(at: now, connected: true))

        // Codable round-trip preserves stepCadenceRaw and decodes legacy JSON without it.
        let encoded = try JSONEncoder().encode(zeroSnapshot)
        let roundTripped = try JSONDecoder().decode(NativeSensorSnapshot.self, from: encoded)
        XCTAssertEqual(roundTripped, zeroSnapshot)
        var legacyDict = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacyDict.removeValue(forKey: "stepCadenceRaw")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyDict)
        let legacyDecoded = try JSONDecoder().decode(NativeSensorSnapshot.self, from: legacyData)
        XCTAssertNil(legacyDecoded.stepCadenceRaw)
        XCTAssertNil(legacyDecoded.stepCadenceSPM)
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

    func testFirmwareR22FieldsReachNativeDrainDiagnostics() throws {
        func frame(_ tag: UInt8, _ unix: UInt8, _ index: UInt8 = 0) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 176)
            bytes[0] = 0x2F
            bytes[1] = 22
            bytes[3] = index
            bytes[7] = unix
            bytes[13] = tag
            return bytes
        }
        var deep = NativeDeepTelemetry()
        var accel = frame(6, 100, 2)
        accel[15] = 0xEF
        accel[16] = 0xBE
        accel[17] = 0xA2
        accel.replaceSubrange(168..<176, with: [4, 9, 21, 0xAB, 0xFE, 0, 0xA5, 0x5A])
        XCTAssertTrue(deep.ingest(accel))
        let observed = try XCTUnwrap(deep.v22WriterCoverage.latestTag6)
        XCTAssertEqual(observed.unix, 100)
        XCTAssertEqual(observed.fields.prefixHalfwordRaw, 0xBEEF)
        XCTAssertEqual(observed.fields.axisActivityCountersRaw, [4, 9, 21])
        XCTAssertEqual(observed.fields.opaqueTail, [0xA5, 0x5A])

        // Replay or an older record counts as an observation, not the newest metadata.
        var older = accel
        older[7] = 99
        older[173] = 0xAB
        older[168] = 99
        XCTAssertTrue(deep.ingest(older))
        older[7] = 100
        older[3] = 1
        XCTAssertTrue(deep.ingest(older))
        XCTAssertEqual(deep.v22WriterCoverage.tag6Frames, 3)
        XCTAssertEqual(deep.v22WriterCoverage.tag6SuffixHighByteNonzeroFrames, 2)
        XCTAssertEqual(deep.v22WriterCoverage.latestTag6, observed)

        // Equal-key contradictory replay is not a newer observation.
        older[3] = 2
        XCTAssertTrue(deep.ingest(older))
        XCTAssertEqual(deep.v22WriterCoverage.latestTag6, observed)

        // Band fractional time wins over a lower record index in the same second.
        var later = accel
        later[11] = 1
        later[3] = 1
        later[168] = 42
        XCTAssertTrue(deep.ingest(later))
        let latest = try XCTUnwrap(deep.v22WriterCoverage.latestTag6)
        XCTAssertEqual(latest.subsecQ15, 1)
        XCTAssertEqual(latest.fields.axisActivityCountersRaw, [42, 9, 21])

        // A newer optical tag must not erase the independent tag-6 observation.
        var optical = frame(3, 101)
        optical[65] = 0xFF
        optical[66] = 0x7F
        optical[117] = 0x01
        XCTAssertTrue(deep.ingest(optical))
        XCTAssertEqual(deep.tagged?.tag, 3)
        XCTAssertEqual(deep.v22WriterCoverage.latestTag6, latest)
        XCTAssertEqual(deep.v22WriterCoverage.tag3Frames, 1)
        XCTAssertEqual(deep.v22WriterCoverage.tag3WriterCandidateSamples, 48)
        XCTAssertEqual(deep.v22WriterCoverage.tag3UnwrittenNonzeroWords, 2)
        XCTAssertEqual(deep.v22WriterCoverage.tag3UnwrittenRailWords, 1)
        // The primary writer-prefix view excludes the unwritten word;
        // the historical interpretation remains available as raw evidence.
        let decoded = try XCTUnwrap(Gen5V22Record.decode(optical))
        XCTAssertEqual(decoded.taggedFields?.windows.map { $0.deltas.count }, [23, 23])
        XCTAssertEqual(decoded.taggedFields?.windows.map { $0.unassignedTrailingWordRaw }, [0x7FFF, 0x0001])
        XCTAssertEqual(decoded.legacyTag3Windows?.map { $0.deltas.count }, [24, 24])
        XCTAssertEqual(decoded.legacyTag3Windows?.first?.deltas.last, Int16.max)
        optical[14] = 1
        XCTAssertTrue(deep.ingest(optical))
        XCTAssertEqual(deep.unknownV22Frames, 1)
        XCTAssertEqual(deep.v22WriterCoverage.tag3Frames, 1)
        XCTAssertFalse(deep.ingest(Array(accel.dropLast())))
        XCTAssertEqual(deep.v22Frames, 7)
        XCTAssertEqual(deep.v22WriterCoverage.tag6Frames, 5)
        XCTAssertEqual(deep.v22WriterCoverage.tag6SuffixHighByteNonzeroFrames, 3)
        XCTAssertNil(V18Decoder.decode(accel))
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
        XCTAssertEqual(dual.windows.map { $0.approximateCodes.count }, [24, 24])
        XCTAssertEqual(dual.windows.map(\.unassignedTrailingWordRaw), [0, 0])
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
                                 accelerationG: [x, zero, zero], angularVelocityDPS: [zero, zero, zero],
                                 rawMetadata: .init(accelPrefix: [4, 100, 0, 100, 0, 3, 0], gyroPrefix: []))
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
        func record(_ second: UInt32, flags: Int = 0x80, clipped: Bool = false,
                    burst: UInt16 = 0, state: UInt16 = 0) -> Gen5V26Record {
            let codes = (0..<25).map { i -> Int32 in
                let time = Double(second) + Double(i) / 25
                return Int32((1000 * sin(2 * Double.pi * 1.25 * time)).rounded())
            }
            var deltas: [Int16] = []
            for i in 1..<codes.count { deltas.append(Int16(codes[i] - codes[i - 1])) }
            if clipped { deltas[0] = Int16.max }
            return Gen5V26Record(header: BandRecordHeader(version: 26, flags: flags,
                recordIndex: second, unix: second, subsecQ15: 0), pipStateCounter: burst,
                firstSampleADC: codes[0], opticalDeltas: deltas,
                channelStateWord: state, primaryFlagsByte: 0, morphologyByte: 1, alignedTailByte: 0)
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

        // A continuous synthetic waveform must not bridge acquisition identity.
        var wrapped = V26PulseEvidence()
        var changedState = V26PulseEvidence()
        for i in UInt32(0)..<8 {
            wrapped.ingest(record(i, burst: UInt16.max))
            changedState.ingest(record(i, state: 1))
        }
        XCTAssertNotNil(wrapped.candidate)
        XCTAssertNotNil(changedState.candidate)
        for i in UInt32(8)..<15 {
            wrapped.ingest(record(i, burst: 0))
            changedState.ingest(record(i, state: 2))
            XCTAssertNil(wrapped.candidate)
            XCTAssertNil(changedState.candidate)
        }
        wrapped.ingest(record(15, burst: 0))
        changedState.ingest(record(15, state: 2))
        XCTAssertEqual(try XCTUnwrap(wrapped.candidate).bpm, 75, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(changedState.candidate).bpm, 75, accuracy: 2)
    }

    func testV26RespiratoryEvidenceRequiresCleanFullBurst() throws {
        func block(_ second: UInt32, moving: Bool = false, burst: UInt16 = 0) -> Gen5V26Record {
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
                recordIndex: second, unix: second, subsecQ15: 0), pipStateCounter: burst,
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

        var acquisition = V26RespiratoryEvidence()
        for i in UInt32(0)..<20 { acquisition.ingest(block(i, burst: 7)) }
        for i in UInt32(20)..<59 { acquisition.ingest(block(i, burst: 8)) }
        XCTAssertEqual(acquisition.attemptedBursts, 0)
        XCTAssertNil(acquisition.candidate)
        XCTAssertEqual(acquisition.resetCounters.channelOrConfigChangeResets, 1)
        acquisition.ingest(block(59, burst: 8))
        XCTAssertEqual(acquisition.attemptedBursts, 1)
        XCTAssertEqual(try XCTUnwrap(acquisition.candidate).breathsPerMinute, 15, accuracy: 0.01)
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
                          accelerationG: [one, zero, zero], angularVelocityDPS: [zero, zero, zero],
                          rawMetadata: .init(accelPrefix: [4, 100, 0, 100, 0, 3, 0],
                                             gyroPrefix: [100, 0, 100, 0, 5, 2, 0, 0, 0, 0, 0, 0]))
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

    // Reconciled from #526: use the existing injected submitter, not real BGTask scheduling.
    func testBackgroundSyncSchedulerSubmissionErrorObservabilityAndRecovery() {
        let scheduler = BackgroundSyncScheduler.shared
        let failedAt = Date(timeIntervalSince1970: 1_765_000_000)
        let simulatedError = NSError(domain: "BGTaskSchedulerErrorDomain", code: 1,
                                     userInfo: [NSLocalizedDescriptionKey: "Background refresh unavailable"])
        var unpairedCalls = 0
        scheduler.scheduleIfPermitted(isPaired: false, now: failedAt) { _ in
            unpairedCalls += 1
        }
        XCTAssertEqual(unpairedCalls, 0)

        let priorScheduledAt = scheduler.lastScheduledAt
        scheduler.scheduleIfPermitted(isPaired: true, now: failedAt) { _ in
            throw simulatedError
        }
        XCTAssertEqual(scheduler.lastScheduledAt, priorScheduledAt)
        XCTAssertEqual(scheduler.lastSubmitFailedAt, failedAt)
        XCTAssertTrue(scheduler.lastSubmitErrorDescription?.contains("BGTaskSchedulerErrorDomain:1") == true)

        let scheduledAt = failedAt.addingTimeInterval(60)
        var successfulCalls = 0
        scheduler.scheduleIfPermitted(isPaired: true, now: scheduledAt) { request in
            successfulCalls += 1
            XCTAssertEqual(request.identifier, BackgroundSyncScheduler.taskIdentifier)
        }
        XCTAssertEqual(successfulCalls, 1)
        XCTAssertEqual(scheduler.lastScheduledAt, scheduledAt)
        XCTAssertNil(scheduler.lastSubmitErrorDescription)
        // The historical failure timestamp remains visible even after recovery.
        XCTAssertEqual(scheduler.lastSubmitFailedAt, failedAt)
    }

    func testHistoryDatabaseCommitsAndHydratesBatchedRevisionEvidenceAcross256FrameBoundary() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rev-evidence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))

        func makeV20Frame(seq: UInt32, unix: UInt32) -> [UInt8] {
            var f = [UInt8](repeating: 0, count: 2128)
            f[0] = 0x2F
            f[1] = 20
            f[3] = UInt8(seq & 0xFF); f[4] = UInt8((seq >> 8) & 0xFF)
            f[5] = UInt8((seq >> 16) & 0xFF); f[6] = UInt8((seq >> 24) & 0xFF)
            f[7] = UInt8(unix & 0xFF); f[8] = UInt8((unix >> 8) & 0xFF)
            f[9] = UInt8((unix >> 16) & 0xFF); f[10] = UInt8((unix >> 24) & 0xFF)
            return f
        }

        // 280 frames crosses the 256-frame SQLite single-batch cap cleanly.
        let frames = (0..<280).map { i in makeV20Frame(seq: UInt32(i + 1), unix: UInt32(1_760_000_000 + i)) }
        let inserted = try db.commitRevisionEvidenceBatched(source: "WHOOP-5-TEST", frames: frames)
        XCTAssertEqual(inserted, 280)

        let counts = try db.revisionEvidenceCounts(source: "WHOOP-5-TEST")
        XCTAssertEqual(counts[20], 280)

        let tail = try db.latestRevisionFrames(source: "WHOOP-5-TEST", revisions: [20], limitPerRevision: 16)
        XCTAssertEqual(tail.count, 16)
        // Sorted oldest-to-newest within the bounded latest tail.
        let firstTailUnix = UInt32(tail.first![7]) | (UInt32(tail.first![8]) << 8)
            | (UInt32(tail.first![9]) << 16) | (UInt32(tail.first![10]) << 24)
        let lastTailUnix = UInt32(tail.last![7]) | (UInt32(tail.last![8]) << 8)
            | (UInt32(tail.last![9]) << 16) | (UInt32(tail.last![10]) << 24)
        XCTAssertEqual(firstTailUnix, 1_760_000_264)
        XCTAssertEqual(lastTailUnix, 1_760_000_279)
    }

    func testBandLinkPreservesHistoricalR17ECGAndHardwareStatusAndPuffinPackState() {
        let band = BandLink(restoreIdentifier: nil)
        band.beginAuthenticatedHistoricalDrainForTesting()

        // Historical R17 (0x2F, rev=17) 228-byte verified frame updates passiveECG + remainingNativeRoutes.
        var r17 = [UInt8](repeating: 0, count: 228)
        r17[0] = 0x2F
        r17[1] = 17
        r17[7] = 0x00; r17[8] = 0x10; r17[9] = 0xEA; r17[10] = 0x68 // unix
        r17[24] = 8 // 8 ECG samples
        r17[26] = 0x2A; r17[27] = 0x00
        band.feedHistoricalInnerForTesting(r17)
        XCTAssertEqual(band.passiveECG?.samples.count, 8)
        XCTAssertEqual(band.remainingNativeRoutes.ecgPackets, 1)

        // Feed a valid V20 optical frame and verify deep telemetry survives an empty second drain.
        var v20 = [UInt8](repeating: 0, count: 2128)
        v20[0] = 0x2F; v20[1] = 20
        v20[7] = 0x01; v20[8] = 0x10; v20[9] = 0xEA; v20[10] = 0x68
        band.feedHistoricalInnerForTesting(v20)
        band.simulateDrainStartForTesting(reason: "finish_check")
        XCTAssertTrue(BandLink.isPersistableRevisionFrame(r17))
        XCTAssertTrue(BandLink.isPersistableRevisionFrame(v20))
        // Emptying a subsequent incremental drain start must NOT wipe retained deep/ECG telemetry.
        band.beginAuthenticatedHistoricalDrainForTesting()
        XCTAssertEqual(band.passiveECG?.samples.count, 8)

        // Hardware BATTERY_LEVEL (eid=3) publishes millivolt voltage.
        let hexBattery = "300303005c39fb6a856b14000251010000c00e00000000100505000801000000"
        let batteryBytes = stride(from: 0, to: hexBattery.count, by: 2).map {
            UInt8(hexBattery[hexBattery.index(hexBattery.startIndex, offsetBy: $0)..<hexBattery.index(hexBattery.startIndex, offsetBy: $0 + 2)], radix: 16)!
        }
        band.simulatePuffinEventInnerForTesting(batteryBytes)
        XCTAssertEqual(band.batteryVoltageMV, 3776)
        XCTAssertEqual(band.nativeSensorSnapshot?.batteryVoltageMV, 3776)

        // Hardware STRAP_CONDITION_REPORT (eid=29) publishes backlog page count.
        let hexCond = "30021d005b39fb6ab85e0c0007000000000054010b000100"
        let condBytes = stride(from: 0, to: hexCond.count, by: 2).map {
            UInt8(hexCond[hexCond.index(hexCond.startIndex, offsetBy: $0)..<hexCond.index(hexCond.startIndex, offsetBy: $0 + 2)], radix: 16)!
        }
        band.simulatePuffinEventInnerForTesting(condBytes)
        XCTAssertEqual(band.conditionPagesBehind, 7)
        XCTAssertEqual(band.conditionWristStateRaw, 1)

        // PuffinPackEvent (0x36, sub=0x0014) reactively publishes pack SoC, serial & attachment.
        var puffin = [UInt8](repeating: 0, count: 44)
        puffin[0] = 0x36
        puffin[2] = 0x14; puffin[3] = 0x00 // subEventID = 0x0014
        puffin[10] = 32; puffin[11] = 0 // bodyLen = 32
        let serialASCII = Array("PUFFIN123".utf8)
        for (idx, b) in serialASCII.enumerated() { puffin[14 + idx] = b }
        // body[30..31] = 850 (85.0%) -> inner[42..43]
        puffin[42] = 0x52; puffin[43] = 0x03
        band.simulatePuffinEventInnerForTesting(puffin)
        XCTAssertEqual(band.batteryPackAttached, true)
        XCTAssertEqual(band.batteryPackPercent, 85.0)
        XCTAssertEqual(band.batteryPackSerial, "PUFFIN123")
    }

    private func makeHistoricalFrame(version: UInt8, length: Int, unix: UInt32, index: UInt32 = 1) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        bytes[0] = 0x2F
        bytes[1] = version
        bytes[3] = UInt8(index & 0xFF)
        bytes[4] = UInt8((index >> 8) & 0xFF)
        bytes[5] = UInt8((index >> 16) & 0xFF)
        bytes[6] = UInt8((index >> 24) & 0xFF)
        bytes[7] = UInt8(unix & 0xFF)
        bytes[8] = UInt8((unix >> 8) & 0xFF)
        bytes[9] = UInt8((unix >> 16) & 0xFF)
        bytes[10] = UInt8((unix >> 24) & 0xFF)
        return bytes
    }

    private func makeR17HistoricalFrame(unix: UInt32, index: UInt32 = 1) -> [UInt8] {
        var r17 = makeHistoricalFrame(version: 17, length: 228, unix: unix, index: index)
        r17[24] = 8
        r17[26] = 0x2A
        r17[27] = 0x00
        return r17
    }

    private func makeV26HistoricalFrame(unix: UInt32, index: UInt32 = 2) -> [UInt8] {
        var v26 = makeHistoricalFrame(version: 26, length: 76, unix: unix, index: index)
        v26[15] = 100
        return v26
    }

    private func makeHistoryStartInner() -> [UInt8] {
        [BandPacket.metadata, 0, BandPacket.historyStart, 0]
    }

    private func makeHistoryEndInner(expected: UInt32, tokenByte: UInt8 = 0xB0) -> [UInt8] {
        var end = [UInt8](repeating: 0, count: 21)
        end[0] = BandPacket.metadata
        end[1] = 0x01
        end[2] = BandPacket.historyEnd
        let ts: UInt32 = 1_768_000_050
        end[3] = UInt8(ts & 0xFF)
        end[4] = UInt8((ts >> 8) & 0xFF)
        end[5] = UInt8((ts >> 16) & 0xFF)
        end[6] = UInt8((ts >> 24) & 0xFF)
        end[9] = UInt8(expected & 0xFF)
        end[10] = UInt8((expected >> 8) & 0xFF)
        end[11] = UInt8((expected >> 16) & 0xFF)
        end[12] = UInt8((expected >> 24) & 0xFF)
        for i in 0..<8 { end[13 + i] = tokenByte &+ UInt8(i) }
        return end
    }

    private func makeHistoryCompletionInner() -> [UInt8] {
        [BandPacket.metadata, 0x02, 0x03]
    }

    private func waitUntil(timeout: TimeInterval = 5.0, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    func testAuxiliaryTrafficCountsAsConfirmedOnlyAfterDurableScopedBurstAndAck() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HistoryAux-\(UUID().uuidString)")
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = dir.appendingPathComponent("history.json")
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archive)
        band.setPreferredBandIDForTesting("SYNTHETIC-AUX")
        band.beginAuthenticatedHistoricalDrainForTesting()
        func log(_ index: UInt8) -> [UInt8] { [BandPacket.consoleLog, index, 0, 0, 0, 0] }
        band.feedHistoricalInnerForTesting(log(10)) // Unscoped: retained on the wire, not proof.
        XCTAssertEqual(band.confirmedScopedFrameCountForTesting, 0)
        band.feedHistoricalInnerForTesting(makeHistoryStartInner())
        band.feedHistoricalInnerForTesting(log(11))
        band.feedHistoricalInnerForTesting(log(12))
        let end = makeHistoryEndInner(expected: 2, tokenByte: 0x31)
        band.feedHistoricalInnerForTesting(end)
        XCTAssertTrue(waitUntil {
            band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue }
        })
        let db = try HistoryDatabase(url: archive.deletingPathExtension().appendingPathExtension("sqlite"))
        XCTAssertEqual(try db.latestSyncCheckpoint()?.lastToken, "3132333435363738")
        XCTAssertEqual(band.confirmedScopedFrameCountForTesting, 0, "SQLite commit alone is not ACK confirmation")
        band.completeQueuedCommandsForTesting() // Simulate the terminal ACK callback, not a physical band.
        XCTAssertEqual(band.confirmedScopedFrameCountForTesting, 2)
        band.feedHistoricalInnerForTesting(end) // duplicate token
        band.completeQueuedCommandsForTesting()
        XCTAssertEqual(band.confirmedScopedFrameCountForTesting, 2)
        band.feedHistoricalInnerForTesting(makeHistoryStartInner())
        band.feedHistoricalInnerForTesting(log(13))
        band.feedHistoricalInnerForTesting(makeHistoryEndInner(expected: 3, tokenByte: 0x51))
        XCTAssertTrue(waitUntil { !band.historyChunkPersistencePendingForTesting })
        XCTAssertEqual(band.confirmedScopedFrameCountForTesting, 2, "Incomplete burst adds no proof")
        XCTAssertEqual(band.historyRequestStateForTesting.records, 0)
    }

    func testMixed53PacketHistoryBurstPersistsAll45RecordsBeforeAck() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MixedHistory-\(UUID().uuidString)")
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = dir.appendingPathComponent("history.json")
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archive)
        band.setPreferredBandIDForTesting("SYNTHETIC-MIXED-HISTORY")
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalInnerForTesting(makeHistoryStartInner())
        let start: UInt32 = 1_768_000_000
        for i in 0..<45 {
            var frame = makeHistoricalFrame(version: 18, length: 112,
                                             unix: start + UInt32(i), index: UInt32(i + 1))
            frame[14] = 65
            XCTAssertNotNil(V18Decoder.decode(frame))
            band.feedHistoricalInnerForTesting(frame)
        }
        // Eight opaque log packets are received on the historical data route.
        // They must be durably archived but must never become fake V18 samples.
        for i in 0..<8 {
            var frame = [UInt8](repeating: 0, count: 64)
            frame[0] = BandPacket.consoleLog
            frame[1] = UInt8(i)
            band.feedHistoricalInnerForTesting(frame)
        }
        let end = makeHistoryEndInner(expected: 53, tokenByte: 0x61)
        band.feedHistoricalInnerForTesting(end)
        band.feedHistoricalInnerForTesting(end)
        XCTAssertTrue(waitUntil {
            band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue }
        })
        let db = try HistoryDatabase(url: archive.deletingPathExtension().appendingPathExtension("sqlite"))
        XCTAssertEqual(try db.samples(from: Int(start), through: Int(start) + 44).count, 45)
        XCTAssertEqual(try db.latestSyncCheckpoint()?.lastToken, "6162636465666768")
        XCTAssertEqual(band.commandEmissionLogForTesting.filter { $0.opcode == BandCommand.historicalDataResult.rawValue }.count, 1)
        XCTAssertEqual(band.missingPacketCount, 0)
        band.feedHistoricalInnerForTesting(makeHistoryCompletionInner())
        band.completeQueuedCommandsForTesting()
    }

    #if DEBUG
    func testNonemptyHistoryArchiveCompletionDoesNotPublishAfterLinkReset() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BandLinkStaleTail-\(UUID())")
        let captures = dir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = UserDefaults.standard
        let completionKey = "strap.history.lastComplete.v1"
        let incompleteKey = "strap.history.incomplete.v1"
        let previousCompletion = defaults.object(forKey: completionKey)
        let previousIncomplete = defaults.object(forKey: incompleteKey)
        defer {
            defaults.set(previousCompletion, forKey: completionKey)
            defaults.set(previousIncomplete, forKey: incompleteKey)
        }

        let archive = dir.appendingPathComponent("history.json")
        let band = BandLink(restoreIdentifier: nil, captureDirectory: captures, archiveURL: archive)
        let initialSync = band.lastHistorySyncAt
        band.setPreferredBandIDForTesting("SYNTHETIC-STALE-TAIL")
        var outcomes = [Bool]()
        var didResetAfterQueue = false
        band.setBackgroundSyncCompletionForTesting { outcomes.append($0) }
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.historyTailArchiveEnqueuedForTesting = { [weak band] in
            didResetAfterQueue = true
            band?.disconnect()
            // Represent newer incomplete evidence, not failure to persist the old rows.
            defaults.set(true, forKey: incompleteKey)
        }

        let unix: UInt32 = 1_768_000_000
        var frame = makeHistoricalFrame(version: 18, length: 112, unix: unix)
        frame[14] = 65
        XCTAssertNotNil(V18Decoder.decode(frame))
        band.feedHistoricalInnerForTesting(makeHistoryStartInner())
        band.feedHistoricalInnerForTesting(frame)
        band.feedHistoricalInnerForTesting(makeHistoryEndInner(expected: 1, tokenByte: 0x71))
        XCTAssertTrue(waitUntil {
            band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue }
        })
        let db = try HistoryDatabase(url: archive.deletingPathExtension().appendingPathExtension("sqlite"))
        // Production ACK was enqueued only after the exact sample was durable.
        XCTAssertEqual(try db.samples(from: Int(unix), through: Int(unix)).count, 1)
        band.feedHistoricalInnerForTesting(makeHistoryCompletionInner())
        band.completeQueuedCommandsForTesting()
        XCTAssertTrue(waitUntil { !outcomes.isEmpty })
        XCTAssertTrue(didResetAfterQueue, "Exercise the delayed nonempty tail callback, not reset during decode")
        XCTAssertEqual(outcomes, [false])
        XCTAssertEqual(band.lastHistorySyncAt, initialSync)
        XCTAssertTrue(defaults.bool(forKey: incompleteKey))
        // A late callback is not permission to discard stored data.
        XCTAssertEqual(try db.samples(from: Int(unix), through: Int(unix)).count, 1)
    }
    #endif

    func testBandLinkSub64FrameRevisionBurstCommitsAtomicallyBeforeAckAndHydratesOnRelaunch() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("BandLinkRevAtomic-\(UUID().uuidString)")
        let capturesDir = tempDir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let archiveURL = tempDir.appendingPathComponent("history.json")
        let sqliteURL = archiveURL.deletingPathExtension().appendingPathExtension("sqlite")

        let band = BandLink(restoreIdentifier: nil, captureDirectory: capturesDir, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("BAND-SUB64-A")
        var bgOutcome: Bool?
        band.setBackgroundSyncCompletionForTesting { bgOutcome = $0 }
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalInnerForTesting(makeHistoryStartInner())

        // Sub-64-frame non-V18 burst (3 frames only, zero V18 records).
        let r17 = makeR17HistoricalFrame(unix: 1_768_000_001, index: 1)
        let v20 = makeHistoricalFrame(version: 20, length: 2128, unix: 1_768_000_002, index: 2)
        let v26 = makeV26HistoricalFrame(unix: 1_768_000_003, index: 3)
        band.feedHistoricalInnerForTesting(r17)
        band.feedHistoricalInnerForTesting(v20)
        band.feedHistoricalInnerForTesting(v26)

        XCTAssertTrue(band.hasPendingRevisionEntriesForTesting, "Sub-64-frame burst should wait for atomic chunk commit instead of eager 64-frame flushing")
        XCTAssertNil(bgOutcome)

        band.feedHistoricalInnerForTesting(makeHistoryEndInner(expected: 3, tokenByte: 0x31))
        band.feedHistoricalInnerForTesting(makeHistoryCompletionInner())

        let ackEnqueued = waitUntil {
            band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue }
        }
        XCTAssertTrue(ackEnqueued, "Validated 3-frame revision burst should emit 0x17 ACK after durable SQLite commit")

        // The 0x17 ACK must only have been emitted AFTER revision_evidence hit SQLite.
        let dbAtAck = try HistoryDatabase(url: sqliteURL)
        let countsAtAck = try dbAtAck.revisionEvidenceCounts(source: "BAND-SUB64-A")
        XCTAssertEqual(countsAtAck[17], 1)
        XCTAssertEqual(countsAtAck[20], 1)
        XCTAssertEqual(countsAtAck[26], 1)
        XCTAssertEqual(try dbAtAck.latestSyncCheckpoint()?.lastToken, "3132333435363738")

        // Simulate ATT write completion for 0x17 ACK so finishDrain & bgSuccess settle cleanly.
        band.completeQueuedCommandsForTesting()
        let bgSettled = waitUntil { bgOutcome != nil && !band.hasPendingRevisionEntriesForTesting }
        XCTAssertTrue(bgSettled)
        XCTAssertEqual(bgOutcome, true)
        XCTAssertTrue(waitUntil { band.durableRevisionFrameCounts == [17: 1, 20: 1, 26: 1] })

        // Verify relaunch hydration against the same SQLite store and device ID.
        let relaunched = BandLink(restoreIdentifier: nil, captureDirectory: capturesDir, archiveURL: archiveURL)
        relaunched.setPreferredBandIDForTesting("BAND-SUB64-A")
        relaunched.historyForegroundDidBecomeActive()
        XCTAssertTrue(waitUntil { relaunched.durableRevisionFrameCounts == [17: 1, 20: 1, 26: 1] })
        XCTAssertEqual(relaunched.passiveECG?.samples.count, 8)
        XCTAssertTrue(relaunched.nativeDeepTelemetry.hasAnyRecords)
    }

    func testBandLinkEmptyCompletionWaitsForRawFlushAndNeverTrimsHistory() throws {
        let defaults = UserDefaults.standard
        let completionKey = "strap.history.lastComplete.v1"
        let incompleteKey = "strap.history.incomplete.v1"
        let previousCompletionValue = defaults.object(forKey: completionKey)
        let previousIncompleteValue = defaults.object(forKey: incompleteKey)
        defer {
            defaults.set(previousCompletionValue, forKey: completionKey)
            defaults.set(previousIncompleteValue, forKey: incompleteKey)
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BandLinkEmpty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let band = BandLink(restoreIdentifier: nil, captureDirectory: directory,
                            archiveURL: directory.appendingPathComponent("history.json"))
        let previousCompletion = band.lastHistorySyncAt
        var backgroundResult: Bool?
        var completionCount = 0
        band.setBackgroundSyncCompletionForTesting {
            completionCount += 1
            backgroundResult = $0
        }
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalInnerForTesting(makeHistoryCompletionInner())
        band.feedHistoricalInnerForTesting(makeHistoryCompletionInner())

        XCTAssertNil(backgroundResult)
        XCTAssertEqual(band.lastHistorySyncAt, previousCompletion)
        XCTAssertEqual(band.historySyncPresentation, .validating)
        XCTAssertTrue(waitUntil { backgroundResult != nil })
        // Without connected hardware, correlated zero-backlog range evidence,
        // and a recent durable archive frontier, empty completion must NOT
        // confirm the archive as up to date.
        XCTAssertEqual(backgroundResult, false)
        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(band.lastHistorySyncAt, previousCompletion)
        XCTAssertFalse(band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue })
    }

    func testBandLinkRevisionPersistenceFailureWithholdsAckRetainsFramesAcrossNewDrainAndCommitsOnRetry() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("BandLinkRevFail-\(UUID().uuidString)")
        let capturesDir = tempDir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let archiveURL = tempDir.appendingPathComponent("history.json")
        let sqliteURL = archiveURL.deletingPathExtension().appendingPathExtension("sqlite")
        // Block SQLite opening by placing a directory at the SQLite file path.
        try FileManager.default.createDirectory(at: sqliteURL, withIntermediateDirectories: true)

        let band = BandLink(restoreIdentifier: nil, captureDirectory: capturesDir, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("BAND-FAIL-A")
        var bgOutcome: Bool?
        band.setBackgroundSyncCompletionForTesting { bgOutcome = $0 }
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.feedHistoricalInnerForTesting(makeHistoryStartInner())

        band.feedHistoricalInnerForTesting(makeR17HistoricalFrame(unix: 1_768_000_010, index: 1))
        band.feedHistoricalInnerForTesting(makeHistoricalFrame(version: 20, length: 2128, unix: 1_768_000_011, index: 2))
        band.feedHistoricalInnerForTesting(makeHistoryEndInner(expected: 2, tokenByte: 0x41))
        band.feedHistoricalInnerForTesting(makeHistoryCompletionInner())

        let failedSettled = waitUntil { bgOutcome != nil || !band.historySyncError.isNilOrEmpty }
        XCTAssertTrue(failedSettled)
        XCTAssertFalse(
            band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue },
            "Failed SQLite revision commit must NEVER emit destructive 0x17 hardware ACK"
        )
        XCTAssertNotEqual(bgOutcome, true)
        XCTAssertTrue(band.hasPendingRevisionEntriesForTesting, "Uncommitted revision frames must remain retained after SQLite failure")

        // Starting a fresh drain / capture file must NOT wipe retained uncommitted revision entries.
        band.beginAuthenticatedHistoricalDrainForTesting()
        XCTAssertTrue(band.hasPendingRevisionEntriesForTesting, "startCaptureFile must preserve uncommitted source-tagged revision entries")

        // Unblock SQLite and retry archive persistence.
        try FileManager.default.removeItem(at: sqliteURL)
        var retryDone = false
        var retryCompletions = 0
        band.retryArchivePersistenceForTesting {
            retryCompletions += 1
            retryDone = true
        }
        XCTAssertTrue(waitUntil { retryDone && !band.hasPendingRevisionEntriesForTesting })
        XCTAssertEqual(retryCompletions, 1)
        XCTAssertFalse(
            band.commandEmissionLogForTesting.contains { $0.opcode == BandCommand.historicalDataResult.rawValue },
            "Local retry after a new drain must not authorize trim of the failed burst"
        )

        let db = try HistoryDatabase(url: sqliteURL)
        let counts = try db.revisionEvidenceCounts(source: "BAND-FAIL-A")
        XCTAssertEqual(counts[17], 1)
        XCTAssertEqual(counts[20], 1)
    }

    func testBandLinkDeviceIsolationResetsTelemetryRejectsStaleHydrationAndRetriesAfterFailure() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("BandLinkDeviceIso-\(UUID().uuidString)")
        let capturesDir = tempDir.appendingPathComponent("captures", isDirectory: true)
        try FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let archiveURL = tempDir.appendingPathComponent("history.json")
        let sqliteURL = archiveURL.deletingPathExtension().appendingPathExtension("sqlite")

        // Part 1: Failure during initial hydration must NOT permanently suppress subsequent retries.
        try FileManager.default.createDirectory(at: sqliteURL, withIntermediateDirectories: true)
        let band = BandLink(restoreIdentifier: nil, captureDirectory: capturesDir, archiveURL: archiveURL)
        band.setPreferredBandIDForTesting("BAND-ISO-A")
        band.hydrateRevisionEvidenceIfNeeded()
        // Wait briefly for the async failed snapshot to return on main.
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        try FileManager.default.removeItem(at: sqliteURL)
        let db = try HistoryDatabase(url: sqliteURL)
        let legacyV20 = makeHistoricalFrame(version: 20, length: 2128, unix: 1_768_000_100, index: 1)
        let deviceAR17 = makeR17HistoricalFrame(unix: 1_768_000_200, index: 2)
        let deviceBV22 = makeHistoricalFrame(version: 22, length: 176, unix: 1_768_000_300, index: 3)
        try db.commitRevisionEvidence(source: "legacy-unattributed", frames: [legacyV20])
        try db.commitRevisionEvidence(source: "BAND-ISO-A", frames: [deviceAR17])
        try db.commitRevisionEvidence(source: "BAND-ISO-B", frames: [deviceBV22])

        // Calling hydrateRevisionEvidenceIfNeeded() again must retry and isolate strictly to BAND-ISO-A.
        band.hydrateRevisionEvidenceIfNeeded()
        XCTAssertTrue(waitUntil { band.durableRevisionFrameCounts == [17: 1] })
        XCTAssertEqual(band.passiveECG?.samples.count, 8)
        XCTAssertNil(band.durableRevisionFrameCounts[20], "Unattributed legacy V20 must never leak into BAND-ISO-A")
        XCTAssertNil(band.durableRevisionFrameCounts[22], "BAND-ISO-B V22 must never leak into BAND-ISO-A")

        // Part 2: Start async hydration for BAND-ISO-A and switch device to BAND-ISO-B before A returns.
        band.setPreferredBandIDForTesting("BAND-ISO-A")
        band.hydrateRevisionEvidenceIfNeeded()
        band.setPreferredBandIDForTesting("BAND-ISO-B")
        XCTAssertTrue(band.durableRevisionFrameCounts.isEmpty, "Switching preferred band must reset previous device counts")
        XCTAssertNil(band.passiveECG, "Switching preferred band must clear previous device passive ECG")
        XCTAssertTrue(band.completedOpticalBursts.isEmpty)
        XCTAssertFalse(band.nativeDeepTelemetry.hasAnyRecords)

        band.hydrateRevisionEvidenceIfNeeded()
        XCTAssertTrue(waitUntil { band.durableRevisionFrameCounts == [22: 1] })
        // Pump runloop once more to confirm any late BAND-ISO-A callback was rejected cleanly.
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(band.durableRevisionFrameCounts, [22: 1])
        XCTAssertNil(band.passiveECG)
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool {
        switch self {
        case .some(let value): return value.isEmpty
        case .none: return true
        }
    }
}
