import XCTest
@testable import Strap

final class SleepPerformanceSPC2Tests: XCTestCase {
    func testPublishedAnchorAndConsistency() {
        let x = SleepPerformanceSPC2.select(asleepHours: 8, needHours: 8,
            consistencyPct: 80, legacyScore: 88)
        XCTAssertEqual(x.score, 90.14036, accuracy: 0.00001)
        XCTAssertEqual(x.model, SleepPerformanceSPC2.version)
        let y = SleepPerformanceSPC2.select(asleepHours: 8, needHours: 8,
            consistencyPct: 0, legacyScore: 88)
        XCTAssertEqual(y.score, 71.26996, accuracy: 0.00001)
    }

    func testShortSleepAndMissingInputsUseLegacy() {
        for (hours, need, consistency) in [(1.0, 8.0, Optional(80.0)),
            (0.0, 8.0, 80.0), (8.0, 0.0, 80.0), (Double.nan, 8.0, 80.0),
            (8.0, 8.0, nil), (8.0, 8.0, 101.0), (8.0, 8.0, Double.nan)] {
            let x = SleepPerformanceSPC2.select(asleepHours: hours, needHours: need,
                consistencyPct: consistency, legacyScore: 47)
            XCTAssertEqual(x.score, 47)
            XCTAssertEqual(x.model, SleepPerformanceSPC2.fallbackVersion)
        }
    }

    func testRollbackSelectsExistingComposite() {
        let x = SleepPerformanceSPC2.select(asleepHours: 8, needHours: 8,
            consistencyPct: 80, legacyScore: 65, enabled: false)
        XCTAssertEqual(x.score, 65)
        XCTAssertEqual(x.model, SleepPerformanceSPC2.fallbackVersion)
    }

    func testCanonicalSessionUsesSelectedScoreAndPreservesDuration() throws {
        let start = 1_790_000_000
        let end = start + 8 * 3600
        let staging = SleepStaging(segments: [
            SleepStageSegment(startUnix: start, endUnix: start + 7200, stage: .deep),
            SleepStageSegment(startUnix: start + 7200, endUnix: start + 21600, stage: .light),
            SleepStageSegment(startUnix: start + 21600, endUnix: end, stage: .rem)
        ], deepMinutes: 120, lightMinutes: 240,
            remMinutes: 120, wakeMinutes: 0, epochs: 960, hrCoverage: 1, reason: nil)
        let session = SleepSession(version: SleepSession.algorithmVersion,
            sourceStartUnix: start, startUnix: start, endUnix: end,
            staging: staging, heartRate: [], movementBouts: 0, isEdited: false)
        let nights = [NightSpan(startUnix: start - 86400, endUnix: end - 86400),
                      NightSpan(startUnix: start, endUnix: end)]
        let report = try XCTUnwrap(SleepReport.analyze(samples: [], session: session,
            needHours: 8, nights: nights, sleepBaseline: nil))
        let legacy = try XCTUnwrap(SleepReport.analyze(samples: [], session: session,
            needHours: 8, nights: nights, sleepBaseline: nil, useSPC2: false))
        XCTAssertEqual(report.performanceModel, SleepPerformanceSPC2.version)
        XCTAssertEqual(try XCTUnwrap(report.performancePct), 94.85796, accuracy: 0.00001)
        XCTAssertEqual(report.legacyPerformancePct, legacy.performancePct)
        XCTAssertEqual(report.hours, legacy.hours)
        XCTAssertEqual(report.efficiencyPct, legacy.efficiencyPct)
    }
}
