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

    func testTimestampedOffReplayCannotUndoType40WearConfirmationWithoutClock() throws {
        let link = BandLink(restoreIdentifier: nil)
        let off: [UInt8] = [0x30, 5, 0x0A, 0, 0x20, 0x20, 0x30, 0x5E, 0, 0, 0, 0]
        var distinctOff = off
        distinctOff[1] = 6
        distinctOff[4] = 0x21
        let first = try XCTUnwrap(BandHardwareEventPacket.decode(off))
        let second = try XCTUnwrap(BandHardwareEventPacket.decode(distinctOff))

        link.handleHardwareEventPacket(first, innerType: 0x30)
        XCTAssertEqual(link.wristState, .offWrist)
        link.handleType40Envelope(envelope(wearing: true, bpm: 75))
        XCTAssertEqual(link.wristState, .onWrist)
        link.handleHardwareEventPacket(first, innerType: 0x30)
        XCTAssertEqual(link.wristState, .onWrist, "exact replay cannot undo independent confirmation")
        XCTAssertEqual(link.liveHeartRate, 75)

        link.handleHardwareEventPacket(second, innerType: 0x30)
        XCTAssertEqual(link.wristState, .offWrist, "a genuinely distinct OFF still takes precedence")
        link.handleType40Envelope(envelope(wearing: true, bpm: 76))
        for replay in [first, second] {
            link.handleHardwareEventPacket(replay, innerType: 0x30)
            XCTAssertEqual(link.wristState, .onWrist)
            XCTAssertEqual(link.liveHeartRate, 76)
        }

        // An event lacking timestamp identity must remain conservative.
        let unidentifiableOff = event(0x0A)
        link.handleHardwareEventPacket(unidentifiableOff, innerType: 0x30)
        XCTAssertEqual(link.wristState, .offWrist)
        link.handleType40Envelope(envelope(wearing: true, bpm: 77))
        link.handleHardwareEventPacket(unidentifiableOff, innerType: 0x30)
        XCTAssertEqual(link.wristState, .offWrist)
    }

    func testWristReceiptWindowDoesNotCrossClockEraOrNewLink() throws {
        let raw: [UInt8] = [0x30, 5, 0x0A, 0, 0x20, 0x20, 0x30, 0x5E, 0, 0, 0, 0]
        let off = try XCTUnwrap(BandHardwareEventPacket.decode(raw))
        var fence = ExplicitOffEventFence()
        XCTAssertTrue(fence.admitWristReceipt(off))
        XCTAssertFalse(fence.admitWristReceipt(off))
        fence.invalidateClock(uptime: 10)
        XCTAssertTrue(fence.admitWristReceipt(off), "a new era must not suppress a real OFF")
        XCTAssertFalse(fence.admitWristReceipt(off))
        fence = ExplicitOffEventFence()
        XCTAssertTrue(fence.admitWristReceipt(off))
    }

    func testExplicitOffFenceRequiresAuthenticatedClockAndOrdersOppositeOpcodes() throws {
        typealias Scope = ExplicitOffEventFence.Scope
        let a = Scope(peer: UUID(), generation: 1, clockRevision: 0)
        let b = Scope(peer: UUID(), generation: 1, clockRevision: 0)
        let nextGeneration = Scope(peer: a.peer, generation: 2, clockRevision: 0)
        let nextClock = Scope(peer: a.peer, generation: 1, clockRevision: 1)
        let t: TimeInterval = 1000
        var f = ExplicitOffEventFence()
        func event(_ id: UInt8, unix: UInt32, sub: UInt16) throws -> BandHardwareEventPacket {
            var raw: [UInt8] = [0x30, 1, id, 0]
            for i in 0..<4 { raw.append(UInt8(truncatingIfNeeded: unix >> (8 * i))) }
            raw += [UInt8(truncatingIfNeeded: sub), UInt8(truncatingIfNeeded: sub >> 8), 0, 0]
            return try XCTUnwrap(BandHardwareEventPacket.decode(raw))
        }
        let off = try event(10, unix: 999, sub: 3)
        let equal = try event(9, unix: 999, sub: 3)
        let stale = try event(9, unix: 999, sub: 2)
        let newer = try event(9, unix: 999, sub: 4)
        XCTAssertNil(f.tick(off, scope: a, uptime: t))
        f.noteClock(scope: a, unix: 1000, uptime: t, plausible: true)
        let offTick = try XCTUnwrap(f.tick(off, scope: a, uptime: t))
        f.recordOff(scope: a, tick: offTick, uptime: t)
        for pkt in [equal, stale] {
            XCTAssertFalse(f.allowsOn(scope: a, tick: f.tick(pkt, scope: a, uptime: t)))
        }
        XCTAssertTrue(f.allowsOn(scope: a, tick: f.tick(newer, scope: a, uptime: t)))
        for other in [b, nextGeneration, nextClock] {
            XCTAssertNil(f.tick(newer, scope: other, uptime: t))
            XCTAssertFalse(f.allowsOn(scope: other, tick: offTick + 1))
        }
        for bad in [try event(9, unix: UInt32.max, sub: 0),
                    try event(9, unix: 999, sub: 32768), try event(9, unix: 0, sub: 0)] {
            XCTAssertFalse(f.allowsOn(scope: a, tick: f.tick(bad, scope: a, uptime: t)))
        }
        // Neither a wall-time jump nor malformed/future/replayed reset can
        // authorize contact or poison a later, genuinely comparable reset.
        let impossible = try event(9, unix: 1800, sub: 0)
        XCTAssertNil(f.tick(impossible, scope: a, uptime: t + 1))
        let era = f.epoch
        for marker in [try event(15, unix: UInt32.max, sub: 0), try event(16, unix: 1001, sub: 32768),
                       try event(13, unix: 998, sub: 0)] {
            f.observeClockMarker(marker, scope: a, uptime: t + 2)
        }
        XCTAssertEqual(f.epoch, era)
        XCTAssertFalse(f.allowsOn(scope: a, tick: offTick))
        let validReset = try event(16, unix: 1001, sub: 0)
        f.observeClockMarker(validReset, scope: a, uptime: t + 2)
        XCTAssertNotEqual(f.epoch, era)
        XCTAssertFalse(f.allowsOn(scope: a, tick: offTick + 1))
        // Unorderable OFF remains a caution. A new authenticated clock observation
        // must postdate that receipt before a later tick can count across eras.
        f.recordOff(scope: a, tick: nil, uptime: t)
        XCTAssertFalse(f.allowsOn(scope: a, tick: f.tick(newer, scope: a, uptime: t)))
        f.invalidateClock(uptime: t)
        f.noteClock(scope: a, unix: 1001, uptime: t + 1, plausible: false)
        XCTAssertFalse(f.allowsOn(scope: a, tick: offTick + 1))
        let anchorTime = t + 2
        let postOffRequest = try XCTUnwrap(f.currentOffRevision)
        let afterAnchor = try event(9, unix: 1003, sub: 0)
        let late = t + 4
        // A pre-OFF request returned late. Its response cannot establish ordering.
        f.noteClock(scope: a, unix: 1002, uptime: anchorTime, plausible: true)
        XCTAssertFalse(f.allowsOn(scope: a, tick: f.tick(afterAnchor, scope: a, uptime: late)))
        f.noteClock(scope: a, unix: 1002, uptime: anchorTime, plausible: true, requestedAfterOff: postOffRequest)
        let exactAnchor = try event(9, unix: 1002, sub: 0)
        XCTAssertFalse(f.allowsOn(scope: a, tick: f.tick(exactAnchor, scope: a, uptime: anchorTime)))
        XCTAssertTrue(f.allowsOn(scope: a, tick: f.tick(afterAnchor, scope: a, uptime: late)))
        // Another OFF while the request is in flight invalidates its witness.
        f.recordOff(scope: a, tick: nil, uptime: anchorTime)
        f.noteClock(scope: a, unix: 1003, uptime: late, plausible: true, requestedAfterOff: postOffRequest)
        let subsequent = try event(9, unix: 1004, sub: 0)
        XCTAssertFalse(f.allowsOn(scope: a, tick: f.tick(subsequent, scope: a, uptime: late + 2)))
    }

    func testExplicitOffFencePreservesCorrelatedClockFractionWithoutFutureTolerance() throws {
        let scope = ExplicitOffEventFence.Scope(peer: UUID(), generation: 1, clockRevision: 1)
        let other = ExplicitOffEventFence.Scope(peer: scope.peer, generation: 2, clockRevision: 1)
        let t: TimeInterval = 1000
        let unix: UInt32 = 1_800_000_000
        func event(_ id: UInt8, unix: UInt32, sub: UInt16) throws -> BandHardwareEventPacket {
            var raw: [UInt8] = [0x30, 1, id, 0]
            for i in 0..<4 { raw.append(UInt8(truncatingIfNeeded: unix >> (8 * i))) }
            raw += [UInt8(truncatingIfNeeded: sub), UInt8(truncatingIfNeeded: sub >> 8), 0, 0]
            return try XCTUnwrap(BandHardwareEventPacket.decode(raw))
        }

        var fence = ExplicitOffEventFence()
        fence.noteClock(scope: scope, unix: unix, subsecQ15: 24576, uptime: t, plausible: true)
        let off = try event(10, unix: unix, sub: 24576)
        let offTick = try XCTUnwrap(fence.tick(off, scope: scope, uptime: t))
        fence.recordOff(scope: scope, tick: offTick, uptime: t)
        let fresh = try event(9, unix: unix + 1, sub: 24576)
        XCTAssertTrue(fence.allowsOn(scope: scope, tick: fence.tick(fresh, scope: scope, uptime: t + 1.125)))
        let boundary = try event(9, unix: unix + 1, sub: 28672)
        let future = try event(9, unix: unix + 1, sub: 28673)
        XCTAssertNotNil(fence.tick(boundary, scope: scope, uptime: t + 1.125))
        XCTAssertNil(fence.tick(future, scope: scope, uptime: t + 1.125))
        XCTAssertFalse(fence.allowsOn(scope: scope, tick: offTick))
        XCTAssertNil(fence.tick(fresh, scope: other, uptime: t + 1.125))
        XCTAssertNil(fence.tick(fresh, scope: scope, uptime: t - 1))
        XCTAssertNil(fence.tick(try event(9, unix: unix + 1, sub: 32768), scope: scope, uptime: t + 1.125))

        let epoch = fence.epoch
        fence.observeClockMarker(try event(16, unix: unix, sub: 24575), scope: scope, uptime: t + 0.125)
        XCTAssertEqual(fence.epoch, epoch)
        fence.observeClockMarker(try event(16, unix: unix, sub: 24577), scope: scope, uptime: t + 0.125)
        XCTAssertNotEqual(fence.epoch, epoch)
        XCTAssertFalse(fence.allowsOn(scope: scope, tick: offTick + 1))

        fence.noteClock(scope: scope, unix: unix, subsecQ15: 32768, uptime: t, plausible: true)
        XCTAssertNil(fence.tick(fresh, scope: scope, uptime: t + 1.125))
        fence.noteClock(scope: scope, unix: unix, uptime: t, plausible: true)
        XCTAssertNil(fence.tick(fresh, scope: scope, uptime: t + 1.125))
        XCTAssertNotNil(fence.tick(try event(9, unix: unix + 1, sub: 0), scope: scope, uptime: t + 1.125))
    }

    #if DEBUG
    // Full production event and command-response handlers. Only the
    // authenticated scope/monotonic time and ATT completion are synthetic;
    // no real peripheral, history transfer or Type-40 confirmation.
    func testCompletedHistoryPreflightResetRequiresFreshCorrelatedContactClock() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = BandLink(restoreIdentifier: nil,
                            captureDirectory: root.appendingPathComponent("captures"),
                            archiveURL: root.appendingPathComponent("history.json"))
        let unix = UInt32(Date().timeIntervalSince1970) - 10
        link.configureContactClockFixtureForTesting(peer: UUID(), uptime: 1000)
        func clock(_ origin: UInt8, at time: UInt32, opcode: UInt8 = 0x0B,
                   result: UInt8 = 1, fraction: UInt16 = 0) -> [UInt8] {
            var inner: [UInt8] = [0x24, 1, opcode, origin, result]
            for i in 0..<4 { inner.append(UInt8(truncatingIfNeeded: time >> (8 * i))) }
            inner += [UInt8(truncatingIfNeeded: fraction), UInt8(truncatingIfNeeded: fraction >> 8)]
            return inner
        }
        func event(_ id: UInt8, at time: UInt32, sequence: UInt8, uptime: TimeInterval,
                   fraction: UInt16 = 0) throws {
            link.setContactClockFixtureUptimeForTesting(uptime)
            var raw: [UInt8] = [0x30, sequence, id, 0]
            for i in 0..<4 { raw.append(UInt8(truncatingIfNeeded: time >> (8 * i))) }
            raw += [UInt8(truncatingIfNeeded: fraction), UInt8(truncatingIfNeeded: fraction >> 8), 0, 0]
            link.handleHardwareEventPacket(try XCTUnwrap(BandHardwareEventPacket.decode(raw)), innerType: 0x30)
        }

        let initial = link.beginClockPreflightForTesting()
        link.feedClockCommandResponseForTesting(clock(initial, at: unix))
        link.completeClockPreflightWriteForTesting()
        XCTAssertEqual(link.clockPreflightLastOutcomeForTesting, "clock_preflight_confirmed")
        XCTAssertFalse(link.isClockPreflightPendingForTesting)
        XCTAssertEqual(link.wristState, .unknown, "a clock read is not wear evidence")
        try event(0x0A, at: unix + 1, sequence: 2, uptime: 1001.25)
        XCTAssertEqual(link.wristState, .offWrist)

        // A stale or impossible marker does not open a new clock exchange.
        try event(0x10, at: unix - 1, sequence: 3, uptime: 1001.25)
        XCTAssertNil(link.contactClockReanchorSequenceForTesting)
        try event(0x10, at: UInt32.max, sequence: 4, uptime: 1001.5)
        XCTAssertNil(link.contactClockReanchorSequenceForTesting)
        // The ordinary event receipt gate may have seen the future marker;
        // the independently qualified contact marker must still request a read.
        link.clearCommandEmissionLogForTesting()
        try event(0x10, at: unix + 2, sequence: 5, uptime: 1002)
        let fresh = try XCTUnwrap(link.contactClockReanchorSequenceForTesting)
        XCTAssertNotEqual(fresh, initial)
        try event(0x09, at: unix + 2, sequence: 6, uptime: 1002.1)
        XCTAssertEqual(link.wristState, .offWrist)

        link.feedClockCommandResponseForTesting(clock(initial, at: unix + 2))
        link.feedClockCommandResponseForTesting(clock(fresh, at: unix + 2, result: 2))
        link.feedClockCommandResponseForTesting(clock(fresh, at: unix + 2, opcode: 0x93))
        link.feedClockCommandResponseForTesting(clock(fresh, at: unix + 2), uuid: BandUUID.events)
        XCTAssertEqual(link.contactClockReanchorSequenceForTesting, fresh)
        link.feedClockCommandResponseForTesting(clock(fresh, at: unix + 2))
        try event(0x09, at: unix + 3, sequence: 7, uptime: 1003.1)
        XCTAssertEqual(link.wristState, .offWrist, "response alone must not reanchor")
        link.completeContactClockReanchorWriteForTesting()
        XCTAssertNil(link.contactClockReanchorSequenceForTesting)
        XCTAssertEqual(link.wristState, .offWrist, "a fresh clock is not ON evidence")
        try event(0x09, at: unix + 1, sequence: 8, uptime: 1004.25)
        try event(0x09, at: unix + 2, sequence: 9, uptime: 1004.25)
        try event(0x09, at: UInt32.max, sequence: 10, uptime: 1004.25)
        try event(0x09, at: unix + 3, sequence: 11, uptime: 1004.25, fraction: 32768)
        XCTAssertEqual(link.wristState, .offWrist)
        try event(0x09, at: unix + 3, sequence: 12, uptime: 1004.25)
        XCTAssertEqual(link.wristState, .onWrist)
        XCTAssertFalse(link.commandEmissionLogForTesting.contains {
            $0.opcode == BandCommand.sendHistoricalData.rawValue || $0.opcode == BandCommand.historicalDataResult.rawValue
        }, "contact-only recovery must not initiate history or ACK")
    }

    func testContactClockReanchorCannotOverruleAnOffReceivedDuringRead() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = BandLink(restoreIdentifier: nil,
                            captureDirectory: root.appendingPathComponent("captures"),
                            archiveURL: root.appendingPathComponent("history.json"))
        let unix = UInt32(Date().timeIntervalSince1970) - 10
        link.configureContactClockFixtureForTesting(peer: UUID(), uptime: 1000)
        func clock(_ origin: UInt8, at time: UInt32) -> [UInt8] {
            var inner: [UInt8] = [0x24, 1, 0x0B, origin, 1]
            for i in 0..<4 { inner.append(UInt8(truncatingIfNeeded: time >> (8 * i))) }
            return inner + [0, 0]
        }
        func event(_ id: UInt8, at time: UInt32, sequence: UInt8, uptime: TimeInterval) throws {
            link.setContactClockFixtureUptimeForTesting(uptime)
            var raw: [UInt8] = [0x30, sequence, id, 0]
            for i in 0..<4 { raw.append(UInt8(truncatingIfNeeded: time >> (8 * i))) }
            raw += [0, 0, 0, 0]
            link.handleHardwareEventPacket(try XCTUnwrap(BandHardwareEventPacket.decode(raw)), innerType: 0x30)
        }
        let initial = link.beginClockPreflightForTesting()
        link.completeClockPreflightWriteForTesting()
        link.feedClockCommandResponseForTesting(clock(initial, at: unix))
        XCTAssertEqual(link.clockPreflightLastOutcomeForTesting, "clock_preflight_confirmed")
        try event(0x0A, at: unix + 1, sequence: 2, uptime: 1001)
        try event(0x10, at: unix + 2, sequence: 3, uptime: 1002)
        let request = try XCTUnwrap(link.contactClockReanchorSequenceForTesting)
        link.completeContactClockReanchorWriteForTesting()
        try event(0x0A, at: unix + 3, sequence: 4, uptime: 1003)
        link.feedClockCommandResponseForTesting(clock(request, at: unix + 3))
        XCTAssertNil(link.contactClockReanchorSequenceForTesting)
        try event(0x09, at: unix + 4, sequence: 5, uptime: 1005)
        XCTAssertEqual(link.wristState, .offWrist, "request did not witness the later OFF")
        try event(0x10, at: unix + 2, sequence: 3, uptime: 1005)
        XCTAssertNil(link.contactClockReanchorSequenceForTesting, "no blind retry on replay")
    }
    func testClockPreflightStartedBeforeMarkerCannotBecomeNewContactWitness() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = BandLink(restoreIdentifier: nil,
                            captureDirectory: root.appendingPathComponent("captures"),
                            archiveURL: root.appendingPathComponent("history.json"))
        let unix = UInt32(Date().timeIntervalSince1970) - 10
        link.configureContactClockFixtureForTesting(peer: UUID(), uptime: 1000)
        func clock(_ origin: UInt8, at time: UInt32) -> [UInt8] {
            var inner: [UInt8] = [0x24, 1, 0x0B, origin, 1]
            for i in 0..<4 { inner.append(UInt8(truncatingIfNeeded: time >> (8 * i))) }
            return inner + [0, 0]
        }
        func event(_ id: UInt8, at time: UInt32, sequence: UInt8, uptime: TimeInterval) throws {
            link.setContactClockFixtureUptimeForTesting(uptime)
            var raw: [UInt8] = [0x30, sequence, id, 0]
            for i in 0..<4 { raw.append(UInt8(truncatingIfNeeded: time >> (8 * i))) }
            raw += [0, 0, 0, 0]
            link.handleHardwareEventPacket(try XCTUnwrap(BandHardwareEventPacket.decode(raw)), innerType: 0x30)
        }
        let initial = link.beginClockPreflightForTesting()
        link.completeClockPreflightWriteForTesting()
        link.feedClockCommandResponseForTesting(clock(initial, at: unix))
        try event(0x0A, at: unix + 1, sequence: 2, uptime: 1001)
        // Synthetic already-dispatched normal preflight, deliberately opened
        // before the accepted reset. Its reply must not serve the new era.
        let preReset = link.beginClockPreflightForTesting()
        link.completeClockPreflightWriteForTesting()
        try event(0x10, at: unix + 2, sequence: 3, uptime: 1002)
        XCTAssertNil(link.contactClockReanchorSequenceForTesting, "no competing exchange")
        link.feedClockCommandResponseForTesting(clock(preReset, at: unix + 2))
        let afterReset = try XCTUnwrap(link.contactClockReanchorSequenceForTesting)
        XCTAssertNotEqual(afterReset, preReset)
        try event(0x09, at: unix + 3, sequence: 4, uptime: 1003.25)
        XCTAssertEqual(link.wristState, .offWrist)
        link.completeContactClockReanchorWriteForTesting()
        link.feedClockCommandResponseForTesting(clock(afterReset, at: unix + 3))
        XCTAssertEqual(link.wristState, .offWrist)
        try event(0x09, at: unix + 4, sequence: 5, uptime: 1004.5)
        XCTAssertEqual(link.wristState, .onWrist)
    }
    func testContactClockReanchorDefersForHistoryPriorityAndExpiresLateEvidence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = BandLink(restoreIdentifier: nil,
                            captureDirectory: root.appendingPathComponent("captures"),
                            archiveURL: root.appendingPathComponent("history.json"))
        let unix = UInt32(Date().timeIntervalSince1970) - 10
        link.configureContactClockFixtureForTesting(peer: UUID(), uptime: 1000)
        func clock(_ origin: UInt8, at time: UInt32) -> [UInt8] {
            var inner: [UInt8] = [0x24, 1, 0x0B, origin, 1]
            for i in 0..<4 { inner.append(UInt8(truncatingIfNeeded: time >> (8 * i))) }
            return inner + [0, 0]
        }
        func event(_ id: UInt8, at time: UInt32, sequence: UInt8, uptime: TimeInterval) throws {
            link.setContactClockFixtureUptimeForTesting(uptime)
            var raw: [UInt8] = [0x30, sequence, id, 0]
            for i in 0..<4 { raw.append(UInt8(truncatingIfNeeded: time >> (8 * i))) }
            raw += [0, 0, 0, 0]
            link.handleHardwareEventPacket(try XCTUnwrap(BandHardwareEventPacket.decode(raw)), innerType: 0x30)
        }
        let initial = link.beginClockPreflightForTesting()
        link.completeClockPreflightWriteForTesting()
        link.feedClockCommandResponseForTesting(clock(initial, at: unix))
        try event(0x0A, at: unix + 1, sequence: 2, uptime: 1001)
        link.setContactClockFixtureForegroundIntentForTesting(true)
        try event(0x10, at: unix + 2, sequence: 3, uptime: 1002)
        XCTAssertNil(link.contactClockReanchorSequenceForTesting, "pending foreground has priority")
        link.servicePendingContactClockFixtureForTesting(simulateAutomaticHistoryDue: true)
        XCTAssertTrue(link.isSavingHistory)
        XCTAssertNil(link.contactClockReanchorSequenceForTesting)
        link.setContactClockFixtureForegroundIntentForTesting(false)
        link.servicePendingContactClockFixtureForTesting()
        XCTAssertNil(link.contactClockReanchorSequenceForTesting, "automatic persistence still owns the link")
        link.setContactClockFixtureSavingForTesting(false)

        // At the next safe idle edge, the single deferred attempt is admitted.
        link.setContactClockFixtureUptimeForTesting(1003)
        link.servicePendingContactClockFixtureForTesting()
        let sequence = try XCTUnwrap(link.contactClockReanchorSequenceForTesting)
        link.completeContactClockReanchorWriteForTesting()
        // Simulate a delayed main-queue timer: the evidence still expires by
        // monotonic elapsed time even if its deadline work item has not run.
        link.setContactClockFixtureUptimeForTesting(1005.501)
        link.feedClockCommandResponseForTesting(clock(sequence, at: unix + 5))
        XCTAssertNil(link.contactClockReanchorSequenceForTesting)
        try event(0x09, at: unix + 6, sequence: 4, uptime: 1007)
        XCTAssertEqual(link.wristState, .offWrist)
        link.servicePendingContactClockFixtureForTesting()
        XCTAssertNil(link.contactClockReanchorSequenceForTesting, "no automatic retry after timeout")
        XCTAssertFalse(link.commandEmissionLogForTesting.contains {
            $0.opcode == BandCommand.sendHistoricalData.rawValue || $0.opcode == BandCommand.historicalDataResult.rawValue
        })
    }
    #endif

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

        // 117 is diagnostic telemetry. A known status decodes; neither status is
        // an actuator command or a replacement for the live 07/08 charging edges.
        let chg255: [UInt8] = [0x30, 3, 117, 0x00, 0x11, 0x20, 0x30, 0x6B, 0x00, 0x00, 4, 0x00, 1, 255, 0, 0]
        let decoded255 = BandHardwareEventPacket.decode(chg255)
        XCTAssertEqual(decoded255?.envelopeComplete, true)
        XCTAssertEqual(decoded255?.isValidLiveMutation, false)
        XCTAssertNil(decoded255?.decodeDetail())
        link.simulatePuffinEventInnerForTesting(chg255)
        XCTAssertFalse(link.isCharging)

        let chg2: [UInt8] = [0x30, 4, 117, 0x00, 0x12, 0x20, 0x30, 0x6B, 0x00, 0x00, 4, 0x00, 1, 2, 0, 0]
        XCTAssertEqual(BandHardwareEventPacket.decode(chg2)?.decodeDetail(),
                       .chargerStatusChanged(chargerStatus: 2, charging: true))
        var chg0 = chg2
        chg0[4] = 0x14 // newer than chg2: this is not a duplicate suppression
        chg0[13] = 0
        var chg1 = chg2
        chg1[13] = 1
        XCTAssertEqual(BandHardwareEventPacket.decode(chg0)?.decodeDetail(),
                       .chargerStatusChanged(chargerStatus: 0, charging: false))
        XCTAssertEqual(BandHardwareEventPacket.decode(chg1)?.decodeDetail(),
                       .chargerStatusChanged(chargerStatus: 1, charging: true))
        let commandCount = link.commandEmissionLogForTesting.count
        link.simulatePuffinEventInnerForTesting(chg2)
        XCTAssertNil(link.observedChargingState)
        XCTAssertEqual(link.commandEmissionLogForTesting.count, commandCount)
        let chargingOn: [UInt8] = [0x30, 7, 0x07, 0, 0x13, 0x20, 0x30, 0x6B, 0, 0, 0, 0]
        link.simulatePuffinEventInnerForTesting(chargingOn)
        XCTAssertTrue(link.isCharging)
        link.simulatePuffinEventInnerForTesting(chg0)
        link.simulatePuffinEventInnerForTesting(chg255)
        XCTAssertTrue(link.isCharging)
        var chargingOff = chargingOn
        chargingOff[2] = 0x08
        link.simulatePuffinEventInnerForTesting(chargingOff)
        XCTAssertEqual(link.observedChargingState, false)

        // 4. Late / duplicate type-48 event with older timestamp is rejected after a newer one.
        let newerWristOff: [UInt8] = [0x30, 5, 0x0A, 0x00, 0x20, 0x20, 0x30, 0x5E, 0x00, 0x00, 0x00, 0x00]
        let staleWristOn: [UInt8] = [0x30, 6, 0x09, 0x00, 0x15, 0x20, 0x30, 0x5E, 0x00, 0x00, 0x00, 0x00]
        link.simulatePuffinEventInnerForTesting(newerWristOff)
        XCTAssertEqual(link.wristState, .offWrist)
        link.simulatePuffinEventInnerForTesting(staleWristOn)
        XCTAssertEqual(link.wristState, .offWrist)

        XCTAssertFalse(link.acceptsUnconfirmedWearHR)
        var sameTickOn = newerWristOff
        sameTickOn[2] = 9
        link.simulatePuffinEventInnerForTesting(sameTickOn)
        XCTAssertEqual(link.wristState, .offWrist)
        var futureOn = sameTickOn
        futureOn.replaceSubrange(4...7, with: [0xFE, 0xFF, 0xFF, 0xFF])
        link.simulatePuffinEventInnerForTesting(futureOn)
        XCTAssertEqual(link.wristState, .offWrist)
        var invalidQ15 = sameTickOn
        invalidQ15[9] = 128
        link.simulatePuffinEventInnerForTesting(invalidQ15)
        XCTAssertEqual(link.wristState, .offWrist)
        link.simulatePuffinEventInnerForTesting([0x09])
        XCTAssertEqual(link.wristState, .offWrist, "a legacy byte cannot override a timestamped OFF")
        // A cached preferred ID alone is not an authenticated connected peer.
        // This applies even if the guest packet claims a newer tick.
        sameTickOn[8] = 1
        link.simulatePuffinEventInnerForTesting(sameTickOn)
        XCTAssertEqual(link.wristState, .offWrist)
        // Existing independent, confirmed wearing evidence still restores contact;
        // no clock, command, forced history drain or synthetic ON is required.
        link.handleType40Envelope(envelope(wearing: true, bpm: 75))
        XCTAssertEqual(link.wristState, .onWrist)

        link.simulatePuffinEventInnerForTesting([0x0A])
        XCTAssertEqual(link.wristState, .offWrist)
        link.simulatePuffinEventInnerForTesting(sameTickOn)
        XCTAssertEqual(link.wristState, .offWrist, "an unorderable legacy OFF still needs fresh corroboration")
        link.handleType40Envelope(envelope(wearing: true, bpm: 76))
        XCTAssertEqual(link.wristState, .onWrist)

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
