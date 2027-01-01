import XCTest
@testable import Strap

final class FirmwareActivityFamilyReferenceTests: XCTestCase {
    private func block(_ i: UInt32, gyroCount: Int = 100) -> Gen5IMUBuffer {
        let zero = Array(repeating: 0.0, count: 100)
        let gyro = Array(repeating: 0.0, count: gyroCount)
        return Gen5IMUBuffer(version: 21, recordIndex: i*3, unix: 1000+i, rawSubsecond: 0,
                             accelerationG: [Array(repeating: 1, count: 100), zero, zero],
                             angularVelocityDPS: [gyro, gyro, gyro],
                             rawMetadata: .init(accelPrefix: [4,100,0,100,0,3,0],
                                                gyroPrefix: [100,0,UInt8(gyroCount),0,0,0,0,0,0,0,0,0]))
    }

    func testQualifiedWindowAndMissingData() throws {
        let blocks = (0..<10).map { block(UInt32($0)) }
        let v = try XCTUnwrap(MotionFamilyReference.qualifiedR21Features(blocks))
        XCTAssertEqual(v.count, 16)
        XCTAssertEqual(v[0], log(2), accuracy: 1e-12)
        XCTAssertEqual(Array(v[8...]), Array(repeating: 0, count: 8))
        XCTAssertNil(MotionFamilyReference.qualifiedR21Features(Array(blocks.dropLast())))
        XCTAssertNil(MotionFamilyReference.qualifiedR21Features(Array(blocks.dropLast()) + [block(11)]))
        XCTAssertNil(MotionFamilyReference.qualifiedR21Features([block(0, gyroCount: 0)] + Array(blocks.dropFirst())))
    }

    func testRankingAndDomainGuard() throws {
        let model = MotionFamilyReference.Model(domain: MotionFamilyReference.basicDomain,
            labels: ["rest", "run"], center: Array(repeating: 1, count: 16),
            scale: Array(repeating: 1, count: 16),
            centroids: [Array(repeating: -1, count: 16), Array(repeating: 1, count: 16)])
        let copy = try JSONDecoder().decode(MotionFamilyReference.Model.self, from: JSONEncoder().encode(model))
        let v = Array(repeating: 1.8, count: 16)
        XCTAssertEqual(copy.rank(v, domain: MotionFamilyReference.basicDomain)?.first?.label, "run")
        XCTAssertNil(copy.rank(v, domain: MotionFamilyReference.r21Domain))
        XCTAssertNil(copy.rank(Array(repeating: .nan, count: 16), domain: MotionFamilyReference.basicDomain))
    }
}
