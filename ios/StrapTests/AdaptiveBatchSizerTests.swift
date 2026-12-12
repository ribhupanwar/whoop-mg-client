import XCTest
@testable import Strap

final class AdaptiveBatchSizerTests: XCTestCase {
    func testDisabledSizerNeverChanges() {
        var sizer = AdaptiveBatchSizer(initial: 7, maximum: 4096, enabled: false)
        sizer.record(count: 7, seconds: 0)
        sizer.record(count: 7, seconds: 10)
        XCTAssertEqual(sizer.size, 7)
    }

    func testGrowsOnlyWhileFastAndFullAndStopsAtTheCap() {
        var sizer = AdaptiveBatchSizer(initial: 1024, maximum: 4096, enabled: true)
        sizer.record(count: 1024, seconds: 0.005)
        XCTAssertEqual(sizer.size, 2048)
        sizer.record(count: 10, seconds: 0.005)
        XCTAssertEqual(sizer.size, 2048)
        sizer.record(count: 2048, seconds: 0.005)
        sizer.record(count: 4096, seconds: 0.005)
        XCTAssertEqual(sizer.size, 4096)
    }

    func testShrinksOnSlowCommitsAndStopsAtTheFloor() {
        var sizer = AdaptiveBatchSizer(initial: 1024, maximum: 4096, enabled: true)
        for _ in 0..<10 { sizer.record(count: 64, seconds: 1) }
        XCTAssertEqual(sizer.size, 64)
    }

    func testMidRangeAndInvalidTimingHoldTheSize() {
        var sizer = AdaptiveBatchSizer(initial: 1024, maximum: 4096, enabled: true)
        for elapsed in [0.1, -.infinity, .infinity, .nan, -1] {
            sizer.record(count: 1024, seconds: elapsed)
            XCTAssertEqual(sizer.size, 1024)
        }
    }

    func testInitialSizeIsClampedIntoRange() {
        XCTAssertEqual(AdaptiveBatchSizer(initial: 0, maximum: 4096, enabled: true).size, 64)
        XCTAssertEqual(AdaptiveBatchSizer(initial: 99_999, maximum: 4096, enabled: true).size, 4096)
        XCTAssertEqual(AdaptiveBatchSizer(initial: 0, maximum: 4096, enabled: false).size, 1)
    }
}
