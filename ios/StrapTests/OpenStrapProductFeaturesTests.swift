import HealthKit
import XCTest
@testable import Strap

final class OpenStrapProductFeaturesTests: XCTestCase {

    func testBatteryIntelligenceRejectsOutOfOrderStaleMissingAndIsolatesDevices() throws {
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let store = BatteryIntelligenceStore(defaults: suite)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Missing timestamp must never be fabricated or stored.
        store.record(percent: 90, isCharging: false, observedAt: nil, deviceID: "band-A", now: now)
        XCTAssertTrue(store.observations(for: "band-A").isEmpty)

        // Chronological valid drain points on band-A: 1.0 %/h, 1.0 %/h, 4.0 %/h (median = 1.0).
        store.record(percent: 90, isCharging: false, observedAt: now.addingTimeInterval(-3 * 3600), deviceID: "band-A", now: now)
        store.record(percent: 89, isCharging: false, observedAt: now.addingTimeInterval(-2 * 3600), deviceID: "band-A", now: now)
        // Out-of-order timestamp must be rejected so discharge segments stay monotonic.
        store.record(percent: 95, isCharging: false, observedAt: now.addingTimeInterval(-2.5 * 3600), deviceID: "band-A", now: now)
        XCTAssertEqual(store.observations(for: "band-A").count, 2)

        store.record(percent: 88, isCharging: false, observedAt: now.addingTimeInterval(-3600), deviceID: "band-A", now: now)
        store.record(percent: 84, isCharging: false, observedAt: now, deviceID: "band-A", now: now)

        // band-B must stay isolated from band-A history.
        store.record(percent: 70, isCharging: false, observedAt: now, deviceID: "band-B", now: now)
        XCTAssertEqual(store.observations(for: "band-B").count, 1)

        let res = store.currentForecast(percent: 84, isCharging: false, observedAt: now, deviceID: "band-A", now: now)
        let forecast = try XCTUnwrap(res.forecast)
        XCTAssertFalse(res.isStale)
        XCTAssertEqual(forecast.drainPctPerHour, 1.0, accuracy: 1e-6)
        XCTAssertEqual(forecast.remainingHours, 84.0, accuracy: 1e-6)

        // Stale or missing observedAt must refuse to emit an active forecast.
        let stale = store.currentForecast(
            percent: 84,
            isCharging: false,
            observedAt: now.addingTimeInterval(-5 * 3600),
            deviceID: "band-A",
            now: now
        )
        XCTAssertTrue(stale.isStale)
        XCTAssertNil(stale.forecast)

        let missing = store.currentForecast(percent: 84, isCharging: false, observedAt: nil, deviceID: "band-A", now: now)
        XCTAssertTrue(missing.isStale)
        XCTAssertNil(missing.forecast)

        // Charging suppresses forecast even with valid history.
        let charging = store.currentForecast(percent: 84, isCharging: true, observedAt: now, deviceID: "band-A", now: now)
        XCTAssertNil(charging.forecast)
    }

