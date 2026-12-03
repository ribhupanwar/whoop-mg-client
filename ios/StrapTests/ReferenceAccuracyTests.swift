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
