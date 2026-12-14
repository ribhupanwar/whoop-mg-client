import XCTest
@testable import Strap

final class V18OpticalLogEvidenceTests: XCTestCase {
    func testAllSignedCodesAndUnknownValues() {
        let rows = (-128...127).compactMap { V18OpticalLogEvidence($0) }
        XCTAssertEqual(rows.count, 256)
        XCTAssertEqual(rows.filter { $0.kind == .interior }.count, 253)
        XCTAssertEqual(rows.filter { $0.interval == nil }.map(\.raw), [-128, -127, 127])
        XCTAssertNil(V18OpticalLogEvidence(nil))
        XCTAssertNil(V18OpticalLogEvidence(-129))
        XCTAssertNil(V18OpticalLogEvidence(128))
        XCTAssertTrue(rows[0].diagnosticText.contains("sentinel/edge ambiguous"))
        XCTAssertTrue(rows[255].diagnosticText.contains("upper rail compatible"))
    }

    func testTowardZeroIntervals() {
        for raw in -126...126 {
            guard let interval = V18OpticalLogEvidence(raw)?.interval else { return XCTFail("missing interior") }
            let center = (Double(interval.lower) + Double(interval.upper)) / 2
            XCTAssertEqual(Int(center), raw)
            if interval.includesLower { XCTAssertEqual(Int(interval.lower), raw) }
            else { XCTAssertNotEqual(Int(interval.lower), raw) }
            if interval.includesUpper { XCTAssertEqual(Int(interval.upper), raw) }
            else { XCTAssertNotEqual(Int(interval.upper), raw) }
        }
        XCTAssertEqual(V18OpticalLogEvidence(-1)?.diagnosticText, "-1 ((-2, -1])")
        XCTAssertEqual(V18OpticalLogEvidence(0)?.diagnosticText, "0 ((-1, 1))")
        XCTAssertEqual(V18OpticalLogEvidence(1)?.diagnosticText, "1 ([1, 2))")
    }
}
