import XCTest
@testable import Strap

/// Regression tests for early-evening fragmented sleep onset, latched state=3
/// after brief nocturnal arousal, and terminal band-up wake detection across a
/// short telemetry/HR dropout gap. Synthetic records only.
final class SleepEarlyEveningAndWakeGapRegressionTests: XCTestCase {
    private var istCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }

    private func makeUnix(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Int {
        Int(istCalendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        ))!.timeIntervalSince1970)
    }

    private func row(
        _ unix: Int,
        hr: Int = 76,
        accel: Double = 0.007,
        state: Int? = 2,
        wearing: Bool = true
    ) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18,
                flags: wearing ? 0x80 : 0x00,
                recordIndex: UInt32(max(0, unix)),
                unix: UInt32(max(0, unix)),
                subsecQ15: 0
            ),
            heartRate: wearing ? hr : 0,
            rrIntervalsMS: wearing && hr > 0 ? [60_000 / hr] : [],
            dynamicAccelG: accel,
            gravityXG: 0,
            gravityYG: 0,
            gravityZG: 1,
            stepCounter: nil,
            stepCadence: nil,
            activityClass: 0,
            skinTempC: nil,
            tempAux1C: nil,
            tempAux2C: nil,
            sleepStateByte: state.map { $0 << 4 },
            sleepState: state,
            cardiacFlags: nil,
            hrQualityFlags: nil,
            spo2CandidateRaw: nil,
            spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil,
            psnrB: nil,
            psnrA: nil
        )
    }

    func testEarlyEveningFragmentedOnsetWithLatchedStateThreeSurvivesAndExcludesAwakeInBed() throws {
        let activeStart = makeUnix(2026, 12, 5, 21, 0)
        let settleStart = makeUnix(2026, 12, 5, 21, 34)
        let sleepOnset = makeUnix(2026, 12, 5, 21, 37)
        let state2Start = makeUnix(2026, 12, 5, 21, 52)
        let arousal1Start = makeUnix(2026, 12, 5, 22, 36)
        let seg1Start = makeUnix(2026, 12, 5, 22, 41)
        let seg1State2 = makeUnix(2026, 12, 5, 23, 34)
        let arousal2Start = makeUnix(2026, 12, 6, 0, 10)
        let seg2Start = makeUnix(2026, 12, 6, 0, 34)
        let wakeStart = makeUnix(2026, 12, 6, 4, 19)
        let bandUpStart = makeUnix(2026, 12, 6, 4, 21)
        let gapStart = makeUnix(2026, 12, 6, 4, 31)
        let gapEnd = makeUnix(2026, 12, 6, 4, 32)
        let archiveEnd = makeUnix(2026, 12, 6, 4, 54)

        var rows: [V18Sample] = []
        // Active waking reference (~89 bpm)
        rows += (activeStart..<settleStart).map { row($0, hr: 89, accel: 0.20, state: 0) }
        // Brief settling lead (3m) then physiological sleep onset (21:37) with delayed state=2 (21:52)
        rows += (settleStart..<sleepOnset).map { row($0, hr: 86, accel: 0.01, state: 0) }
        rows += (sleepOnset..<state2Start).map { row($0, hr: 78, accel: 0.007, state: 1) }
        rows += (state2Start..<arousal1Start).map { row($0, hr: 75, accel: 0.007, state: 2) }
        // Brief 5-minute arousal (triggers HR splitter)
        rows += (arousal1Start..<seg1Start).map { row($0, hr: 96, accel: 0.06, state: 3) }
        // Quiet low-HR rest with firmware-latched state=3 (22:41..23:34) followed by state=2 (23:34..00:10)
        rows += (seg1Start..<seg1State2).map { row($0, hr: 78, accel: 0.008, state: 3) }
        rows += (seg1State2..<arousal2Start).map { row($0, hr: 77, accel: 0.010, state: 2) }
        // Second brief arousal (24m gap)
        rows += (arousal2Start..<seg2Start).map { row($0, hr: 90, accel: 0.05, state: 3) }
        // Main overnight block
        rows += (seg2Start..<wakeStart).map { row($0, hr: 76, accel: 0.007, state: 2) }
        // Morning wake at 04:19 -> band state=3 at 04:21 -> 50s gap + 10s hr=0 -> 22m state=0
        rows += (wakeStart..<bandUpStart).map { row($0, hr: 95, accel: 0.12, state: 2) }
        rows += (bandUpStart..<gapStart).map { row($0, hr: 100, accel: 0.07, state: 3) }
        rows += (gapEnd..<(gapEnd + 10)).map { row($0, hr: 0, accel: 0.007, state: 0, wearing: false) }
        rows += ((gapEnd + 10)..<archiveEnd).map { row($0, hr: 94, accel: 0.03, state: 0) }

        var trace: [[String: Any]] = []
        let periods = SleepDetect.detect(rows, calendar: istCalendar, traceSink: { trace.append($0) })
        XCTAssertEqual(periods.count, 1)
        let night = try XCTUnwrap(periods.first)
        XCTAssertLessThanOrEqual(abs(night.startUnix - sleepOnset), 60,
                                 "Early-evening sleep onset must survive 90-min and latched-state=3 gates")
        XCTAssertLessThanOrEqual(night.endUnix, bandUpStart,
                                 "Morning wake before brief telemetry gap + state=0 suffix must trim awake tail")
        XCTAssertTrue(trace.contains { ($0["gate"] as? String) == "earlyEvening90Min" && ($0["verdict"] as? String) == "qualified" })
        XCTAssertTrue(trace.contains { ($0["gate"] as? String) == "leadingUp" && ($0["verdict"] as? String) == "retained" })
    }

    func testEarlyEveningAwakeInBedWithoutStateTwoRemainsRejected() {
        let activeStart = makeUnix(2026, 12, 5, 20, 30)
        let restStart = makeUnix(2026, 12, 5, 21, 15)
        let restEnd = makeUnix(2026, 12, 5, 22, 20) // 65 min (< 90 min), state=1 only
        var rows = (activeStart..<restStart).map { row($0, hr: 90, accel: 0.22, state: 0) }
        rows += (restStart..<restEnd).map { row($0, hr: 76, accel: 0.008, state: 1) }

        var trace: [[String: Any]] = []
        let periods = SleepDetect.detect(rows, calendar: istCalendar, traceSink: { trace.append($0) })
        XCTAssertTrue(periods.isEmpty, "Unconfirmed pre-22:00 rest under 90 minutes must remain rejected")
        XCTAssertTrue(trace.contains { ($0["gate"] as? String) == "earlyEvening90Min" && ($0["verdict"] as? String) == "dropped" })
    }

    func testEarlyEveningDisjointQuietAndMovingStateTwoDoesNotBypassNinetyMinuteGate() {
        let activeStart = makeUnix(2026, 12, 5, 20, 30)
        let restStart = makeUnix(2026, 12, 5, 21, 15)
        let restEnd = makeUnix(2026, 12, 5, 22, 20) // 65 min (< 90 min)
        let firstMove = restStart + 20 * 60
        let secondQuiet = firstMove + 5 * 60
        let secondMove = secondQuiet + 20 * 60
        let finalQuiet = secondMove + 5 * 60

        var rows = (activeStart..<restStart).map { row($0, hr: 90, accel: 0.22, state: 0) }
        // All rest rows declare state 2, but quiet evidence is split into
        // 20/20/15-minute runs by two gap-closed five-minute moving bouts.
        // Total quiet time is 55 minutes; longest contiguous quiet time is 20.
        rows += (restStart..<firstMove).map { row($0, accel: 0.008, state: 2) }
        rows += (firstMove..<secondQuiet).map { row($0, accel: 0.12, state: 2) }
        rows += (secondQuiet..<secondMove).map { row($0, accel: 0.008, state: 2) }
        rows += (secondMove..<finalQuiet).map { row($0, accel: 0.12, state: 2) }
        rows += (finalQuiet..<restEnd).map { row($0, accel: 0.008, state: 2) }

        var trace: [[String: Any]] = []
        let periods = SleepDetect.detect(rows, calendar: istCalendar, traceSink: { trace.append($0) })
        XCTAssertTrue(periods.isEmpty,
                      "Disjoint quiet fragments must not combine with moving state-2 rows to bypass the 90-minute gate")
        XCTAssertTrue(trace.contains {
            ($0["gate"] as? String) == "earlyEvening90Min" && ($0["verdict"] as? String) == "dropped"
        })
        XCTAssertFalse(trace.contains {
            ($0["gate"] as? String) == "earlyEvening90Min" && ($0["verdict"] as? String) == "qualified"
        })
    }

    func testQuietAwakeInBedStateThreeWithoutPriorSleepIsTrimmed() throws {
        let activeStart = makeUnix(2026, 12, 5, 22, 15)
        let awakeLeadStart = makeUnix(2026, 12, 5, 22, 45)
        let sleepStart = makeUnix(2026, 12, 5, 23, 25) // 40m quiet state=3 lead at initial bedtime
        let sleepEnd = makeUnix(2026, 12, 6, 1, 25)
        var rows = (activeStart..<awakeLeadStart).map { row($0, hr: 92, accel: 0.22, state: 0) }
        // Motionless state=3 with only a small (2 bpm) HR difference vs later sleep,
        // and NO preceding state=2 sleep: must still be trimmed as uncorroborated awake-in-bed.
        rows += (awakeLeadStart..<sleepStart).map { row($0, hr: 78, accel: 0.008, state: 3) }
        rows += (sleepStart..<sleepEnd).map { row($0, hr: 76, accel: 0.008, state: 2) }

        var trace: [[String: Any]] = []
        let periods = SleepDetect.detect(rows, calendar: istCalendar, traceSink: { trace.append($0) })
        XCTAssertEqual(periods.count, 1)
        let night = try XCTUnwrap(periods.first)
        XCTAssertEqual(night.startUnix, sleepStart,
                       "Quiet state=3 at initial bedtime without prior sleep must not be retained as sleep")
        XCTAssertTrue(trace.contains { ($0["gate"] as? String) == "leadingUp" && ($0["verdict"] as? String) == "trimmed" })
    }

    func testQuietStateThreeFollowedByStateOneWithoutStateTwoIsTrimmedAndRejected() {
        let activeStart = makeUnix(2026, 12, 5, 22, 15)
        let awakeLeadStart = makeUnix(2026, 12, 5, 22, 45)
        let stillStart = makeUnix(2026, 12, 5, 23, 15) // 30m state=3 + 35m state=1, zero state=2
        let stillEnd = makeUnix(2026, 12, 5, 23, 50)
        var rows = (activeStart..<awakeLeadStart).map { row($0, hr: 92, accel: 0.22, state: 0) }
        rows += (awakeLeadStart..<stillStart).map { row($0, hr: 78, accel: 0.008, state: 3) }
        rows += (stillStart..<stillEnd).map { row($0, hr: 76, accel: 0.008, state: 1) }

        XCTAssertTrue(SleepDetect.detect(rows, calendar: istCalendar).isEmpty,
                      "Quiet state=3 followed only by state=1 without confirmed state=2 must remain excluded")
    }

    func testStandaloneSplitEveningFragmentUnderSixtyMinutesAfterBacktrackIsPruned() {
        let activeStart = makeUnix(2026, 12, 5, 20, 30)
        let leadStart = makeUnix(2026, 12, 5, 21, 0)
        let state2Start = makeUnix(2026, 12, 5, 21, 15)
        let restEnd = makeUnix(2026, 12, 5, 22, 5) // 65m raw, 50m after trim, no following sleep
        var rows = (activeStart..<leadStart).map { row($0, hr: 92, accel: 0.25, state: 0) }
        rows += (leadStart..<state2Start).map { row($0, hr: 83, accel: 0.01, state: 1) }
        rows += (state2Start..<restEnd).map { row($0, hr: 72, accel: 0.008, state: 2) }
        rows += (restEnd..<(restEnd + 900)).map { row($0, hr: 92, accel: 0.25, state: 0) }

        XCTAssertTrue(SleepDetect.detect(rows, calendar: istCalendar).isEmpty,
                      "A <60 min fragment that does not merge into overnight sleep must not survive alone")
    }

    func testAfternoonSixtyFiveMinuteRestWithFiveMinuteStateTwoIsRejected() {
        let activeStart = makeUnix(2026, 12, 5, 12, 45)
        let restStart = makeUnix(2026, 12, 5, 13, 0)
        let restEnd = makeUnix(2026, 12, 5, 14, 5) // 65m (< 90m) daytime rest
        var rows = (activeStart..<restStart).map { row($0, hr: 92, accel: 0.25, state: 0) }
        rows += (restStart..<restEnd).map { unix in
            row(unix, hr: 72, accel: 0.008, state: unix < restStart + 360 ? 2 : 1)
        }
        XCTAssertTrue(SleepDetect.detect(rows, calendar: istCalendar).isEmpty,
                      "Afternoon <90 min rest with only a 6-min state=2 segment must stay rejected")
    }

    func testExtendedWasoMergesCorroboratedSubSixtyMinuteReturnAndRejectsUncorroborated() {
        let start1 = makeUnix(2026, 12, 5, 23, 0)
        let end1 = makeUnix(2026, 12, 6, 3, 0) - 1
        let start2 = makeUnix(2026, 12, 6, 4, 15) // 75m WASO (< 06:00)
        let end2 = start2 + 48 * 60 - 1 // 48m (< 60m) corroborated return

        let p1 = SleepPeriod(startUnix: start1, endUnix: end1, quietFraction: 0.9, meanHR: 60, wakeEvents: 0)
        let p2 = SleepPeriod(startUnix: start2, endUnix: end2, quietFraction: 0.9, meanHR: 60, wakeEvents: 0)

        let gap = ((end1 + 1)..<start2).map { row($0, hr: 74, accel: 0.02, state: 3) }
        let strongReturn = (start2...end2).map { row($0, hr: 60, accel: 0.008, state: 2) }
        var trace: [[String: Any]] = []
        let merged = SleepDetect.mergeNocturnalPeriods([p1, p2], samples: gap + strongReturn,
                                                       calendar: istCalendar, traceSink: { trace.append($0) })
        XCTAssertEqual(merged.count, 1, "48m strong state-2 return across 75m quiet WASO should merge")
        XCTAssertEqual(merged.first?.startUnix, start1)
        XCTAssertEqual(merged.first?.endUnix, end2)
        XCTAssertTrue(trace.contains { ($0["gate"] as? String) == "wasoMerge" && ($0["verdict"] as? String) == "passed" })

        let uncorroboratedReturn = (start2...end2).map { row($0, hr: 60, accel: 0.008, state: 1) }
        var droppedTrace: [[String: Any]] = []
        let unmerged = SleepDetect.mergeNocturnalPeriods([p1, p2], samples: gap + uncorroboratedReturn,
                                                         calendar: istCalendar, traceSink: { droppedTrace.append($0) })
        XCTAssertEqual(unmerged.count, 2, "Sub-60m return without state-2 quiet corroboration must not merge")
        XCTAssertTrue(droppedTrace.contains { ($0["gate"] as? String) == "wasoMerge" && ($0["verdict"] as? String) == "dropped" })
    }

    func testDaytimeActigraphyPrefixSleepRollsGapAtWakeAndExtendedAwakeTailFinalizeDec05Pipeline() throws {
        // Mirrors real Dec 5-6 hardware structure:
        // 1) Daytime sedentary run gap-closed into evening (fullRun starts in hour 11)
        // 2) Active pre-bed baseline 21:20..21:37, bedtime onset at 21:37, delayed state=2 at 21:51
        // 3) 59-min initial evening segment (21:37..22:36) with brief 5-sec posture rolls inside state=2
        // 4) Arousal 22:36..22:41 -> latched state=3 -> overnight through 04:18:52
        // 5) Wake at 04:18:53 -> state=3 04:21..04:31 -> 61s gap at 04:31..04:32 -> 41m awake state=0 until 05:13
        let daytimeStart = makeUnix(2026, 12, 5, 11, 35)
        let eveningMoveStart = makeUnix(2026, 12, 5, 21, 28)
        let settleStart = makeUnix(2026, 12, 5, 21, 37, 17)
        let stillStart = makeUnix(2026, 12, 5, 21, 39, 18)
        let state2Start = makeUnix(2026, 12, 5, 21, 51, 48)
        let arousal1Start = makeUnix(2026, 12, 5, 22, 36, 17)
        let seg1Start = makeUnix(2026, 12, 5, 22, 41, 17)
        let seg1State2 = makeUnix(2026, 12, 5, 23, 33, 48)
        let arousal2Start = makeUnix(2026, 12, 6, 0, 10, 17)
        let seg2Start = makeUnix(2026, 12, 6, 0, 34, 17)
        let wakeStart = makeUnix(2026, 12, 6, 4, 18, 53)
        let bandUpStart = makeUnix(2026, 12, 6, 4, 21, 19)
        let gapStart = makeUnix(2026, 12, 6, 4, 31, 31)
        let gapEnd = makeUnix(2026, 12, 6, 4, 32, 22)
        let extendedWakeEnd = makeUnix(2026, 12, 6, 5, 13, 0)
        let morningWalkEnd = makeUnix(2026, 12, 6, 5, 45, 0)

        func variedRow(_ unix: Int, hr: Int, accel: Double, state: Int?, wearing: Bool = true) -> V18Sample {
            let rr = hr > 0 && wearing ? [60_000 / hr + (unix.isMultiple(of: 2) ? 25 : -25)] : []
            return V18Sample(
                header: BandRecordHeader(
                    version: 18,
                    flags: wearing ? 0x80 : 0x00,
                    recordIndex: UInt32(max(0, unix)),
                    unix: UInt32(max(0, unix)),
                    subsecQ15: 0
                ),
                heartRate: wearing ? hr : 0,
                rrIntervalsMS: rr,
                dynamicAccelG: accel,
                gravityXG: 0,
                gravityYG: 0,
                gravityZG: 1,
                stepCounter: nil,
                stepCadence: nil,
                activityClass: 0,
                skinTempC: 34.0,
                tempAux1C: nil,
                tempAux2C: nil,
                sleepStateByte: state.map { $0 << 4 },
                sleepState: state,
                cardiacFlags: nil,
                hrQualityFlags: nil,
                spo2CandidateRaw: nil,
                spo2CandidatePct: nil,
                spo2CandidateKind: .absent,
                signalQualityLogVariance: nil,
                psnrB: nil,
                psnrA: nil
            )
        }

        var rows: [V18Sample] = []
        // Daytime sedentary desk periods with <5m movement intervals keep fullRun unbroken from 11:35
        rows += (daytimeStart..<eveningMoveStart).map { u in
            let offset = (u - daytimeStart) % (45 * 60)
            let isBriefMove = offset >= 43 * 60
            return variedRow(u, hr: isBriefMove ? 95 : 88, accel: isBriefMove ? 0.14 : 0.02, state: 0)
        }
        rows += (eveningMoveStart..<settleStart).map { variedRow($0, hr: 91, accel: 0.22, state: 0) }
        rows += (settleStart..<stillStart).map { variedRow($0, hr: 80, accel: 0.007, state: 0) }
        rows += (stillStart..<state2Start).map { variedRow($0, hr: 76, accel: 0.007, state: 1) }
        rows += (state2Start..<arousal1Start).map { u in
            // Normal brief 5-second sleep posture shifts every 10 minutes inside state=2
            let inRoll = ((u - state2Start) % 600) >= 595
            return variedRow(u, hr: inRoll ? 80 : 75, accel: inRoll ? 0.25 : 0.007, state: 2)
        }
        rows += (arousal1Start..<seg1Start).map { variedRow($0, hr: 99, accel: 0.07, state: 3) }
        rows += (seg1Start..<seg1State2).map { variedRow($0, hr: 79, accel: 0.007, state: 3) }
        rows += (seg1State2..<arousal2Start).map { variedRow($0, hr: 78, accel: 0.010, state: 2) }
        rows += (arousal2Start..<seg2Start).map { variedRow($0, hr: 90, accel: 0.05, state: 3) }
        rows += (seg2Start..<wakeStart).map { variedRow($0, hr: 74, accel: 0.007, state: 2) }
        // Morning wake with 61s packet dropout at 04:31..04:32 followed by 41m awake state=0
        rows += (wakeStart..<bandUpStart).map { variedRow($0, hr: 96, accel: 0.14, state: 2) }
        rows += (bandUpStart..<gapStart).map { variedRow($0, hr: 100, accel: 0.06, state: 3) }
        rows += (gapEnd..<extendedWakeEnd).map { variedRow($0, hr: 88, accel: 0.025, state: 0) }
        rows += (extendedWakeEnd..<morningWalkEnd).map { variedRow($0, hr: 98, accel: 0.20, state: 0) }

        var summary = CaptureSummary.make(samples: rows, sex: .unspecified, maxHR: nil, sleepCalendar: istCalendar)
        let session = try XCTUnwrap(summary.latestSleepSession)
        XCTAssertLessThanOrEqual(abs(session.startUnix - settleStart), 60,
                                 "True 21:37 onset must survive daytime actigraphy merge and brief sleep rolls")
        XCTAssertLessThanOrEqual(abs(session.endUnix - wakeStart), 10,
                                 "Final wake at 04:18:53 must survive 61s gap and >30m awake state=0 tail")
        XCTAssertTrue(session.isComplete)
        XCTAssertFalse(summary.latestSleepWakePending, "Observed morning wake must clear Wake Confirmation Pending")
        XCTAssertFalse(summary.latestSleepOnsetPending)
        XCTAssertFalse(summary.latestSleepPublicationPending)

        let days = DailyAnalysis.metrics(
            from: rows,
            sex: .unspecified,
            maxHR: nil,
            calendar: istCalendar,
            analyzedSleepSessions: summary.sleepSessions,
            retainedPendingSleepIDs: summary.unscoredSleepSessionIDs
        )
        let report = SleepReport.analyze(samples: rows, session: session, needHours: 8, nights: [], sleepBaseline: nil)
        XCTAssertNotNil(report, "Finalized night must publish canonical SleepReport without End Sleep tap")
        let monitor = HealthMonitor.make(days: days, session: session, calendar: istCalendar)
        XCTAssertGreaterThan(monitor.availableCount, 0, "Health Monitor must not stay stuck at 0/5")
    }
}

