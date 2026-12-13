import XCTest
@testable import Strap

/// Regression coverage for the full-recalculation / morning-publication race.
/// All timestamps are synthetic fixture values matching the observed tail order.
final class SleepPublicationStalenessTests: XCTestCase {
    private let oldTail = 1_796_512_436
    private let newTail = 1_796_513_028

    func testNewerMorningTailBlocksOldRecalculation() {
        XCTAssertTrue(SleepReliabilityV5.isStaleRecalculation(
            resultTail: oldTail, shownTail: oldTail, morningTail: newTail))
    }

    func testNewerShownSummaryBlocksOldRecalculation() {
        XCTAssertTrue(SleepReliabilityV5.isStaleRecalculation(
            resultTail: oldTail, shownTail: newTail, morningTail: nil))
    }

    func testEqualTailsAllowRecalculation() {
        XCTAssertFalse(SleepReliabilityV5.isStaleRecalculation(
            resultTail: newTail, shownTail: newTail, morningTail: newTail))
    }

    func testNewerRecalculationAllowsPublication() {
        XCTAssertFalse(SleepReliabilityV5.isStaleRecalculation(
            resultTail: newTail, shownTail: oldTail, morningTail: oldTail))
    }

    func testMissingMorningTailUsesShownSummary() {
        XCTAssertFalse(SleepReliabilityV5.isStaleRecalculation(
            resultTail: newTail, shownTail: oldTail, morningTail: nil))
    }

    func testMissingShownTailUsesMorningTail() {
        XCTAssertTrue(SleepReliabilityV5.isStaleRecalculation(
            resultTail: oldTail, shownTail: nil, morningTail: newTail))
    }

    func testBothMissingTailsAllowFirstPublication() {
        XCTAssertFalse(SleepReliabilityV5.isStaleRecalculation(
            resultTail: oldTail, shownTail: nil, morningTail: nil))
    }

    func testMorningTailTakesPrecedenceOverOlderShownTail() {
        XCTAssertTrue(SleepReliabilityV5.isStaleRecalculation(
            resultTail: oldTail, shownTail: oldTail - 10, morningTail: newTail))
    }

    func testShownTailTakesPrecedenceOverOlderMorningTail() {
        XCTAssertTrue(SleepReliabilityV5.isStaleRecalculation(
            resultTail: oldTail, shownTail: newTail, morningTail: oldTail - 10))
    }

    func testSameTailDoesNotInferBoundaryChanges() {
        // Session identity and correction revisions are checked by the callers.
        XCTAssertFalse(SleepReliabilityV5.isStaleRecalculation(
            resultTail: oldTail, shownTail: oldTail, morningTail: oldTail))
    }
}
