import XCTest
@testable import Strap

/// Synthetic regression fixtures for the Dec 5/6 fragmented-night failure.
/// No WHOOP times are asserted as ground truth; onset is asserted only against
/// independently corroborated band-sleep evidence.
final class SleepV6Dec05RegressionTests: XCTestCase {
    private func kolkata() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }

    private func row(unix: Int, hr: Int, accel: Double, state: Int?) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18, flags: 0x80, recordIndex: UInt32(unix % 100_000),
                unix: UInt32(unix), subsecQ15: 0
            ),
            heartRate: hr,
            rrIntervalsMS: [Int(60_000 / max(1, hr))],
            dynamicAccelG: accel,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: nil,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: state,
            cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }

    private func span(from start: Int, through end: Int, hr: Int, accel: Double, state: Int?) -> [V18Sample] {
        (start...end).map { row(unix: $0, hr: hr, accel: accel, state: state) }
    }

    private func ist(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Int {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.timeZone = TimeZone(identifier: "Asia/Kolkata")
        return Int(calendar.date(from: components)!.timeIntervalSince1970)
    }

    private let calendar = Calendar.current

    func testCorroboratedFragmentedNightMergesIntoOnePeriod() {
        var decisions: [[String: Any]] = []
        var rows: [V18Sample] = []
        let base = ist(2026, 12, 5, 21, 27)

        rows += span(from: base, through: base + 9 * 60 - 1, hr: 90, accel: 0.3, state: 0)
        rows += span(from: base + 12 * 60, through: base + 23 * 60 - 1, hr: 72, accel: 0.02, state: 1)
        rows += span(from: base + 24 * 60, through: base + 1 + 72 * 60 - 1, hr: 66, accel: 0.01, state: 2)
        rows += span(from: base + 72 * 60, through: base + 1 + 125 * 60 - 1, hr: 90, accel: 0.02, state: 3)
        rows += span(from: base + 126 * 60, through: base + 1 + 164 * 60 - 1, hr: 64, accel: 0.01, state: 2)
        rows += span(from: base + 165 * 60, through: base + 1 + 185 * 60 - 1, hr: 90, accel: 0.02, state: 3)
        rows += span(from: base + 186 * 60, through: base + 1 + 410 * 60 - 1, hr: 62, accel: 0.01, state: 2)
        rows += span(from: base + 411 * 60, through: base + 420 * 60 - 1, hr: 90, accel: 0.3, state: 0)

        let periods = SleepDetect.detect(rows, traceSink: { decisions.append($0) }, calendar: kolkata())

        let segmentDurationDrops = decisions.filter {
            ($0["gate"] as? String) == "segmentDuration" && ($0["verdict"] as? String) == "dropped"
        }
        let daytimeDrops = decisions.filter {
            ($0["gate"] as? String) == "daytimeMinDuration" && ($0["verdict"] as? String) == "dropped"
        }
        let postMergeDrops = decisions.filter {
            ($0["gate"] as? String) == "postMergeDuration" && ($0["verdict"] as? String) == "dropped"
        }

        XCTAssertTrue(segmentDurationDrops.isEmpty, "Corroborated fragments must not be duration-dropped")
        XCTAssertTrue(daytimeDrops.isEmpty, "Band-corroborated pre-22:00 onset must pass daytime gate")
        XCTAssertTrue(postMergeDrops.isEmpty, "Merged night must satisfy minimum duration")
        XCTAssertEqual(periods.count, 1, "Fragmented nocturnal sleep must merge into one period")

        let night = try XCTUnwrap(periods.first)
        XCTAssertEqual(night.startUnix, base + 24 * 60)
        XCTAssertEqual(night.endUnix, base + 410 * 60 - 1)
        XCTAssertGreaterThan(night.durationS, 6 * 3600)
    }

    func testUncorroboratedPre22RestStillRejectedByDaytimeGate() {
        var rows: [V18Sample] = []
        let base = ist(2026, 12, 5, 21, 27)

        rows += span(from: base, through: base + 9 * 60 - 1, hr: 90, accel: 0.3, state: 0)
        rows += span(from: base + 10 * 60, through: base + 1 + 71 * 60 - 1, hr: 70, accel: 0.01, state: 1)
        rows += span(from: base + 81 * 60, through: base + 190 * 60 - 1, hr: 70, accel: 0.01, state: 0)

        let periods = SleepDetect.detect(rows, calendar: kolkata())
        XCTAssertTrue(periods.isEmpty, "Uncorroborated evening rest must not pass the daytime safeguard")
    }

    func testSplitterPreservesShortCorroboratedNocturnalSegment() {
        var rows: [V18Sample] = []
        let base = ist(2026, 12, 5, 22, 0)

        rows += span(from: base, through: base + 29 * 60 - 1, hr: 90, accel: 0.3, state: 0)
        rows += span(from: base + 30 * 60, through: base + 1 + 68 * 60 - 1, hr: 66, accel: 0.01, state: 2)
        rows += span(from: base + 69 * 60, through: base + 1 + 98 * 60 - 1, hr: 90, accel: 0.02, state: 3)
        rows += span(from: base + 99 * 60, through: base + 1 + 218 * 60 - 1, hr: 62, accel: 0.01, state: 2)
        rows += span(from: base + 219 * 60, through: base + 228 * 60 - 1, hr: 90, accel: 0.3, state: 0)

        let segments = SleepDetect.splitRunAtHRTransitions(
            rows, activeMedian: 90, hrDropBPM: 5, minSegmentS: 3600
        )
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].first?.unix, base + 30 * 60)
        XCTAssertEqual(segments[0].last?.unix, base + 1 + 68 * 60 - 1)
        XCTAssertEqual(segments[1].first?.unix, base + 99 * 60)
        XCTAssertEqual(segments[1].last?.unix, base + 1 + 218 * 60 - 1)
    }

    func testSplitterDropsShortUncorroboratedSegment() {
        var rows: [V18Sample] = []
        let base = ist(2026, 12, 5, 22, 0)

        rows += span(from: base, through: base + 29 * 60 - 1, hr: 90, accel: 0.3, state: 0)
        rows += span(from: base + 30 * 60, through: base + 1 + 68 * 60 - 1, hr: 66, accel: 0.01, state: 0)
        rows += span(from: base + 69 * 60, through: base + 1 + 98 * 60 - 1, hr: 90, accel: 0.02, state: 3)
        rows += span(from: base + 99 * 60, through: base + 1 + 218 * 60 - 1, hr: 62, accel: 0.01, state: 2)
        rows += span(from: base + 219 * 60, through: base + 228 * 60 - 1, hr: 90, accel: 0.3, state: 0)

        let segments = SleepDetect.splitRunAtHRTransitions(
            rows, activeMedian: 90, hrDropBPM: 5, minSegmentS: 3600
        )
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].first?.unix, base + 99 * 60)
        XCTAssertEqual(segments[0].last?.unix, base + 1 + 218 * 60 - 1)
    }

    func testConfirmedExtendedNocturnalResumptionMerges54MinuteGap() {
        let base = ist(2026, 12, 5, 20, 0)
        let previous = SleepPeriod(
            startUnix: base, endUnix: base + 47 * 60, quietFraction: 0.95, meanHR: 55, wakeEvents: 0
        )
        let next = SleepPeriod(
            startUnix: base + 101 * 60, endUnix: base + 139 * 60,
            quietFraction: 0.95, meanHR: 55, wakeEvents: 0
        )
        let gap = span(from: base + 48 * 60, through: base + 100 * 60 - 1, hr: 90, accel: 0.02, state: 0)
        let previousEvidence = span(from: base + 17 * 60, through: base + 46 * 60 - 1, hr: 55, accel: 0.01, state: 2)
        let nextEvidence = span(from: base + 101 * 60, through: base + 130 * 60 - 1, hr: 55, accel: 0.01, state: 2)
        let samples = previousEvidence + gap + nextEvidence

        let merged = SleepDetect.mergeNocturnalPeriods([previous, next], samples: samples, calendar: kolkata())
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.startUnix, base)
        XCTAssertEqual(merged.first?.endUnix, base + 139 * 60)

        let noisyGap = span(from: base + 48 * 60, through: base + 100 * 60 - 1, hr: 90, accel: 0.12, state: 0)
        let unmerged = SleepDetect.mergeNocturnalPeriods(
            [previous, next], samples: previousEvidence + noisyGap + nextEvidence, calendar: kolkata()
        )
        XCTAssertEqual(unmerged.count, 2)
    }

    func testSustainedHROnlyTerminalWakeTrimsWithoutMotion() {
        var rows: [V18Sample] = []
        let base = ist(2026, 12, 6, 2, 0)
        let sleepStart = base + 10 * 60
        let wakeStart = sleepStart + 6 * 3600

        rows += span(from: base, through: base + 9 * 60 - 1, hr: 90, accel: 0.3, state: 0)
        rows += span(from: sleepStart, through: wakeStart - 1, hr: 60, accel: 0.01, state: 2)
        rows += span(from: wakeStart, through: wakeStart + 24 * 60, hr: 78, accel: 0.008, state: 2)

        let night = try XCTUnwrap(SleepDetect.detect(rows, calendar: kolkata()).first)
        XCTAssertLessThanOrEqual(night.endUnix, wakeStart + 60, "Sustained terminal HR-only wake should trim sleep")
    }

    func testBriefHROnlyRiseDoesNotTrimQuietTail() {
        var rows: [V18Sample] = []
        let base = ist(2026, 12, 6, 2, 0)
        let sleepStart = base + 10 * 60
        let wakeStart = sleepStart + 6 * 3600

        rows += span(from: base, through: base + 9 * 60 - 1, hr: 90, accel: 0.3, state: 0)
        rows += span(from: sleepStart, through: wakeStart - 1, hr: 60, accel: 0.01, state: 2)
        rows += span(from: wakeStart, through: wakeStart + 9 * 60, hr: 78, accel: 0.008, state: 2)

        let night = try XCTUnwrap(SleepDetect.detect(rows, calendar: kolkata()).first)
        XCTAssertEqual(night.endUnix, wakeStart + 9 * 60)
    }

    func testHROnlyRiseFollowedByResumedSleepDoesNotTrim() {
        var rows: [V18Sample] = []
        let base = ist(2026, 12, 6, 2, 0)
        let sleepStart = base + 10 * 60
        let arousalStart = sleepStart + 6 * 3600
        let resettledStart = arousalStart + 20 * 60
        let end = resettledStart + 20 * 60

        rows += span(from: base, through: base + 9 * 60 - 1, hr: 90, accel: 0.3, state: 0)
        rows += span(from: sleepStart, through: arousalStart - 1, hr: 60, accel: 0.01, state: 2)
        rows += span(from: arousalStart, through: resettledStart - 1, hr: 78, accel: 0.008, state: 2)
        rows += span(from: resettledStart, through: end, hr: 60, accel: 0.01, state: 2)

        let night = try XCTUnwrap(SleepDetect.detect(rows, calendar: kolkata()).first)
        XCTAssertEqual(night.endUnix, end)
    }

    func testSparseHROnlyTailDoesNotTrim() {
        var rows: [V18Sample] = []
        let base = ist(2026, 12, 6, 2, 0)
        let sleepStart = base + 10 * 60
        let wakeStart = sleepStart + 6 * 3600

        rows += span(from: base, through: base + 9 * 60 - 1, hr: 90, accel: 0.3, state: 0)
        rows += span(from: sleepStart, through: wakeStart - 1, hr: 60, accel: 0.01, state: 2)
        stride(from: wakeStart, through: wakeStart + 20 * 60, by: 2).forEach {
            rows.append(row(unix: $0, hr: 78, accel: 0.008, state: 2))
        }

        let night = try XCTUnwrap(SleepDetect.detect(rows, calendar: kolkata()).first)
        XCTAssertEqual(night.endUnix, rows.last!.unix)
    }

    func testAwakeInBedHighHRIsNotSleep() {
        var rows: [V18Sample] = []
        let base = ist(2026, 12, 5, 21, 0)

        rows += span(from: base, through: base + 29 * 60 - 1, hr: 90, accel: 0.3, state: 0)
        rows += span(from: base + 30 * 60, through: base + 1 + 179 * 60 - 1, hr: 88, accel: 0.02, state: 2)
        rows += span(from: base + 209 * 60, through: base + 238 * 60 - 1, hr: 90, accel: 0.3, state: 0)

        XCTAssertTrue(SleepDetect.detect(rows, calendar: kolkata()).isEmpty)
    }
}