extension SleepEarlyEveningAndWakeGapRegressionTests {
    // Synthetic elapsed-time fixture, deliberately unrelated to any personal night.
    func testWakeDominatedRestCannotBorrowLaterConfirmedSleepOnset() {
        let early = makeUnix(2025, 2, 1, 22, 0)
        let restEnd = early + 50 * 60
        let onset = restEnd + 10 * 60
        let wake = onset + 3 * 3600
        let rest = SleepPeriod(startUnix: early, endUnix: restEnd - 1,
            quietFraction: 1, meanHR: 76, wakeEvents: 0)
        let night = SleepPeriod(startUnix: onset, endUnix: wake - 1,
            quietFraction: 1, meanHR: 65, wakeEvents: 0)
        let prefix = (early..<restEnd).map { row($0, hr: 76, state: 0) }
        let gap = (restEnd..<onset).map { row($0, hr: 76, state: 0) }
        let sleep = (onset..<wake).map { row($0, hr: 65, state: 2) }
        XCTAssertTrue(SleepDetect.hasWakeDominatedPrefix(from: early, to: restEnd,
            samples: prefix))
        let merged = SleepDetect.mergeNocturnalPeriods([rest, night],
            samples: prefix + gap + sleep, calendar: istCalendar)
        XCTAssertEqual(merged.map(\.startUnix), [early, onset])
        XCTAssertEqual(merged.last?.endUnix, wake - 1)

        // Genuine corroborated early sleep remains eligible for short-gap merge.
        let confirmed = (early..<restEnd).map { row($0, hr: 65, state: 2) }
        let legitimate = SleepDetect.mergeNocturnalPeriods([rest, night],
            samples: confirmed + gap + sleep, calendar: istCalendar)
        XCTAssertEqual(legitimate.count, 1)
        XCTAssertEqual(legitimate.first?.startUnix, early)
    }

