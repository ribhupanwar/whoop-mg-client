import XCTest
@testable import Strap

final class PIPReferenceOverlapTests: XCTestCase {
    private func pair(seconds: UInt32 = 1_796_000_000, sub: UInt16 = 123) -> ([UInt8], [UInt8]) {
        var shared = (0..<68).map { UInt8(truncatingIfNeeded: $0 * 17 + 3) }
        for i in 0..<4 { shared[i] = UInt8(truncatingIfNeeded: seconds >> (8 * i)) }
        shared[4] = UInt8(truncatingIfNeeded: sub)
        shared[5] = UInt8(truncatingIfNeeded: sub >> 8)
        var r26 = [UInt8](repeating: 0, count: 76)
        r26[0] = 47; r26[1] = 26; r26[2] = 0x80
        r26.replaceSubrange(7..<75, with: shared)
        // Valid sign-extended anchor for the native R26 decoder.
        r26.replaceSubrange(15..<19, with: [1, 0, 0, 0])
        var tag5 = [UInt8](repeating: 0xFF, count: 176)
        tag5[0] = 47; tag5[1] = 22; tag5[2] = 0x80
        tag5.replaceSubrange(7..<13, with: [0, 0, 0, 0, 0, 0])
        tag5[13] = 5; tag5[14] = 0
        tag5.replaceSubrange(15..<83, with: r26[7..<75])
        return (r26, tag5)
    }

    func testExactSharedFootprintExcludesWrapperAndTail() throws {
        var (r26, tag5) = pair()
        let a = try XCTUnwrap(PIPReferenceOverlap.inspect(r26))
        let b = try XCTUnwrap(PIPReferenceOverlap.inspect(tag5))
        XCTAssertEqual(a.origin, b.origin)
        XCTAssertEqual(a.origin.secondsRaw, 1_796_000_000)
        XCTAssertEqual(a.origin.subsecondsRaw, 123)
        XCTAssertEqual(a.sharedBytes.count, 68)
        XCTAssertEqual(a.sharedBytes, b.sharedBytes)
        r26[3] = 19; r26[75] = 44
        tag5[3] = 57; tag5[7] = 90; tag5[83] = 0; tag5[175] = 1
        var ledger = PIPReferenceOverlap()
        for _ in 0..<10 { ledger.record(tag5); ledger.record(r26) }
        XCTAssertEqual(ledger.coverage.exactPairs, 1)
        XCTAssertEqual(ledger.r26Observations, 10)
        XCTAssertEqual(ledger.tag5Observations, 10)
        XCTAssertEqual(ledger.coverage.conflictingOrigins, 0)
    }

    func testRawConflictIsNeverResolvedByArrivalOrderOrIdenticalReplay() {
        let (r26, tag5) = pair()
        var changed = tag5; changed[82] ^= 1
        for order in [[r26, tag5, changed], [changed, r26, tag5]] {
            var ledger = PIPReferenceOverlap()
            for frame in order { ledger.record(frame) }
            ledger.record(tag5); ledger.record(r26)
            XCTAssertEqual(ledger.coverage.exactPairs, 0)
            XCTAssertEqual(ledger.coverage.differentPairs, 0)
            XCTAssertEqual(ledger.coverage.conflictingOrigins, 1)
        }
        var ledger = PIPReferenceOverlap()
        ledger.record(r26); ledger.record(changed)
        XCTAssertEqual(ledger.coverage.differentPairs, 1)
        XCTAssertEqual(ledger.coverage.exactPairs, 0)
    }

    func testSubsecondsAndBoundedRetentionRemainSeparate() {
        let (a, b) = pair()
        let (c, d) = pair(sub: 124)
        let (e, _) = pair(seconds: 1_796_000_001)
        var ledger = PIPReferenceOverlap(capacity: 2)
        ledger.record(a); ledger.record(b); ledger.record(d)
        XCTAssertEqual(ledger.coverage.exactPairs, 1)
        XCTAssertEqual(ledger.coverage.tag5Only, 1)
        ledger.record(c); ledger.record(e)
        XCTAssertEqual(ledger.coverage.exactPairs, 1)
        XCTAssertEqual(ledger.coverage.r26Only, 1)
        XCTAssertEqual(ledger.evictedOrigins, 1)
        ledger.record(b)
        XCTAssertEqual(ledger.coverage.exactPairs, 0)
        XCTAssertEqual(ledger.coverage.tag5Only, 1)
        XCTAssertEqual(ledger.evictedOrigins, 2)
    }

    func testEachSharedByteDistinguishesWaveformMetadataAndAssessment() {
        let (r26, tag5) = pair()
        // Exclude the six origin bytes, which identify different keys.
        for offset in 6..<68 {
            var changed = tag5
            changed[15 + offset] ^= 1
            var ledger = PIPReferenceOverlap()
            ledger.record(r26)
            ledger.record(changed)
            let result = ledger.coverage
            let waveform = (8..<60).contains(offset)
            XCTAssertEqual(result.exactPairs, 0, "offset \(offset)")
            XCTAssertEqual(result.differentPairs, 1)
            XCTAssertEqual(result.differentWaveformPairs, waveform ? 1 : 0)
            XCTAssertEqual(result.sameWaveformDifferentMetadataPairs, waveform ? 0 : 1)
            XCTAssertEqual(result.assessmentCodeDifferentPairs, offset == 67 ? 1 : 0)
            XCTAssertEqual(result.conflictingOrigins, 0)
            // Conflicting same-route copies remain quarantined, regardless
            // of whether the waveform or only the assessment byte differs.
            ledger.record(tag5)
            XCTAssertEqual(ledger.coverage.differentPairs, 0)
            XCTAssertEqual(ledger.coverage.differentWaveformPairs, 0)
            XCTAssertEqual(ledger.coverage.sameWaveformDifferentMetadataPairs, 0)
            XCTAssertEqual(ledger.coverage.assessmentCodeDifferentPairs, 0)
            XCTAssertEqual(ledger.coverage.conflictingOrigins, 1)
        }
    }

    func testUnknownLayoutsAndWrongTransportStayOpaque() {
        let (r26, tag5) = pair()
        var wrong = tag5; wrong[13] = 8
        var unsupported = tag5; unsupported[14] = 1
        var live = r26; live[0] = 43
        var revision = r26; revision[1] = 18
        for invalid in [[], Array(r26.dropLast()), tag5 + [0], wrong, unsupported, live, revision] {
            XCTAssertNil(PIPReferenceOverlap.inspect(invalid))
        }
    }
}
