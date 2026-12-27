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
}
