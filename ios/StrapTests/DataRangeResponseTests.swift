import XCTest
@testable import Strap

final class DataRangeResponseTests: XCTestCase {
    private func makePayload(
        rev: UInt8 = 1,
        rawOld: UInt32 = 10,
        readP: UInt32 = 20,
        writeP: UInt32 = 130,
        trimP: UInt32 = 100,
        wrapC: UInt32 = 0,
        totalP: UInt32 = 131072,
        usedRec: UInt32 = 5000,
        freeRec: UInt32 = 80000,
        oldestS: UInt32 = 1780000000,
        trimS: UInt32 = 1781000000,
        readS: UInt32 = 1782000000,
        newestS: UInt32 = 1786000000
    ) -> [UInt8] {
        var body = [UInt8]()
        body.append(rev)
        func appendU32(_ v: UInt32) {
            body.append(UInt8(v & 0xFF))
            body.append(UInt8((v >> 8) & 0xFF))
            body.append(UInt8((v >> 16) & 0xFF))
            body.append(UInt8((v >> 24) & 0xFF))
        }
        appendU32(rawOld)
        appendU32(readP)
        appendU32(writeP)
        appendU32(trimP)
        appendU32(wrapC)
        appendU32(totalP)
        appendU32(usedRec)
        appendU32(freeRec)
        appendU32(oldestS); appendU32(0)
        appendU32(trimS); appendU32(0)
        appendU32(readS); appendU32(0)
        appendU32(newestS); appendU32(0)
        return body
    }

    func testBandLinkRangeHandlerRejectsWrongRouteWrongSequenceAndDuplicate() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let band = BandLink(restoreIdentifier: nil, captureDirectory: directory,
                            archiveURL: directory.appendingPathComponent("history.sqlite"))
        func reply(_ origin: UInt8, write: UInt32) -> [UInt8] {
            [0x24, 1, BandCommand.getDataRange.rawValue, origin, 1] + makePayload(writeP: write)
        }
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.armHistoryRangePreflightForTesting(sequence: 42)
        let original = band.lastDataRangeResponse
        let originalClock = band.lastClockDriftObservation
        band.feedHistoryCommandReplyForTesting(reply(41, write: 150))
        XCTAssertEqual(band.lastDataRangeResponse, original)
        XCTAssertEqual(band.lastClockDriftObservation, originalClock)
        band.feedHistoryCommandReplyForTesting(reply(42, write: 150), onCommandRoute: false)
        XCTAssertEqual(band.lastDataRangeResponse, original)
        XCTAssertEqual(band.lastClockDriftObservation, originalClock)

        // Physical capture has a short PENDING then a full SUCCESS for the
        // same origin. PENDING must not spend the one final-response slot.
        band.feedHistoryCommandReplyForTesting([0x24, 0xC7, BandCommand.getDataRange.rawValue, 42, 0x02, 0, 0, 0])
        XCTAssertEqual(band.lastDataRangeResponse, original)
        XCTAssertEqual(band.lastClockDriftObservation, originalClock)
        band.feedHistoryCommandReplyForTesting(reply(42, write: 130))
        XCTAssertEqual(band.lastDataRangeResponse?.writePage, 130)
        let acceptedClock = band.lastClockDriftObservation
        band.feedHistoryCommandReplyForTesting(reply(42, write: 170))
        XCTAssertEqual(band.lastDataRangeResponse?.writePage, 130)
        XCTAssertEqual(band.lastClockDriftObservation, acceptedClock)

