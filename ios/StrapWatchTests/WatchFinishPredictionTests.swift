import XCTest
@testable import WatchRunCore

final class WatchFinishPredictionTests: XCTestCase {
    func testHalfMarathonProjectionUsesObservedMovingPace() {
        let prediction = WatchFinishPrediction.projectedActiveSeconds(
            distanceMeters: 10_000, activeSeconds: 3_600, targetMeters: 21_097.5)
        XCTAssertEqual(prediction ?? 0, 7_595.1, accuracy: 0.01)
    }

    func testRejectsSparseAndInvalidGpsObservations() {
        XCTAssertNil(WatchFinishPrediction.projectedActiveSeconds(
            distanceMeters: 100, activeSeconds: 30, targetMeters: 5_000))
        XCTAssertNil(WatchFinishPrediction.projectedActiveSeconds(
            distanceMeters: .nan, activeSeconds: 360, targetMeters: 5_000))
        XCTAssertNil(WatchFinishPrediction.projectedActiveSeconds(
            distanceMeters: 1_000, activeSeconds: 360, targetMeters: .infinity))
    }

    func testNoPredictionAfterTargetAndRemainingIsBounded() {
        XCTAssertNil(WatchFinishPrediction.projectedActiveSeconds(
            distanceMeters: 5_000, activeSeconds: 1_800, targetMeters: 5_000))
        XCTAssertEqual(WatchFinishPrediction.remainingActiveSeconds(
            distanceMeters: 5_000, activeSeconds: 1_800, targetMeters: 10_000) ?? -1,
                       1_800, accuracy: 0.01)
    }
}
