import XCTest
@testable import Strap

final class SleepTimelinePresentationTests: XCTestCase {
    func testHypnogramClipsStagesAndLeavesUnclassifiedSeconds() {
        let domain = SleepTimeDomain(startUnix: 100, endUnix: 250)
        let raw = [
            SleepStageSegment(startUnix: 210, endUnix: 300, stage: .rem),
            SleepStageSegment(startUnix: 90, endUnix: 101, stage: .wake),
            SleepStageSegment(startUnix: 101, endUnix: 175, stage: .light),
            SleepStageSegment(startUnix: 180, endUnix: 180, stage: .deep),
            SleepStageSegment(startUnix: 251, endUnix: 280, stage: .deep)
        ]
        let staged = StageHypnogram.clippedSegments(raw, in: domain)

        XCTAssertEqual(staged.map(\.durationS), [1, 74, 40])
        XCTAssertEqual(StageHypnogram.unclassifiedIntervals(in: domain, segments: staged), [175..<210])
        XCTAssertEqual(StageHypnogram.stage(at: 100, segments: staged), .wake)
        XCTAssertEqual(StageHypnogram.stage(at: 101, segments: staged), .light)
        XCTAssertNil(StageHypnogram.stage(at: 175, segments: staged))
        XCTAssertEqual(StageHypnogram.stage(at: 210, segments: staged), .rem)
        XCTAssertNil(StageHypnogram.stage(at: 250, segments: staged))
        XCTAssertEqual(domain.time(at: 1), 249)
    }

    func testMissingHeartRateMinuteHasNoSelectedValue() {
        let readings = [
            SleepHRPoint(unix: 100, bpm: 53),  // Clipped first minute bucket.
            SleepHRPoint(unix: 120, bpm: 78),
            SleepHRPoint(unix: 240, bpm: 62)
        ]
        XCTAssertEqual(SleepHeartRateChart.bpm(at: 105, readings: readings), 53)
        XCTAssertEqual(SleepHeartRateChart.bpm(at: 179, readings: readings), 78)
        XCTAssertNil(SleepHeartRateChart.bpm(at: 180, readings: readings))
        XCTAssertNil(SleepHeartRateChart.bpm(at: 239, readings: readings))
        XCTAssertEqual(SleepHeartRateChart.bpm(at: 240, readings: readings), 62)
    }
}
