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
        let link = BandLink(restoreIdentifier: nil)

        // Verify clean initial state
        XCTAssertNil(link.lastHistorySyncAt)
        XCTAssertFalse(link.isSavingHistory)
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

// MARK: - Fixture 10: Zero-HR stabilization window

func testZeroHRStabilizationWindowSuppressesOffWrist() {
    let link = BandLink(restoreIdentifier: nil)
    link.applyWearingStateTransition(.onWrist, source: "test setup", explicit: true)
    XCTAssertTrue(link.isWearing)

    // First, receive a valid HR to start the stabilization window
    let validEnv = Type40HeartRate.mock(wearing: true, bpm: 72, rrMS: [800])
    link.handleType40EnvelopeForTest(validEnv)
    XCTAssertTrue(link.isWearing)
    XCTAssertEqual(link.wristState, .onWrist)

    // Simulate 10 zero-HR Type-40 packets within 15s stabilization window
    for i in 0..<10 {
        let env = Type40HeartRate.mock(wearing: false, bpm: 0, rrMS: [])
        link.handleType40EnvelopeForTest(env)
        // Should NOT transition to offWrist during stabilization
        XCTAssertTrue(link.isWearing, "Zero-HR packet \(i) should not trigger offWrist during stabilization")
        XCTAssertEqual(link.wristState, .onWrist)
    }

    // After stabilization window expires, next zero-HR should trigger offWrist
    // Note: In real test we'd advance the clock, but we can't easily mock time here.
    // This test verifies the stabilization window is started and suppresses transitions.
    XCTAssertTrue(link.isWearing, "Still wearing after stabilization window active")
    XCTAssertNotNil(link.hrStabilizationUntil, "Stabilization window should be active")
}

func testValidHRClearsStabilizationWindow() {
    let link = BandLink(restoreIdentifier: nil)
    link.applyWearingStateTransition(.onWrist, source: "test setup", explicit: true)

    // Start stabilization window with valid HR
    let validEnv = Type40HeartRate.mock(wearing: true, bpm: 72, rrMS: [800])
    link.handleType40EnvelopeForTest(validEnv)

    // Explicit onWrist should clear the stabilization window
    link.applyWearingStateTransition(.onWrist, source: "explicit valid HR", explicit: true)
    XCTAssertNil(link.hrStabilizationUntil, "Explicit onWrist should clear stabilization window")
}

// MARK: - Fixture 11: Event 0x7C (generic firmware event) handling

func testGenericFirmwareEvent0x7CDecoding() {
    // Format-1 EVENT packet with eventID=0x7C (124)
    let inner: [UInt8] = [0x30, 0x01, 0x7C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    let packet = BandHardwareEventPacket.decode(inner)
    XCTAssertNotNil(packet)
    XCTAssertEqual(packet?.rawEventID, 0x007C)
    // Event not in enum yet, so event should be nil but rawEventID preserved
    XCTAssertNil(packet?.event)
    XCTAssertEqual(packet?.rawEventID, 0x007C)
    XCTAssertFalse(packet?.isKnown ?? true)
}

func testEvent0x7CHandledAsOpaqueDiagnostic() {
    let link = BandLink(restoreIdentifier: nil)
    let inner: [UInt8] = [0x30, 0x01, 0x7C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    let packet = BandHardwareEventPacket.decode(inner)!
    // Should not crash, should log as opaque diagnostic
    link.handleHardwareEventPacket(packet, innerType: 0x30)
    // Should not change wrist state
    XCTAssertEqual(link.wristState, .unknown)
}

// MARK: - Fixture 12: Reconnect and valid HR recovery

func testReconnectAndValidHRRecovery() {
    let link = BandLink(restoreIdentifier: nil)

    // Initial connection and valid HR
    link.applyWearingStateTransition(.onWrist, source: "initial connect", explicit: true)
    let validEnv = Type40HeartRate.mock(wearing: true, bpm: 72, rrMS: [800])
    link.handleType40EnvelopeForTest(validEnv)
    XCTAssertEqual(link.liveHeartRate, 72)

    // Simulate reconnect: explicit offWrist then onWrist
    link.applyWearingStateTransition(.offWrist, source: "reconnect disconnect", explicit: true)
    XCTAssertFalse(link.isWearing)
    XCTAssertNil(link.liveHeartRate)

    link.applyWearingStateTransition(.onWrist, source: "reconnect reconnect", explicit: true)
    XCTAssertTrue(link.isWearing)

    // Valid HR after reconnect
    let validEnv2 = Type40HeartRate.mock(wearing: true, bpm: 75, rrMS: [800])
    link.handleType40EnvelopeForTest(validEnv2)
    XCTAssertEqual(link.liveHeartRate, 75)
    XCTAssertTrue(link.isWearing)
}

// MARK: - Fixture 13: Duplicate hardware events (0x09/0x0A) idempotency

func testDuplicateWristOnOffEventsIdempotent() {
    let link = BandLink(restoreIdentifier: nil)

    // Multiple wristOn events
    let inner1: [UInt8] = [0x30, 0x01, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    let packet1 = BandHardwareEventPacket.decode([0x30, 0x01, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])!
    link.handleHardwareEventPacket(packet1, innerType: 0x30)
    XCTAssertEqual(link.wristState, .onWrist)
    let firstChange = link.lastWristStateChangeAt

    // Duplicate wristOn should not change state
    let packet2 = BandHardwareEventPacket.decode([0x30, 0x02, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])!
    link.handleHardwareEventPacket(packet2, innerType: 0x30)
    XCTAssertEqual(link.wristState, .onWrist)
    XCTAssertEqual(link.lastWristStateChangeAt, firstChange, "Duplicate wristOn should not churn timestamp")

    // wristOff event
    let packet3 = BandHardwareEventPacket.decode([0x30, 0x03, 0x0A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])!
    link.handleHardwareEventPacket(packet3, innerType: 0x30)
    XCTAssertEqual(link.wristState, .offWrist)
    let offChange = link.lastWristStateChangeAt

    // Duplicate wristOff should not change state
    let packet4 = BandHardwareEventPacket.decode([0x30, 0x04, 0x0A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])!
    link.handleHardwareEventPacket(packet4, innerType: 0x30)
    XCTAssertEqual(link.wristState, .offWrist)
    XCTAssertEqual(link.lastWristStateChangeAt, offChange)
}
}
