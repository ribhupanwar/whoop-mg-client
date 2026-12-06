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
}