    func testUnknownOrRepeatedSparsePrefixDoesNotEstablishWakeCoverage() {
        let start = makeUnix(2025, 2, 1, 22, 0)
        let end = start + 50 * 60
        let sparse = (start..<start + 60).map { row($0, state: 0) }
        let replay = Array(repeating: sparse, count: 50).flatMap { $0 }
        XCTAssertFalse(SleepDetect.hasWakeDominatedPrefix(from: start, to: end,
            samples: replay))
        let unknown = (start..<end).map { row($0, state: nil) }
        XCTAssertFalse(SleepDetect.hasWakeDominatedPrefix(from: start, to: end,
            samples: unknown))
    }

    func testReopenedConfirmedNightRejectsWakeDominatedEarlierReplay() throws {
        let onset = makeUnix(2025, 2, 1, 23, 0)
        let wake = onset + 3 * 3600
        let early = onset - 50 * 60
        let staging = SleepStaging(segments: [
            SleepStageSegment(startUnix: onset, endUnix: wake, stage: .light)
        ], deepMinutes: 0, lightMinutes: 180, remMinutes: 0,
           wakeMinutes: 0, epochs: 360, hrCoverage: 1, reason: nil)
        let saved = SleepSession(version: 15, sourceStartUnix: onset,
            startUnix: onset, endUnix: wake, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: false, sourceEndUnix: wake,
            bandSleepConfirmed: true, timezoneIdentifier: "Asia/Kolkata")
        let reopened = try JSONDecoder().decode(SleepSession.self,
            from: JSONEncoder().encode(saved))
        XCTAssertTrue(reopened.isComplete)
        let expanded = SleepPeriod(startUnix: early, endUnix: wake - 1,
            quietFraction: 1, meanHR: 70, wakeEvents: 0)
        let prefix = (early..<onset).map { row($0, hr: 76, state: 0) }
        let sleep = (onset..<wake).map { row($0, hr: 65, state: 2) }
        let sessions = SleepSession.makeAll(samples: prefix + sleep,
            periods: [expanded], overrides: [:], previous: [reopened], calendar: istCalendar)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.startUnix, onset)
        XCTAssertEqual(sessions.first?.endUnix, wake)
        XCTAssertEqual(sessions.first?.isEdited, false)

