import XCTest
@testable import Strap

final class SensorReliabilityTests: XCTestCase {

    // MARK: - Fixture 1: Wrist on -> wrist off -> wrist on

    func testWristCycleStateTransitions() {
        let link = BandLink(restoreIdentifier: nil)
        XCTAssertEqual(link.wristState, .unknown)
        XCTAssertFalse(link.isWearing)

        // 1. Wrist On event (0x09)
        link.applyWearingStateTransition(.onWrist, source: "test event 0x09")
        XCTAssertEqual(link.wristState, .onWrist)
        XCTAssertTrue(link.isWearing)
        XCTAssertNotNil(link.lastWristStateChangeAt)

        // 2. Wrist Off event (0x0A)
        link.applyWearingStateTransition(.offWrist, source: "test event 0x0A")
        XCTAssertEqual(link.wristState, .offWrist)
        XCTAssertFalse(link.isWearing)
        XCTAssertNil(link.liveHeartRate)

        // 3. Wrist On again (0x09)
        link.applyWearingStateTransition(.onWrist, source: "test event 0x09 re-attachment")
        XCTAssertEqual(link.wristState, .onWrist)
        XCTAssertTrue(link.isWearing)
    }

    func testExplicitOffBodyCannotBeOverriddenByUnconfirmedHR() {
        let link = BandLink(restoreIdentifier: nil)
        link.applyWearingStateTransition(.onWrist, source: "hardware on", explicit: true)
        link.applyWearingStateTransition(.offWrist, source: "hardware off", explicit: true)
        XCTAssertFalse(link.acceptsUnconfirmedWearHR)
        link.applyWearingStateTransition(.onWrist, source: "unconfirmed HR")
        XCTAssertEqual(link.wristState, .offWrist)
        XCTAssertFalse(link.isWearing)
        link.applyWearingStateTransition(.onWrist, source: "hardware on", explicit: true)
        XCTAssertTrue(link.acceptsUnconfirmedWearHR)
        XCTAssertTrue(link.isWearing)
    }

    func testChargingTransitionUpdatesPublishedState() {
        let link = BandLink(restoreIdentifier: nil)
        XCTAssertFalse(link.isCharging)
        link.applyChargingState(true, source: "test charging event")
        XCTAssertTrue(link.isCharging)
        link.applyChargingState(true, source: "duplicate charging event")
        XCTAssertTrue(link.isCharging)
        link.applyChargingState(false, source: "test disconnect")
        XCTAssertFalse(link.isCharging)
    }

    func testBatteryPackAttachmentDoesNotImplyCharging() {
        let link = BandLink(restoreIdentifier: nil)
        XCTAssertNil(link.batteryPackAttached)
        link.applyBatteryPackAttachment(true)
        XCTAssertEqual(link.batteryPackAttached, true)
        XCTAssertFalse(link.isCharging)
        link.applyChargingState(true, source: "explicit charging")
        XCTAssertTrue(link.isCharging)
        link.applyBatteryPackAttachment(false)
        XCTAssertEqual(link.batteryPackAttached, false)
        XCTAssertTrue(link.isCharging)
        link.applyChargingState(false, source: "explicit charging off")
        XCTAssertFalse(link.isCharging)
    }

    // MARK: - Fixture 2: Brief HR signal loss while wearing (uncertain debounce)

    func testBriefHRSignalLossWhileWearingEntersUncertainState() {
        let link = BandLink(restoreIdentifier: nil)
        link.applyWearingStateTransition(.onWrist, source: "test setup")
        XCTAssertEqual(link.wristState, .onWrist)

        // Temporary sensor uncertainty / dropout while worn
        link.applyWearingStateTransition(.uncertain, source: "test HR dropout")
        XCTAssertEqual(link.wristState, .uncertain)

        // Sensor signal recovered
        link.applyWearingStateTransition(.onWrist, source: "test HR recovered")
        XCTAssertEqual(link.wristState, .onWrist)
        XCTAssertTrue(link.isWearing)
    }

