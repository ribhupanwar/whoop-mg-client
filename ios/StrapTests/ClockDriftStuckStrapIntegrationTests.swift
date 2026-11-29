import XCTest
@testable import Strap

/// Round 2 (Sixteen audit P1): a future-dated band clock (GET_DATA_RANGE
/// `newestUnix` ahead of the phone's now) must not be treated as a genuine
/// "strap has newer records" frontier. Sixteen 2.0.11 ignores such a range
/// ("The strap clock reads in the future, so its range was ignored").
///
/// These tests are written failing-first against the current production path:
/// `StuckStrapDetector` alone compares strapNewest vs our frontier and will
/// report a false "stuck strap" when the band clock is ahead, driving repeated
/// historical-drain re-initiation.
final class ClockDriftStuckStrapIntegrationTests: XCTestCase {

    /// A future-dated strap frontier must be rejected by the clock gate so the
    /// stuck detector never sees it.
    func testFutureStrapFrontierIsRejectedByClockGate() {
        let now: TimeInterval = 1_800_000_000
        let futureStrap = now + 3600 // band clock one hour ahead
        XCTAssertTrue(ClockDrift.isFuture(strapClock: futureStrap, reference: now))
        XCTAssertFalse(ClockDrift.isAcceptable(strapClock: futureStrap, reference: now),
                       "A future-dated band frontier must not be accepted")
    }

    /// The composed frontier gate returns nil for a future strap clock, so the
    /// caller falls back to the last durable frontier instead of the band's claim.
    func testFrontierGateSuppressesFutureStrapNewest() {
        let now: TimeInterval = 1_800_000_000
        let accepted = HistoryFrontierClock.acceptedStrapNewest(
            reported: Int(now) + 3600, reference: now)
        XCTAssertNil(accepted, "Future strap newest must be suppressed")
        // A plausible, on-time strap newest passes through unchanged.
        let ok = HistoryFrontierClock.acceptedStrapNewest(
            reported: Int(now) - 30, reference: now)
        XCTAssertEqual(ok, Int(now) - 30)
    }

    /// Regression: without the gate, a future strap newest makes the pure stuck
    /// detector report stuck once the frontier stops advancing. This documents the
    /// real defect the gate prevents.
    func testFutureStrapNewestWouldCauseFalseStuckWithoutGate() {
        let now: TimeInterval = 1_800_000_000
        let frontier = Int(now) - 600
        var detector = StuckStrapDetector(stuckAfterSeconds: 60, behindGapSeconds: 300)
        _ = detector.observe(strapNewestTs: Int(now) + 3600, ourFrontierTs: frontier, now: now)
        let stuck = detector.observe(strapNewestTs: Int(now) + 3600, ourFrontierTs: frontier,
                                     now: now + 61)
        XCTAssertTrue(stuck,
                      "A future strap clock with a frozen frontier is a false stuck that the clock gate must prevent")
    }
}