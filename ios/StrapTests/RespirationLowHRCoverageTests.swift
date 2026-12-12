import Foundation
import XCTest
@testable import Strap

/// Deterministic synthetic fixtures for the low-heart-rate respiratory coverage defect.
/// Synthetic only: these are NOT hardware measurements and say nothing about accuracy on
/// real nights. Beat binning assumption: each R-R value is reported in the second in which
/// its closing beat occurs. Production `Respiration` is exercised unmodified.
final class RespirationLowHRCoverageTests: XCTestCase {
    private typealias Candidate = RespirationEmptySecondCandidate
    private let start = 1_800_000_000
    private let heartRates = [40, 45, 48, 50, 55, 60, 70]
    private let respiratoryRates = [12.0, 15.0]

    // MARK: Helpers

    private func sample(_ index: Int, hr: Int, rr: [Int], motion: Double? = 0.01,
                        padding: Bool = true) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 128,
            recordIndex: UInt32(start + index), unix: UInt32(start + index), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: motion, sleepState: 2,
            rrPaddingValid: padding)
    }

    private func fixture(hr: Int, components: [(hz: Double, amplitudeMS: Double)],
                         seconds: Int = 1200) -> [V18Sample] {
        var beats: [Int: [Int]] = [:]
        var t = 0.0
        let base = 60_000.0 / Double(hr)
        while t < Double(seconds) {
            var rr = base
            for component in components {
                rr += component.amplitudeMS * sin(2 * Double.pi * component.hz * t)
            }
            let value = Int(rr.rounded())
            t += Double(value) / 1000.0
            if t < Double(seconds) { beats[Int(t), default: []].append(value) }
        }
        return (0..<seconds).map { sample($0, hr: hr, rr: beats[$0] ?? []) }
    }

    private func fixture(hr: Int, rpm: Double, seconds: Int = 1200) -> [V18Sample] {
        fixture(hr: hr, components: [(hz: rpm / 60.0, amplitudeMS: 60.0)], seconds: seconds)
    }

    private func flatFixture(hr: Int, seconds: Int = 1200) -> [V18Sample] {
        fixture(hr: hr, components: [], seconds: seconds)
    }

    private func mutated(_ rows: [V18Sample], at index: Int, hr: Int? = nil, rr: [Int]? = nil,
                         motion: Double? = nil, clearMotion: Bool = false,
                         padding: Bool? = nil) -> [V18Sample] {
        var copy = rows
        let old = rows[index]
        copy[index] = V18Sample(header: old.header, heartRate: hr ?? old.heartRate,
            rrIntervalsMS: rr ?? old.rrIntervalsMS,
            dynamicAccelG: clearMotion ? nil : (motion ?? old.dynamicAccelG),
            sleepState: old.sleepState, rrPaddingValid: padding ?? old.rrPaddingValid)
        return copy
    }

    private func flat(_ segments: [[(unix: Int, rr: Int)]]) -> [[[Int]]] {
        segments.map { $0.map { [$0.unix, $0.rr] } }
    }

    private func longest(_ segments: [[(unix: Int, rr: Int)]]) -> Int {
        segments.map { ($0.last?.unix ?? 0) - ($0.first?.unix ?? 0) + 1 }.max() ?? 0
    }

    private func emptyFraction(_ rows: [V18Sample]) -> Double {
        Double(rows.filter { $0.rrIntervalsMS.isEmpty }.count) / Double(rows.count)
    }

    // MARK: Fixture validity

    func testFixtureEmptySecondFractionMatchesOneMinusHROver60() {
        for hr in [40, 45, 48, 50, 55] {
            let fraction = emptyFraction(fixture(hr: hr, rpm: 15))
            XCTAssertEqual(fraction, 1.0 - Double(hr) / 60.0, accuracy: 0.03, "HR \(hr)")
        }
    }

    // MARK: Production vs V4 vs candidate

    func testSweepAcrossHeartRatesAndRespiratoryRates() throws {
        let seconds = 1200
        for hr in heartRates {
            for rpm in respiratoryRates {
                let rows = fixture(hr: hr, rpm: rpm, seconds: seconds)
                let production = Respiration.estimate(rows)
                let productionSegments = Respiration.beatSegments(rows)
                let candidate = Candidate.estimate(rows)
                let v4 = RespirationV4Evidence.evaluate(rows, start: start, end: start + seconds)
                let label = "HR \(hr) rpm \(rpm)"
                let parts: [String] = [
                    "RESP_LOWHR hr=\(hr)",
                    "rpm=\(rpm)",
                    "emptyFraction=\(emptyFraction(rows))",
                    "productionRPM=\(String(describing: production.breathsPerMinute))",
                    "productionLongestS=\(longest(productionSegments))",
                    "v4RPM=\(String(describing: v4.candidateRPM))",
                    "v4Windows=\(v4.acceptedWindows)/\(v4.attemptedWindows)",
                    "candidateRPM=\(String(describing: candidate.breathsPerMinute))",
                    "candidateLongestS=\(candidate.segmentation.longestSegmentSeconds)",
                    "candidateWindows=\(candidate.acceptedWindows)/\(candidate.attemptedWindows)"
                ]
                print(parts.joined(separator: " "))

                // Candidate must recover the known modulation with continuous coverage.
                let candidateRPM = try XCTUnwrap(candidate.breathsPerMinute, label)
                XCTAssertEqual(candidateRPM, rpm, accuracy: 1.0, label)
                XCTAssertGreaterThanOrEqual(candidate.segmentation.longestSegmentSeconds, 1150, label)
                XCTAssertEqual(candidate.segmentation.count(.implausibleEmptyRun), 0, label)

                // Main now deliberately preserves physiologically plausible empty
                // seconds at <=60 bpm (PR #543 continuity and subsequent low-HR gate).
                // Keep the regression strict: the clean low-HR fixture must recover
                // the known modulation, not merely avoid a wrong published value.
                if hr <= 55 {
                    XCTAssertGreaterThanOrEqual(longest(productionSegments), 1150, label)
                    XCTAssertEqual(try XCTUnwrap(production.breathsPerMinute, label),
                                   rpm, accuracy: 1.0, label)
                }
                // Never publish a wrong value, whichever estimator produced it.
                if let value = production.breathsPerMinute {
                    XCTAssertEqual(value, rpm, accuracy: 1.0, "production \(label)")
                }
                if let value = v4.candidateRPM {
                    XCTAssertEqual(value, rpm, accuracy: 1.5, "V4 \(label)")
                }
            }
        }
    }

    func testCandidateSegmentationEqualsProductionWhenNoSecondIsEmpty() {
        for rpm in respiratoryRates {
            let rows = fixture(hr: 70, rpm: rpm)
            XCTAssertLessThan(emptyFraction(rows), 0.01)
            let candidate = Candidate.buildSegments(rows).segments
            XCTAssertEqual(flat(candidate), flat(Respiration.beatSegments(rows)))
            XCTAssertEqual(Candidate.estimate(rows).breathsPerMinute,
                           Respiration.estimate(rows).breathsPerMinute)
        }
    }

    // MARK: Cumulative R-R versus wall clock

    func testCumulativeRRDurationMatchesElapsedWallClock() throws {
        for hr in [40, 50, 55] {
            let built = Candidate.buildSegments(fixture(hr: hr, rpm: 15))
            let segment = try XCTUnwrap(built.segments.max { $0.count < $1.count })
            let first = try XCTUnwrap(segment.first)
            let last = try XCTUnwrap(segment.last)
            let span = Double(last.unix - first.unix + 1)
            let beatSeconds = segment.reduce(0.0) { $0 + Double($1.rr) } / 1000
            XCTAssertEqual(beatSeconds / span, 1.0, accuracy: 0.01, "HR \(hr)")
            XCTAssertGreaterThan(built.report.observedEmptySecondsTolerated, 0, "HR \(hr)")
        }
    }

    func testToleratedEmptySecondsDoNotCreateModulation() {
        // Constant R-R with natural empty seconds has no respiratory content.
        for hr in [40, 50, 55] {
            let rows = flatFixture(hr: hr)
            XCTAssertGreaterThan(emptyFraction(rows), 0.05)
            XCTAssertNil(Candidate.estimate(rows).breathsPerMinute, "HR \(hr)")
            XCTAssertNil(Respiration.estimate(rows).breathsPerMinute, "HR \(hr)")
        }
    }

    // MARK: Distinguishing the cause of a gap

    private func baseline() -> [V18Sample] { fixture(hr: 50, rpm: 15, seconds: 400) }

    func testBaselineHasNoBreaks() {
        let report = Candidate.buildSegments(baseline()).report
        XCTAssertEqual(report.segmentCount, 1)
        XCTAssertTrue(report.breaks.isEmpty)
        XCTAssertGreaterThan(report.observedEmptySecondsTolerated, 0)
    }

    func testMissingRecordsAreNotObservedEmptySeconds() {
        let rows = baseline().filter { ($0.unix - start) % 60 != 30 }
        let report = Candidate.buildSegments(rows).report
        XCTAssertGreaterThanOrEqual(report.count(.missingRecord), 6)
        XCTAssertLessThan(report.longestSegmentSeconds, 150)
        XCTAssertNil(Candidate.estimate(rows).breathsPerMinute)
    }

    func testInvalidPaddingOnEmptyRecordBreaksSegment() throws {
        let rows = baseline()
        let index = try XCTUnwrap(rows.indices.first { $0 > 100 && rows[$0].rrIntervalsMS.isEmpty })
        let report = Candidate.buildSegments(mutated(rows, at: index, padding: false)).report
        XCTAssertEqual(report.count(.invalidPadding), 1)
        XCTAssertEqual(report.segmentCount, 2)
    }

    func testInvalidRRValueBreaksSegment() throws {
        let rows = baseline()
        let index = try XCTUnwrap(rows.indices.first { $0 > 100 && !rows[$0].rrIntervalsMS.isEmpty })
        let report = Candidate.buildSegments(mutated(rows, at: index, rr: [150])).report
        XCTAssertEqual(report.count(.invalidRR), 1)
        XCTAssertEqual(report.segmentCount, 2)
    }

    func testMotionContaminationBreaksSegment() {
        let rows = baseline()
        let excess = Candidate.buildSegments(mutated(rows, at: 150, motion: 0.25)).report
        XCTAssertEqual(excess.count(.motionExcess), 1)
        XCTAssertEqual(excess.segmentCount, 2)
        let missing = Candidate.buildSegments(mutated(rows, at: 150, clearMotion: true)).report
        XCTAssertEqual(missing.count(.motionMissing), 1)
        XCTAssertEqual(missing.segmentCount, 2)
    }

    func testOffWristTransitionBreaksSegment() {
        var rows = baseline()
        for index in 150..<160 { rows = mutated(rows, at: index, hr: 0) }
        let report = Candidate.buildSegments(rows).report
        XCTAssertGreaterThanOrEqual(report.count(.offWristOrNoHeartRate), 1)
        XCTAssertEqual(report.segmentCount, 2)
    }

    func testProlongedEmptySequenceBreaksSegment() {
        var rows = baseline()
        for index in 200...202 { rows = mutated(rows, at: index, rr: []) }
        let report = Candidate.buildSegments(rows).report
        XCTAssertGreaterThanOrEqual(report.count(.implausibleEmptyRun), 1)
        XCTAssertGreaterThanOrEqual(report.segmentCount, 2)
    }

    // MARK: Replay

    func testIdenticalDuplicateRecordsAreIdempotent() {
        let rows = fixture(hr: 50, rpm: 15)
        XCTAssertEqual(Candidate.estimate(rows + rows), Candidate.estimate(rows))
    }

    func testConflictingReplayEndsSegmentInsteadOfChoosingARecord() {
        let rows = baseline()
        let altered = (rows[300].rrIntervalsMS.first ?? 1000) + 7
        let conflicting = mutated(rows, at: 300, rr: [altered])[300]
        let report = Candidate.buildSegments(rows + [conflicting]).report
        XCTAssertEqual(report.count(.conflictingReplay), 1)
        XCTAssertEqual(report.segmentCount, 2)
    }

    // MARK: Harmonics

    func testDominantHarmonicIsRejectedNotPublished() {
        // 15 rpm fundamental with a three-times-larger 30 rpm component at HR 70.
        let rows = fixture(hr: 70, components: [(hz: 0.25, amplitudeMS: 20), (hz: 0.5, amplitudeMS: 60)])
        XCTAssertNil(Candidate.estimate(rows).breathsPerMinute)
    }

    func testSmallHarmonicDoesNotShiftFundamental() throws {
        let rows = fixture(hr: 70, components: [(hz: 0.25, amplitudeMS: 60), (hz: 0.5, amplitudeMS: 15)])
        XCTAssertEqual(try XCTUnwrap(Candidate.estimate(rows).breathsPerMinute), 15, accuracy: 1.0)
    }
}
