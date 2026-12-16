import XCTest
@testable import Strap

final class MotionHybridReferenceTests: XCTestCase {
    func testPairedSchema() {
        let m = Array(repeating: 1.0, count: 16), d = Array(repeating: 2.0, count: 16)
        XCTAssertEqual(MotionHybridReference.combine(m, d), m+d)
        XCTAssertEqual(MotionHybridReference.featureCount, 32)
        XCTAssertNotEqual(MotionHybridReference.r21Domain, MotionFamilyReference.r21Domain)
        XCTAssertNotEqual(MotionHybridReference.r21Domain, MotionDirectionalReference.r21Domain)
    }

    func testInvalidViewRejected() {
        let v = Array(repeating: 0.0, count: 16)
        XCTAssertNil(MotionHybridReference.combine(nil, v))
        XCTAssertNil(MotionHybridReference.combine(v, [0]))
        XCTAssertNil(MotionHybridReference.combine(v, Array(repeating: .infinity, count: 16)))
        XCTAssertNil(MotionHybridReference.qualifiedR21Features([]))
    }
}
