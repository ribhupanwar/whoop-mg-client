import XCTest
@testable import Strap

final class WakeAlarmTests: XCTestCase {

    override func tearDown() {
        super.tearDown()
        WakeAlarm.isEnabled = false
        WakeAlarm.bandConfirmedEpoch = nil
    }

    func testUpgradePreservesExistingWakeTimeAndNeverOverwritesNewPreference() throws {
        let name = "WakeAlarmTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        WakeAlarm.restoreWakeTimeIfNeeded(6 * 60 + 40, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "strap.wake.alarm.minutes.v1"), 400)
        WakeAlarm.restoreWakeTimeIfNeeded(7 * 60, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: "strap.wake.alarm.minutes.v1"), 400)
        XCTAssertNil(defaults.object(forKey: "strap.wake.alarm.enabled.v1"))
    }

    func testDefaultScheduleHasSevenDaysWithWakeMinutes() {
        WakeAlarm.wakeMinutes = 7 * 60 + 30 // 7:30 AM
        let defaultSched = WakeAlarm.defaultSchedule
        XCTAssertEqual(defaultSched.count, 7)
        for (idx, entry) in defaultSched.enumerated() {
            XCTAssertEqual(entry.weekday, idx + 1)
            XCTAssertTrue(entry.isEnabled)
            XCTAssertEqual(entry.wakeMinutes, 450)
            XCTAssertFalse(entry.weekdayName.isEmpty)
            XCTAssertFalse(entry.weekdayShort.isEmpty)
        }
    }

    func testUpdateScheduleUpdatesSpecificDay() {
        let sched = WakeAlarm.defaultSchedule
        WakeAlarm.schedule = sched

        // Update Wednesday (weekday 4) to 06:15 (375 mins)
        WakeAlarm.updateSchedule(weekday: 4, isEnabled: true, wakeMinutes: 375)
        let updated = WakeAlarm.schedule
        let wednesday = updated.first(where: { $0.weekday == 4 })
        XCTAssertNotNil(wednesday)
        XCTAssertEqual(wednesday?.wakeMinutes, 375)
        XCTAssertEqual(wednesday?.isEnabled, true)

        // Disable Sunday (weekday 1)
        WakeAlarm.updateSchedule(weekday: 1, isEnabled: false, wakeMinutes: 450)
        let reloaded = WakeAlarm.schedule
        let sunday = reloaded.first(where: { $0.weekday == 1 })
        XCTAssertEqual(sunday?.isEnabled, false)
    }

    func testNextWakeDateComputesCorrectUpcomingDate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!

        // Create a fixed reference date: Wednesday 2026-11-18 10:00:00 UTC
        let components = DateComponents(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 0)
        let now = try XCTUnwrap(calendar.date(from: components))

        // Set up schedule where Wednesday is 7:00 AM (already past), Thursday is 6:45 AM (upcoming tomorrow)
        WakeAlarm.isEnabled = true
        var schedule: [DayAlarmSchedule] = []
        for d in 1...7 {
            // Thursday is day 5 in gregorian (Sun=1, Mon=2, Tue=3, Wed=4, Thu=5, Fri=6, Sat=7)
            schedule.append(DayAlarmSchedule(weekday: d, isEnabled: true, wakeMinutes: d == 5 ? (6 * 60 + 45) : (7 * 60)))
        }
        WakeAlarm.schedule = schedule

        let next = try XCTUnwrap(WakeAlarm.nextWakeDate(after: now, calendar: calendar))
        let nextComp = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: next)
        XCTAssertEqual(nextComp.year, 2026)
        XCTAssertEqual(nextComp.month, 11)
        XCTAssertEqual(nextComp.day, 19) // Thursday
        XCTAssertEqual(nextComp.weekday, 5)
        XCTAssertEqual(nextComp.hour, 6)
        XCTAssertEqual(nextComp.minute, 45)
    }

    func testNextWakeDateReturnsNilWhenAlarmIsDisabled() {
        WakeAlarm.isEnabled = false
        XCTAssertNil(WakeAlarm.nextWakeDate())
    }

    func testBandLatchingConfirmationAndClearOnDisable() {
        let now = Date()
        WakeAlarm.isEnabled = true
        WakeAlarm.bandConfirmedEpoch = Int(now.timeIntervalSince1970)

        // Exact match is confirmed
        XCTAssertTrue(WakeAlarm.isBandConfirmed(for: now))

        // Within 60 seconds tolerance is confirmed
        let driftedDate = now.addingTimeInterval(35)
        XCTAssertTrue(WakeAlarm.isBandConfirmed(for: driftedDate))

        // Beyond 60 seconds is NOT confirmed
        let distantDate = now.addingTimeInterval(120)
        XCTAssertFalse(WakeAlarm.isBandConfirmed(for: distantDate))

        // Disabling alarm clears the band confirmation epoch
        WakeAlarm.isEnabled = false
        XCTAssertNil(WakeAlarm.bandConfirmedEpoch)
        XCTAssertFalse(WakeAlarm.isBandConfirmed(for: now))
    }

    func testAlarmConfirmationBindsToDeviceGenerationAndReconcilesGetAlarmResponse() throws {
        let prevEpoch = WakeAlarm.bandConfirmedEpoch
        defer { WakeAlarm.bandConfirmedEpoch = prevEpoch }

        let targetEpoch = 1_800_100_000
        WakeAlarm.confirmBandAlarm(deviceID: "band-A", generation: 1, epoch: targetEpoch)
        XCTAssertEqual(WakeAlarm.bandConfirmedEpoch, targetEpoch)
        XCTAssertEqual(WakeAlarm.bandConfirmedDeviceID, "band-A")
        XCTAssertEqual(WakeAlarm.bandConfirmedGeneration, 1)

        // Switching to another band clears stale alarm confirmation immediately
        WakeAlarm.clearBandConfirmationIfDeviceChanged(currentDeviceID: "band-B")
        XCTAssertNil(WakeAlarm.bandConfirmedEpoch)
        XCTAssertNil(WakeAlarm.bandConfirmedDeviceID)

        // Candidate 0x43 fixture decoding must not expose a sendable command.
        XCTAssertNil(BandCommand(rawValue: 0x43))
        // Armed vs disabled decoding (synthetic responses only).
        var armedFrame: [UInt8] = [0x24, 1, 0x43, 1, 0x01, 4, 1, 1]
        for shift in stride(from: 0, to: 32, by: 8) {
            armedFrame.append(UInt8(truncatingIfNeeded: UInt32(targetEpoch) >> shift))
        }
        let parsedArmed = try XCTUnwrap(Gen5AlarmTimeResponse.decodeFromCommandResponse(armedFrame))
        XCTAssertTrue(parsedArmed.isArmed)
        XCTAssertEqual(parsedArmed.epochSeconds, targetEpoch)
        var wrongOpcode = armedFrame
        wrongOpcode[2] = 0x44
        XCTAssertNil(Gen5AlarmTimeResponse.decodeFromCommandResponse(wrongOpcode))

        let disabledFrame: [UInt8] = [0x24, 2, 0x43, 2, 0x01, 1, 0]
        let parsedDisabled = try XCTUnwrap(Gen5AlarmTimeResponse.decodeFromCommandResponse(disabledFrame))
        XCTAssertFalse(parsedDisabled.isArmed)
        XCTAssertNil(parsedDisabled.epochSeconds)

        // Failed result code does not decode as confirmed
        let failedFrame: [UInt8] = [0x24, 3, 0x43, 3, 0x05, 4, 1, 1, 0, 0, 0, 0]
        XCTAssertNil(Gen5AlarmTimeResponse.decodeFromCommandResponse(failedFrame))
    }

    func testAlarm01RequiresFirmwareConfirmationAndRejectsMismatchFailureAndTimeout() {
        let prevEpoch = WakeAlarm.bandConfirmedEpoch
        defer { WakeAlarm.bandConfirmedEpoch = prevEpoch }

        let link = BandLink(restoreIdentifier: nil)
        let targetEpoch = 1_800_200_000

        // 1. ATT write completion alone leaves bandConfirmedEpoch nil until firmware confirms.
        WakeAlarm.bandConfirmedEpoch = nil
        link.armPendingAlarmForTesting(
            deviceID: "band-A",
            opcode: BandHaptics.alarmOpcode,
            targetEpoch: targetEpoch,
            seq: 11,
            simulateATTWriteCompleted: true
        )
        XCTAssertNil(WakeAlarm.bandConfirmedEpoch)

        // 2. Wrong sequence response must be ignored.
        let wrongSeqResp: [UInt8] = [0x24, 1, BandHaptics.alarmOpcode, 99, 0x01]
        link.feedClockCommandResponseForTesting(wrongSeqResp)
        XCTAssertNil(WakeAlarm.bandConfirmedEpoch)

        // 3. Matching sequence negative response leaves alarm unconfirmed.
        let rejectedResp: [UInt8] = [0x24, 2, BandHaptics.alarmOpcode, 11, 0x05]
        link.feedClockCommandResponseForTesting(rejectedResp)
        XCTAssertNil(WakeAlarm.bandConfirmedEpoch)

        // 4. Matching sequence positive firmware response confirms device + epoch.
        link.armPendingAlarmForTesting(
            deviceID: "band-A",
            opcode: BandHaptics.alarmOpcode,
            targetEpoch: targetEpoch,
            seq: 12,
            simulateATTWriteCompleted: true
        )
        let okResp: [UInt8] = [0x24, 3, BandHaptics.alarmOpcode, 12, 0x01]
        link.feedClockCommandResponseForTesting(okResp)
        XCTAssertEqual(WakeAlarm.bandConfirmedEpoch, targetEpoch)
        XCTAssertEqual(WakeAlarm.bandConfirmedDeviceID, "band-A")

        // 5. Silent timeout after ATT write clears pending confirmation and fallback phone alert remains active.
        link.armPendingAlarmForTesting(
            deviceID: "band-A",
            opcode: BandHaptics.alarmOpcode,
            targetEpoch: targetEpoch + 3600,
            seq: 13,
            simulateATTWriteCompleted: true
        )
        link.expireAlarmConfirmationTimeoutForTesting(deviceID: "band-A")
        XCTAssertNil(WakeAlarm.bandConfirmedEpoch)
    }

    func testUnverifiedReadbackCannotConsumeSetOrDisableOrMintCurrentAcknowledgement() throws {
        // Use isolated local storage and preserve all affected test defaults.
        let keys = ["strap.wake.alarm.enabled.v1", "strap.wake.alarm.oneTimeUnix.v1",
                    "strap.wake.alarm.bandConfirmedEpoch.v1", "strap.wake.alarm.bandConfirmedDevice.v1",
                    "strap.wake.alarm.bandConfirmedGen.v1"]
        let defaults = UserDefaults.standard
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let link = BandLink(restoreIdentifier: nil, captureDirectory: directory,
                            archiveURL: directory.appendingPathComponent("history.sqlite"))
        link.setPreferredBandIDForTesting("alarm-band-A")
        link.setConnectedReadyForLeaseTesting(true)
        let epoch = Int(Date().timeIntervalSince1970) + 3600
        let date = Date(timeIntervalSince1970: TimeInterval(epoch))
        defaults.set(false, forKey: "strap.wake.alarm.enabled.v1")
        defaults.set(epoch, forKey: "strap.wake.alarm.oneTimeUnix.v1")

        // Even identical saved legacy provenance must not create a live badge.
        WakeAlarm.confirmBandAlarm(deviceID: "alarm-band-A", generation: link.connectionGeneration, epoch: epoch)
        XCTAssertEqual(WakeAlarm.bandConfirmedEpoch, epoch)
        XCTAssertNil(link.currentBandAlarmAcknowledgedEpoch)
        XCTAssertFalse(link.isCurrentBandAlarmAcknowledged(for: date))

        // Every response here is synthetic and fed into the response handler;
        // 0x43 must not be an emitted command or consume an actual SET exchange.
        XCTAssertNil(BandCommand(rawValue: 0x43))
        let different = UInt32(epoch + 120)
        var queryArmed: [UInt8] = [0x24, 1, 0x43, 12, 0x01, 4, 1, 1]
        for shift in stride(from: 0, to: 32, by: 8) {
            queryArmed.append(UInt8(truncatingIfNeeded: different >> shift))
        }
        let queryDisabled: [UInt8] = [0x24, 2, 0x43, 12, 0x01, 1, 0]
        let queryFailure: [UInt8] = [0x24, 3, 0x43, 12, 0x05]
        let queryPending: [UInt8] = [0x24, 4, 0x43, 12, 0x02]
        let success: [UInt8] = [0x24, 5, BandHaptics.alarmOpcode, 12, 0x01]

        // A stale-generation SET is not accepted even with its exact sequence.
        link.armPendingAlarmForTesting(deviceID: "alarm-band-A", opcode: BandHaptics.alarmOpcode,
                                      targetEpoch: epoch, seq: 12,
                                      pendingGeneration: link.connectionGeneration &- 1)
        link.receiveCommandResponseFrameForTesting(success)
        XCTAssertTrue(link.isAlarmAwaitingConfirmationForTesting)
        XCTAssertEqual(WakeAlarm.bandConfirmedEpoch, epoch)
        XCTAssertNil(link.currentBandAlarmAcknowledgedEpoch)

        // A legacy accepted transport response outside an authenticated link
        // must not mint a presentation receipt that becomes current later.
        link.setConnectedReadyForLeaseTesting(false)
        link.armPendingAlarmForTesting(deviceID: "alarm-band-A", opcode: BandHaptics.alarmOpcode,
                                      targetEpoch: epoch, seq: 12)
        link.receiveCommandResponseFrameForTesting(success)
        link.setConnectedReadyForLeaseTesting(true)
        XCTAssertEqual(WakeAlarm.bandConfirmedEpoch, epoch)
        XCTAssertNil(link.currentBandAlarmAcknowledgedEpoch)

        link.armPendingAlarmForTesting(deviceID: "alarm-band-A", opcode: BandHaptics.alarmOpcode,
                                      targetEpoch: epoch, seq: 12)
        link.clearCommandEmissionLogForTesting()
        for frame in [queryArmed, queryDisabled, queryFailure, queryPending] {
            link.receiveCommandResponseFrameForTesting(frame)
            XCTAssertTrue(link.isAlarmAwaitingConfirmationForTesting)
            XCTAssertEqual(WakeAlarm.bandConfirmedEpoch, epoch)
            XCTAssertEqual(WakeAlarm.bandConfirmedDeviceID, "alarm-band-A")
            XCTAssertNil(link.currentBandAlarmAcknowledgedEpoch)
        }
        XCTAssertTrue(link.commandEmissionLogForTesting.isEmpty)

        // Wrong characteristic, sequence and peer cannot consume the SET.
        link.feedClockCommandResponseForTesting(success, uuid: BandUUID.data)
        link.receiveCommandResponseFrameForTesting([0x24, 6, BandHaptics.alarmOpcode, 13, 0x01])
        link.setPreferredBandIDForTesting("alarm-band-B")
        link.receiveCommandResponseFrameForTesting(success)
        XCTAssertTrue(link.isAlarmAwaitingConfirmationForTesting)
        XCTAssertNil(link.currentBandAlarmAcknowledgedEpoch)
        link.setPreferredBandIDForTesting("alarm-band-A")

        // Actual correlated command acknowledgement remains unchanged.
        link.receiveCommandResponseFrameForTesting(success)
        XCTAssertFalse(link.isAlarmAwaitingConfirmationForTesting)
        XCTAssertEqual(WakeAlarm.bandConfirmedEpoch, epoch)
        XCTAssertEqual(WakeAlarm.bandConfirmedDeviceID, "alarm-band-A")
        XCTAssertEqual(WakeAlarm.bandConfirmedGeneration, link.connectionGeneration)
        XCTAssertEqual(link.currentBandAlarmAcknowledgedEpoch, epoch)
        XCTAssertTrue(link.isCurrentBandAlarmAcknowledged(for: date))
        XCTAssertFalse(link.isCurrentBandAlarmAcknowledged(for: date.addingTimeInterval(35)))
        XCTAssertFalse(link.isCurrentBandAlarmAcknowledged(for: nil))
        XCTAssertFalse(link.isCurrentBandAlarmAcknowledged(for: Date(timeIntervalSince1970: 1e30)))

        // An unsolicited fixture does not alter a legitimate new acknowledgement.
        link.clearCommandEmissionLogForTesting()
        for frame in [queryArmed, queryDisabled, queryFailure, queryPending] {
            link.receiveCommandResponseFrameForTesting(frame)
            XCTAssertEqual(WakeAlarm.bandConfirmedEpoch, epoch)
            XCTAssertEqual(link.currentBandAlarmAcknowledgedEpoch, epoch)
            XCTAssertFalse(link.isAlarmAwaitingConfirmationForTesting)
        }
        XCTAssertTrue(link.commandEmissionLogForTesting.isEmpty)

        // Presentation is live-link/source scoped, never readback or persisted proof.
        link.setConnectedReadyForLeaseTesting(false)
        XCTAssertNil(link.currentBandAlarmAcknowledgedEpoch)
        link.setConnectedReadyForLeaseTesting(true)
        link.setPreferredBandIDForTesting("alarm-band-B")
        XCTAssertNil(link.currentBandAlarmAcknowledgedEpoch)
        link.setPreferredBandIDForTesting("alarm-band-A")

        defaults.removeObject(forKey: "strap.wake.alarm.oneTimeUnix.v1")
        link.armPendingAlarmForTesting(deviceID: "alarm-band-A", opcode: BandHaptics.disableOpcode,
                                      targetEpoch: nil, seq: 12)
        link.receiveCommandResponseFrameForTesting(queryDisabled)
        XCTAssertTrue(link.isAlarmAwaitingConfirmationForTesting)
        XCTAssertEqual(WakeAlarm.bandConfirmedEpoch, epoch)
        XCTAssertNil(link.currentBandAlarmAcknowledgedEpoch)
        link.receiveCommandResponseFrameForTesting([0x24, 7, BandHaptics.disableOpcode, 12, 0x01])
        XCTAssertFalse(link.isAlarmAwaitingConfirmationForTesting)
        XCTAssertNil(WakeAlarm.bandConfirmedEpoch)
        XCTAssertNil(link.currentBandAlarmAcknowledgedEpoch)
        XCTAssertFalse(link.commandEmissionLogForTesting.contains { $0.opcode == 0x43 })
    }
}
