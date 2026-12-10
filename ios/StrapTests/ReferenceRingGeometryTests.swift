import XCTest
@testable import Strap

final class ReferenceRingGeometryTests: XCTestCase {
    func testOwnerReferenceAt440PointViewport() {
        XCTAssertEqual(StrapDesign.Ring.homeDiameter(contentWidth: 408), 81, accuracy: 0.01)
        XCTAssertEqual(StrapDesign.Ring.referenceHomeValueSize, 26)
        XCTAssertEqual(StrapDesign.Ring.scoreDetailDiameter(contentWidth: 408), 260, accuracy: 0.01)
        XCTAssertEqual(StrapDesign.Ring.referenceScale(contentWidth: 408), 1, accuracy: 0.01)
    }

    func testSmallerContentScalesDownAndLargerContentDoesNotOvershoot() {
        for width: CGFloat in [288, 370, 388] {
            let home = StrapDesign.Ring.homeDiameter(contentWidth: width)
            let detail = StrapDesign.Ring.scoreDetailDiameter(contentWidth: width)
            XCTAssertEqual(home / width, 81.0 / 408.0, accuracy: 0.001)
            XCTAssertEqual(detail / width, 260.0 / 408.0, accuracy: 0.001)
            XCTAssertLessThan(3 * home + 4, width)
            XCTAssertLessThan(detail, width)
        }
        XCTAssertEqual(StrapDesign.Ring.scoreDetailDiameter(contentWidth: 600), 260)
    }

    func testInvalidGeometryUsesFiniteReferenceFallback() {
        for width: CGFloat in [0, -1, .infinity, .nan] {
            XCTAssertEqual(StrapDesign.Ring.referenceScale(contentWidth: width), 1)
        }
    }
}