    func testBattery01DenseAndIrregularReadingsDoNotBridgeChargingAndKeepAtomicProvenance() throws {
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let store = BatteryIntelligenceStore(defaults: suite)
        let now = Date(timeIntervalSince1970: 1_800_200_000)

        // 1. Dense (<30 min adjacent) 10-minute readings before charge cycle must accumulate into valid segments (never dropped).
        // 0m: 90%, 10m: 90%, 20m: 89%, 35m: 88% (first segment 0m->35m: 2% in 0.5833h)
        // 45m: 88%, 65m: 87% (second segment 35m->65m: 1% in 0.500h)
        store.record(percent: 90, isCharging: false, observedAt: now.addingTimeInterval(-3 * 3600), deviceID: "band-D", source: "hello", now: now)
        store.record(percent: 90, isCharging: false, observedAt: now.addingTimeInterval(-3 * 3600 + 600), deviceID: "band-D", source: "hello", now: now)
        store.record(percent: 89, isCharging: false, observedAt: now.addingTimeInterval(-3 * 3600 + 1200), deviceID: "band-D", source: "statusPacket", now: now)
        store.record(percent: 88, isCharging: false, observedAt: now.addingTimeInterval(-3 * 3600 + 2100), deviceID: "band-D", source: "statusPacket", now: now)
        store.record(percent: 88, isCharging: false, observedAt: now.addingTimeInterval(-3 * 3600 + 2700), deviceID: "band-D", source: "statusPacket", now: now)
        store.record(percent: 87, isCharging: false, observedAt: now.addingTimeInterval(-3 * 3600 + 3900), deviceID: "band-D", source: "statusPacket", now: now)

        // 2. Charging session MUST break continuity (never bridge pre-charge 87% to post-charge 86%).
        store.record(percent: 96, isCharging: true, observedAt: now.addingTimeInterval(-3 * 3600 + 5400), deviceID: "band-D", source: "statusPacket", now: now)
        store.record(percent: 86, isCharging: false, observedAt: now.addingTimeInterval(-3600), deviceID: "band-D", source: "hello", now: now)
        store.record(percent: 84, isCharging: false, observedAt: now, deviceID: "band-D", source: "hello", now: now)

        let obs = store.observations(for: "band-D")
        XCTAssertEqual(obs.last?.source, "hello")
        let forecast = try XCTUnwrap(store.currentForecast(percent: 84, isCharging: false, observedAt: now, deviceID: "band-D", now: now).forecast)
        XCTAssertEqual(forecast.segmentCount, 3)
        XCTAssertEqual(forecast.drainPctPerHour, 2.0, accuracy: 0.05)
    }

    func testWakeAlarmOneTimeLifecycleIndependentOfWeeklyToggle() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let oneTimeSoon = now.addingTimeInterval(3600)
        let oneTimeLater = now.addingTimeInterval(7200)
        let weeklyLater = now.addingTimeInterval(6 * 3600)

        // 1. One-time set with weekly OFF still arms the band and ignores synced weekly state.
        WakeAlarm.setOneTimeAlarm(oneTimeSoon, now: now, defaults: suite)
        XCTAssertEqual(WakeAlarm.oneTimeAlarmDate(after: now, defaults: suite), oneTimeSoon)
        let initialPlan = WakeAlarm.bandSyncPlan(
            weeklyEnabled: false,
            weeklyNextDate: weeklyLater,
            oneTimeDate: WakeAlarm.oneTimeAlarmDate(after: now, defaults: suite),
            syncedEpoch: nil,
            alarmWasDisabled: true,
            bandConfirmedEpoch: nil,
            force: false,
            now: now
        )
        XCTAssertTrue(initialPlan.isArmed)
        XCTAssertEqual(initialPlan.targetEpoch, Int(oneTimeSoon.timeIntervalSince1970))
        XCTAssertTrue(initialPlan.shouldSendCommand)

        // 2. Reconnect with identical confirmed epoch skips redundant write.
        let syncedEpoch = initialPlan.targetEpoch
        let reconnectSame = WakeAlarm.bandSyncPlan(
            weeklyEnabled: false,
            weeklyNextDate: weeklyLater,
            oneTimeDate: oneTimeSoon,
            syncedEpoch: syncedEpoch,
            alarmWasDisabled: false,
            bandConfirmedEpoch: syncedEpoch,
            force: false,
            now: now
        )
        XCTAssertTrue(reconnectSame.isArmed)
        XCTAssertFalse(reconnectSame.shouldSendCommand)

