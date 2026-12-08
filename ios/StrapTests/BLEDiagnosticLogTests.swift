import XCTest
@testable import Strap

final class BLEDiagnosticLogTests: XCTestCase {
    func testExportURLIsNonNilAndReachable() {
        // Regression: the previous implementation force-unwrapped the
        // documents directory URL. The shared singleton must initialise
        // without crashing and exportURL() must return a usable path.
        let url = BLEDiagnosticLog.shared.exportURL()
        XCTAssertFalse(url.path.isEmpty)
        XCTAssertTrue(url.lastPathComponent == "ble-diagnostics.log")
    }

    func testRedactDoesNotCrashOnShortStrings() {
        let log = BLEDiagnosticLog.shared
        XCTAssertEqual(log.redact(""), "****")
        XCTAssertEqual(log.redact("ab"), "****")
        XCTAssertEqual(log.redact("abcd"), "****")
        XCTAssertEqual(log.redact("abcdef"), "ab...ef")
    }
}
