import XCTest
@testable import Strap

final class DataRangeFallbackDaterTests: XCTestCase {
    private var dater: DataRangeFallbackDater!
    private var validRange: DataRangeResponse!

    override func setUp() {
        super.setUp()
        dater = DataRangeFallbackDater(maxRetries: 3)
        validRange = DataRangeResponse(
            writePage: 100,
            trimPage: 80,
            pagesBehind: 20,
            oldestUnix: 1_700_000_000,
            newestUnix: 1_700_003_600, // 1 hour span
            crcVerified: true
        )
    }

    func testPlausibleTimestampNeverModified() {
        let ts = 1_700_001_234
        let dated = dater.dateRecord(sampleUnix: ts, recordIndex: 0)
        XCTAssertEqual(dated, ts)
        XCTAssertEqual(dater.recordsDatedCount, 0)
    }

    func testUnanchoredTimestampDroppedWhenDisabled() {
        let dated = dater.dateRecord(sampleUnix: 0, recordIndex: 0)
        XCTAssertNil(dated)
        XCTAssertFalse(dater.isFallbackDatingEnabled)
    }

    func testFallbackDatingEngagedAfterThreeRTCFailures() {
        dater.setDataRange(validRange)
        XCTAssertFalse(dater.noteRtcFailure())
        XCTAssertFalse(dater.noteRtcFailure())
        XCTAssertTrue(dater.noteRtcFailure())
        XCTAssertTrue(dater.isFallbackDatingEnabled)

        // Batch of 5 unanchored records across the 3600s span
        let dated0 = dater.dateRecord(sampleUnix: 0, recordIndex: 0, firstIndexInBatch: 0, totalRecordsInBatch: 5)
        let dated2 = dater.dateRecord(sampleUnix: 0, recordIndex: 2, firstIndexInBatch: 0, totalRecordsInBatch: 5)
        let dated4 = dater.dateRecord(sampleUnix: 0, recordIndex: 4, firstIndexInBatch: 0, totalRecordsInBatch: 5)

        XCTAssertEqual(dated0, 1_700_000_000)
        XCTAssertEqual(dated2, 1_700_001_800)
        XCTAssertEqual(dated4, 1_700_003_600)
        XCTAssertEqual(dater.recordsDatedCount, 3)
    }

    func testRTCSynchronizationDisablesFallbackDating() {
        dater.setDataRange(validRange)
        for _ in 0..<3 { dater.noteRtcFailure() }
        XCTAssertTrue(dater.isFallbackDatingEnabled)

        dater.noteRtcSynchronized()
        XCTAssertFalse(dater.isFallbackDatingEnabled)
        XCTAssertEqual(dater.rtcSyncFailures, 0)

        XCTAssertNil(dater.dateRecord(sampleUnix: 0, recordIndex: 0))
    }

    func testInvalidRangeSpanRejected() {
        let invalidRange = DataRangeResponse(
            writePage: 100,
            trimPage: 80,
            pagesBehind: 20,
            oldestUnix: 1_700_000_000,
            newestUnix: 1_700_000_000 - 100, // backwards
            crcVerified: true
        )
        dater.setDataRange(invalidRange)
        for _ in 0..<3 { dater.noteRtcFailure() }
        XCTAssertFalse(dater.isFallbackDatingEnabled)
        XCTAssertNil(dater.dateRecord(sampleUnix: 0, recordIndex: 0))
    }
}
