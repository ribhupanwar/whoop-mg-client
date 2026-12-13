import XCTest
@testable import Strap

final class OffloadStepDiagnosticsTests: XCTestCase {
    func testMissingStationaryAndMovingCounter() {
        var probe = OffloadStepDiagnostics()
        probe.observe(unix: 1, counter: nil, wearing: true)
        probe.observe(unix: 2, counter: 0, wearing: true)
        probe.observe(unix: 3, counter: 0, wearing: true)
        probe.observe(unix: 4, counter: 3, wearing: true)
        XCTAssertEqual(probe.records, 3)
        XCTAssertEqual(probe.missing, 1)
        XCTAssertEqual(probe.zeros, 2)
        XCTAssertEqual(probe.changes, 1)
        XCTAssertEqual(probe.plausibleAdvance, 3)
    }

    func testWrapResetAndImplausibleLeap() {
        var probe = OffloadStepDiagnostics()
        probe.observe(unix: 1, counter: 65534, wearing: true)
        probe.observe(unix: 2, counter: 2, wearing: true)
        probe.observe(unix: 3, counter: 1000, wearing: true)
        probe.observe(unix: 4, counter: 0, wearing: true)
        XCTAssertEqual(probe.wraps, 1)
        XCTAssertEqual(probe.resets, 1)
        XCTAssertEqual(probe.discontinuities, 1)
        XCTAssertEqual(probe.plausibleAdvance, 4)
    }

    func testDoesNotBridgeOffWristOrGapsOrConflicts() {
        var probe = OffloadStepDiagnostics()
        probe.observe(unix: 1, counter: 10, wearing: true)
        probe.observe(unix: 2, counter: 11, wearing: false)
        probe.observe(unix: 3, counter: 12, wearing: true)
        probe.observe(unix: 20, counter: 20, wearing: true)
        probe.observe(unix: 20, counter: 21, wearing: true)
        probe.observe(unix: 21, counter: 22, wearing: true)
        XCTAssertEqual(probe.plausibleAdvance, 0)
        XCTAssertEqual(probe.discontinuities, 2)
    }
}