        // A newly armed drain must not accept the old query's response.
        band.beginAuthenticatedHistoricalDrainForTesting()
        band.armHistoryRangePreflightForTesting(sequence: 43)
        band.feedHistoryCommandReplyForTesting(reply(42, write: 180))
        XCTAssertEqual(band.lastDataRangeResponse?.writePage, 130)
        band.feedHistoryCommandReplyForTesting(reply(43, write: 140))
        XCTAssertEqual(band.lastDataRangeResponse?.writePage, 140)
    }

    func testDecodeValidPayload() {
        let payload = makePayload()
        guard let res = DataRangeResponse.decode(payload) else {
            XCTFail("Failed to decode valid payload")
            return
        }
        XCTAssertEqual(res.revision, 1)
        XCTAssertEqual(res.writePage, 130)
        XCTAssertEqual(res.trimPage, 100)
        XCTAssertEqual(res.pagesBehind, 30)
        XCTAssertEqual(res.oldestUnix, 1780000000)
        XCTAssertEqual(res.newestUnix, 1786000000)
        XCTAssertFalse(res.isEmpty)
    }

    func testPagesBehindRingWrap() {
        let payload = makePayload(writeP: 5, trimP: 131070, totalP: 131072)
        guard let res = DataRangeResponse.decode(payload) else {
            XCTFail("Failed to decode wrapped payload")
            return
        }
        XCTAssertEqual(res.pagesBehind, 7)
    }

    func testShortPayloadReturnsNil() {
        XCTAssertNil(DataRangeResponse.decode([1, 2, 3]))
    }

    func testSentinelNewestReturnsNil() {
        let payload = makePayload(newestS: 0xFFFFFFFF)
        guard let res = DataRangeResponse.decode(payload) else {
            XCTFail("Failed to decode sentinel payload")
            return
        }
        XCTAssertNil(res.newestUnix)
        XCTAssertFalse(res.hasClockAnchor)
        XCTAssertTrue(res.hasValidRingGeometry)
        XCTAssertTrue(res.hasBacklog)
        XCTAssertFalse(res.hasZeroBacklog)
        XCTAssertTrue(res.isEmpty)
    }

    func testInvalidRingGeometryNeverNegativeOrZeroBacklog() throws {
        let badTrim = try XCTUnwrap(DataRangeResponse.decode(
            makePayload(writeP: 10, trimP: 150, totalP: 100, usedRec: 500, newestS: 1786000000)
        ))
        XCTAssertFalse(badTrim.hasValidRingGeometry)
        XCTAssertNil(badTrim.validatedPagesBehind)
        XCTAssertEqual(badTrim.pagesBehind, 0)
        XCTAssertFalse(badTrim.hasZeroBacklog)
        XCTAssertFalse(badTrim.isEmpty)

        let badWrite = try XCTUnwrap(DataRangeResponse.decode(
            makePayload(writeP: 250, trimP: 10, totalP: 100, usedRec: 500, newestS: 0xFFFFFFFF)
        ))
        XCTAssertFalse(badWrite.hasValidRingGeometry)
        XCTAssertNil(badWrite.validatedPagesBehind)
        XCTAssertEqual(badWrite.pagesBehind, 0)
        XCTAssertFalse(badWrite.isEmpty)

        let zeroTotal = try XCTUnwrap(DataRangeResponse.decode(
            makePayload(writeP: 5, trimP: 1, totalP: 0, usedRec: 100)
        ))
        XCTAssertFalse(zeroTotal.hasValidRingGeometry)
        XCTAssertFalse(zeroTotal.hasZeroBacklog)
        XCTAssertFalse(zeroTotal.isEmpty)
    }

    func testPartialPageOrFullWrapWithUsedRecordsNotZeroBacklog() throws {
        let partial = try XCTUnwrap(DataRangeResponse.decode(
            makePayload(writeP: 100, trimP: 100, totalP: 131072, usedRec: 42, newestS: 1786000000)
        ))
        XCTAssertTrue(partial.hasValidRingGeometry)
        XCTAssertEqual(partial.pagesBehind, 0)
        XCTAssertFalse(partial.hasZeroBacklog)
        XCTAssertTrue(partial.hasBacklog)
        XCTAssertFalse(partial.isEmpty)

        let trulyEmpty = try XCTUnwrap(DataRangeResponse.decode(
            makePayload(writeP: 100, trimP: 100, totalP: 131072, usedRec: 0, newestS: 1786000000)
        ))
        XCTAssertTrue(trulyEmpty.hasValidRingGeometry)
        XCTAssertTrue(trulyEmpty.hasZeroBacklog)
        XCTAssertFalse(trulyEmpty.hasBacklog)
        XCTAssertTrue(trulyEmpty.isEmpty)
    }

    func testCrcGateMatchingValid() {
        var gate = DataRangeCrcGate(maxConsecutiveFailures: 3)
        let body: [UInt8] = Array(repeating: 0x41, count: 65)
        // Known CRC32 of 65 'A's
        var crc: UInt32 = 0xFFFFFFFF
        for byte in body {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = (crc & 1) != 0 ? 0xEDB88320 : 0
                crc = (crc >> 1) ^ UInt32(mask)
            }
        }
        let expected = ~crc

        let result = gate.validate(body: body, expectedCrc: expected)
        XCTAssertTrue(result.isValid)
        XCTAssertFalse(result.isStoodDown)
        XCTAssertEqual(gate.consecutiveFailures, 0)
    }

    func testCrcGateStandsDownAfterThreeFailures() {
        var gate = DataRangeCrcGate(maxConsecutiveFailures: 3)
        let body: [UInt8] = Array(repeating: 0x41, count: 65)
        let wrongCrc: UInt32 = 0x12345678

        let r1 = gate.validate(body: body, expectedCrc: wrongCrc)
        XCTAssertFalse(r1.isValid)
        XCTAssertFalse(r1.isStoodDown)

        let r2 = gate.validate(body: body, expectedCrc: wrongCrc)
        XCTAssertFalse(r2.isValid)
        XCTAssertFalse(r2.isStoodDown)

        // Third consecutive failure stands down gate
        let r3 = gate.validate(body: body, expectedCrc: wrongCrc)
        XCTAssertTrue(r3.isValid)
        XCTAssertTrue(r3.isStoodDown)
        XCTAssertTrue(gate.isStoodDown)
    }

    func testUnsupportedRevisionGeometryStaysDiagnosticOnlyAndDisarmsFallback() {
        func makeBody(revision: UInt8, used: UInt32 = 30, writePage: UInt32 = 6, withClock: Bool = true) -> [UInt8] {
            var b = [UInt8](repeating: 0, count: 65)
            b[0] = revision
            func put32(_ off: Int, _ val: UInt32) {
                b[off] = UInt8(val & 0xFF)
                b[off + 1] = UInt8((val >> 8) & 0xFF)
                b[off + 2] = UInt8((val >> 16) & 0xFF)
                b[off + 3] = UInt8((val >> 24) & 0xFF)
            }
            put32(1, 1); put32(5, 4); put32(9, writePage); put32(13, 4)
            put32(17, 0); put32(21, 100); put32(25, used)
            put32(29, 15 * (100 - (writePage - 4)))
            let unix: UInt32 = withClock ? 1_797_000_000 : 0
            put32(33, unix); put32(41, withClock ? unix + 200 : 0)
            put32(49, withClock ? unix + 200 : 0); put32(57, withClock ? unix + 1000 : 0)
            return b
        }

        let badRev = DataRangeResponse.decode(makeBody(revision: 0x22))!
        XCTAssertFalse(badRev.isValidRevision)
        XCTAssertTrue(badRev.hasValidRingGeometry)
        XCTAssertFalse(badRev.hasUsableRange)
        XCTAssertNil(badRev.validatedPagesBehind)
        XCTAssertFalse(badRev.hasZeroBacklog)
        XCTAssertFalse(badRev.hasBacklog)
        XCTAssertFalse(badRev.hasClockAnchor)
        XCTAssertFalse(badRev.isEmpty)
        XCTAssertFalse(badRev.hasConsistentFreeRecords)

        let dater = DataRangeFallbackDater()
        let goodRev = DataRangeResponse.decode(makeBody(revision: 1))!
        dater.setDataRange(goodRev)
        for _ in 0..<3 { _ = dater.noteRtcFailure() }
        XCTAssertTrue(dater.isFallbackDatingEnabled)
        // Switching to unsupported revision revokes fallback dating immediately
        dater.setDataRange(badRev)
        XCTAssertFalse(dater.isFallbackDatingEnabled)
        XCTAssertNil(dater.dateRecord(sampleUnix: 0, recordIndex: 0, firstIndexInBatch: 0, totalRecordsInBatch: 3))
    }
}