        let confirmedPrefix = (early..<onset).map { row($0, hr: 65, state: 2) }
        let refined = SleepSession.protectingObservedOnset(expanded,
            previous: [reopened], samples: confirmedPrefix + sleep)
        XCTAssertEqual(refined.startUnix, early, "Do not permanently lock genuine earlier sleep")
    }

    func testReopenedConfirmedNightRejectsEarlierOnsetEvenWhenWakeContracts() throws {
        // Synthetic relative timing, not private retained sensor data.
        let onset = makeUnix(2025, 2, 1, 23, 0)
        let wake = onset + 3 * 3600
        let early = onset - 50 * 60
        let staging = SleepStaging(segments: [
            SleepStageSegment(startUnix: onset, endUnix: wake, stage: .light)
        ], deepMinutes: 0, lightMinutes: 180, remMinutes: 0,
           wakeMinutes: 0, epochs: 360, hrCoverage: 1, reason: nil)
        let saved = SleepSession(version: 15, sourceStartUnix: onset,
            startUnix: onset, endUnix: wake, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: false, sourceEndUnix: wake,
            bandSleepConfirmed: true, timezoneIdentifier: "Asia/Kolkata")
        let reopened = try JSONDecoder().decode(SleepSession.self,
            from: JSONEncoder().encode(saved))
        XCTAssertTrue(reopened.isComplete)
        let prefix = (early..<onset).map { row($0, hr: 76, state: 0) }
        let sleep = (onset..<wake).map { row($0, hr: 65, state: 2) }
        let rows = prefix + sleep
        for contraction in [1, 18, 60, 300] {
            let proposed = SleepPeriod(startUnix: early, endUnix: wake - 1 - contraction,
                quietFraction: 1, meanHR: 70, wakeEvents: 0)
            let protected = SleepSession.protectingObservedOnset(proposed,
                previous: [reopened], samples: rows)
            XCTAssertEqual(protected.startUnix, onset)
            XCTAssertEqual(protected.endUnix, proposed.endUnix,
                           "Onset guard must not invent a wake boundary")
            // Both the full-history and bounded morning lanes use makeAll.
            let staged = SleepSession.makeAll(samples: rows, periods: [proposed],
                overrides: [:], previous: [reopened], calendar: istCalendar)
            let morning = try XCTUnwrap(DailyAnalysis.primaryNight(staged))
            XCTAssertEqual(morning.startUnix, onset)
            XCTAssertEqual(morning.endUnix, wake - contraction)
            let reconciled = SleepSession.retainingUncovered(previous: [reopened],
                fresh: staged, coverageStart: rows.first?.unix, coverageEnd: rows.last?.unix,
                samples: rows, upgradeReconcile: true)
            XCTAssertEqual(reconciled.count, 1)
            XCTAssertEqual(reconciled.first?.startUnix, onset)
        }
        let short = SleepPeriod(startUnix: early, endUnix: onset + 600,
            quietFraction: 1, meanHR: 70, wakeEvents: 0)
        XCTAssertEqual(SleepSession.protectingObservedOnset(short,
            previous: [reopened], samples: rows).startUnix, early,
            "Do not attach a short overlapping fragment to the saved night")
        let earlierSleep = (early..<onset).map { row($0, hr: 65, state: 2) }
        let contracted = SleepPeriod(startUnix: early, endUnix: wake - 2,
            quietFraction: 1, meanHR: 65, wakeEvents: 0)
        XCTAssertEqual(SleepSession.protectingObservedOnset(contracted,
            previous: [reopened], samples: earlierSleep + sleep).startUnix, early,
            "New positive sleep evidence must remain eligible")
    }
}


