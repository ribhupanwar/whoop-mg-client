import XCTest
@testable import Strap

/// Engineering diagnostics only. Synthetic RR is not PSG or device validation.
final class RespirationUnavailableReasonTests: XCTestCase {
    private func rows(seconds: Int, rr: (Int) -> [Int] = { _ in [1000] }) -> [V18Sample] {
        (0..<seconds).map { index in
            let unix = UInt32(1_800_000_000 + index)
            return V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
                recordIndex: unix, unix: unix, subsecQ15: 0),
                heartRate: 60, rrIntervalsMS: rr(index), dynamicAccelG: 0.007,
                gravityXG: 0, gravityYG: 0, gravityZG: 1, sleepState: 2)
        }
    }

    func testConstantRRAfterEnoughTimeDoesNotClaimTheWindowIsTooShort() {
        for seconds in [300, 1800] {
            let result = Respiration.estimate(rows(seconds: seconds))
            XCTAssertNil(result.breathsPerMinute)
            XCTAssertEqual(result.beats, seconds)
            XCTAssertEqual(result.windows, 0)
            XCTAssertTrue(result.reason?.contains("no accepted respiratory peak") == true,
                "Sufficient continuous constant RR has no peak; it is not a short capture: \(String(describing: result.reason))")
            XCTAssertFalse(result.reason?.contains("short of") == true)
        }
    }

    func testActuallyShortRRWindowRetainsDurationExplanation() {
        let result = Respiration.estimate(rows(seconds: 90))
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertEqual(result.beats, 90)
        XCTAssertEqual(result.windows, 0)
        XCTAssertTrue(result.reason?.contains("90 s, short of 150 s") == true)
    }

    func testMissingRRRetainsBeatRequirementExplanation() {
        let result = Respiration.estimate(rows(seconds: 600, rr: { _ in [] }))
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertEqual(result.beats, 0)
        XCTAssertEqual(result.windows, 0)
        XCTAssertEqual(result.reason, "needs at least 30 R-R beats from a still or sleep window")
    }

    func testWallClockSpanWithoutEnoughBeatDurationIsNotCalledTooShort() {
        let result = Respiration.estimate(rows(seconds: 150, rr: { _ in [800] }))
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertEqual(result.beats, 150)
        XCTAssertEqual(result.windows, 0)
        XCTAssertEqual(result.reason,
            "no usable RSA peak train — no continuous R-R segment met the 150 s analysis window requirements")
    }

    func testKnownModulationStillReturnsExistingRateAndWindowCount() {
        let samples = rows(seconds: 600) { index in
            [1000 + Int((50 * sin(2 * Double.pi * 0.25 * Double(index))).rounded())]
        }
        let result = Respiration.estimate(samples)
        XCTAssertEqual(result.breathsPerMinute, 15)
        XCTAssertEqual(result.beats, 600)
        XCTAssertEqual(result.windows, 2)
        XCTAssertNil(result.reason)
    }
}
