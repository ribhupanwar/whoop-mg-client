import HealthKit
import XCTest
@testable import Strap

final class OpenStrapProductFeaturesTests: XCTestCase {

    func testBatteryIntelligenceMedianDrainRateAndChargingSuppression() throws {
        let base = 1_796_000_000
        let obs: [BatteryIntelligenceStore.Observation] = [
            .init(unix: base, percent: 90, isCharging: false),
            .init(unix: base + 3600, percent: 89, isCharging: false), // 1.0 %/h
            .init(unix: base + 7200, percent: 88, isCharging: false), // 1.0 %/h
            .init(unix: base + 10_800, percent: 84, isCharging: false) // 4.0 %/h outlier
        ]
        // Median of [1.0, 1.0, 4.0] == 1.0 %/h -> 84h remaining at 84%.
        let forecast = try XCTUnwrap(BatteryIntelligenceStore.forecast(from: obs, currentPercent: 84, isCharging: false))
        XCTAssertEqual(forecast.drainPctPerHour, 1.0, accuracy: 1e-6)
        XCTAssertEqual(forecast.remainingHours, 84.0, accuracy: 1e-6)
        XCTAssertEqual(forecast.segmentCount, 3)

        // While charging, discharge forecast must be suppressed.
        XCTAssertNil(BatteryIntelligenceStore.forecast(from: obs, currentPercent: 84, isCharging: true))
    }

    func testLiveSleepPolicyVerdictsAndOneTimeAlarmPriority() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = 1_796_250_000

        let mistap = LiveSleepPolicy.resolve(startUnix: start, wakeUnix: start + 300, calendar: calendar)
        XCTAssertEqual(mistap.verdict, .tooShort)

        let overnight = LiveSleepPolicy.resolve(startUnix: start, wakeUnix: start + 7 * 3600, calendar: calendar)
        XCTAssertEqual(overnight.verdict, .ok)

        let unclosed = LiveSleepPolicy.resolve(startUnix: start, wakeUnix: start + 20 * 3600, calendar: calendar)
        XCTAssertEqual(unclosed.verdict, .tooLong)

        // One-time alarm supersedes later weekly occurrence and respects clean Budget cap (< 64 notifications).
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let soon = Date().addingTimeInterval(3600)
        WakeAlarm.setOneTimeAlarm(soon, defaults: suite)
        let savedUnix = suite.integer(forKey: "strap.wake.alarm.oneTimeUnix.v1")
        XCTAssertGreaterThan(savedUnix, 0)

        let many = (0..<60).map { HabitMedicationReminder(title: "Reminder \($0)", category: .medication, hour: 9, minute: 0) }
        XCTAssertEqual(HabitReminderStore.budgetedReminders(many).count, HabitReminderStore.maxScheduledReminders)
        XCTAssertLessThanOrEqual(HabitReminderStore.maxScheduledReminders, 48)
    }

    func testHealthKitRMSSDIdentifierAndNapNeverFabricatesStages() throws {
        XCTAssertEqual(
            HealthKitBridge.rmssdIdentifier.rawValue,
            "HKQuantityTypeIdentifierHeartRateVariabilityRMSSD"
        )
        let sleepType = try XCTUnwrap(HKObjectType.categoryType(forIdentifier: .sleepAnalysis))
        let napStart = 1_796_302_800 // noon+ UTC
        let nap = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: napStart,
            startUnix: napStart,
            endUnix: napStart + 3600,
            staging: SleepStaging(
                segments: [SleepStageSegment(startUnix: napStart, endUnix: napStart + 3600, stage: .deep)],
                deepMinutes: 60, lightMinutes: 0, remMinutes: 0, wakeMinutes: 0,
                epochs: 120, hrCoverage: 1.0, reason: nil
            ),
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            bandSleepConfirmed: true,
            timezoneIdentifier: "UTC"
        )
        let napSamples = HealthKitBridge.sleepSamples(for: nap, sleepType: sleepType)
        XCTAssertEqual(napSamples.count, 2) // Only inBed + asleepUnspecified, never fabricated stages.
        XCTAssertEqual(napSamples[0].value, HKCategoryValueSleepAnalysis.inBed.rawValue)
        XCTAssertEqual(napSamples[1].value, HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue)
    }

    @MainActor
    func testBiometricLockDefaultsOffForSafety() {
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let lock = AppBiometricLock(defaults: suite)
        XCTAssertFalse(lock.isEnabled)
        XCTAssertTrue(lock.isUnlocked)
        lock.isEnabled = true
        lock.lockIfEnabled()
        XCTAssertFalse(lock.isUnlocked)
        lock.isEnabled = false
        XCTAssertTrue(lock.isUnlocked)
    }
}