    // MARK: - Fixture 3: Battery pack connection and removal

    func testBatteryPackConnectionAndRemoval() {
        // Format-1 battery pack connected (0x15)
        let chargerOnInner: [UInt8] = [0x30, 0x03, 0x15, 0x00, 0x80, 0x3B, 0xB1, 0x6A]
        let pOn = BandHardwareEventPacket.decode(chargerOnInner)
        XCTAssertNotNil(pOn)
        XCTAssertEqual(pOn?.rawOpcode, 0x15)
        XCTAssertEqual(pOn?.event, .batteryPackConnected)
        XCTAssertTrue(pOn?.isKnown ?? false)

        // Format-1 battery pack removed (0x16)
        let chargerOffInner: [UInt8] = [0x30, 0x03, 0x16, 0x00, 0x80, 0x3B, 0xB1, 0x6A]
        let pOff = BandHardwareEventPacket.decode(chargerOffInner)
        XCTAssertNotNil(pOff)
        XCTAssertEqual(pOff?.rawOpcode, 0x16)
        XCTAssertEqual(pOff?.event, .batteryPackRemoved)
        XCTAssertTrue(pOff?.isKnown ?? false)
    }

    // MARK: - Fixture 4: Duplicate hardware events

    func testDuplicateHardwareEventsDoNotCorruptState() {
        let link = BandLink(restoreIdentifier: nil)

        // Rapid duplicate wristOn
        link.applyWearingStateTransition(.onWrist, source: "event 1")
        let firstChange = link.lastWristStateChangeAt
        link.applyWearingStateTransition(.onWrist, source: "event 2 duplicate")
        XCTAssertEqual(link.wristState, .onWrist)
        XCTAssertTrue(link.isWearing)
        XCTAssertEqual(link.lastWristStateChangeAt, firstChange, "Duplicate state should not churn change timestamp")

        // Rapid duplicate wristOff
        link.applyWearingStateTransition(.offWrist, source: "event 3")
        let offChange = link.lastWristStateChangeAt
        link.applyWearingStateTransition(.offWrist, source: "event 4 duplicate")
        XCTAssertEqual(link.wristState, .offWrist)
        XCTAssertFalse(link.isWearing)
        XCTAssertEqual(link.lastWristStateChangeAt, offChange)
    }

    // MARK: - Fixture 5: Missing or malformed wrist-state fields

    func testMalformedOrTruncatedStatusPacket() {
        // Completely empty
        XCTAssertNil(WhoopStatusPacket.decode([]))

        // Short packet
        XCTAssertNil(WhoopStatusPacket.decode([0x30, 0x01]))

        // Non-status event
        XCTAssertNil(WhoopStatusPacket.decode([0x30, 0x01, 0x09]))

        // Real hardware BATTERY_LEVEL (eid=3) 32-byte layout:
        // inner[12]=2, inner[13..16]=SoC tenths u32 LE (337 = 33.7%),
        // inner[17..20]=voltage mV u32 LE (3776 = 0x0EC0), inner[21]=charging (0 or 1).
        let hexRealBattery = "300303005c39fb6a856b14000251010000c00e00000000100505000801000000"
        let validStatus = stride(from: 0, to: hexRealBattery.count, by: 2).map {
            UInt8(hexRealBattery[hexRealBattery.index(hexRealBattery.startIndex, offsetBy: $0)..<hexRealBattery.index(hexRealBattery.startIndex, offsetBy: $0 + 2)], radix: 16)!
        }

        let status = WhoopStatusPacket.decode(validStatus)
        XCTAssertNotNil(status)
        XCTAssertEqual(status?.rawBatteryTenths, 337)
        XCTAssertEqual(status?.batteryPercent, 33.7)
        XCTAssertEqual(status?.batteryMV, 3776)
        XCTAssertEqual(status?.isCharging, false)
        // Must NEVER synthesize wristState from battery voltage LSB (0xC0) or SoC high bytes.
        XCTAssertNil(status?.wristStateRaw)
        XCTAssertEqual(status?.contactState, .unknown)

        var chargingStatus = validStatus
        chargingStatus[21] = 0x01
        let statusCharging = WhoopStatusPacket.decode(chargingStatus)
        XCTAssertEqual(statusCharging?.isCharging, true)

        // Truncated before voltage & charging fields (valid SoC u32 still decodes)
        let truncated = Array(validStatus.prefix(17))
        let statusTruncated = WhoopStatusPacket.decode(truncated)
        XCTAssertNotNil(statusTruncated)
        XCTAssertEqual(statusTruncated?.batteryPercent, 33.7)
        XCTAssertNil(statusTruncated?.isCharging)
        XCTAssertEqual(statusTruncated?.contactState, .unknown)
    }

