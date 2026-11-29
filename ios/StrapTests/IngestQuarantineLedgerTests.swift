import XCTest
@testable import Strap

final class IngestQuarantineLedgerTests: XCTestCase {
    private var ledger: IngestQuarantineLedger!

    override func setUp() {
        super.setUp()
        ledger = IngestQuarantineLedger(quarantineFramesPerPassCap: 5)
    }

    func testInitialStateHealthy() {
        XCTAssertFalse(ledger.isQuarantined)
        XCTAssertFalse(ledger.shouldRefuseBackfill)
        XCTAssertNil(ledger.quarantineReason)
        XCTAssertEqual(ledger.undecodedCount, 0)
        XCTAssertEqual(ledger.droppedImplausibleCount, 0)
        XCTAssertEqual(ledger.rrBundlesRejectedCount, 0)
    }

    func testCapEngagesQuarantine() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        for i in 0..<4 {
            let quarantined = ledger.recordUndecodedFrame(
                reason: .truncatedPayload,
                timestamp: baseDate.addingTimeInterval(Double(i))
            )
            XCTAssertFalse(quarantined)
        }

        // 5th frame reaches cap
        let quarantined = ledger.recordUndecodedFrame(
            reason: .corruptFrames,
            timestamp: baseDate.addingTimeInterval(5)
        )
        XCTAssertTrue(quarantined)
        XCTAssertTrue(ledger.isQuarantined)
        XCTAssertTrue(ledger.shouldRefuseBackfill)
        XCTAssertEqual(ledger.quarantineReason, .corruptFrames)
        XCTAssertEqual(ledger.quarantinedAt, baseDate.addingTimeInterval(5))
        XCTAssertEqual(ledger.undecodedCount, 5)
    }

    func testCleanPassRecoversQuarantine() {
        for _ in 0..<5 {
            ledger.recordUndecodedFrame(reason: .corruptFrames)
        }
        XCTAssertTrue(ledger.isQuarantined)

        // End corrupt pass with 0 valid records
        ledger.notePassCompleted(validRecordCount: 0)
        XCTAssertTrue(ledger.isQuarantined)

        // Next pass decodes 100 valid records with zero errors
        ledger.notePassCompleted(validRecordCount: 100)
        XCTAssertFalse(ledger.isQuarantined)
        XCTAssertFalse(ledger.shouldRefuseBackfill)
        XCTAssertNil(ledger.quarantineReason)
        XCTAssertNil(ledger.quarantinedAt)
    }

    func testAuxiliaryCounters() {
        ledger.recordDroppedImplausible()
        ledger.recordDroppedImplausible()
        ledger.recordRejectedRRBundle()

        XCTAssertEqual(ledger.droppedImplausibleCount, 2)
        XCTAssertEqual(ledger.rrBundlesRejectedCount, 1)
    }
}