extension SleepEarlyEveningAndWakeGapRegressionTests {
    // Synthetic data only: mixed wake/still rest, a measured settling
    // bridge and a delayed firmware sleep hint.
    func testUnsplitWakePrefixRepairsWithoutCorrectCache() throws {
        let early = makeUnix(2025, 6, 1, 22, 0)
        let onset = early + 60 * 60
        let hint = onset + 20 * 60
        let wake = hint + 3 * 3600
        let prefix = (early..<onset).map { unix in
            row(unix, hr: 67, accel: 0.008,
                state: (unix - early) % 180 < 120 || unix >= onset - 60 ? 0 : 1)
        }
        let bridge = (onset..<hint).map { row($0, hr: 65, accel: 0.007, state: 1) }
        let sleep = (hint..<wake).map { row($0, hr: 65, accel: 0.007, state: 2) }
        let active = ((early - 1800)..<early).map { row($0, hr: 95, accel: 0.2, state: 0) }
        let after = (wake..<(wake + 1800)).map { row($0, hr: 95, accel: 0.2, state: 0) }
        let rows = active + prefix + bridge + sleep + after
        let wide = SleepPeriod(startUnix: early, endUnix: wake - 1,
            quietFraction: 0.5, meanHR: 80, wakeEvents: 9)
        let trimmed = SleepDetect.trimmingWakeDominatedPrefix(wide, samples: rows)
        XCTAssertEqual(trimmed.startUnix, onset)
        XCTAssertEqual(trimmed.endUnix, wide.endUnix)
        XCTAssertEqual(trimmed.meanHR, 65, accuracy: 0.001)
        XCTAssertEqual(trimmed.quietFraction, 1, accuracy: 0.001)
        XCTAssertEqual(trimmed.wakeEvents, 0)

        let detected = SleepDetect.detect(rows, calendar: istCalendar)
        let fresh = SleepSession.makeAll(samples: rows, periods: detected,
            overrides: [:], calendar: istCalendar)
        let uncached = try XCTUnwrap(DailyAnalysis.primaryNight(fresh))
        XCTAssertEqual(uncached.startUnix, onset)
        XCTAssertTrue(uncached.isComplete)
        let stale = SleepSession(version: 16, sourceStartUnix: early,
            startUnix: early, endUnix: wake,
            staging: SleepStaging(segments: [
                SleepStageSegment(startUnix: early, endUnix: wake, stage: .light)
            ], deepMinutes: 0, lightMinutes: Double(wake - early) / 60,
                remMinutes: 0, wakeMinutes: 0, epochs: (wake - early) / 30,
                hrCoverage: 1, reason: nil),
            heartRate: [], movementBouts: 0, isEdited: false,
            sourceEndUnix: wake, bandSleepConfirmed: true,
            timezoneIdentifier: istCalendar.timeZone.identifier)
        XCTAssertTrue(stale.isComplete)
        let staged = SleepSession.makeAll(samples: rows, periods: detected,
            overrides: [:], previous: [stale], calendar: istCalendar)
        let repaired = SleepSession.retainingUncovered(previous: [stale], fresh: staged,
            coverageStart: rows.first?.unix, coverageEnd: rows.last?.unix,
            samples: rows, upgradeReconcile: true)
        XCTAssertEqual(repaired.count, 1)
        XCTAssertEqual(repaired.first?.version, SleepSession.algorithmVersion)
        XCTAssertEqual(repaired.first?.startUnix, onset)
        XCTAssertEqual(repaired.first?.endUnix, uncached.endUnix)
        XCTAssertEqual(repaired.first?.isEdited, false)
        let full = CaptureSummary.make(samples: rows, sex: .unspecified, maxHR: nil,
            previousSleepSessions: [stale], sleepCalendar: istCalendar)
        XCTAssertEqual(full.latestSleepSession?.startUnix, onset)
    }

