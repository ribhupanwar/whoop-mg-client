import Foundation
import XCTest
@testable import Strap

/// Synthetic allocation regression controls. These pin the existing RSA
/// estimator outputs and duplicate selection; they are not accuracy evidence.
final class RespirationAllocationEquivalenceTests: XCTestCase {
    private let origin: UInt32 = 1_800_000_000

    private func row(_ t: UInt32, hr: Int = 55, rr: [Int],
                     motion: Double? = 0.02) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
            recordIndex: t, unix: t, subsecQ15: 0), heartRate: hr,
            rrIntervalsMS: rr, dynamicAccelG: motion)
    }

    private func wave(start: UInt32, count: Int) -> [V18Sample] {
        (0..<count).map { i in
            let rr = Int((1000 + 50 * sin(2 * Double.pi * 17 / 60 * Double(i))).rounded())
            return row(start + UInt32(i), rr: [rr])
        }
    }

    func testNonzeroSliceStartRetainsEntireQualifiedWindow() {
        let signal = wave(start: origin + 11, count: 900)
        let prefix = (0..<11).map { row(origin + UInt32($0), hr: 0, rr: []) }
        let expected = RespRate(breathsPerMinute: 17.1, reason: nil, beats: 900, windows: 7)
        XCTAssertEqual(Respiration.estimate(signal), expected)
        XCTAssertEqual(Respiration.estimate(prefix + signal), expected)
        XCTAssertEqual(Respiration.estimate(Array((prefix + signal).reversed())), expected)
    }

    func testSeparateAbsoluteWindowGridsAcrossLongPresentEmptyGap() {
        let first = wave(start: origin, count: 480)
        let gap = (0..<4).map { row(origin + 480 + UInt32($0), rr: []) }
        let second = wave(start: origin + 484, count: 480)
        let rows = first + gap + second
        let expected = RespRate(breathsPerMinute: 17.1, reason: nil, beats: 960, windows: 8)
        XCTAssertEqual(Respiration.estimate(rows), expected)
        XCTAssertEqual(Respiration.estimate(Array(rows.reversed())), expected)
    }

    func testRRQualityTieRetainsFirstObservationAndNoDuplicateBeats() throws {
        let eligible = row(origin, rr: [1000])
        let padded = row(origin, rr: [900, 0])
        let tied = row(origin, rr: [950])
        let first = Respiration.beatSegments([padded, eligible, tied])
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.first?.count, 1)
        XCTAssertEqual(try XCTUnwrap(first.first?.first?.rr), 1000)
        let reverse = Respiration.beatSegments([tied, eligible, padded])
        XCTAssertEqual(reverse.count, 1)
        XCTAssertEqual(reverse.first?.count, 1)
        XCTAssertEqual(try XCTUnwrap(reverse.first?.first?.rr), 950)
    }
}
