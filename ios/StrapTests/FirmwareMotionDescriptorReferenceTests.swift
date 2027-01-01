import XCTest
@testable import Strap

final class FirmwareMotionDescriptorReferenceTests: XCTestCase {
    func testTwoContiguousBlocks() throws {
        var r = FirmwareMotionDescriptorReference()
        XCTAssertEqual(FirmwareMotionDescriptorReference.quantizedModelShape, [45, 15, 10, 10, 1])
        let first = try XCTUnwrap(r.append((0..<100).map(Float.init)))
        XCTAssertEqual(first.count, 12)
        XCTAssertEqual(r.pendingCount, 4)
        XCTAssertEqual(r.pendingSum, 390)
        let second = try XCTUnwrap(r.append((100..<200).map(Float.init)))
        XCTAssertEqual(first + second, stride(from: 0, to: 200, by: 8).map { Float($0) + 3.5 })
        XCTAssertEqual(r.pendingCount, 0)
        XCTAssertEqual(r.pendingSum, 0)
    }

    func testInvalidBlockAtomicAndReset() {
        var r = FirmwareMotionDescriptorReference()
        _ = r.append(Array(repeating: 2, count: 100))
        XCTAssertNil(r.append(Array(repeating: 1, count: 99)))
        XCTAssertNil(r.append(Array(repeating: 1, count: 99) + [.nan]))
        XCTAssertNil(r.append(Array(repeating: Float.greatestFiniteMagnitude, count: 100)))
        XCTAssertEqual(r.pendingCount, 4)
        XCTAssertEqual(r.pendingSum, 8)
        r.reset()
        XCTAssertEqual(r.append(Array(repeating: 6, count: 100)), Array(repeating: 6, count: 12))
    }
}
