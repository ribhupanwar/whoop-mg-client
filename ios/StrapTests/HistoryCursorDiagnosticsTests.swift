import XCTest
@testable import Strap

final class HistoryCursorDiagnosticsTests: XCTestCase {
    private func body(readP: UInt32, writeP: UInt32, trimP: UInt32, curRead: UInt32 = 1_786_000_000) -> [UInt8] {
        var out: [UInt8] = [1]
        func put(_ v: UInt32) {
            out += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }
        put(10)            // rawOld
        put(readP)
        put(writeP)
        put(trimP)
        put(0)             // wrap
        put(131_072)       // total pages
        put(5_000)         // used
        put(80_000)        // free
        put(1_780_000_000); put(0)   // oldest
        put(1_781_000_000); put(0)   // trim time
        put(curRead); put(0)         // current read time
        put(1_786_000_000); put(0)   // newest
        return out
    }

    func testDescribeReportsReadCursorAtWriteCursor() throws {
        let range = try XCTUnwrap(DataRangeResponse.decode(body(readP: 500, writeP: 500, trimP: 100)))
        let text = HistoryCursorDiagnostics.describe(range)
        XCTAssertTrue(text.contains("readEqualsWrite=true"), text)
        XCTAssertTrue(text.contains("pagesBehind=400"), text)
    }

    func testDescribeReportsReadCursorBehindWriteCursor() throws {
        let range = try XCTUnwrap(DataRangeResponse.decode(body(readP: 120, writeP: 500, trimP: 100)))
        let text = HistoryCursorDiagnostics.describe(range)
        XCTAssertTrue(text.contains("readEqualsWrite=false"), text)
        XCTAssertTrue(text.contains("readPage=120"), text)
    }

    func testDescribeWithoutRangeIsExplicit() {
        XCTAssertEqual(HistoryCursorDiagnostics.describe(nil), "range=none")
    }

    func testOffloadOutcomeNeverReportsSilentFailureAsEmpty() {
        XCTAssertEqual(HistoryCursorDiagnostics.offloadOutcome(acceptedRequest: true, dataBytes: 0), "silent_no_data")
        XCTAssertEqual(HistoryCursorDiagnostics.offloadOutcome(acceptedRequest: true, dataBytes: 1352), "delivered")
        XCTAssertEqual(HistoryCursorDiagnostics.offloadOutcome(acceptedRequest: false, dataBytes: 0), "not_requested")
    }
}
