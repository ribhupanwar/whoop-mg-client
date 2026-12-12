import XCTest
@testable import Strap

/// Synthetic aggregate fixtures for the existing display-only estimate policy.
/// No detector thresholds, staging weights or production score inputs are tuned.
final class SleepNearCompleteBoundaryTests: XCTestCase {
    private let start = 1_800_000_000

    private func session(totalSeconds: Int, gapSeconds: Int, coverage: Double = 0.99,
                         awakeSeconds: Double = 0, asleepOverride: Double? = nil) -> SleepSession {
        let classifiedSeconds = totalSeconds - gapSeconds
        let asleepSeconds = asleepOverride ?? (Double(classifiedSeconds) - awakeSeconds)
        let staging = SleepStaging(
            segments: [SleepStageSegment(startUnix: start,
                endUnix: start + max(1, classifiedSeconds), stage: .light)],
            deepMinutes: 0, lightMinutes: asleepSeconds / 60,
            remMinutes: 0, wakeMinutes: awakeSeconds / 60,
            epochs: max(0, classifiedSeconds / 30), hrCoverage: coverage, reason: nil)
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: start + totalSeconds, staging: staging,
            heartRate: [], movementBouts: 0, isEdited: false)
    }

    func testExactlyOnePercentUnknownRetainsDisplayEstimate() throws {
        // 60 seconds out of 100 minutes. The old hours arithmetic produces
        // 60.00000000000058 seconds and incorrectly rejects the 1% boundary.
        let value = session(totalSeconds: 6000, gapSeconds: 60)
        XCTAssertFalse(value.isComplete)
        XCTAssertEqual(try XCTUnwrap(value.nearCompleteAsleepHours), 5940.0 / 3600, accuracy: 1e-12)
        XCTAssertEqual(value.displayAsleepDuration, "~1:39")
        XCTAssertNil(value.asleepHours, "An accepted estimate must not become canonical sleep duration")
        XCTAssertNil(value.efficiencyPct)
    }

    func testExactlyTwoMinutesAndOnePercentUnknownRetainDisplayEstimate() throws {
        // 120 seconds out of 200 minutes reaches both existing limits.
        let value = session(totalSeconds: 12000, gapSeconds: 120)
        XCTAssertFalse(value.isComplete)
        XCTAssertEqual(try XCTUnwrap(value.nearCompleteAsleepHours), 11880.0 / 3600, accuracy: 1e-12)
        XCTAssertEqual(value.displayAsleepDuration, "~3:18")
        XCTAssertNil(value.asleepHours)
        XCTAssertNil(value.efficiencyPct)
    }

    func testOneRealSecondAboveEitherLimitRemainsRejected() {
        XCTAssertNil(session(totalSeconds: 6000, gapSeconds: 61).nearCompleteAsleepHours,
                     "61 seconds exceeds the 1% limit despite being below two minutes")
        XCTAssertNil(session(totalSeconds: 28800, gapSeconds: 121).nearCompleteAsleepHours,
                     "121 seconds exceeds the two-minute limit despite being below 1%")
        XCTAssertNil(session(totalSeconds: 12000, gapSeconds: 121).nearCompleteAsleepHours)
    }

    func testInteriorEstimateAndCoverageFloorAreUnchanged() {
        XCTAssertNotNil(session(totalSeconds: 12000, gapSeconds: 90, coverage: 0.95).nearCompleteAsleepHours)
        XCTAssertNil(session(totalSeconds: 12000, gapSeconds: 90, coverage: 0.80).nearCompleteAsleepHours)
        XCTAssertNil(session(totalSeconds: 12000, gapSeconds: 90, coverage: 0.949).nearCompleteAsleepHours)
        XCTAssertNil(session(totalSeconds: 12000, gapSeconds: 90, coverage: .nan).nearCompleteAsleepHours)
    }

    func testNegativeAndNonfiniteStageDurationsRemainRejected() {
        for invalid in [-1.0, Double.nan, Double.infinity, -Double.infinity] {
            XCTAssertNil(session(totalSeconds: 6000, gapSeconds: 60,
                                 asleepOverride: invalid).nearCompleteAsleepHours)
            XCTAssertNil(session(totalSeconds: 6000, gapSeconds: 60,
                                 awakeSeconds: invalid, asleepOverride: 5940).nearCompleteAsleepHours)
        }
    }

    func testOvercountAndEmptyWindowRemainRejected() {
        XCTAssertNil(session(totalSeconds: 6000, gapSeconds: -2).nearCompleteAsleepHours)
        XCTAssertNil(session(totalSeconds: 0, gapSeconds: 0).nearCompleteAsleepHours)
    }

    func testCompleteSessionRetainsCanonicalDurationWithoutEstimate() {
        let value = session(totalSeconds: 28800, gapSeconds: 0, coverage: 1)
        XCTAssertTrue(value.isComplete)
        XCTAssertEqual(value.asleepHours, 8)
        XCTAssertNil(value.nearCompleteAsleepHours)
        XCTAssertEqual(value.displayAsleepDuration, "8:00")
    }
}
