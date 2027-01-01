import XCTest
@testable import Strap

final class BoundedHistoryWindowTests: XCTestCase {
    private struct Row: Equatable {
        let unix: Int
        let quality: Int
        let value: Int
    }

    private let t0 = 1_780_000_000

    private func makeWindow(seconds: Int) -> BoundedHistoryWindow<Row> {
        BoundedHistoryWindow(windowSeconds: seconds,
                             unix: { $0.unix },
                             prefers: { candidate, stored in candidate.quality > stored.quality })
    }

    func testReplayOfSameRowsIsIdempotent() {
        var window = makeWindow(seconds: 1_000)
        let rows = (0..<50).map { Row(unix: t0 + $0, quality: 1, value: $0) }
        XCTAssertEqual(window.apply(rows), 50)
        XCTAssertEqual(window.apply(rows), 0)
        XCTAssertEqual(window.count, 50)
    }

    func testLowerQualityDuplicateDoesNotReplaceStoredRow() {
        var window = makeWindow(seconds: 1_000)
        window.apply([Row(unix: t0, quality: 5, value: 60)])
        XCTAssertEqual(window.apply([Row(unix: t0, quality: 2, value: 99)]), 0)
        XCTAssertEqual(window.snapshot(), [Row(unix: t0, quality: 5, value: 60)])
    }

    func testHigherQualityDuplicateReplacesStoredRow() {
        var window = makeWindow(seconds: 1_000)
        window.apply([Row(unix: t0, quality: 2, value: 60)])
        XCTAssertEqual(window.apply([Row(unix: t0, quality: 5, value: 61)]), 1)
        XCTAssertEqual(window.snapshot(), [Row(unix: t0, quality: 5, value: 61)])
    }

    func testWindowEvictsRowsOlderThanWindowFromNewest() {
        var window = makeWindow(seconds: 100)
        for chunk in 0..<20 {
            window.apply((0..<10).map { Row(unix: t0 + chunk * 10 + $0, quality: 1, value: $0) })
        }
        guard let newest = window.newest else { return XCTFail("expected newest") }
        XCTAssertLessThanOrEqual(window.count, 101)
        XCTAssertTrue(window.snapshot().allSatisfy { $0.unix >= newest - 100 })
    }

    func testOutOfOrderChunkDoesNotMoveNewestBackwards() {
        var window = makeWindow(seconds: 1_000)
        window.apply([Row(unix: t0 + 500, quality: 1, value: 1)])
        window.apply([Row(unix: t0 + 10, quality: 1, value: 2)])
        XCTAssertEqual(window.newest, t0 + 500)
    }

    func testIncrementalChunksEqualBulkLoad() {
        let all = (0..<500).map { Row(unix: t0 + $0, quality: 1, value: $0) }
        var incremental = makeWindow(seconds: 200)
        var start = 0
        while start < all.count {
            let end = min(start + 37, all.count)
            incremental.apply(Array(all[start..<end]))
            start = end
        }
        var bulk = makeWindow(seconds: 200)
        bulk.apply(all)
        XCTAssertEqual(incremental.snapshot(), bulk.snapshot())
    }
}
