import XCTest
@testable import Strap

final class ArchiveMemoryHygieneTests: XCTestCase {
    func testMilestonesAreSparseAndResetOnlyAfterDurableSettlement() {
        var monitor = ArchiveBacklogMilestone(minimum: 1024)
        XCTAssertFalse(monitor.note(1023))
        XCTAssertTrue(monitor.note(1024))
        XCTAssertFalse(monitor.note(1024))
        XCTAssertFalse(monitor.note(2047))
        XCTAssertTrue(monitor.note(2048))
        XCTAssertFalse(monitor.note(3000))
        XCTAssertTrue(monitor.note(4096))
        monitor.reset()
        XCTAssertTrue(monitor.note(1024))
    }

    func testDrainPrefixEvictionPreservesAbsoluteOffsetsAndAllUncommittedRows() {
        var buffer = HistoryDrainBuffer<Int>(capacity: 16)
        for value in 0..<16 { XCTAssertTrue(buffer.append(value)) }
        let held = buffer.suffix(from: 0)
        XCTAssertFalse(buffer.append(16))
        XCTAssertTrue(buffer.evictDurablePrefix(through: 8))
        XCTAssertEqual(buffer.base, 8)
        XCTAssertEqual(buffer.count, 16)
        XCTAssertEqual(buffer.suffix(from: 8), Array(8..<16))
        XCTAssertEqual(held, Array(0..<16))
        XCTAssertFalse(buffer.evictDurablePrefix(through: 17))
        for value in 16..<24 { XCTAssertTrue(buffer.append(value)) }
        XCTAssertTrue(buffer.evictDurablePrefix(through: 24))
        XCTAssertEqual(buffer.base, 24)
        XCTAssertEqual(buffer.retainedCount, 0)
        XCTAssertTrue(buffer.append(24))
        XCTAssertEqual(buffer.suffix(from: 24), [24])
    }
}
