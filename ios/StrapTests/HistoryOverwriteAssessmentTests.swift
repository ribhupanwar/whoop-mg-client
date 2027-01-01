import XCTest
@testable import Strap

final class HistoryOverwriteAssessmentTests: XCTestCase {
    private let t0 = 1_780_000_000

    private func assess(oldest: Int? = nil, newest: Int? = nil, wrap: Int = 0,
                        previousWrap: Int? = nil, frontier: Int? = nil,
                        tolerance: Int = 300) -> HistoryOverwriteAssessment {
        HistoryOverwriteAssessor.assess(
            oldestUnix: oldest ?? t0, newestUnix: newest ?? (t0 + 3_600), wrapCount: wrap,
            previousWrapCount: previousWrap, hostDurableNewestUnix: frontier,
            toleranceSeconds: tolerance)
    }

    func testMissingRangeGivesNoVerdict() {
        XCTAssertEqual(HistoryOverwriteAssessor.assess(
            oldestUnix: nil, newestUnix: nil, wrapCount: 0, previousWrapCount: nil,
            hostDurableNewestUnix: t0).verdict, .noRange)
    }

    func testImplausibleClockNeverClaimsOverwrite() {
        let out = assess(oldest: 0, newest: 5, frontier: t0)
        XCTAssertEqual(out.verdict, .clockImplausible)
        XCTAssertNil(out.missingStartUnix)
    }

    func testNewestBeforeOldestIsInconsistent() {
        XCTAssertEqual(assess(oldest: t0 + 10, newest: t0, frontier: t0).verdict, .inconsistent)
    }

    func testMissingFrontierIsReportedNotGuessed() {
        XCTAssertEqual(assess(frontier: nil).verdict, .noHostFrontier)
    }

    func testOverlappingRangeIsContiguous() {
        XCTAssertEqual(assess(frontier: t0 + 100).verdict, .contiguous)
    }

    func testGapWithinToleranceIsContiguous() {
        XCTAssertEqual(assess(oldest: t0 + 300, frontier: t0, tolerance: 300).verdict, .contiguous)
    }

    func testGapBeyondToleranceIsProbableOverwriteWithInterval() {
        let out = assess(oldest: t0 + 301, frontier: t0, tolerance: 300)
        XCTAssertEqual(out.verdict, .probableOverwrite)
        XCTAssertEqual(out.missingStartUnix, t0)
        XCTAssertEqual(out.missingEndUnix, t0 + 301)
    }

    func testWrapAdvanceReportedIndependentlyOfVerdict() {
        let out = assess(wrap: 5, previousWrap: 4, frontier: t0 + 100)
        XCTAssertTrue(out.wrapAdvanced)
        XCTAssertEqual(out.verdict, .contiguous)
    }

    func testNoPreviousWrapCountMeansNoWrapSignal() {
        XCTAssertFalse(assess(wrap: 9, previousWrap: nil, frontier: t0).wrapAdvanced)
    }
}
