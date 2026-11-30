import XCTest
@testable import Strap

final class LateNightHRVResearchTests: XCTestCase {
    func testLateWeightingAnchor() throws {
        let x = try XCTUnwrap(Hrv.lateWeightedRMSSD(values: [20, 60],
            midpoints: [150, 450], bounds: 0..<600))
        XCTAssertEqual(x, (20 * 1.25 + 60 * 1.75) / 3, accuracy: 1e-9)
    }
    func testNoInventedValues() {
        XCTAssertNil(Hrv.lateWeightedRMSSD(values: [], midpoints: [], bounds: 0..<600))
        XCTAssertNil(Hrv.lateWeightedRMSSD(values: [20], midpoints: [], bounds: 0..<600))
        XCTAssertNil(Hrv.lateWeightedRMSSD(values: [.nan], midpoints: [150], bounds: 0..<600))
        XCTAssertNil(Hrv.lateWeightedRMSSD(values: [20], midpoints: [150], bounds: 0..<0))
    }
    func testConstantSeriesStaysConstant() throws {
        let x = try XCTUnwrap(Hrv.lateWeightedRMSSD(values: [40, 40],
            midpoints: [150, 450], bounds: 0..<600))
        XCTAssertEqual(x, 40, accuracy: 1e-9)
    }
}
