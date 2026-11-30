import XCTest
@testable import Strap

/// Deterministic tests for the pure clock-drift / future-timestamp helper.
/// No BLE hardware, network, or private records required.
final class ClockDriftTests: XCTestCase {
    private let reference: TimeInterval = 1_800_000_000

    func testSignedDriftIsStrapMinusReference() {
        let drift = ClockDrift.seconds(strapClock: reference + 12, reference: reference)
        XCTAssertEqual(drift, 12)
        let behind = ClockDrift.seconds(strapClock: reference - 30, reference: reference)
        XCTAssertEqual(behind, -30)
    }

    func testImplausibleOrNonFiniteClockYieldsNilDrift() {
        XCTAssertNil(ClockDrift.seconds(strapClock: Double(DataRangeResponse.minPlausibleUnix) - 1,
                                        reference: reference))
        XCTAssertNil(ClockDrift.seconds(strapClock: Double(DataRangeResponse.maxPlausibleUnix) + 1,
                                        reference: reference))
        XCTAssertNil(ClockDrift.seconds(strapClock: .nan, reference: reference))
        XCTAssertNil(ClockDrift.seconds(strapClock: .infinity, reference: reference))
    }

    func testFutureDatedClockIsRejectedNotClamped() {
        // A strap clock five minutes ahead is at the tolerance boundary and still
        // acceptable; beyond it the range must be ignored.
        XCTAssertFalse(ClockDrift.isFuture(strapClock: reference + ClockDrift.futureToleranceS,
                                           reference: reference))
        XCTAssertTrue(ClockDrift.isFuture(strapClock: reference + ClockDrift.futureToleranceS + 1,
                                          reference: reference))
        // A future clock is not acceptable, so callers never clamp to "now".
        XCTAssertFalse(ClockDrift.isAcceptable(strapClock: reference + 3600, reference: reference))
        // A slightly-behind or on-time clock is acceptable.
        XCTAssertTrue(ClockDrift.isAcceptable(strapClock: reference - 1, reference: reference))
        XCTAssertTrue(ClockDrift.isAcceptable(strapClock: reference, reference: reference))
    }

    func testNewestAcceptableIgnoresFutureFrontier() {
        let clocks: [TimeInterval] = [reference - 100, reference + 60, reference + 3600, reference + 7200]
        // The 1h/2h future frontier entries are ignored; the newest usable clock
        // is the +60s one (within tolerance), never the band's claimed frontier.
        XCTAssertEqual(ClockDrift.newestAcceptable(in: clocks, reference: reference), reference + 60)
        // When every reported clock is future-dated, none are acceptable.
        let allFuture: [TimeInterval] = [reference + 3600, reference + 7200]
        XCTAssertNil(ClockDrift.newestAcceptable(in: allFuture, reference: reference))
    }
}