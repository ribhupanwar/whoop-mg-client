import Foundation
import XCTest
@testable import Strap

final class ReferenceAccuracyTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }
    private let start = 1_767_312_000
    private var end: Int { start + 28800 }
    private var day: String { WhoopComparisonSnapshot.dayString(Date(timeIntervalSince1970: Double(end-1)), calendar: utc) }

    private func local(state: String = "sleep", qualified: Bool = true, shifted: Int = 0) -> DayMetrics {
        DayMetrics(dateKey: day, state: state, restingHR: 52, lnRMSSD: log(50),
            hrvWindowSeconds: qualified ? 300 : 0, sleepHours: 7,
            sleepStartUnix: start + shifted, sleepEndUnix: end - 1 + shifted, strain: nil, steps: nil,
            sleepDurationReliable: true, respiratoryRate: 15, sleepPerformancePct: 80,
            restingHRWindowSeconds: qualified ? 300 : 0, respiratoryWindows: qualified ? 5 : 0)
    }
    private func row(hrv: String = "48", source: String = "") -> WhoopCSVImport.SupplementalRecord {
        let iso = ISO8601DateFormatter()
        return .init(source: "physiological_cycles", fields: [
            "Sleep onset": iso.string(from: Date(timeIntervalSince1970: Double(start))),
            "Wake onset": iso.string(from: Date(timeIntervalSince1970: Double(end))),
            "Heart rate variability (ms)": hrv, "Resting heart rate (bpm)": "50", "Source": source])
    }
    func testMeasuredPairsAndMissingProvenance() {
        let sources = ["physiological_cycles": [row()]]
        let good = ReferenceAccuracy.report(sources: sources, local: [local()], calendar: utc)
        XCTAssertEqual(good.rows(.hrv).count, 1)
        XCTAssertEqual(good.mae(.hrv) ?? -1, 2, accuracy: 0.00001)
        for bad in [local(qualified: false), local(state: "imported"), local(shifted: 20000)] {
            XCTAssertNil(ReferenceAccuracy.report(sources: sources, local: [bad], calendar: utc).mae(.hrv))
        }
    }
    func testDuplicateReferencesAndConflicts() {
        let exact = ReferenceAccuracy.report(sources: ["physiological_cycles": [row(), row()]], local: [local()], calendar: utc)
        XCTAssertEqual(exact.rows(.hrv).count, 1)
        let conflict = ReferenceAccuracy.report(sources: ["physiological_cycles": [row(), row(hrv: "49")]], local: [local()], calendar: utc)
        XCTAssertEqual(conflict.ambiguousCount, 1)
        XCTAssertTrue(conflict.rows(.hrv).isEmpty)
    }
    func testRejectKnownStrapExport() {
        let report = ReferenceAccuracy.report(sources: ["physiological_cycles": [row(source: "STRAP")]], local: [local()], calendar: utc)
        XCTAssertTrue(report.pairs.isEmpty)
    }
}


final class PhysiologicalShadowLabTests: XCTestCase {
    private func rows(_ count: Int, first: Int = 0, residual: Double = 4) -> [PhysiologicalShadowLab.Observation] {
        (first..<(first + count)).map { i in
            let start = 1_700_000_000 + i * 86_400
            return .init(day: String(format: "%04d", i), start: start, end: start + 28_800,
                         local: 50, reference: 50 + residual)
        }
    }

    func testRequiresThreeChronologicalPartitions() {
        let r = PhysiologicalShadowLab.evaluate(rows(41), metric: .hrv)
        XCTAssertEqual(r.status, .insufficient)
        XCTAssertNil(r.offset)
        let good = PhysiologicalShadowLab.evaluate(rows(42), metric: .hrv)
        XCTAssertEqual(good.trainingCount, 14)
        XCTAssertEqual(good.validationCount, 14)
        XCTAssertEqual(good.testCount, 14)
        XCTAssertEqual(good.trainingThrough, "0013")
        XCTAssertEqual(good.validationThrough, "0027")
        XCTAssertEqual(good.testThrough, "0041")
        XCTAssertEqual(good.offset, 4)
        XCTAssertEqual(good.status, .promising)
        XCTAssertEqual(good.testCandidate?.mae, 0)
    }

    func testLaterTestCannotTuneOffsetOrValidation() {
        let input = rows(28) + rows(14, first: 28, residual: -4)
        let r = PhysiologicalShadowLab.evaluate(input, metric: .hrv)
        XCTAssertEqual(r.offset, 4)
        XCTAssertEqual(r.validationCandidate?.mae, 0)
        XCTAssertEqual(r.testCandidate?.mae, 8)
        XCTAssertEqual(r.status, .testRegression)
    }

    func testValidationRejectsAndDoesNotEvaluateLaterTest() {
        let r = PhysiologicalShadowLab.evaluate(rows(14) + rows(14, first: 14, residual: -4) + rows(14, first: 28), metric: .hrv)
        XCTAssertEqual(r.status, .rejected)
        XCTAssertNil(r.testCandidate)
        XCTAssertEqual(r.offset, 4)
        let excessive = PhysiologicalShadowLab.evaluate(rows(42, residual: 25), metric: .hrv)
        XCTAssertEqual(excessive.status, .rejected)
    }

    func testDuplicatesConflictsAndOverlappingIntervalsCannotLeak() {
        let original = rows(42)
        let replay = PhysiologicalShadowLab.normalized(original + [original[0]], metric: .hrv)
        XCTAssertEqual(replay.count, 42)
        let conflict = PhysiologicalShadowLab.normalized(original + rows(1, residual: 3), metric: .hrv)
        XCTAssertEqual(conflict.count, 41)
        let first = original[0]
        let overlap = PhysiologicalShadowLab.Observation(day: "other", start: first.start + 60,
            end: first.end + 60, local: 50, reference: 54)
        XCTAssertEqual(PhysiologicalShadowLab.normalized(original + [overlap], metric: .hrv).count, 41)
    }

    func testInvalidValuesAndPerfectBaselineNeverPromote() {
        let r = PhysiologicalShadowLab.evaluate(rows(42, residual: 0), metric: .hrv)
        XCTAssertEqual(r.status, .rejected)
        let input = rows(42) + [.init(day: "invalid", start: 1, end: 2, local: .nan, reference: 50)]
        XCTAssertEqual(PhysiologicalShadowLab.normalized(input, metric: .hrv).count, 42)
        XCTAssertNil(PhysiologicalShadowLab.errors(rows(1), offset: 60, metric: .performance))
    }
}
