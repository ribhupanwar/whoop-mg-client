import Foundation
import XCTest
@testable import Strap

final class V18ReferenceCardiacBit6Tests: XCTestCase {
    private func frame(_ first: UInt8, _ second: UInt8) -> [UInt8] {
        var raw = [UInt8](repeating: 0, count: 112)
        raw[0] = 0x2F; raw[1] = 18
        raw[24] = first; raw[28] = second
        return raw
    }

    func testReferenceShapeIsAsymmetricAndOnlyReadsBit6() {
        let cases: [(UInt32, UInt32, V18ReferenceCardiacBit6)] = [
            (0xFFFFFFBF, 0xFFFFFFBF, .bothClear),
            (0x40, 0xFFFFFF40, .bothSet),
            (0x40, 0, .firstOnly),
            (0, 0x40, .secondOnly)
        ]
        for (first, second, expected) in cases {
            let relation = V18ReferenceCardiacBit6.classify(firstWord: first, secondWord: second)
            XCTAssertEqual(relation, expected)
            XCTAssertEqual(relation?.matchesReferenceShape, expected != .secondOnly)
        }
        XCTAssertNil(V18ReferenceCardiacBit6.classify(firstWord: nil, secondWord: 0))
        XCTAssertNil(V18ReferenceCardiacBit6.classify(firstWord: 0, secondWord: nil))
    }

    func testCensusPartitionsEveryValidObservationAndRetainsDisagreement() throws {
        var evidence = V18ReferenceCardiacBit6Evidence()
        for raw in [frame(0, 0), frame(0x40, 0x40), frame(0x40, 0), frame(0x40, 0), frame(0, 0x40)] {
            evidence.observe(raw)
        }
        XCTAssertEqual(evidence.frames, 5)
        XCTAssertEqual(evidence.referenceCompatibleFrames, 4)
        XCTAssertEqual(evidence.bothClear, 1)
        XCTAssertEqual(evidence.bothSet, 1)
        XCTAssertEqual(evidence.firstOnly, 2)
        XCTAssertEqual(evidence.secondOnly, 1)
        let restored = try JSONDecoder().decode(V18ReferenceCardiacBit6Evidence.self,
            from: JSONEncoder().encode(evidence))
        XCTAssertEqual(restored, evidence)
    }

    func testMalformedOrUnrelatedRecordsDoNotChangeDenominator() {
        var evidence = V18ReferenceCardiacBit6Evidence()
        let good = frame(0x40, 0)
        var otherRoute = good; otherRoute[0] = 43
        var otherRevision = good; otherRevision[1] = 26
        for raw in [[], Array(good.dropLast()), good + [0], otherRoute, otherRevision] {
            evidence.observe(raw)
        }
        XCTAssertEqual(evidence.frames, 0)
        evidence.observe(good)
        XCTAssertEqual(evidence.firstOnly, 1)
    }
}
