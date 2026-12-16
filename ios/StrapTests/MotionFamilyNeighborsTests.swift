import XCTest
@testable import Strap

final class MotionFamilyNeighborsTests: XCTestCase {
    func testNeighborDomainCalibrationAndJSON() throws {
        typealias Ref = MotionFamilyReference
        func v(_ x: Double) -> [Double] { Array(repeating: x, count: 16) }
        let model = Ref.NeighborModel(domain: Ref.mhealthDomain, labels: ["a", "b"],
            center: v(0), scale: v(1), exemplars: [[v(-10),v(10)],[v(0),v(1)]], k: 1)
        let policy = Ref.CalibratedNeighborModel(model: model, limits: ["a": .init(n: 3, maxDistance: 1, minMargin: 0.1)])
        let restored = try JSONDecoder().decode(Ref.CalibratedNeighborModel.self, from: JSONEncoder().encode(policy))
        XCTAssertEqual(restored.decide(v(10), domain: Ref.mhealthDomain), "a")
        XCTAssertNil(restored.decide(v(100), domain: Ref.mhealthDomain))
        XCTAssertNil(restored.decide(v(10), domain: Ref.r21Domain))
        XCTAssertNil(restored.decide(v(5.5), domain: Ref.mhealthDomain))
        XCTAssertNil(model.rank(v(.nan), domain: Ref.mhealthDomain))
        let broad = Ref.NeighborModel(domain: Ref.mhealthDomain, labels: model.labels, center: v(0),
            scale: v(1), exemplars: model.exemplars, k: 2)
        XCTAssertEqual(broad.rank(v(10), domain: Ref.mhealthDomain)?.first?.label, "b")
    }
}
