import XCTest
@testable import Strap

final class StressEngineV3Tests: XCTestCase {
    private let now = 1_800_000_000
    private var reference: StressEngineV3.Reference {
        StressEngineV3.Reference(hr: Array(repeating: [55.0, 65, 75], count: 6).flatMap { $0 },
            lnRMSSD: Array(repeating: [log(20.0), log(40.0), log(80.0)], count: 6).flatMap { $0 },
            days: 3, endUnix: now - 86400)
    }
    func testPercentileUsesMidRankAndRejectsInvalid() throws {
        XCTAssertEqual(try XCTUnwrap(StressEngineV3.percentile(2, in: [1,2,2,3])), 0.5)
        XCTAssertNil(StressEngineV3.percentile(.nan, in: [1]))
        XCTAssertNil(StressEngineV3.percentile(2, in: []))
    }
    func testLowerHRVIncreasesScoreAtFixedHR() throws {
        let a = try XCTUnwrap(StressEngineV3.score(hr: 70, rmssd: 20, motion: 0,
            reference: reference, unix: now, source: "test"))
        let b = try XCTUnwrap(StressEngineV3.score(hr: 70, rmssd: 80, motion: 0,
            reference: reference, unix: now, source: "test"))
        XCTAssertGreaterThan(a.index, b.index)
        let c = try XCTUnwrap(StressEngineV3.score(hr: 70, rmssd: 20, motion: 0.2,
            reference: reference, unix: now, source: "test"))
        XCTAssertLessThan(c.index, a.index)
    }
    func testNoMotionRequiresProvisionalAndNoInventedRR() throws {
        XCTAssertNil(StressEngineV3.score(hr: 70, rmssd: 20, motion: nil,
            reference: reference, unix: now, source: "test"))
        let live = try XCTUnwrap(StressEngineV3.score(hr: 70, rmssd: 20, motion: nil,
            reference: reference, unix: now, source: "test", provisional: true))
        XCTAssertEqual(live.confidence, "low")
        XCTAssertNil(live.motionG)
        XCTAssertNil(StressEngineV3.score(hr: 70, rmssd: nil, motion: nil,
            reference: reference, unix: now, source: "test", provisional: true))
        XCTAssertNil(StressEngineV3.score(hr: 70, rmssd: 20, motion: 0.5,
            reference: reference, unix: now, source: "test"))
    }
    func testColdStartAndExpiredReference() {
        let report = StressEngineV3.build(samples: [], sleep: [], workouts: [], nowUnix: now)
        XCTAssertNil(report.reference)
        XCTAssertTrue(report.points.isEmpty)
        XCTAssertNil(StressEngineV3.score(hr: 70, rmssd: 20, motion: 0,
            reference: reference, unix: now + 2 * 86400, source: "test"))
    }
    func testLiveOffWristAndWorkoutAreUnavailable() {
        XCTAssertNil(StressEngineV3.live(windows: LiveRRSourceWindows(), reference: reference,
            nowUnix: now, onWrist: false, workoutActive: false))
        XCTAssertNil(StressEngineV3.live(windows: LiveRRSourceWindows(), reference: reference,
            nowUnix: now, onWrist: true, workoutActive: true))
    }
}
