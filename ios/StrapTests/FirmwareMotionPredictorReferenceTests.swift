import XCTest
@testable import Strap

final class FirmwareMotionPredictorReferenceTests: XCTestCase {
    func testSingleGradientAndPerfectPrediction() throws {
        let a = try XCTUnwrap(FirmwareMotionPredictorReference.update(
            history: [1] + Array(repeating: 0, count: 14),
            coefficients: Array(repeating: 0, count: 15),
            samples: [2] + Array(repeating: 0, count: 24)))
        XCTAssertEqual(a.coefficients[0], 0.4, accuracy: 0.000001)
        XCTAssertEqual(Array(a.coefficients.dropFirst()), Array(repeating: 0, count: 14))
        XCTAssertEqual(a.residualEnergy, 4)
        XCTAssertEqual(a.iterations, 1)
        XCTAssertEqual(a.history, Array(repeating: 0, count: 15))
        let b = try XCTUnwrap(FirmwareMotionPredictorReference.update(
            history: Array(repeating: 2, count: 15),
            coefficients: [1] + Array(repeating: 0, count: 14),
            samples: Array(repeating: 2, count: 25)))
        XCTAssertEqual(b.iterations, 0)
        XCTAssertEqual(b.residualEnergy, 0)
        XCTAssertEqual(b.coefficients, [1] + Array(repeating: 0, count: 14))
    }

    func testFiveIterationsAndInputProtection() throws {
        let h = (0..<15).map { Float(($0 * 3) % 11 - 5) }
        let y = (0..<25).map { Float(($0 * 7) % 19 - 9) }
        let c = try XCTUnwrap(FirmwareMotionPredictorReference.update(
            history: h, coefficients: Array(repeating: 0, count: 15), samples: y))
        XCTAssertEqual(c.iterations, 5)
        XCTAssertEqual(c.history, Array(y.suffix(15)))
        let x = h + y
        var after: Float = 0
        for i in y.indices {
            let pred = zip(x[i..<(i + 15)], c.coefficients).reduce(Float(0)) {
                $0.addingProduct($1.0, $1.1)
            }
            let e = y[i] - pred
            after += e * e
        }
        XCTAssertLessThan(after, c.residualEnergy)
        XCTAssertNil(FirmwareMotionPredictorReference.update(
            history: Array(repeating: .nan, count: 15),
            coefficients: Array(repeating: 0, count: 15), samples: y))
        let features = try XCTUnwrap(FirmwareMotionPredictorReference.featureVector(
            axes: [c, c, c], axisEnergy: [5, 6, 7]))
        XCTAssertEqual(features.count, 51)
        XCTAssertEqual(Array(features[45...47]), [5, 6, 7])
        XCTAssertEqual(Array(features[48...50]), Array(repeating: c.residualEnergy, count: 3))
    }
}