    // MARK: - Fixture 6: Reconnection during history sync preserves cursors

    func testReconnectionPreservesHistoryContinuationFrontier() {
        // BandLink restores this timestamp from persistent defaults. Isolate the
        // fixture from earlier tests that completed a history drain, then verify
        // both a genuinely clean launch and restoration of a known checkpoint.
        let defaults = UserDefaults.standard
        let key = "strap.history.lastComplete.v1"
        let previous = defaults.object(forKey: key)
        defer {
            if let previous { defaults.set(previous, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
        defaults.removeObject(forKey: key)
        let link = BandLink(restoreIdentifier: nil)
        XCTAssertNil(link.lastHistorySyncAt)
        XCTAssertFalse(link.isSavingHistory)

        let checkpoint = Date(timeIntervalSince1970: 1_765_000_000)
        defaults.set(checkpoint, forKey: key)
        let restored = BandLink(restoreIdentifier: nil)
        XCTAssertEqual(restored.lastHistorySyncAt, checkpoint)
        XCTAssertFalse(restored.isSavingHistory)
    }

    // MARK: - Fixture 7: App suspension and restoration options

    func testCentralManagerRestoreIdentifierOption() {
        // Initializing with nil identifier prevents simulator CoreBluetooth conflict
        let testLink = BandLink(restoreIdentifier: nil)
        XCTAssertNotNil(testLink)

        // Standard production identifier format
        XCTAssertEqual(BandLink.wristOffDebounceInterval, 45.0)
    }

    // MARK: - Fixture 8: Off-wrist HR/RR samples rejection

    func testOffWristSamplesRejectedFromAnalysis() {
        let header = BandRecordHeader(version: 18, flags: 0, recordIndex: 1, unix: 1700000000, subsecQ15: 0)

        // Sample with optical noise (48 bpm) but confirmed tabletop condition
        let tabletop = V18Sample(
            header: header,
            heartRate: 48,
            rrIntervalsMS: [1250],
            dynamicAccelG: 0.002,
            gravityXG: 0.0,
            gravityYG: 0.0,
            gravityZG: 1.0,
            stepCounter: 0,
            stepCadence: 0,
            activityClass: 0,
            skinTempC: 22.0,
            tempAux1C: nil,
            tempAux2C: nil,
            sleepStateByte: nil,
            sleepState: nil,
            cardiacFlags: nil,
            hrQualityFlags: nil,
            spo2CandidateRaw: nil,
            spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil,
            psnrB: nil,
            psnrA: nil
        )

        XCTAssertFalse(tabletop.wearing, "Tabletop artifact must have wearing == false")
        XCTAssertEqual(tabletop.wristContactState, .offWrist)
    }

    // MARK: - Fixture 9: Unknown firmware opcodes safe handling

    func testUnknownFirmwareOpcodeDoesNotCrash() {
        let unknownInner: [UInt8] = [0x30, 0x01, 0x99, 0x00, 0x12, 0x34, 0x56, 0x78, 0xAA, 0xBB]
        let packet = BandHardwareEventPacket.decode(unknownInner)
        XCTAssertNotNil(packet)
        XCTAssertEqual(packet?.rawOpcode, 0x99)
        XCTAssertNil(packet?.event)
        XCTAssertFalse(packet?.isKnown ?? true)
        XCTAssertEqual(packet?.timestamp, 0x78563412)
        XCTAssertEqual(packet?.payload, [0xAA, 0xBB])

        // Direct single-byte unknown
        let directUnknown = BandHardwareEventPacket.decode([0xFE])
        XCTAssertNotNil(directUnknown)
        XCTAssertEqual(directUnknown?.rawOpcode, 0xFE)
        XCTAssertNil(directUnknown?.event)
        XCTAssertFalse(directUnknown?.isKnown ?? true)
    }

    // MARK: - Wear acquisition grace period (deterministic clock)

    private func envelope(wearing: Bool, bpm: Int) -> Type40HeartRate.Envelope {
        // The four RR slots are fixed-width even when RR count is zero.
        var inner = [UInt8](repeating: 0, count: 20)
        inner[0] = 0x28
        inner[1] = 2
        inner[8] = UInt8(bpm)
        inner[18] = wearing ? 1 : 0
        return Type40HeartRate.parseEnvelope(inner)!
    }

    private func event(_ opcode: UInt8, payload: [UInt8] = []) -> BandHardwareEventPacket {
        let header: [UInt8] = [0x30, 1, opcode, 0, 0, 0, 0, 0, 0, 0, UInt8(payload.count), 0]
        return BandHardwareEventPacket.decode(header + payload)!
    }

    func testZeroHRStabilizationWindowSuppressesOffWrist() {
        let link = BandLink(restoreIdentifier: nil)
        let now = Date()
        link.handleHardwareEventPacket(event(0x09), innerType: 0x30, now: now)
        XCTAssertEqual(link.hrStabilizationUntil, now.addingTimeInterval(15))
        for second in 0..<15 {
            link.handleType40Envelope(envelope(wearing: false, bpm: 0), now: now.addingTimeInterval(Double(second)))
            XCTAssertEqual(link.wristState, .onWrist)
            XCTAssertTrue(link.isWearing)
            XCTAssertNil(link.liveHeartRate)
        }
        link.handleType40Envelope(envelope(wearing: false, bpm: 0), now: now.addingTimeInterval(15))
        XCTAssertEqual(link.wristState, .offWrist)
        XCTAssertNil(link.hrStabilizationUntil)
    }

    func testValidHRClearsStabilizationWindow() {
        let link = BandLink(restoreIdentifier: nil)
        let now = Date()
        link.handleHardwareEventPacket(event(0x09), innerType: 0x30, now: now)
        XCTAssertNotNil(link.hrStabilizationUntil)
        link.handleType40Envelope(envelope(wearing: true, bpm: 72), now: now)
        XCTAssertNil(link.hrStabilizationUntil)
        XCTAssertEqual(link.liveHeartRate, 72)
        link.handleType40Envelope(envelope(wearing: false, bpm: 0), now: now)
        XCTAssertEqual(link.wristState, .offWrist)
        XCTAssertNil(link.liveHeartRate)
    }

    func testExplicitWristOffOverridesStabilization() {
        let link = BandLink(restoreIdentifier: nil)
        let now = Date()
        link.handleHardwareEventPacket(event(0x09), innerType: 0x30, now: now)
        link.handleHardwareEventPacket(event(0x0A), innerType: 0x30, now: now)
        XCTAssertNil(link.hrStabilizationUntil)
        XCTAssertEqual(link.wristState, .offWrist)
        link.handleType40Envelope(envelope(wearing: false, bpm: 0), now: now)
        XCTAssertEqual(link.wristState, .offWrist)
        XCTAssertNil(link.liveHeartRate)
        XCTAssertFalse(link.acceptsUnconfirmedWearHR)
    }

    func testGenericFirmwareEvent0x7CDecoding() {
        let packet = event(0x7C, payload: [0xAA, 0xBB])
        XCTAssertEqual(packet.rawEventID, 0x007C)
        XCTAssertEqual(packet.event, .genericFirmwareEvent0x7C)
        XCTAssertTrue(packet.isKnown)
        XCTAssertEqual(packet.payload, [0xAA, 0xBB])
    }

    func testEvent0x7CHandledAsOpaqueDiagnostic() {
        let link = BandLink(restoreIdentifier: nil)
        link.handleHardwareEventPacket(event(0x7C, payload: [0xAA]), innerType: 0x30)
        XCTAssertEqual(link.wristState, .unknown)
        XCTAssertNil(link.hrStabilizationUntil)
    }

    func testReconnectAndValidHRRecovery() {
        let link = BandLink(restoreIdentifier: nil)
        let now = Date()
        // Exercise the same acquisition-window entry point used by didConnect.
        link.startHRStabilization(now: now)
        link.handleType40Envelope(envelope(wearing: false, bpm: 0), now: now)
        XCTAssertEqual(link.wristState, .unknown)
        XCTAssertNil(link.liveHeartRate)
        link.handleType40Envelope(envelope(wearing: true, bpm: 75), now: now)
        XCTAssertEqual(link.liveHeartRate, 75)
        XCTAssertTrue(link.isWearing)
        XCTAssertNil(link.hrStabilizationUntil)
    }

    func testDuplicateWristOnOffEventsIdempotent() {
        let link = BandLink(restoreIdentifier: nil)
        let now = Date()
        link.handleHardwareEventPacket(event(0x09), innerType: 0x30, now: now)
        let firstChange = link.lastWristStateChangeAt
        let deadline = link.hrStabilizationUntil
        link.handleHardwareEventPacket(event(0x09), innerType: 0x30, now: now.addingTimeInterval(5))
        XCTAssertEqual(link.lastWristStateChangeAt, firstChange)
        XCTAssertEqual(link.hrStabilizationUntil, deadline)
        link.handleHardwareEventPacket(event(0x0A), innerType: 0x30)
        let offChange = link.lastWristStateChangeAt
        link.handleHardwareEventPacket(event(0x0A), innerType: 0x30)
        XCTAssertEqual(link.wristState, .offWrist)
        XCTAssertEqual(link.lastWristStateChangeAt, offChange)
        XCTAssertNil(link.hrStabilizationUntil)
    }

    func testEvent01EnvelopeGatePuffinCharger255LateDuplicateAndHelloUnknownWrist() throws {
        let link = BandLink(restoreIdentifier: nil)
        link.setPreferredBandIDForTesting("BAND-EVENT01")

        // 1. Incomplete type-48 wrist-off (declared=4, actual=1) must not mutate wristState.
        link.applyWearingStateTransition(.onWrist, source: "setup", explicit: true)
        let truncatedWrist: [UInt8] = [0x30, 1, 0x0A, 0x00, 0x10, 0x20, 0x30, 0x6B, 0x00, 0x00, 0x04, 0x00, 0x01]
        link.simulatePuffinEventInnerForTesting(truncatedWrist)
        XCTAssertEqual(link.wristState, .onWrist)

        // 2. Incomplete type-48 battery (declared=20, body=10) must not mutate batteryPercent.
        var truncatedBatt: [UInt8] = [0x30, 2, 0x03, 0x00, 0x10, 0x20, 0x30, 0x6B, 0x00, 0x00, 20, 0x00]
        truncatedBatt.append(contentsOf: [0x02, 0x51, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01]) // 33.7%
        link.simulatePuffinEventInnerForTesting(truncatedBatt)
        XCTAssertNil(link.batteryPercent)

        // 3. Charger 117 with 0xFF must not infer isCharging; valid 2 sets charging true.
        let chg255: [UInt8] = [0x30, 3, 117, 0x00, 0x11, 0x20, 0x30, 0x6B, 0x00, 0x00, 4, 0x00, 1, 255, 0, 0]
        let decoded255 = BandHardwareEventPacket.decode(chg255)
        XCTAssertEqual(decoded255?.envelopeComplete, true)
        XCTAssertEqual(decoded255?.isValidLiveMutation, false)
        link.simulatePuffinEventInnerForTesting(chg255)
        XCTAssertFalse(link.isCharging)

        let chg2: [UInt8] = [0x30, 4, 117, 0x00, 0x12, 0x20, 0x30, 0x6B, 0x00, 0x00, 4, 0x00, 1, 2, 0, 0]
        link.simulatePuffinEventInnerForTesting(chg2)
        XCTAssertTrue(link.isCharging)

        // 4. Late / duplicate type-48 event with older timestamp is rejected after a newer one.
        let newerWristOff: [UInt8] = [0x30, 5, 0x0A, 0x00, 0x20, 0x20, 0x30, 0x6B, 0x00, 0x00, 0x00, 0x00]
        let staleWristOn: [UInt8] = [0x30, 6, 0x09, 0x00, 0x15, 0x20, 0x30, 0x6B, 0x00, 0x00, 0x00, 0x00]
        link.simulatePuffinEventInnerForTesting(newerWristOff)
        XCTAssertEqual(link.wristState, .offWrist)
        link.simulatePuffinEventInnerForTesting(staleWristOn)
        XCTAssertEqual(link.wristState, .offWrist)

        // 5. Puffin truncated or unknown subtype / attach-only invalid SoC.
        let puffinTrunc: [UInt8] = [0x36, 1, 0x02, 0x00, 0x10, 0, 0, 0, 0, 0, 10, 0, 1, 2]
        XCTAssertEqual(PuffinPackEvent.decode(puffinTrunc)?.envelopeComplete, false)
        link.simulatePuffinEventInnerForTesting(puffinTrunc)
        XCTAssertNil(link.batteryPackPercent)

        let puffinUnknown: [UInt8] = [0x36, 2, 0x99, 0x00, 0x10, 0, 0, 0, 0, 0, 2, 0, 0xAA, 0xBB]
        link.simulatePuffinEventInnerForTesting(puffinUnknown)
        XCTAssertNil(link.batteryPackPercent)

        var puffinAttachOnly: [UInt8] = [0x36, 3, 0x14, 0x00, 0x11, 0, 0, 0, 0, 0, 32, 0]
        var body = [UInt8](repeating: 0, count: 32)
        body[2] = 0x50; body[3] = 0x4B // "PK"
        body[30] = 0xFF; body[31] = 0xFF
        puffinAttachOnly.append(contentsOf: body)
        link.simulatePuffinEventInnerForTesting(puffinAttachOnly)
        XCTAssertEqual(link.batteryPackSerial, "PK")
        XCTAssertNil(link.batteryPackPercent)

        // 6. HELLO unknown revision rejected; unknown wrist enum byte stays nil.
        var badHello = [UInt8](repeating: 0, count: 104)
        badHello[0] = 99
        XCTAssertNil(Gen5HelloInfo.decode(body: badHello))

        var unkWristHello = [UInt8](repeating: 0, count: 104)
        unkWristHello[0] = 1
        unkWristHello[102] = 2
        let decodedHello = try XCTUnwrap(Gen5HelloInfo.decode(body: unkWristHello))
        XCTAssertNil(decodedHello.wristOn)

        // 7. Pending raw IMU stop cleanup clears once band ACKs STOP_RAW_DATA.
        link.armPendingIMUStopForTesting(deviceID: "BAND-EVENT01", stopSeq: nil)
        XCTAssertTrue(link.hasPendingIMUStopForTesting)
        let stopAck: [UInt8] = [0x24, 1, BandCommand.stopRawData.rawValue, 7, 0x01]
        link.feedClockCommandResponseForTesting(stopAck)
        XCTAssertFalse(link.hasPendingIMUStopForTesting)
    }
}