    func testUnsplitPrefixTrimPreservesDelayedAndEarlierSleep() {
        let early = makeUnix(2025, 6, 1, 22, 0)
        let hint = early + 70 * 60
        let wake = hint + 2 * 3600
        let period = SleepPeriod(startUnix: early, endUnix: wake - 1,
            quietFraction: 1, meanHR: 65, wakeEvents: 0)
        let sleep = (hint..<wake).map { row($0, hr: 65, state: 2) }
        for state: Int? in [1, nil, 2] {
            let prefix = (early..<hint).map { row($0, hr: 65, state: state) }
            XCTAssertEqual(SleepDetect.trimmingWakeDominatedPrefix(period,
                samples: prefix + sleep).startUnix, early)
        }
        let earlier = (early..<hint).map {
            row($0, hr: 65, state: $0 < early + 300 ? 2 : 0)
        }
        XCTAssertEqual(SleepDetect.trimmingWakeDominatedPrefix(period,
            samples: earlier + sleep).startUnix, early)
        let sparse = (early..<hint).filter { $0.isMultiple(of: 3) }.map {
            row($0, hr: 65, state: 0)
        }
        XCTAssertEqual(SleepDetect.trimmingWakeDominatedPrefix(period,
            samples: sparse + sleep).startUnix, early)
    }
}