        // 3. Changing one-time wake triggers reprogram even without force.
        WakeAlarm.setOneTimeAlarm(oneTimeLater, now: now, defaults: suite)
        let changedPlan = WakeAlarm.bandSyncPlan(
            weeklyEnabled: false,
            weeklyNextDate: weeklyLater,
            oneTimeDate: WakeAlarm.oneTimeAlarmDate(after: now, defaults: suite),
            syncedEpoch: syncedEpoch,
            alarmWasDisabled: false,
            bandConfirmedEpoch: syncedEpoch,
            force: false,
            now: now
        )
        XCTAssertTrue(changedPlan.isArmed)
        XCTAssertEqual(changedPlan.targetEpoch, Int(oneTimeLater.timeIntervalSince1970))
        XCTAssertTrue(changedPlan.shouldSendCommand)

        // 4. Expiration auto-clears one-time override and cancels band when weekly is OFF,
        //    or reprograms weekly wake when weekly is ON.
        let afterExpiry = oneTimeLater.addingTimeInterval(10)
        XCTAssertNil(WakeAlarm.oneTimeAlarmDate(after: afterExpiry, defaults: suite))
        let expiredCancel = WakeAlarm.bandSyncPlan(
            weeklyEnabled: false,
            weeklyNextDate: weeklyLater,
            oneTimeDate: WakeAlarm.oneTimeAlarmDate(after: afterExpiry, defaults: suite),
            syncedEpoch: Int(oneTimeLater.timeIntervalSince1970),
            alarmWasDisabled: false,
            bandConfirmedEpoch: Int(oneTimeLater.timeIntervalSince1970),
            force: false,
            now: afterExpiry
        )
        XCTAssertFalse(expiredCancel.isArmed)
        XCTAssertTrue(expiredCancel.shouldSendCommand)

        let expiredFallbackWeekly = WakeAlarm.bandSyncPlan(
            weeklyEnabled: true,
            weeklyNextDate: weeklyLater,
            oneTimeDate: nil,
            syncedEpoch: Int(oneTimeLater.timeIntervalSince1970),
            alarmWasDisabled: false,
            bandConfirmedEpoch: Int(oneTimeLater.timeIntervalSince1970),
            force: false,
            now: afterExpiry
        )
        XCTAssertTrue(expiredFallbackWeekly.isArmed)
        XCTAssertEqual(expiredFallbackWeekly.targetEpoch, Int(weeklyLater.timeIntervalSince1970))
        XCTAssertTrue(expiredFallbackWeekly.shouldSendCommand)

