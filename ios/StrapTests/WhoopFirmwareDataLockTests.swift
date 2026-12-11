import XCTest
@testable import Strap

final class WhoopFirmwareDataLockTests: XCTestCase {
    private let generic = "History sync stopped (x). Saved data is safe; retry to fetch the remaining records."

    func testReportedLockedFirmwareLinesAreRecognised() {
        XCTAssertTrue(WhoopFirmwareDataLock.isLockedFirmware("50.43.1.0"))
        XCTAssertTrue(WhoopFirmwareDataLock.isLockedFirmware("50.43.2.0"))
    }

    func testOtherFirmwareAndMissingRevisionAreNotClassifiedAsLocked() {
        XCTAssertFalse(WhoopFirmwareDataLock.isLockedFirmware("50.41.1.0"))
        XCTAssertFalse(WhoopFirmwareDataLock.isLockedFirmware("50.430.0.0"))
        XCTAssertFalse(WhoopFirmwareDataLock.isLockedFirmware("41.17.6.0"))
        XCTAssertFalse(WhoopFirmwareDataLock.isLockedFirmware(nil))
    }

    func testSilentStallOnLockedFirmwareExplainsFirmwareNotCharging() {
        let text = WhoopFirmwareDataLock.historyStallMessage(
            firmware: "50.43.1.0",
            reason: WhoopFirmwareDataLock.silentOffloadReason,
            generic: generic)
        XCTAssertEqual(text, WhoopFirmwareDataLock.silentOffloadMessage)
        XCTAssertTrue(text.contains("firmware"))
        XCTAssertTrue(text.contains("Saved history is safe"))
        XCTAssertFalse(text.contains("retry"), "must not suggest retrying as the fix")
    }

    func testSilentStallWithAppendedCooldownStillMatches() {
        // recoverHistoryTransfer appends a cooldown suffix after 3 silent attempts.
        let reason = WhoopFirmwareDataLock.silentOffloadReason
            + "; 3 silent/unresponsive history attempts; automatic retry cooldown 90s"
        XCTAssertEqual(
            WhoopFirmwareDataLock.historyStallMessage(firmware: "50.43.1.0", reason: reason, generic: generic),
            WhoopFirmwareDataLock.silentOffloadMessage)
    }

    func testSilentStallOnOtherFirmwareKeepsGenericMessage() {
        XCTAssertEqual(
            WhoopFirmwareDataLock.historyStallMessage(
                firmware: "50.41.1.0", reason: WhoopFirmwareDataLock.silentOffloadReason, generic: generic),
            generic)
        XCTAssertEqual(
            WhoopFirmwareDataLock.historyStallMessage(firmware: nil, reason: WhoopFirmwareDataLock.silentOffloadReason, generic: generic),
            generic)
    }

    func testOtherFailureReasonsOnLockedFirmwareKeepGenericMessage() {
        XCTAssertEqual(
            WhoopFirmwareDataLock.historyStallMessage(
                firmware: "50.43.1.0", reason: "history request has no firmware response", generic: generic),
            generic)
    }
}
