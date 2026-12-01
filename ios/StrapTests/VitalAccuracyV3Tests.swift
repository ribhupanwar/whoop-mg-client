import Foundation
import XCTest
@testable import Strap

final class VitalAccuracyV3Tests: XCTestCase {
    private let start = 1_800_000_000
    private func rows(flat: Bool = false) -> [V18Sample] {
        (0..<60).map { i in
            let rr = flat ? 1000 : Int(1000 + 40 * sin(2 * Double.pi * 0.25 * Double(i)))
            return V18Sample(header: BandRecordHeader(version: 18, flags: 128,
                recordIndex: UInt32(start + i), unix: UInt32(start + i), subsecQ15: 0),
                heartRate: 60, rrIntervalsMS: [rr], dynamicAccelG: 0.01, sleepState: 2)
        }
    }

    func testShortRSASyntheticAndMissingData() throws {
        let full = rows()
        let result = VitalAccuracyV3.window(full, start: start, end: start + 60)
        XCTAssertEqual(try XCTUnwrap(result.rpm), 15, accuracy: 1)
        XCTAssertNil(VitalAccuracyV3.window(rows(flat: true), start: start, end: start + 60).rpm)
        XCTAssertNil(VitalAccuracyV3.window(Array(full.prefix(20)), start: start, end: start + 60).rpm)
        XCTAssertNil(VitalAccuracyV3.window(full.filter { $0.unix % 5 != 0 }, start: start, end: start + 60).rpm)
    }

    func testConsensusCountsMissingAttempts() {
        XCTAssertNil(VitalAccuracyV3.consensus([18, 18, 18], attempts: 10, minimum: 3, fraction: 0.5).1)
        XCTAssertEqual(VitalAccuracyV3.consensus([18, 18, 19, 18, 18], attempts: 8, minimum: 5, fraction: 0.5).1, 18)
        XCTAssertNil(VitalAccuracyV3.consensus([12, 18, 24], attempts: 3, minimum: 3, fraction: 0.5).1)
    }

    func testOpticalMorphologyRefusesFlatAndShortWaveform() throws {
        XCTAssertNil(V26PulseMorphologySummary.measure(Array(repeating: 1, count: 1000)))
        XCTAssertNil(V26PulseMorphologySummary.measure(Array(repeating: 1, count: 25)))
        let signal = (0..<1000).map { 1000 + 100 * sin(2 * Double.pi * Double($0) / 25) }
        let shape = try XCTUnwrap(V26PulseMorphologySummary.measure(signal))
        XCTAssertGreaterThan(shape.pulseCount, 20)
        XCTAssertGreaterThan(shape.medianRiseSlopeADCPerSecond, 0)
        XCTAssertGreaterThan(shape.medianHalfWidthSeconds, 0)
    }
}
