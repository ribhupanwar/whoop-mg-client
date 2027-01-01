import Foundation
import XCTest
@testable import Strap

/// Beat-segment continuity and respiratory availability regressions.
///
/// Fixtures are built from cumulative heartbeat timestamps: each beat is placed in
/// the integer-second V18 record in which it completes, and EVERY second of the
/// recording gets a record, so seconds without a beat are present-but-empty records
/// exactly as the strap emits them at low heart rate.
///
/// V18Sample is immutable (`let` fields), so records are built once, never mutated.
/// `V18Sample.wearing` requires heartRate > 0 (the decoder maps HR outside 25...230
/// to 0) and rejects the cold-and-motionless tabletop signature, so off-wrist
/// boundaries are produced with `hr: 0` or `skinTempC`, never a header flag.
final class RespirationBeatSegmentReliabilityTests: XCTestCase {
    private let start = 1_800_000_000

    private func record(_ second: Int, rr: [Int], hr: Int = 60, motion: Double? = 0.01,
                        skinTempC: Double? = nil) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
                                           recordIndex: UInt32(second),
                                           unix: UInt32(start + second), subsecQ15: 0),
                  heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: motion, skinTempC: skinTempC)
    }

    private func empty(_ second: Int, hr: Int = 60, motion: Double? = 0.01) -> V18Sample {
        record(second, rr: [], hr: hr, motion: motion)
    }

    private func emptyRun(_ seconds: Range<Int>) -> [V18Sample] {
        seconds.map { empty($0) }
    }

    private func rrs(_ segments: [[(unix: Int, rr: Int)]]) -> [[Int]] {
        segments.map { $0.map { $0.rr } }
    }

    private struct Fixture {
        let records: [V18Sample]
        let beatCount: Int
    }

    /// Cumulative-beat-time generator with respiratory sinus modulation.
    private func fixture(durationS: Int, meanRRMS: Double, modulationMS: Double,
                         breathsPerMinute: Double, motion: Double? = 0.01) -> Fixture {
        var perSecond: [Int: [Int]] = [:]
        var t = 0.0
        var beats = 0
        while true {
            let phase = 2 * Double.pi * (breathsPerMinute / 60.0) * t
            let rr = Int((meanRRMS + modulationMS * sin(phase)).rounded())
            t += Double(rr) / 1000.0
            if t >= Double(durationS) { break }
            perSecond[Int(t), default: []].append(rr)
            beats += 1
        }
        let hr = Int((60_000.0 / meanRRMS).rounded())
        let records = (0..<durationS).map { record($0, rr: perSecond[$0] ?? [], hr: hr, motion: motion) }
        return Fixture(records: records, beatCount: beats)
    }

    /// Overnight-style night: heart rate drifts slowly between about 45 and 60 BPM.
    private func overnight(durationS: Int, breathsPerMinute: Double) -> Fixture {
        var perSecond: [Int: [Int]] = [:]
        var t = 0.0
        var beats = 0
        while true {
            let mean = 1200.0 + 100.0 * sin(2 * Double.pi * t / 5400.0)
            let phase = 2 * Double.pi * (breathsPerMinute / 60.0) * t
            let rr = Int((mean + 60.0 * sin(phase)).rounded())
            t += Double(rr) / 1000.0
            if t >= Double(durationS) { break }
            perSecond[Int(t), default: []].append(rr)
            beats += 1
        }
        let records = (0..<durationS).map { record($0, rr: perSecond[$0] ?? [], hr: 50) }
        return Fixture(records: records, beatCount: beats)
    }

    // MARK: - Fixture sanity

    func testGeneratedLowHeartRateFixtureContainsPresentEmptyRecords() {
        let fx = fixture(durationS: 600, meanRRMS: 1200, modulationMS: 60, breathsPerMinute: 15)
        XCTAssertEqual(fx.records.count, 600)
        XCTAssertEqual(fx.records.reduce(0) { $0 + $1.rrIntervalsMS.count }, fx.beatCount)
        XCTAssertGreaterThan(fx.records.filter { $0.rrIntervalsMS.isEmpty }.count, 50,
                             "A 50 BPM fixture must contain many present-but-empty seconds")
        XCTAssertTrue(fx.records.allSatisfy { $0.wearing })
    }

    // MARK: - Local gap tolerance with an empty-second run

    func testNaturalEmptySecondKeepsOneSegment() {
        let segments = Respiration.beatSegments([record(0, rr: [1200]), empty(1), record(2, rr: [1200])])
        XCTAssertEqual(rrs(segments), [[1200, 1200]])
    }

    func testToleranceBoundaryUsesValidIntervalsAndIsNotExceededAtExactlyThreeSeconds() {
        // Anchor span 1.000 s. Next beat 4 s later: local gap 3.0 s, which is NOT > 3.0 s.
        let atTolerance = [record(0, rr: [1000])] + emptyRun(1..<4) + [record(4, rr: [1000])]
        XCTAssertEqual(rrs(Respiration.beatSegments(atTolerance)), [[1000, 1000]])
        // Next beat 5 s later: local gap 4.0 s > 3.0 s.
        let overTolerance = [record(0, rr: [1000])] + emptyRun(1..<5) + [record(5, rr: [1000])]
        XCTAssertEqual(rrs(Respiration.beatSegments(overTolerance)), [[1000], [1000]])
        // Anchor span 0.800 s, next beat 4 s later: local gap 3.2 s > 3.0 s.
        let shortSpan = [record(0, rr: [800])] + emptyRun(1..<4) + [record(4, rr: [800])]
        XCTAssertEqual(rrs(Respiration.beatSegments(shortSpan)), [[800], [800]])
    }

    func testTenPresentButEmptyRecordsBreakTheSegment() {
        let rows = [record(0, rr: [1200])] + emptyRun(1..<11) + [record(11, rr: [1200])]
        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(rrs(segments), [[1200], [1200]])
        XCTAssertEqual(segments.map { $0[0].unix }, [start, start + 11])
    }

    func testTwentyPresentButEmptyRecordsBreakTheSegment() {
        let rows = [record(0, rr: [1200])] + emptyRun(1..<21) + [record(21, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[1200], [1200]])
    }

    func testEmptyRecordsNeverAdvanceTheAnchorEvenWhenEachIsWithinToleranceOfThePreviousRecord() {
        // Each empty record is 1 s after the previous record, but the last valid beat
        // is 6 s before the next one: local gap 6 - 1.2 = 4.8 s.
        let rows = [record(0, rr: [1200])] + emptyRun(1..<6) + [record(6, rr: [1200]), record(7, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[1200], [1200, 1200]])
    }

    func testGenuinelyAbsentRecordsBreakTheSegment() {
        var rows = (0..<6).map { record($0, rr: [800]) }
        rows.append(record(16, rr: [800]))   // seconds 6...15 were never acquired
        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(segments.map { $0.count }, [6, 1])
        XCTAssertEqual(segments.map { $0[0].unix }, [start, start + 16])
    }

    func testEarlyBeatTimeSurplusCannotMaskLaterDropout() {
        // 60 s of two 600 ms beats per second (large cumulative beat-time surplus),
        // then 8 present-but-empty records, then beats resume.
        var rows = (0..<60).map { record($0, rr: [600, 600]) }
        rows += emptyRun(60..<68)
        rows.append(record(68, rr: [600, 600]))
        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(segments.map { $0.count }, [120, 2])
        XCTAssertEqual(segments[1][0].unix, start + 68)
    }

    func testLeadingAndTrailingEmptyRecordsDoNotCreateOrBreakSegments() {
        let rows = [empty(0), empty(1), record(2, rr: [1000]), record(3, rr: [1000]), empty(4), empty(5)]
        XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[1000, 1000]])
    }

    func testLowHeartRateWithNaturallyEmptySecondsStaysContinuous() {
        // 40 BPM: beats complete at 1.5, 3.0, 4.5, 6.0 s ... leaving an empty second every other second.
        let fx = fixture(durationS: 300, meanRRMS: 1500, modulationMS: 0, breathsPerMinute: 15)
        let segments = Respiration.beatSegments(fx.records)
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].count, fx.beatCount)
    }

    // MARK: - Invalid RR handling

    func testInvalidOnlyRRRecordIsAHardBoundary() {
        // Words present but none physiologically valid: corrupted acquisition,
        // which original production behaviour treated as a boundary.
        let rows = [record(0, rr: [1200]), record(1, rr: [100, 65_535]), record(2, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[1200], [1200]])
    }

    func testMixedValidAndInvalidRRKeepsOnlyTheValidIntervals() {
        let rows = [record(0, rr: [1200]), record(1, rr: [1200, 100]), record(2, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[1200, 1200, 1200]])
    }

    func testReplayPaddingCannotDisplaceValidBeatsAtTheSameTimestamp() {
        let valid = record(0, rr: [900, 920])
        let padded = record(0, rr: [900, 0, 65_535])
        for rows in [[padded, valid], [valid, padded]] {
            XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[900, 920]])
        }
    }

    // MARK: - Hard boundaries

    func testInvalidHeartRateBreaksSegmentAtPresentRecordWithOrWithoutRR() {
        // wearing == false whenever heartRate <= 0.
        let withRR = [record(0, rr: [1200]), record(1, rr: [1200], hr: 0), record(2, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(withRR)), [[1200], [1200]])
        let emptyOffWrist = [record(0, rr: [1200]), empty(1, hr: 0), record(2, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(emptyOffWrist)), [[1200], [1200]])
    }

    func testColdMotionlessTabletopSignatureBreaksSegment() {
        let rows = [record(0, rr: [1200]),
                    record(1, rr: [1200], motion: 0.001, skinTempC: 22.0),
                    record(2, rr: [1200])]
        XCTAssertFalse(rows[1].wearing)
        XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[1200], [1200]])
    }

    func testMotionBoundaryIsInclusiveAtPointOneZeroG() {
        let atLimit = [record(0, rr: [1200]), record(1, rr: [1200], motion: 0.10), record(2, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(atLimit)), [[1200, 1200, 1200]])
        let above = [record(0, rr: [1200]), record(1, rr: [1200], motion: 0.1001), record(2, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(above)), [[1200], [1200]])
    }

    func testInvalidMissingOrEmptyMotionBreaksSegment() {
        let invalidMotion: [Double?] = [nil, .nan, -0.01, 0.5]
        for motion in invalidMotion {
            let withBeat = [record(0, rr: [1200]), record(1, rr: [1200], motion: motion), record(2, rr: [1200])]
            XCTAssertEqual(rrs(Respiration.beatSegments(withBeat)), [[1200], [1200]],
                           "motion \(String(describing: motion)) with RR")
            let withoutBeat = [record(0, rr: [1200]), empty(1, motion: motion), record(2, rr: [1200])]
            XCTAssertEqual(rrs(Respiration.beatSegments(withoutBeat)), [[1200], [1200]],
                           "motion \(String(describing: motion)) without RR")
        }
    }

    // MARK: - Ordering, duplicates, clock discontinuities

    func testOutOfOrderRecordsAreSortedIntoOneSegment() {
        let rows = [record(2, rr: [1200]), record(0, rr: [1200]), record(1, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[1200, 1200, 1200]])
    }

    func testRetransmittedIdenticalRecordIsCountedOnce() {
        let rows = [record(0, rr: [1200]), record(0, rr: [1200]), record(1, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[1200, 1200]])
    }

    func testForwardClockJumpBreaksSegment() {
        let rows = [record(0, rr: [1200]), record(1, rr: [1200]), record(3_600, rr: [1200])]
        XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[1200, 1200], [1200]])
    }

    func testBackwardClockBlockSortsBeforeAndNeverStitchesToLaterBlock() {
        let rows = (0..<5).map { record(1_000 + $0, rr: [1200]) } + (0..<5).map { record($0, rr: [1200]) }
        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(segments.map { $0.count }, [5, 5])
        XCTAssertEqual(segments.map { $0[0].unix }, [start, start + 1_000])
    }

    // MARK: - Positive estimator availability (a missing estimate must fail)

    func testHeartRateByRespirationMatrixProducesAccurateEstimates() throws {
        let meanRRs: [(bpm: Int, ms: Double)] = [(40, 1500), (45, 1333), (50, 1200),
                                                  (55, 1091), (60, 1000), (75, 800)]
        for entry in meanRRs {
            for breaths in [12.0, 15.0, 18.0] {
                let fx = fixture(durationS: 900, meanRRMS: entry.ms, modulationMS: 60,
                                 breathsPerMinute: breaths)
                let segments = Respiration.beatSegments(fx.records)
                XCTAssertEqual(segments.count, 1, "\(entry.bpm) BPM / \(breaths) rpm segmentation")
                XCTAssertEqual(segments.first?.count, fx.beatCount, "\(entry.bpm) BPM beat count")
                let result = Respiration.estimate(fx.records)
                let rpm = try XCTUnwrap(result.breathsPerMinute,
                                        "\(entry.bpm) BPM / \(breaths) rpm: \(result.reason ?? "no reason")")
                XCTAssertEqual(rpm, breaths, accuracy: 1.0, "\(entry.bpm) BPM / \(breaths) rpm")
                XCTAssertEqual(result.beats, fx.beatCount)
                XCTAssertGreaterThanOrEqual(result.windows, 3)
            }
        }
    }

    func testTenMinuteFiftyBPMFifteenBreathFixtureProducesEstimate() throws {
        let fx = fixture(durationS: 600, meanRRMS: 1200, modulationMS: 60, breathsPerMinute: 15)
        let segments = Respiration.beatSegments(fx.records)
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].count, fx.beatCount)
        let result = Respiration.estimate(fx.records)
        let rpm = try XCTUnwrap(result.breathsPerMinute, result.reason ?? "no reason")
        XCTAssertEqual(rpm, 15, accuracy: 1.0)
        XCTAssertEqual(result.beats, fx.beatCount)
        XCTAssertEqual(result.windows, 5) // 600 / 120 s spectral windows
    }

    func testFourHourOvernightWithDriftingHeartRateProducesEstimate() throws {
        let fx = overnight(durationS: 14_400, breathsPerMinute: 14)
        XCTAssertGreaterThan(fx.records.filter { $0.rrIntervalsMS.isEmpty }.count, 1_000)
        let segments = Respiration.beatSegments(fx.records)
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].count, fx.beatCount)
        let result = Respiration.estimate(fx.records)
        let rpm = try XCTUnwrap(result.breathsPerMinute, result.reason ?? "no reason")
        XCTAssertEqual(rpm, 14, accuracy: 0.6)
        XCTAssertGreaterThanOrEqual(result.windows, 40)
    }

    func testPreviouslyValidContinuousResultIsUnchanged() throws {
        // One beat per second, no empty records: the rate and beat count remain
        // unchanged; recipe 7 reports actual 120 s spectral-window counts.
        let rows = (0..<900).map { second in
            record(second, rr: [1000 + Int(80 * sin(2 * Double.pi * 15 * Double(second) / 60))])
        }
        XCTAssertEqual(Respiration.beatSegments(rows).map { $0.count }, [900])
        let result = Respiration.estimate(rows)
        let rpm = try XCTUnwrap(result.breathsPerMinute)
        XCTAssertEqual(rpm, 15.0, accuracy: 0.05)
        XCTAssertEqual(result.windows, 7)
        XCTAssertEqual(result.beats, 900)
    }

    // MARK: - Rejections stay rejections

    func testTwelveSecondHoleInsideRecordingYieldsTwoSegmentsWithExactBeatCounts() {
        // 12 s of present-but-empty records between two 330 s halves must not be stitched.
        let first = fixture(durationS: 330, meanRRMS: 1200, modulationMS: 60, breathsPerMinute: 15)
        let second = fixture(durationS: 330, meanRRMS: 1200, modulationMS: 60, breathsPerMinute: 15)
        let rows = first.records + emptyRun(330..<342)
            + second.records.enumerated().map { record(342 + $0.offset, rr: $0.element.rrIntervalsMS, hr: 50) }
        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].count, first.beatCount)
        XCTAssertEqual(segments[1].count, second.beatCount)
    }

    func testFlatRRSignalRemainsUnavailable() {
        let fx = fixture(durationS: 600, meanRRMS: 1200, modulationMS: 0, breathsPerMinute: 15)
        let result = Respiration.estimate(fx.records)
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertTrue(result.reason?.contains("no qualifying respiratory modulation") == true,
                      result.reason ?? "no reason")
    }

    func testInsufficientBeatsReturnsNil() {
        let fx = fixture(durationS: 20, meanRRMS: 1000, modulationMS: 60, breathsPerMinute: 15)
        let result = Respiration.estimate(fx.records)
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertTrue(result.reason?.contains("at least 30") == true, result.reason ?? "no reason")
    }

    func testTooShortSegmentReturnsNil() {
        let fx = fixture(durationS: 100, meanRRMS: 1000, modulationMS: 60, breathsPerMinute: 15)
        XCTAssertNil(Respiration.estimate(fx.records).breathsPerMinute)
    }

    func testHigherHeartRateEmptyRRBreaksSegmentToPreventConsensusCollapse() {
        // Empirical Dec 10 history shows empty rrIntervalsMS occurs in 32.74% of worn still
        // seconds >= 60 bpm (up to 92.4% at 120-129 bpm). Bridging > 60 bpm empty seconds
        // inflates attemptedWindows with distorted omission runs (PR #543: 6/26 -> 0/26 nights).
        for higherHR in [61, 75, 85, 110] {
            let rows = [record(0, rr: [800], hr: higherHR),
                        empty(1, hr: higherHR),
                        record(2, rr: [800], hr: higherHR)]
            XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[800], [800]],
                           "Empty R-R at hr=\(higherHR) must break segment")
        }
        // Slow HR <= 60 bpm stays continuous across single-second integer boundary waits.
        for lowHR in [50, 60] {
            let rows = [record(0, rr: [1150], hr: lowHR),
                        empty(1, hr: lowHR),
                        record(2, rr: [1150], hr: lowHR)]
            XCTAssertEqual(rrs(Respiration.beatSegments(rows)), [[1150, 1150]],
                           "Empty R-R at hr=\(lowHR) should stay continuous within 3 s local gap")
        }
    }

    func testMixedHeartRateOvernightWithHigherHROmissionGapsPublishesLowHRSignal() throws {
        // Reproduces PR #543 nightly collapse profile: a valid sleeping slow-HR segment
        // (55 bpm, 19 bpm RSA with natural empty seconds) followed by quiet elevated-HR
        // epochs (~80 bpm, ~0.90 coverage via 2-beat catchup seconds + every-5th-sec empty voids
        // and slow out-of-band 4 bpm drift). Without the <= 60 bpm guard, PR #543 bridges those
        // voids into ~3 non-respiratory attempted windows that collapse consensus below 50%.
        let sleeping = fixture(durationS: 660, meanRRMS: 1091, modulationMS: 65, breathsPerMinute: 19)
        let elevatedWithGaps: [V18Sample] = (700..<1600).map { offset in
            let s = offset - 700
            let drift = Int((40.0 * sin(2.0 * Double.pi * (4.0 / 60.0) * Double(s))).rounded())
            let mod = s % 5
            if mod == 4 {
                return empty(offset, hr: 80)
            } else if mod == 0 || mod == 2 {
                return record(offset, rr: [750 + drift, 750 + drift], hr: 80)
            }
            return record(offset, rr: [750 + drift], hr: 80)
        }
        let result = Respiration.estimate(sleeping.records + elevatedWithGaps)
        let rpm = try XCTUnwrap(result.breathsPerMinute, result.reason ?? "unexpected consensus drop")
        XCTAssertEqual(rpm, 19.0, accuracy: 1.0)
    }

    func testTwentyEmptyRecordsInTheMiddleOfARecordingLeaveTwoShortSegmentsAndNoEstimate() {
        // Two 140 s halves cannot satisfy the 150 s window requirement once the
        // twenty-second hole is no longer hidden.
        let half = fixture(durationS: 140, meanRRMS: 1200, modulationMS: 60, breathsPerMinute: 15)
        let rows = half.records + emptyRun(140..<160)
            + half.records.enumerated().map { record(160 + $0.offset, rr: $0.element.rrIntervalsMS, hr: 50) }
        XCTAssertEqual(Respiration.beatSegments(rows).count, 2)
        XCTAssertNil(Respiration.estimate(rows).breathsPerMinute)
    }
}