        // 5. Explicit cancellation disarms cleanly when weekly is OFF.
        WakeAlarm.setOneTimeAlarm(oneTimeSoon, now: now, defaults: suite)
        WakeAlarm.setOneTimeAlarm(nil, now: now, defaults: suite)
        XCTAssertNil(WakeAlarm.oneTimeAlarmDate(after: now, defaults: suite))
    }

    func testLiveSleepModesHoldAutomaticPromptsAndResolveBounds() throws {
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let start = Date(timeIntervalSince1970: 1_796_250_000)

        SleepQuickModeStore.setStayAwake(minutes: 120, now: start, defaults: suite)
        XCTAssertTrue(SleepQuickModeStore.shouldHoldAutomaticWakePrompt(at: start.addingTimeInterval(600), defaults: suite))
        XCTAssertFalse(SleepQuickModeStore.shouldHoldAutomaticWakePrompt(at: start.addingTimeInterval(3 * 3600), defaults: suite))

        // Marking Going to Bed automatically clears Stay Awake and tracks bedtime.
        SleepQuickModeStore.setStayAwake(minutes: 120, now: start, defaults: suite)
        SleepQuickModeStore.markGoingToBed(at: start, defaults: suite)
        XCTAssertFalse(SleepQuickModeStore.isStayAwakeActive(at: start, defaults: suite))
        XCTAssertEqual(SleepQuickModeStore.goingToBedDate(defaults: suite), start)

        let ok = try XCTUnwrap(SleepQuickModeStore.markAwake(at: start.addingTimeInterval(7 * 3600), defaults: suite))
        XCTAssertEqual(ok.verdict, .ok)
        XCTAssertNil(SleepQuickModeStore.goingToBedDate(defaults: suite))

        let mistap = LiveSleepPolicy.resolve(startUnix: Int(start.timeIntervalSince1970), wakeUnix: Int(start.timeIntervalSince1970) + 300)
        XCTAssertEqual(mistap.verdict, .tooShort)
        let tooLong = LiveSleepPolicy.resolve(startUnix: Int(start.timeIntervalSince1970), wakeUnix: Int(start.timeIntervalSince1970) + 20 * 3600)
        XCTAssertEqual(tooLong.verdict, .tooLong)
    }

    func testHealthKitExternalUUIDIsolationNoonToNoonAndQualificationGates() throws {
        XCTAssertEqual(
            HealthKitBridge.rmssdIdentifier.rawValue,
            "HKQuantityTypeIdentifierHeartRateVariabilityRMSSD"
        )
        let sleepType = try XCTUnwrap(HKObjectType.categoryType(forIdentifier: .sleepAnalysis))
        let napStart = 1_796_302_800 // daytime UTC -> nap
        let nightStart = 1_796_256_000 // night UTC -> overnight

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
        let overnight = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: nightStart,
            startUnix: nightStart,
            endUnix: nightStart + 8 * 3600,
            staging: SleepStaging(
                segments: [SleepStageSegment(startUnix: nightStart, endUnix: nightStart + 8 * 3600, stage: .light)],
                deepMinutes: 0, lightMinutes: 480, remMinutes: 0, wakeMinutes: 0,
                epochs: 960, hrCoverage: 1.0, reason: nil
            ),
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            bandSleepConfirmed: true,
            timezoneIdentifier: "UTC"
        )

        // Overnight and nap external UUIDs must remain disjoint so neither deletes the other.
        XCTAssertNotEqual(HealthKitBridge.sleepExternalUUID(for: overnight), HealthKitBridge.sleepExternalUUID(for: nap))
        XCTAssertTrue(HealthKitBridge.sleepExternalUUID(for: nap).hasPrefix("strap-sleep-nap-"))
        XCTAssertTrue(HealthKitBridge.sleepExternalUUID(for: overnight).hasPrefix("strap-sleep-overnight-"))

        let napSamples = HealthKitBridge.sleepSamples(for: nap, sleepType: sleepType)
        XCTAssertEqual(napSamples.count, 2)
        XCTAssertEqual(napSamples[0].value, HKCategoryValueSleepAnalysis.inBed.rawValue)
        XCTAssertEqual(napSamples[1].value, HKCategoryValueSleepAnalysis.asleepDeep.rawValue)
        XCTAssertEqual(napSamples[0].metadata?[HKMetadataKeyExternalUUID] as? String, HealthKitBridge.sleepExternalUUID(for: nap))

        // Unqualified / unstaged / unconfirmed sleep must NEVER export asleepUnspecified or claim full sleep.
        let unstagedOvernight = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: nightStart,
            startUnix: nightStart,
            endUnix: nightStart + 8 * 3600,
            staging: .unavailable,
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            bandSleepConfirmed: true,
            timezoneIdentifier: "UTC"
        )
        let unstagedSamples = HealthKitBridge.sleepSamples(for: unstagedOvernight, sleepType: sleepType)
        XCTAssertEqual(unstagedSamples.map(\.value), [HKCategoryValueSleepAnalysis.inBed.rawValue])
        XCTAssertFalse(HealthKitBridge.isQualifiedAsleepSession(unstagedOvernight))

        let unconfirmed = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: nightStart,
            startUnix: nightStart,
            endUnix: nightStart + 8 * 3600,
            staging: overnight.staging,
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            bandSleepConfirmed: false,
            timezoneIdentifier: "UTC"
        )
        XCTAssertTrue(HealthKitBridge.sleepSamples(for: unconfirmed, sleepType: sleepType).isEmpty)

        // Boundary refinements preserving sourceStartUnix keep the exact same logical export identity.
        let refinedOvernight = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: nightStart,
            startUnix: nightStart - 900,
            endUnix: nightStart + 8 * 3600 + 1800,
            staging: overnight.staging,
            heartRate: [],
            movementBouts: 0,
            isEdited: true,
            sourceEndUnix: nightStart + 8 * 3600,
            bandSleepConfirmed: true,
            timezoneIdentifier: "UTC"
        )
        XCTAssertEqual(
            HealthKitBridge.sleepExternalUUID(for: refinedOvernight),
            HealthKitBridge.sleepExternalUUID(for: overnight)
        )
        let refinedNap = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: napStart,
            startUnix: napStart + 600,
            endUnix: napStart + 4500,
            staging: nap.staging,
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            sourceEndUnix: napStart + 3600,
            bandSleepConfirmed: true,
            timezoneIdentifier: "UTC"
        )
        XCTAssertEqual(
            HealthKitBridge.sleepExternalUUID(for: refinedNap),
            HealthKitBridge.sleepExternalUUID(for: nap)
        )

        // Unqualified days must never produce RMSSD export values.
        let unreliable = DayMetrics(
            dateKey: "2026-12-10", state: "sleep", restingHR: 54, lnRMSSD: log(65),
            hrvWindowSeconds: 600, sleepHours: 6, sleepStartUnix: nightStart, sleepEndUnix: nightStart + 6 * 3600,
            strain: nil, steps: nil, sleepDurationReliable: false
        )
        XCTAssertNil(HealthKitBridge.qualifiedRmssdMilliseconds(for: unreliable))

        let shortHRV = DayMetrics(
            dateKey: "2026-12-10", state: "sleep", restingHR: 54, lnRMSSD: log(65),
            hrvWindowSeconds: 180, sleepHours: 6, sleepStartUnix: nightStart, sleepEndUnix: nightStart + 6 * 3600,
            strain: nil, steps: nil, sleepDurationReliable: true
        )
        XCTAssertNil(HealthKitBridge.qualifiedRmssdMilliseconds(for: shortHRV))

        let qualified = DayMetrics(
            dateKey: "2026-12-10", state: "sleep", restingHR: 54, lnRMSSD: log(65),
            hrvWindowSeconds: 600, sleepHours: 8, sleepStartUnix: nightStart, sleepEndUnix: nightStart + 8 * 3600,
            strain: nil, steps: nil, sleepDurationReliable: true
        )
        XCTAssertEqual(try XCTUnwrap(HealthKitBridge.qualifiedRmssdMilliseconds(for: qualified)), 65.0, accuracy: 1e-6)

        // Noon-to-noon window respects inclusive endUnix - 1.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let noonPlusZero = utc.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12, minute: 0, second: 0))!
        let w = try XCTUnwrap(HealthKitBridge.noonToNoonWindow(endingAtUnix: Int(noonPlusZero.timeIntervalSince1970), timezoneIdentifier: "UTC", calendar: utc))
        XCTAssertEqual(w.end, noonPlusZero)
    }

    @MainActor
    func testBiometricLockPreventsConcurrentAuthStaleCompletionAndSnapshotExposure() async {
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let lock = AppBiometricLock(defaults: suite)
        XCTAssertFalse(lock.isEnabled)
        XCTAssertFalse(lock.shouldShieldContent)

        lock.isEnabled = true
        lock.handleSceneTransition(to: .inactive)
        XCTAssertTrue(lock.isPrivacyObscured)
        XCTAssertTrue(lock.shouldShieldContent)

        lock.handleSceneTransition(to: .background)
        XCTAssertFalse(lock.isUnlocked)
        XCTAssertTrue(lock.shouldShieldContent)

        // Stale completion captured before background re-lock must be rejected.
        var evalCount = 0
        await lock.unlockWithDeviceAuth { _ in
            evalCount += 1
            lock.lockIfEnabled() // simulates background relock mid-FaceID prompt
            return true
        }
        XCTAssertEqual(evalCount, 1)
        XCTAssertFalse(lock.isUnlocked)
        XCTAssertTrue(lock.shouldShieldContent)

        // Current generation unlock succeeds cleanly and clears privacy shield.
        await lock.unlockWithDeviceAuth { _ in true }
        XCTAssertTrue(lock.isUnlocked)
        XCTAssertFalse(lock.isPrivacyObscured)
        XCTAssertFalse(lock.shouldShieldContent)
    }

    @MainActor
    func testStaleBiometricCompletionCannotClearNewAttemptInFlight() async throws {
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let lock = AppBiometricLock(defaults: suite)
        lock.isEnabled = true
        lock.lockIfEnabled()

        let (started, signal) = AsyncStream<Void>.makeStream()
        var oldResult: CheckedContinuation<Bool, Never>?
        let oldTask = Task { @MainActor in
            await lock.unlockWithDeviceAuth { _ in
                await withCheckedContinuation { continuation in
                    oldResult = continuation
                    signal.yield(())
                    signal.finish()
                }
            }
        }
        for await _ in started { break }
        let completion = try XCTUnwrap(oldResult)
        XCTAssertTrue(lock.isAuthenticating)

        lock.lockIfEnabled()
        await lock.unlockWithDeviceAuth { _ in
            completion.resume(returning: true)
            await oldTask.value
            XCTAssertFalse(lock.isUnlocked, "An invalidated result must not unlock the app")
            XCTAssertTrue(lock.isAuthenticating, "The newer attempt still owns the authentication slot")
            var duplicateEvaluated = false
            await lock.unlockWithDeviceAuth { _ in
                duplicateEvaluated = true
                return true
            }
            XCTAssertFalse(duplicateEvaluated, "Do not start another prompt while the current one is in flight")
            return true
        }
        XCTAssertTrue(lock.isUnlocked)
        XCTAssertFalse(lock.isAuthenticating)
        XCTAssertFalse(lock.shouldShieldContent)
    }

    @MainActor
    func testHealthKitExportSerializesConcurrentCallsAndReconcilesSupersededSafely() async {
        let nightStart = 1_796_256_000
        let overnight = SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: nightStart,
            startUnix: nightStart,
            endUnix: nightStart + 8 * 3600,
            staging: SleepStaging(
                segments: [SleepStageSegment(startUnix: nightStart, endUnix: nightStart + 8 * 3600, stage: .light)],
                deepMinutes: 0, lightMinutes: 480, remMinutes: 0, wakeMinutes: 0,
                epochs: 960, hrCoverage: 1.0, reason: nil
            ),
            heartRate: [],
            movementBouts: 0,
            isEdited: false,
            bandSleepConfirmed: true,
            timezoneIdentifier: "UTC"
        )

        var events: [String] = []
        var activeBackendOps = 0
        var maxConcurrentOps = 0
        var allowSave = true
        var persistSuccessfulSave = true

        // Include BOTH a superseded pre-refinement overnight record and an unrelated nap record.
        let legacyOvernight = HealthKitBridge.ExportSampleRecord(
            externalUUID: "strap-sleep-overnight-legacy-mutable-id",
            sourceTag: "strap-sleep-overnight",
            startDate: Date(timeIntervalSince1970: TimeInterval(nightStart + 60)),
            endDate: Date(timeIntervalSince1970: TimeInterval(nightStart + 7 * 3600)),
            categoryValue: HKCategoryValueSleepAnalysis.inBed.rawValue
        )
        let unrelatedNap = HealthKitBridge.ExportSampleRecord(
            externalUUID: "strap-sleep-nap-other",
            sourceTag: "strap-sleep-nap",
            startDate: Date(timeIntervalSince1970: TimeInterval(nightStart + 10 * 3600)),
            endDate: Date(timeIntervalSince1970: TimeInterval(nightStart + 11 * 3600)),
            categoryValue: HKCategoryValueSleepAnalysis.inBed.rawValue
        )

        var storedRecords = [legacyOvernight, unrelatedNap]
        let originalRecordIDs = Set(storedRecords.map(\.recordID))
        let bridge = HealthKitBridge()
        bridge.configureExportBackendForTesting(.init(
            isHealthDataAvailable: { true },
            sleepAuthorized: { true },
            rmssdAuthorized: { false },
            existingSamples: { _, _ in
                activeBackendOps += 1
                maxConcurrentOps = max(maxConcurrentOps, activeBackendOps)
                try? await Task.sleep(nanoseconds: 25_000_000)
                activeBackendOps -= 1
                return storedRecords
            },
            saveSamples: { samples in
                events.append("save:\(samples.count)")
                guard allowSave else { return false }
                if persistSuccessfulSave {
                    storedRecords.append(contentsOf: samples.map { HealthKitBridge.ExportSampleRecord(sample: $0) })
                }
                return true
            },
            deleteRecords: { records in
                let deletedIDs = records.compactMap(\.externalUUID).joined(separator: ",")
                events.append("delete:\(deletedIDs)")
                let deletedRecordIDs = Set(records.map(\.recordID))
                storedRecords.removeAll { deletedRecordIDs.contains($0.recordID) }
                return true
            }
        ))

        // 1. Failing save must NEVER delete existing records.
        allowSave = false
        await bridge.exportNightlyMetrics(days: [], sessions: [overnight])
        XCTAssertTrue(events.allSatisfy { !$0.hasPrefix("delete:") })
        XCTAssertEqual(Set(storedRecords.map(\.recordID)), originalRecordIDs)

        // 2. A successful callback is not durable read-back evidence.
        // A stale query must not authorize retirement of the old samples.
        events.removeAll()
        allowSave = true
        persistSuccessfulSave = false
        await bridge.exportNightlyMetrics(days: [], sessions: [overnight])
        XCTAssertEqual(events, ["save:2"])
        XCTAssertEqual(bridge.lastNightlyExportReport?.status, .blocked)
        XCTAssertEqual(bridge.lastNightlyExportReport?.saveFailures, 1)
        XCTAssertEqual(Set(storedRecords.map(\.recordID)), originalRecordIDs)

        // 3. Concurrent overlapping calls serialize and delete ONLY superseded overnight (never nap),
        // after the replacement is actually visible to the query backend.
        events.removeAll()
        persistSuccessfulSave = true
        async let pass1: Void = bridge.exportNightlyMetrics(days: [], sessions: [overnight])
        async let pass2: Void = bridge.exportNightlyMetrics(days: [], sessions: [overnight])
        _ = await (pass1, pass2)

        XCTAssertEqual(maxConcurrentOps, 1)
        XCTAssertEqual(events.first, "save:2")
        XCTAssertEqual(events.dropFirst().first, "delete:strap-sleep-overnight-legacy-mutable-id")
        XCTAssertFalse(events.joined(separator: "|").contains("strap-sleep-nap-other"))
        XCTAssertEqual(events, ["save:2", "delete:strap-sleep-overnight-legacy-mutable-id"],
                       "A replay must not save duplicates or retire legacy evidence twice")
        XCTAssertFalse(storedRecords.contains { $0.recordID == legacyOvernight.recordID })
        XCTAssertTrue(storedRecords.contains { $0.recordID == unrelatedNap.recordID })
        let replacementID = HealthKitBridge.sleepExternalUUID(for: overnight)
        XCTAssertEqual(storedRecords.filter { $0.externalUUID == replacementID }.count, 2)
        XCTAssertEqual(storedRecords.count, 3)
        XCTAssertEqual(bridge.lastNightlyExportReport?.status, .succeeded)
    }
}
