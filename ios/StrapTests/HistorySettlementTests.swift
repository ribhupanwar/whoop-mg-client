import XCTest
@testable import Strap

final class HistorySettlementTests: XCTestCase {
    private let first: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
    private let second: [UInt8] = [8, 7, 6, 5, 4, 3, 2, 1]

    private func valid(_ token: [UInt8], _ tracker: inout HistoryTransferIntegrityTracker) {
        XCTAssertEqual(tracker.noteHistoryEnd(token: token, declaredExpectedFrames: 1,
            observedRawFrames: 1, distinctTransportFrames: 1, uniqueValidatedRecords: 1),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false))
    }

    func testZeroDeficitDoesNotSettlePendingOrFailedTokens() {
        var tracker = HistoryTransferIntegrityTracker()
        XCTAssertFalse(tracker.hasUnacknowledgedTokens)
        valid(first, &tracker)
        XCTAssertFalse(tracker.hasUnrecoverableMissing)
        XCTAssertTrue(tracker.hasUnacknowledgedTokens)
        tracker.markTokenPersistenceOrAckFailed(first, reason: "revision persistence failed")
        XCTAssertFalse(tracker.hasUnrecoverableMissing)
        XCTAssertTrue(tracker.hasUnacknowledgedTokens)
        valid(first, &tracker)
        XCTAssertTrue(tracker.hasUnacknowledgedTokens)
        tracker.markTokenAcknowledged(first)
        XCTAssertFalse(tracker.hasUnacknowledgedTokens)
    }

    func testOneAcknowledgedTokenCannotSettleAnother() {
        var tracker = HistoryTransferIntegrityTracker()
        valid(first, &tracker)
        valid(second, &tracker)
        tracker.markTokenAcknowledged(first)
        XCTAssertTrue(tracker.hasUnacknowledgedTokens)
        XCTAssertEqual(tracker.noteHistoryEnd(token: first, declaredExpectedFrames: 1,
            observedRawFrames: 0, distinctTransportFrames: 0, uniqueValidatedRecords: 0,
            hasScopedBurst: false), .ignoreAlreadyAcknowledged)
        XCTAssertTrue(tracker.hasUnacknowledgedTokens)
        tracker.markTokenAcknowledged(second)
        XCTAssertFalse(tracker.hasUnacknowledgedTokens)
        tracker.reset()
        XCTAssertFalse(tracker.hasUnacknowledgedTokens)
    }

    func testMarkerOnlyRetryAndIncompleteZeroDeficitRemainUnsettled() {
        var tracker = HistoryTransferIntegrityTracker(maxGapRetries: 1)
        XCTAssertEqual(tracker.noteHistoryEnd(token: first, declaredExpectedFrames: 0,
            observedRawFrames: 0, distinctTransportFrames: 0, uniqueValidatedRecords: 0,
            hasScopedBurst: false), .persistOnlyIncomplete(deficit: 0, allowRetryRecovery: true))
        XCTAssertTrue(tracker.hasUnacknowledgedTokens)
        XCTAssertTrue(tracker.hasUnrecoverableMissing)
        XCTAssertEqual(tracker.noteHistoryEnd(token: first, declaredExpectedFrames: 0,
            observedRawFrames: 0, distinctTransportFrames: 0, uniqueValidatedRecords: 0,
            hasScopedBurst: false), .persistOnlyIncomplete(deficit: 0, allowRetryRecovery: false))
        XCTAssertTrue(tracker.hasUnacknowledgedTokens)
        tracker.reset()
        XCTAssertFalse(tracker.hasUnacknowledgedTokens)
    }

    func testOpenOrUnscopedHistoryCannotBeCalledSealed() {
        var accounting = HistoryBurstFrameAccounting()
        XCTAssertFalse(accounting.hasUnsealedEvidence)
        XCTAssertFalse(accounting.observe([BandPacket.historicalData, 18], onDataCharacteristic: false))
        XCTAssertFalse(accounting.hasUnsealedEvidence)
        XCTAssertFalse(accounting.observe([BandPacket.historicalData, 18], onDataCharacteristic: true))
        XCTAssertFalse(accounting.hasOpenBurst)
        XCTAssertTrue(accounting.hasUnsealedEvidence)
        accounting.begin()
        XCTAssertTrue(accounting.hasUnsealedEvidence)
        XCTAssertFalse(accounting.seal().hasScopedBurst)
        XCTAssertFalse(accounting.hasUnsealedEvidence)
        accounting.begin()
        XCTAssertTrue(accounting.observe([BandPacket.historicalData, 18], onDataCharacteristic: true))
        let evidence = accounting.seal()
        XCTAssertTrue(evidence.hasScopedBurst)
        XCTAssertEqual(evidence.distinctFrames, 1)
        var tracker = HistoryTransferIntegrityTracker()
        XCTAssertEqual(tracker.noteHistoryEnd(token: first, declaredExpectedFrames: 1,
            transport: evidence, uniqueValidatedRecords: 1),
            .persistAndAcknowledge(allowHardwareAck: true, allowRetryRecovery: false))
        XCTAssertFalse(accounting.hasUnsealedEvidence)
        XCTAssertTrue(tracker.hasUnacknowledgedTokens)
        tracker.markTokenAcknowledged(first)
        XCTAssertFalse(tracker.hasUnacknowledgedTokens)
    }
}
