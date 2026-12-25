import Foundation
import SQLite3
import XCTest
@testable import Strap

final class ProductionReliabilityLifecycleTests: XCTestCase {
    private var nyCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return cal
    }

    private func makeV18(
        unix: Int,
        hr: Int = 62,
        rr: [Int] = [920, 940],
        wearing: Bool = true,
        motion: Double = 0.01
    ) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18,
                flags: wearing ? 0x80 : 0x00,
                recordIndex: UInt32(unix % 100_000),
                unix: UInt32(unix),
                subsecQ15: 0
            ),
            heartRate: hr,
            rrIntervalsMS: rr,
            dynamicAccelG: motion,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: 0,
            skinTempC: 33.5, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: 0,
            cardiacFlags: nil, hrQualityFlags: 5,
            spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil,
            rrPaddingValid: true
        )
    }

    private func tempURL(_ filename: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("strap-lifecycle-\(UUID().uuidString)")
            .appendingPathComponent(filename)
    }

    // MARK: - 1. Qualified Stress Continuity (Calibration, Live RR Drop/Return, Workout Gate, Midnight, Device Switch)

    func testStressContinuityAcrossReanalysisMidnightLiveRRAndDeviceSwitch() throws {
        let dbURL = tempURL("stress-continuity.sqlite")
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let db = try HistoryDatabase(url: dbURL)

        let devA = "DEVICE-A-\(UUID().uuidString)"
        let devB = "DEVICE-B-\(UUID().uuidString)"
        let tokenA = LiveRRRecord.stressDeviceToken(devA)
        let tokenB = LiveRRRecord.stressDeviceToken(devB)

        // Build 3 prior quiet-awake days for personal calibration + 1 midnight-spanning day
        var cal = nyCalendar
        let baseDate = cal.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 23, minute: 50))!
        let midnightMinus10m = Int(baseDate.timeIntervalSince1970)
        var samples: [V18Sample] = []

        // Prior 3 days: 60 qualified quiet-awake minutes per calendar day
        for dayBack in 1...3 {
            let dayStart = midnightMinus10m - dayBack * 86_400 - 12 * 3600
            for sec in stride(from: 0, to: 3_600, by: 1) {
                samples.append(makeV18(unix: dayStart + sec, hr: 60, rr: [sec.isMultiple(of: 2) ? 980 : 1020], wearing: true, motion: 0.005))
            }
        }

        // Tonight crossing midnight: 23:50..23:55 worn quiet awake, 23:55..00:00 workout excluded,
        // 00:00..00:05 off-wrist dropped, 00:05..00:10 live RR only from devA + foreign devB
        for sec in 0..<300 {
            samples.append(makeV18(unix: midnightMinus10m + sec, hr: 68, rr: [880, 900], wearing: true, motion: 0.01))
        }
        for sec in 300..<600 {
            samples.append(makeV18(unix: midnightMinus10m + sec, hr: 155, rr: [390, 395], wearing: true, motion: 0.25))
        }
        for sec in 600..<900 {
            samples.append(makeV18(unix: midnightMinus10m + sec, hr: 0, rr: [], wearing: false, motion: 0.0))
        }

        var liveRecords: [LiveRRRecord] = []
        let recoveryStart = midnightMinus10m + 900 // 00:05 next calendar day
        for sec in 0..<300 {
            let u = recoveryStart + sec
            // Foreign device B tries to inject extreme stress beats — must be rejected when active device is A
            liveRecords.append(LiveRRRecord.received(
                LiveSample(unix: u, heartRate: 135, rrIntervalsMS: [444, 444]),
                source: "WHOOP Type-40",
                at: Date(timeIntervalSince1970: Double(u)),
                stressEligibleDeviceToken: tokenB
            ))
            // Active verified device A delivers calm live RR beats
            liveRecords.append(LiveRRRecord.received(
                LiveSample(unix: u, heartRate: 64, rrIntervalsMS: [935, 945]),
                source: "WHOOP Type-40",
                at: Date(timeIntervalSince1970: Double(u)),
                stressEligibleDeviceToken: tokenA
            ))
        }

        let workoutWindow = [(start: midnightMinus10m + 300, end: midnightMinus10m + 599)]
        let nowUnix = recoveryStart + 299
        let result = StressEngineV2.buildPersonalArchive(
            samples: samples,
            liveRecords: liveRecords,
            workoutWindows: workoutWindow,
            priorDays: [],
            nowUnix: nowUnix,
            calendar: cal,
            liveEvidenceDeviceID: devA
        )

        XCTAssertFalse(result.minutes.isEmpty)
        // Workout minutes remain available in the full stress timeline, but are
        // excluded from the outside-workout aggregate. Evaluate the workout's day,
        // not the post-midnight day (which contains no workout minutes).
        let beforeMidnight = StressEngineV2.build(
            samples: samples,
            workoutWindows: workoutWindow,
            nowUnix: midnightMinus10m + 599,
            calendar: cal,
            deferCalibrationWrite: true
        )
        let workoutScored = beforeMidnight.minutes.filter {
            $0.unix >= midnightMinus10m + 300 && $0.unix < midnightMinus10m + 600 && $0.method != .unavailable
        }
        XCTAssertEqual(workoutScored.count, 5, "Workout evidence must remain in the full timeline")
        XCTAssertEqual(beforeMidnight.awakeSplit.windows, 10)
        XCTAssertEqual(beforeMidnight.outsideWorkoutSplit.windows, 5)
        XCTAssertEqual(beforeMidnight.awakeSplit.measuredDurationSeconds - beforeMidnight.outsideWorkoutSplit.measuredDurationSeconds, 300)
        XCTAssertEqual(beforeMidnight.outsideWorkoutSplit.dateKey, "2026-06-10")
        let offWristScored = result.minutes.filter {
            $0.unix >= midnightMinus10m + 600 && $0.unix < midnightMinus10m + 900 && $0.method != .unavailable
        }
        XCTAssertTrue(offWristScored.isEmpty, "Off-wrist gap must not be scored")

        // Only the matching verified band's live evidence can enter this result.
        let verifiedLiveMinutes = result.minutes.filter { $0.usesLiveTransport }
        XCTAssertEqual(verifiedLiveMinutes.count, 5)
        XCTAssertTrue(verifiedLiveMinutes.allSatisfy {
            $0.source == .type40 && $0.hr == 64 && $0.method != .unavailable
        })
        XCTAssertEqual(result.liveEvidenceToken, tokenA)

        // Personal rows replay exactly, while device-scoped transport minutes
        // must never leak into the unscoped personal archive.
        let persisted = try StressStore.persistPersonalArchive(result, to: db)
        XCTAssertGreaterThan(persisted, 0)
        let replayed = StressStore.replayPersonalArchive(
            database: db,
            from: midnightMinus10m,
            through: nowUnix
        )
        let expectedPersonal = result.minutes.filter {
            $0.unix >= midnightMinus10m && $0.unix <= nowUnix && !$0.usesLiveTransport
        }
        XCTAssertEqual(expectedPersonal.count, 15)
        XCTAssertEqual(replayed, expectedPersonal)
        XCTAssertFalse(replayed.contains { $0.usesLiveTransport })

        let latestAfterMidnight = StressStore.latest(database: db, deviceID: nil, atOrBefore: nowUnix)
        XCTAssertNotNil(latestAfterMidnight)
        XCTAssertGreaterThanOrEqual(latestAfterMidnight?.unix ?? 0, midnightMinus10m + 600)
    }

    // MARK: - 2. Strain Reconciliation Lifecycle (Accumulation -> Batch Merge -> Authoritative Correction -> Midnight Reset)

    func testStrainReconciliationLifecycleAndMidnightRollover() {
        let rhr = 55.0
        let maxHR = 190.0
        var liveRaw = 0.0
        for _ in 0..<600 {
            liveRaw = WhoopDerivedStrain.accumulateStep(
                currentRaw: liveRaw, hr: 152, deltaSeconds: 1.0, restingHR: rhr, maxHR: maxHR
            )
        }
        guard !WhoopDerivedStrain.lookup.isEmpty else {
            // Lookup resource lives in app bundle; verify monotonic raw accumulator even if bundle lookup unavailable
            XCTAssertGreaterThan(liveRaw, 0)
            return
        }
        let liveScore = WhoopDerivedStrain.display(raw: liveRaw) ?? 0
        XCTAssertGreaterThan(liveScore, 0)

        // Same-day non-authoritative batch that is lower than live accumulator keeps live strain
        let merged = WhoopDerivedStrain.reconcileLive(
            batch: max(0, liveScore - 1.0),
            liveDateKey: "2026-06-10",
            todayKey: "2026-06-10",
            raw: liveRaw,
            score: liveScore,
            authoritativeBatch: false
        )
        XCTAssertGreaterThanOrEqual(merged?.score ?? 0, liveScore)

        // Authoritative full-day batch after repaired sleep/archive bounds can adjust downward cleanly
        let corrected = WhoopDerivedStrain.reconcileLive(
            batch: 4.2,
            liveDateKey: "2026-06-10",
            todayKey: "2026-06-10",
            raw: liveRaw,
            score: liveScore,
            authoritativeBatch: true
        )
        XCTAssertEqual(corrected?.score ?? -1, 4.2, accuracy: 0.2)

        // Across midnight (liveDateKey != todayKey), yesterday's live accumulator never leaks into today
        let rollover = WhoopDerivedStrain.reconcileLive(
            batch: 0.4,
            liveDateKey: "2026-06-09",
            todayKey: "2026-06-10",
            raw: liveRaw,
            score: liveScore,
            authoritativeBatch: false
        )
        XCTAssertEqual(rollover?.score ?? -1, 0.4, accuracy: 0.2)
    }

    // MARK: - 3. VO2 Migration Lifecycle (Legacy UserDefaults Migration, Qualification, 30d Expiry & Corrupt File Protection)

    func testVO2ArchiveMigrationReEvaluation30DayWindowAndCorruptProtection() throws {
        let dir = tempURL("vo2-lifecycle").deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "strap.vo2.lifecycle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let runEnd = Date(timeIntervalSince1970: 1_780_001_000)
        let runStart = runEnd.addingTimeInterval(-900)
        var points: [GPSRunPoint] = []
        for idx in stride(from: 0, through: 900, by: 10) {
            points.append(GPSRunPoint(
                latitude: 28.5 + Double(idx) * 0.00003,
                longitude: 77.2,
                unix: runStart.timeIntervalSince1970 + Double(idx),
                accuracyMeters: 4.0,
                altitudeMeters: 215.0,
                verticalAccuracyMeters: 4.0
            ))
        }
        let legacyRun = GPSRunRecord(
            id: UUID(),
            startedAt: runStart,
            endedAt: runEnd,
            movingSeconds: 900,
            distanceMeters: 2_800,
            splitSeconds: [320, 322, 321],
            route: points,
            watchMetrics: GPSRunRecord.WatchMetrics(
                lastHeartRate: 155,
                activeEnergyKcal: 180,
                savedToAppleHealth: true,
                cadenceSpm: 172,
                qualifiedStrain: nil,
                meanHeartRate: 154,
                heartRateSampleCount: 850,
                heartRateCoverageSeconds: 880
            ),
            vo2Observation: nil
        )
        let legacyKey = "strap.gps.runs.v1"
        defaults.set(try JSONEncoder().encode([legacyRun]), forKey: legacyKey)

        // Migration loads legacy UserDefaults, writes v2 archive, and removes legacy defaults key
        let history = GPSRunHistory(defaults: defaults, directory: dir)
        let migrated = history.all()
        XCTAssertEqual(migrated.count, 1)
        XCTAssertNil(migrated.first?.vo2Observation)
        XCTAssertNil(defaults.data(forKey: legacyKey))

        // Evaluate qualified observation & save upgraded record
        let eval = RunningVO2Evaluator.evaluate(
            run: legacyRun,
            bandHeartRates: [],
            restingHR: 54,
            maxHR: 192,
            nowUnix: Int(runEnd.timeIntervalSince1970) + 60
        )
        let obs = try XCTUnwrap(eval.observation, "Expected qualified Watch HR steady run VO2 observation")
        var upgraded = legacyRun
        upgraded.vo2Observation = obs
        XCTAssertTrue(history.save(upgraded))
        XCTAssertEqual(history.all().first?.vo2Observation?.runID, legacyRun.id)

        // Corrupt v2 archive on disk must fail closed without erasing or reverting to old data
        let v2File = dir.appendingPathComponent("Strap", isDirectory: true).appendingPathComponent("gps-runs-v2.json")
        try Data("not-valid-json".utf8).write(to: v2File)
        XCTAssertFalse(history.save(upgraded), "Saving over unreadable archive must refuse overwrite")
        XCTAssertEqual(try Data(contentsOf: v2File), Data("not-valid-json".utf8))

        // MetricTimeline mixes running VO2 on run day and Uth fallback only on sleep days without running VO2
        let cal = nyCalendar
        let runDayKey = JournalStore.dayKey(for: runEnd, calendar: cal)
        let nextDay = runEnd.addingTimeInterval(86_400)
        let nextDayKey = JournalStore.dayKey(for: nextDay, calendar: cal)
        let days = [
            DayMetrics(dateKey: runDayKey, state: "sleep", restingHR: 54, lnRMSSD: log(55), hrvWindowSeconds: 300, sleepHours: 8, sleepStartUnix: nil, sleepEndUnix: nil, strain: 8, steps: 10_000),
            DayMetrics(dateKey: nextDayKey, state: "sleep", restingHR: 54, lnRMSSD: log(55), hrvWindowSeconds: 300, sleepHours: 8, sleepStartUnix: nil, sleepEndUnix: nil, strain: 4, steps: 7_000),
        ]
        let pointsTimeline = MetricTimeline.make(
            days: days, live: [], manual: [], caloriesByDay: [:],
            ending: nextDay, count: 2, sleepNeedHours: 8, maxHR: 192,
            runningVO2Observations: [obs], calendar: cal
        )
        XCTAssertEqual(try XCTUnwrap(pointsTimeline[0].vo2), obs.value, accuracy: 0.0001)
        XCTAssertNotNil(pointsTimeline[1].vo2)

        // 30-day expiry removes outdated VO2 trend points across >= 3 distinct days
        let day1Obs = obs
        let day2Obs = RunningVO2Observation(
            runID: UUID(), unix: Int(runEnd.timeIntervalSince1970) + 86_400, value: obs.value + 0.5,
            method: obs.method, hrSource: obs.hrSource, speedMetersPerSecond: obs.speedMetersPerSecond,
            meanHeartRate: obs.meanHeartRate, restingHeartRate: obs.restingHeartRate, maxHeartRate: obs.maxHeartRate,
            reserveFraction: obs.reserveFraction, durationSeconds: obs.durationSeconds, distanceMeters: obs.distanceMeters,
            netGrade: 0, meanAbsoluteGrade: 0, hrSampleCount: obs.hrSampleCount, hrCoverageFraction: 1,
            splitPaceCV: 0.01, evaluatedAtUnix: Int(runEnd.timeIntervalSince1970)
        )
        let day3Obs = RunningVO2Observation(
            runID: UUID(), unix: Int(runEnd.timeIntervalSince1970) + 172_800, value: obs.value + 1.0,
            method: obs.method, hrSource: obs.hrSource, speedMetersPerSecond: obs.speedMetersPerSecond,
            meanHeartRate: obs.meanHeartRate, restingHeartRate: obs.restingHeartRate, maxHeartRate: obs.maxHeartRate,
            reserveFraction: obs.reserveFraction, durationSeconds: obs.durationSeconds, distanceMeters: obs.distanceMeters,
            netGrade: 0, meanAbsoluteGrade: 0, hrSampleCount: obs.hrSampleCount, hrCoverageFraction: 1,
            splitPaceCV: 0.01, evaluatedAtUnix: Int(runEnd.timeIntervalSince1970)
        )
        let activeTrend = RunningVO2Evaluator.trend(
            from: [day1Obs, day2Obs, day3Obs],
            nowUnix: day3Obs.unix + 3600
        )
        XCTAssertNotNil(activeTrend)
        let expiredTrend = RunningVO2Evaluator.trend(
            from: [day1Obs, day2Obs, day3Obs],
            nowUnix: day3Obs.unix + 35 * 86_400
        )
        XCTAssertNil(expiredTrend, "All running VO2 observations older than 30d window must expire trend")
    }

    // MARK: - 4. Healthspan Eligibility Lifecycle (Profile Gates, 4-Night/4-Day Coverage, Live+Detected Dedup)

    func testHealthspanEligibilityGatesAndWorkoutDedup() {
        let cal = nyCalendar
        let asOf = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!
        var days: [DayMetrics] = []
        for offset in 0..<4 {
            let d = cal.date(byAdding: .day, value: -offset, to: asOf)!
            days.append(DayMetrics(
                dateKey: JournalStore.dayKey(for: d, calendar: cal),
                state: "sleep", restingHR: 56, lnRMSSD: log(60),
                hrvWindowSeconds: 300, sleepHours: 7.5,
                sleepStartUnix: nil, sleepEndUnix: nil, strain: 6.0, steps: 8_000
            ))
        }
        let workoutStart = Int(asOf.timeIntervalSince1970) - 3_600
        let workoutEnd = workoutStart + 1_200
        let detected = [
            ActivitySession(startUnix: workoutStart, endUnix: workoutEnd, kind: "run", steps: 2000, meanHR: 162, walkTicks: 0, runTicks: 1200)
        ]
        // Overlapping live recording must deduplicate instead of inflating activity days/minutes
        let overlappingLive = [
            LiveActivityRecord(
                dateKey: JournalStore.dayKey(for: asOf, calendar: cal),
                startedUnix: workoutStart + 60,
                endedUnix: workoutEnd + 60,
                meanHR: 162,
                maxHR: 175,
                beats: 3200,
                hrv: HrvResult.empty,
                zoneSeconds: [0, 0, 200, 700, 300]
            )
        ]

        // Missing profile age/sex blocks evaluation
        XCTAssertEqual(
            FitnessAgeModel.evaluate(age: 32, sex: .male, ageConfirmed: false, days: days, detected: detected, live: [], asOf: asOf),
            .blocked(.missingProfile)
        )
        // Insufficient coverage (< 4 resting nights) blocks evaluation
        XCTAssertEqual(
            FitnessAgeModel.evaluate(age: 32, sex: .male, ageConfirmed: true, days: Array(days.prefix(3)), detected: detected, live: [], asOf: asOf),
            .blocked(.insufficientCoverage(restingNights: 3, stepDays: 3))
        )
        // Short < 10 min workout counts as missing qualified workout
        let shortWorkout = [ActivitySession(startUnix: workoutStart, endUnix: workoutStart + 500, kind: "walk", steps: 500, meanHR: 110, walkTicks: 500, runTicks: 0)]
        XCTAssertEqual(
            FitnessAgeModel.evaluate(age: 32, sex: .male, ageConfirmed: true, days: days, detected: shortWorkout, live: [], asOf: asOf),
            .blocked(.missingWorkout)
        )

        // Ready evaluation deduplicates overlapping detected + live workout into 1 exercise day
        let singleReady = FitnessAgeModel.evaluate(
            age: 32, sex: .male, ageConfirmed: true, days: days, detected: detected, live: [], asOf: asOf
        ).snapshot
        let dedupedReady = FitnessAgeModel.evaluate(
            age: 32, sex: .male, ageConfirmed: true, days: days, detected: detected, live: overlappingLive, asOf: asOf
        ).snapshot
        XCTAssertNotNil(singleReady)
        XCTAssertEqual(dedupedReady?.exerciseDays, 1)
        XCTAssertEqual(dedupedReady?.physicalActivityIndex, singleReady?.physicalActivityIndex)
    }

    // MARK: - 5. Coach Publication & Scope Isolation Lifecycle

    func testCoachSnapshotPublicationAndContextIsolation() {
        var ctx = CoachConversationContext()
        let sharedScope = CoachConversationContext.Scope(engine: "groq", sharesHealth: true)
        let privateScope = CoachConversationContext.Scope(engine: "groq", sharesHealth: false)
        let onDeviceScope = CoachConversationContext.Scope(engine: "on_device", sharesHealth: true)

        ctx.record(question: "Why was my HRV 42 ms?", answer: "Resting load looked high.", for: sharedScope)
        XCTAssertEqual(ctx.turns(for: sharedScope).count, 2)
        XCTAssertTrue(ctx.turns(for: privateScope).isEmpty, "Revoking health context sharing must isolate prior health turns")
        XCTAssertTrue(ctx.turns(for: onDeviceScope).isEmpty, "Switching engine scope must stay isolated")

        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let snapUnavailable = CoachBiometricSnapshotBuilder.build(
            days: [], recoveryScore: nil, dayStrain: nil, lastCaptureHRV: nil, measuredRHR: nil,
            recordedNights: [], detectedActivities: [], now: now, calendar: nyCalendar
        )
        XCTAssertTrue(snapUnavailable.contains("Recovery: Pending"))
        XCTAssertTrue(snapUnavailable.contains("Live Day Strain: Unavailable"))
        XCTAssertTrue(snapUnavailable.contains("Latest qualified nightly HRV: Unavailable"))
        XCTAssertFalse(snapUnavailable.contains("NaN"))
    }
}
