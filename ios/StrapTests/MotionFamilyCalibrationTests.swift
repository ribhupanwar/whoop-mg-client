import XCTest
@testable import Strap

final class MotionFamilyCalibrationTests: XCTestCase {
    func testDomainDistanceTieAndJSON() throws {
        typealias Ref = MotionFamilyReference
        let model = Ref.Model(domain: Ref.mhealthDomain, labels: ["rest", "running"],
            center: Array(repeating: 1, count: 16), scale: Array(repeating: 1, count: 16),
            centroids: [Array(repeating: -1, count: 16), Array(repeating: 1, count: 16)])
        let policy = Ref.CalibratedModel(model: model, limits: ["rest": .init(n: 3, maxDistance: 0.5, minMargin: 0.1)])
        let restored = try JSONDecoder().decode(Ref.CalibratedModel.self, from: JSONEncoder().encode(policy))
        XCTAssertEqual(restored.decide(Array(repeating: 0.1, count: 16), domain: Ref.mhealthDomain), "rest")
        XCTAssertNil(restored.decide(Array(repeating: 1, count: 16), domain: Ref.mhealthDomain))
        XCTAssertNil(restored.decide(Array(repeating: 2, count: 16), domain: Ref.mhealthDomain))
        XCTAssertNil(restored.decide(Array(repeating: 100, count: 16), domain: Ref.mhealthDomain))
        XCTAssertNil(restored.decide(Array(repeating: 0, count: 16), domain: Ref.r21Domain))
    }
}
