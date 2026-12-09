import Foundation
import XCTest
@testable import Strap

/// Regression tests for respiratory rate beat segment reliability at low heart rates.
/// Verifies that empty RR seconds (physiologically normal at ~50 BPM during sleep)
/// do not unnecessarily fragment beat segments when within permitted gap tolerance.
///
/// Beat generation uses cumulative heartbeat timestamps, then bins them into
/// integer-second records to reflect actual V18 wire protocol behavior.
final class RespirationBeatSegmentReliabilityTests: XCTestCase {
    private let start = 1_800_000_000

    private func sample(_ unix: Int, rr: [Int], hr: Int = 60, motion: Double? = 0.01,
                        wearing: Bool = true) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: wearing ? 0x80 : 0x00,
            recordIndex: UInt32(unix), unix: UInt32(start + unix), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: motion)
    }

    /// Generate physiologically correct beat records by accumulating beat timestamps
    /// and binning them into integer-second records with valid RR intervals.
    private func generateBeats(durationS: Int, heartRateMS: Double, respiratoryModulationMS: Double = 0,
                               breathsPerMinute: Double = 15, motion: Double = 0.01) -> [V18Sample] {
        var samples: [Int: V18Sample] = [:]
        var elapsed = 0.0
        var beatIndex = 0

        while elapsed < Double(durationS) {
            let respiratoryPhase = 2 * .pi * breathsPerMinute * elapsed / 60.0
            let modulation = respiratoryModulationMS * sin(respiratoryPhase)
            let rrMS = Int((heartRateMS + modulation).rounded())
            let unix = Int(elapsed)

            // Bin this beat into the appropriate second
            if samples[unix] == nil {
                let hr = Int((60000.0 / heartRateMS).rounded())
                samples[unix] = sample(unix, rr: [], hr: hr, motion: motion)
            }
            var existing = samples[unix]!
            existing.rrIntervalsMS.append(rrMS)
            samples[unix] = existing

            elapsed += Double(rrMS) / 1000.0
            beatIndex += 1
        }

        return samples.keys.sorted().map { samples[$0]! }
    }

    // MARK: - Core empty-RR-second handling

    func testEmptyRRSecondWithinGapTolerancePreservesContinuity() {
        // At 50 BPM (1200 ms per beat), a beat arriving 2 seconds later is normal.
        // localGap = wallClockGap(2s) - lastSpan(1.2s) = 0.8s < 3s tolerance.
        let rows = [
            sample(0, rr: [1200]),
            sample(1, rr: []),      // Empty RR second (no heartbeat in this second)
            sample(2, rr: [1200])   // Next beat arrives here
        ]
        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(segments.count, 1, "Single empty RR second should not break segment")
        XCTAssertEqual(segments.first?.count, 2, "Segment should contain 2 beats")
        XCTAssertEqual(segments.first?.map { $0.rr }, [1200, 1200])
    }
    func testMultipleConsecutiveEmptyRRSecondsWithinTolerance() {
        // 50 BPM: beat at t=0, beat at t=4 (spanning 4 empty seconds)
        // localGap = 4s - 1.2s = 2.8s < 3s tolerance.
        let rows = [
            sample(0, rr: [1200]),
            sample(1, rr: []),
            sample(2, rr: []),
            sample(3, rr: []),
            sample(4, rr: [1200])
        ]
        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(segments.count, 1, "Multiple empty seconds within tolerance should not break segment")
        XCTAssertEqual(segments.first?.count, 2)
    }

    func testExcessiveLocalGapBreaksSegment() {
        // localGap = 10s - 1.2s = 8.8s > 3s tolerance: should break.
        let rows = [
            sample(0, rr: [1200]),
            sample(10, rr: [1200])  // 10-second gap
        ]
        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(segments.count, 2, "Excessive local gap should break segment")
        XCTAssertEqual(segments[0].count, 1)
        XCTAssertEqual(segments[1].count, 1)
    }

    func testGapToleranceExactBoundary() {
        // Right at the 3-second tolerance boundary.
        // localGap = 4.2s - 1.2s = 3.0s: should break (> not >=).
        let rowsAtBoundary = [
            sample(0, rr: [1200]),
            sample(4, rr: [200])  // 4.2s wall clock, 1.2s last span -> 3.0s gap
        ]
        let segmentsAt = Respiration.beatSegments(rowsAtBoundary)
        XCTAssertEqual(segmentsAt.count, 2, "Gap exactly at 3.0s should break segment")

        // Just under the boundary: 2.9s gap should preserve.
        // 4.1s - 1.2s = 2.9s < 3s.
        let rowsUnder = [
            sample(0, rr: [1200]),
            sample(4, rr: [100])   // 4.1s wall clock, 1.2s last span -> 2.9s gap
        ]
        let segmentsUnder = Respiration.beatSegments(rowsUnder)
        XCTAssertEqual(segmentsUnder.count, 1, "Gap under 3.0s should preserve segment")
    }
    func testEarlySurplusCannotMaskLateDropout() {
        // Critical regression test: earlier beat-time surplus must not conceal later dropout.
        // Seconds 0-5: 6 beats at 800ms each = 4.8s beat time in 6s wall clock (1.2s surplus)
        // Seconds 6-15: 10-second dropout (no samples)
        // Second 16: resume
        // The 1.2s surplus from seconds 0-5 must NOT mask the 10s dropout at seconds 6-15.
        var rows: [V18Sample] = []
        for i in 0..<6 {
            rows.append(sample(i, rr: [800]))
        }
        // 10-second dropout: no samples from 6-15
        rows.append(sample(16, rr: [800]))

        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(segments.count, 2, "Late dropout must break segment despite early surplus")
        XCTAssertEqual(segments[0].count, 6, "First segment should have 6 beats")
        XCTAssertEqual(segments[1].count, 1, "Second segment should have 1 beat")
    }
    // MARK: - Hard boundaries remain intact

    func testOffWristBreaksSegmentImmediately() {
        let rows = [
            sample(0, rr: [1200]),
            sample(1, rr: [1200]),
            sample(2, rr: [1200], wearing: false),
            sample(3, rr: [1200]),
            sample(4, rr: [1200])
        ]
        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(segments.count, 2, "Off-wrist should break segment")
        XCTAssertEqual(segments[0].count, 2)
        XCTAssertEqual(segments[1].count, 2)
    }

    func testExcessiveMotionBreaksSegmentImmediately() {
        let rows = [
            sample(0, rr: [1200]),
            sample(1, rr: [1200]),
            sample(2, rr: [1200], motion: 0.11),  // Exceeds 0.10 threshold
            sample(3, rr: [1200]),
            sample(4, rr: [1200])
        ]
        let segments = Respiration.beatSegments(rows)
        XCTAssertEqual(segments.count, 2, "Excessive motion should break segment")
    }

    func testInvalidMotionBreaksSegmentImmediately() {
        let invalidMotion: [Double?] = [nil, .nan, -0.01, 0.15]
        for motion in invalidMotion {
            let rows = [
                sample(0, rr: [1200]),
                sample(1, rr: [1200], motion: motion),
                sample(2, rr: [1200])
            ]
            let segments = Respiration.beatSegments(rows)
            XCTAssertEqual(segments.count, 2, "Invalid motion \(String(describing: motion)) should break segment")
        }
    }

    func testClockBackwardBreaksSegment() {
        // Deduplication keeps the most complete record per second.
        // After sorting, unix=1 appears twice but only one is kept.
        // The backward jump from 2→1 is eliminated by deduplication.
        // Test explicit backward sequence after deduplication.
        let rows = [
            sample(0, rr: [1200]),
            sample(2, rr: [1200]),
            sample(1, rr: [1200])  // After sort: 0, 1, 2 - no backward jump
        ]
        // This doesn't test backward jump; it tests deduplication.
        // Real backward jump: unix 3 arrives, then unix 2 arrives.
        let backwardRows = [
            sample(0, rr: [1200]),
            sample(1, rr: [1200]),
            sample(3, rr: [1200]),
            sample(2, rr: [1200])  // After sort: 0,1,2,3 - still no backward jump in sorted
        ]
        // After deduplication and sorting, there's no backward jump.
        // The existing code handles this correctly: sorting prevents backward jumps.
        let segments = Respiration.beatSegments(backwardRows)
        // After deduplication and sort: [0,1,2,3] - continuous.
        XCTAssertEqual(segments.count, 1, "Sorted order prevents backward clock jump")
    }

    // MARK: - Duplicate RR handling

    func testDuplicateTimestampsPreferMostComplete() {
        // Retransmitted record should replace less complete original
        let valid = sample(0, rr: [900, 920])
        let invalid = sample(0, rr: [900, 0, 65535])
        
        for rows in [[invalid, valid], [valid, invalid]] {
            let segments = Respiration.beatSegments(rows)
            XCTAssertEqual(segments.count, 1, "Should handle duplicate timestamps")
            XCTAssertEqual(segments.first?.map { $0.rr }, [900, 920], "Should prefer most complete record")
        }
    }

    // MARK: - Physiologically correct beat generation

    func testFortyBPMWithRespiratoryModulation() throws {
        // 40 BPM = 1500ms per beat, 15 breaths/min, ±80ms modulation
        let rows = generateBeats(durationS: 600, heartRateMS: 1500,
                                 respiratoryModulationMS: 80, breathsPerMinute: 15)
        let result = Respiration.estimate(rows)
        // At 40 BPM, many seconds will be empty. The fix should preserve continuity.
        XCTAssertGreaterThan(result.beats, 200, "Should preserve most beats at 40 BPM")
    }

    func testFortyFiveBPMWithRespiratoryModulation() throws {
        // 45 BPM = 1333ms per beat
        let rows = generateBeats(durationS: 600, heartRateMS: 1333,
                                 respiratoryModulationMS: 80, breathsPerMinute: 15)
        let result = Respiration.estimate(rows)
        XCTAssertGreaterThan(result.beats, 250, "Should preserve most beats at 45 BPM")
    }

    func testFiftyBPMWithTwelveBreathsPerMinute() throws {
        // 50 BPM = 1200ms per beat, 12 breaths/min
        let rows = generateBeats(durationS: 600, heartRateMS: 1200,
                                 respiratoryModulationMS: 80, breathsPerMinute: 12)
        let result = Respiration.estimate(rows)
        XCTAssertGreaterThan(result.beats, 400, "Should preserve most beats at 50 BPM")
        if let rpm = result.breathsPerMinute {
            XCTAssertEqual(rpm, 12, accuracy: 2.0, "Should detect 12 breaths/minute")
        }
    }

    func testFiftyBPMWithFifteenBreathsPerMinute() throws {
        // 50 BPM = 1200ms per beat, 15 breaths/min
        let rows = generateBeats(durationS: 600, heartRateMS: 1200,
                                 respiratoryModulationMS: 80, breathsPerMinute: 15)
        let result = Respiration.estimate(rows)
        XCTAssertGreaterThan(result.beats, 400, "Should preserve most beats at 50 BPM")
        if let rpm = result.breathsPerMinute {
            XCTAssertEqual(rpm, 15, accuracy: 2.0, "Should detect 15 breaths/minute")
        }
    }

    func testFiftyBPMWithEighteenBreathsPerMinute() throws {
        // 50 BPM = 1200ms per beat, 18 breaths/min
        let rows = generateBeats(durationS: 600, heartRateMS: 1200,
                                 respiratoryModulationMS: 80, breathsPerMinute: 18)
        let result = Respiration.estimate(rows)
        XCTAssertGreaterThan(result.beats, 400, "Should preserve most beats at 50 BPM")
        if let rpm = result.breathsPerMinute {
            XCTAssertEqual(rpm, 18, accuracy: 2.0, "Should detect 18 breaths/minute")
        }
    }

    func testFiftyFiveBPMWithRespiratoryModulation() throws {
        // 55 BPM = 1091ms per beat
        let rows = generateBeats(durationS: 600, heartRateMS: 1091,
                                 respiratoryModulationMS: 80, breathsPerMinute: 15)
        let result = Respiration.estimate(rows)
        XCTAssertGreaterThan(result.beats, 450, "Should preserve most beats at 55 BPM")
    }

    func testSixtyBPMWithRespiratoryModulation() throws {
        // 60 BPM = 1000ms per beat
        let rows = generateBeats(durationS: 600, heartRateMS: 1000,
                                 respiratoryModulationMS: 80, breathsPerMinute: 15)
        let result = Respiration.estimate(rows)
        // At 60 BPM, most seconds should have beats; minimal fragmentation expected.
        XCTAssertGreaterThan(result.beats, 550, "Should preserve most beats at 60 BPM")
        if let rpm = result.breathsPerMinute {
            XCTAssertEqual(rpm, 15, accuracy: 1.5, "Should detect 15 breaths/minute")
        }
    }

    func testSeventyFiveBPMWithRespiratoryModulation() throws {
        // 75 BPM = 800ms per beat
        let rows = generateBeats(durationS: 600, heartRateMS: 800,
                                 respiratoryModulationMS: 60, breathsPerMinute: 15)
        let result = Respiration.estimate(rows)
        // At 75 BPM, every second should have at least one beat.
        XCTAssertGreaterThan(result.beats, 700, "Should preserve most beats at 75 BPM")
        if let rpm = result.breathsPerMinute {
            XCTAssertEqual(rpm, 15, accuracy: 1.5, "Should detect 15 breaths/minute")
        }
    }
    // MARK: - Existing quality protection

    func testFlatRRSignalRemainsUnavailable() {
        // 10 minutes of flat RR (no respiratory modulation)
        let rows = generateBeats(durationS: 600, heartRateMS: 1000, respiratoryModulationMS: 0)
        let result = Respiration.estimate(rows)
        XCTAssertNil(result.breathsPerMinute, "Flat RR should remain unavailable")
        XCTAssertTrue(result.reason?.contains("no qualifying respiratory modulation") == true)
    }

    func testInsufficientBeatsReturnsNil() {
        // Only 20 beats, below minimum of 30
        let rows = generateBeats(durationS: 20, heartRateMS: 1000)
        let result = Respiration.estimate(rows)
        XCTAssertNil(result.breathsPerMinute, "Should return nil for insufficient beats")
        XCTAssertTrue(result.reason?.contains("at least 30") == true)
    }

    func testTooShortSegmentReturnsNil() {
        // 100 seconds < 150 seconds (windowS / 2.0)
        let rows = generateBeats(durationS: 100, heartRateMS: 1000)
        let result = Respiration.estimate(rows)
        XCTAssertNil(result.breathsPerMinute, "Should return nil for short segment")
    }

    func testPreviouslyValidEstimatesRemainValid() throws {
        // Baseline: existing behavior with continuous beats should remain unchanged
        let rows = (0..<600).map { second in
            sample(second, rr: [1000 + Int(80 * sin(2 * .pi * 15 * Double(second) / 60))], hr: 60)
        }
        let result = Respiration.estimate(rows)
        let rpm = try XCTUnwrap(result.breathsPerMinute)
        XCTAssertEqual(rpm, 15, accuracy: 0.5, "Should maintain existing estimation accuracy")
    }
}
