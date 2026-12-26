import Foundation
import XCTest
@testable import Strap

/// Exercises the ascending archive allocation path against the existing
/// shuffled/duplicate fallback without changing any protected stress rule.
final class StressAllocationParityTests: XCTestCase {
    private func row(_ unix: Int, rr: [Int], motion: Double? = 0.006) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 128,
                                          recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
                  heartRate: 62, rrIntervalsMS: rr, dynamicAccelG: motion,
                  sleepStateByte: 32, sleepState: 2)
    }

    func testSortedArchiveMatchesLegacyFallbackIncludingRejectedBuckets() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let today = Int(now.timeIntervalSince1970)
        var rows: [V18Sample] = []
        for day in (1...7).reversed() {
            let start = today - day * 86_400
            // Exactly two qualified windows a day, with genuine inter-day
            // variation. Two-value floating addition has no hash-order
            // dependence here, so the baseline is bit-for-bit comparable.
            for offset in [0, 600] {
                for second in 0..<200 {
                    rows.append(row(start + offset + second,
                                    rr: [second.isMultiple(of: 2) ? 800 : 810 + day * 2 + offset / 300]))
                }
            }
            // A sparse key and an over-counted key must both be inserted
            // then rejected; the missing-motion window is never admitted.
            for second in 0..<100 {
                rows.append(row(start + 1200 + second, rr: [820]))
            }
            for second in 0..<300 {
                rows.append(row(start + 1800 + second, rr: [900, 900]))
                // Appended in its own later loop to preserve ascending order.
            }
            for second in 0..<300 {
                rows.append(row(start + 2400 + second, rr: [820], motion: nil))
            }
        }
        // Today's records lie outside the calibration interval.
        rows += (0..<300).map { row(today + $0, rr: [800 + ($0 % 13)]) }
        let legacyOrder = Array(rows.reversed()) + Array(rows.prefix(30))
        let chronological = try XCTUnwrap(StressWindows.calibration(
            samples: rows, excluded: [], now: now, calendar: calendar))
        let fallback = try XCTUnwrap(StressWindows.calibration(
            samples: legacyOrder, excluded: [], now: now, calendar: calendar))
        XCTAssertEqual(chronological.days, 7)
        XCTAssertGreaterThan(chronological.lnRMSSDSD, 0)
        XCTAssertEqual(chronological, fallback)
        let series = StressWindows.series(samples: rows, baseline: chronological, excluded: [])
        XCTAssertFalse(series.isEmpty)
        XCTAssertEqual(series, StressWindows.series(samples: legacyOrder, baseline: chronological, excluded: []))
        XCTAssertEqual(StressWindows.share(samples: rows, baseline: chronological),
                       StressWindows.share(samples: legacyOrder, baseline: chronological))
        let missingDay = [(start: today - 86_400, end: today - 1)]
        XCTAssertNil(StressWindows.calibration(samples: rows, excluded: missingDay, now: now, calendar: calendar))
        XCTAssertNil(StressWindows.calibration(samples: legacyOrder, excluded: missingDay, now: now, calendar: calendar))
    }

    func testShadowSleepStressIgnoresOnlyOutsidePeriodEvidence() throws {
        let start = 1_800_000_000
        let window = (0..<300).map {
            row(start + $0, rr: [$0.isMultiple(of: 2) ? 800 : 830])
        }
        let period = SleepPeriod(startUnix: start, endUnix: start + 299,
                                 quietFraction: 1, meanHR: 62, wakeEvents: 0)
        let ln = try XCTUnwrap(Hrv.fromSamples(window, rrRange: 300...2000).lnRMSSD)
        let norm = Baseline(lnRMSSDMean: ln + 1.5, lnRMSSDSD: 0.5,
                            rhrMean: 62, rhrSD: 3, days: 7)
        let expected = try XCTUnwrap(SleepReport.experimentalHighSleepStress(
            samples: window, period: period, baseline: norm))
        XCTAssertEqual(expected, 100)
        let before = (1...300).map { row(start - $0, rr: [800, 900], motion: 0.02) }
        let after = (300..<600).map { row(start + $0, rr: [750], motion: 0.006) }
        // Keep duplicate evidence INSIDE the exact report scope too; the
        // existing canonical per-second choice must still handle it.
        let mixed = Array(after.reversed()) + before + Array(window.reversed()) + Array(window.prefix(40))
        XCTAssertEqual(SleepReport.experimentalHighSleepStress(samples: mixed, period: period, baseline: norm), expected)
    }
}
