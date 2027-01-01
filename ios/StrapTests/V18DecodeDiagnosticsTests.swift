import Foundation
import XCTest
@testable import Strap

/// Shadow classifier checks. Production `V18Decoder.decode` is exercised unmodified
/// to document the collapse the classifier exists to resolve.
final class V18DecodeDiagnosticsTests: XCTestCase {
    /// Builds a 109-byte inner record with a valid header, HR 60, the given declared
    /// count, RR values written little-endian from offset 16, and optional raw bytes.
    private func inner(declared: Int, rr: [Int] = [], extra: [Int: UInt8] = [:]) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 109)
        bytes[0] = 0x2F
        bytes[1] = 18
        bytes[2] = 128
        let unix: UInt32 = 1_800_000_000
        for i in 0..<4 {
            bytes[7 + i] = UInt8((unix >> UInt32(8 * i)) & 0xFF)
        }
        bytes[14] = 60
        bytes[15] = UInt8(declared)
        for (index, value) in rr.enumerated() {
            let bits = UInt16(bitPattern: Int16(value))
            bytes[16 + 2 * index] = UInt8(bits & 0xFF)
            bytes[17 + 2 * index] = UInt8(bits >> 8)
        }
        for (offset, value) in extra {
            bytes[offset] = value
        }
        return bytes
    }

    func testZeroPaddedEmptyRecordIsTrustedEmptySecond() {
        let bytes = inner(declared: 0)
        XCTAssertEqual(V18RRClassifier.classify(bytes), .observedEmpty)
        XCTAssertTrue(V18RRClassifier.classify(bytes).isTrustedEmptySecond)
        XCTAssertEqual(V18Decoder.decode(bytes)?.rrIntervalsMS, [])
    }

    func testEmptyLookingRecordWithNonzeroPaddingIsNotTrusted() {
        let bytes = inner(declared: 0, extra: [20: 0x05])
        let disposition = V18RRClassifier.classify(bytes)
        XCTAssertEqual(disposition, .emptyWithInvalidPadding)
        XCTAssertFalse(disposition.isTrustedEmptySecond)
        XCTAssertTrue(disposition.decodesToNoBeats)
        XCTAssertEqual(V18Decoder.decode(bytes)?.rrIntervalsMS, [])
    }

    func testAllInvalidDeclaredBeatsAreDistinctFromObservedEmpty() {
        let bytes = inner(declared: 2, rr: [100, 5000])
        let disposition = V18RRClassifier.classify(bytes)
        XCTAssertEqual(disposition, .allRRInvalid(declared: 2))
        XCTAssertNotEqual(disposition, .observedEmpty)
        XCTAssertFalse(disposition.isTrustedEmptySecond)
        // Production collapses this to the same empty array as a true empty second.
        XCTAssertEqual(V18Decoder.decode(bytes)?.rrIntervalsMS, [])
    }

    func testDeclaredCountAboveCapacityIsReportedNotEmpty() {
        let bytes = inner(declared: 5, rr: [1000, 1000, 1000, 1000, 1000])
        XCTAssertEqual(V18RRClassifier.classify(bytes), .declaredOverCapacity(declared: 5))
        XCTAssertEqual(V18Decoder.decode(bytes)?.rrIntervalsMS, [])
        XCTAssertEqual(V18Decoder.decode(bytes)?.rrPaddingValid, false)
    }

    func testPartiallyInvalidBeatsKeepValidValues() {
        let bytes = inner(declared: 3, rr: [1000, 150, 900])
        XCTAssertEqual(V18RRClassifier.classify(bytes),
                       .beats(valid: 2, invalid: 1, paddingValid: true))
        XCTAssertEqual(V18Decoder.decode(bytes)?.rrIntervalsMS, [1000, 900])
    }

    func testInvalidTrailingPaddingDoesNotDiscardDeclaredBeats() {
        // Offset 22 is an unused RR slot for declared == 2.
        let bytes = inner(declared: 2, rr: [1000, 950], extra: [22: 0x01])
        XCTAssertEqual(V18RRClassifier.classify(bytes),
                       .beats(valid: 2, invalid: 0, paddingValid: false))
        XCTAssertEqual(V18Decoder.decode(bytes)?.rrIntervalsMS, [1000, 950])
        XCTAssertEqual(V18Decoder.decode(bytes)?.rrPaddingValid, false)
    }

    /// Both packets decode to the same RR array; raw-backed segmentation must
    /// nevertheless reject the invalid one instead of bridging it as an empty second.
    func testRawReplayRejectsInvalidAndConflictingEmptyRecords() throws {
        let empty = inner(declared: 0)
        let invalid = inner(declared: 1, rr: [100])
        let emptySample = try XCTUnwrap(V18Decoder.decode(empty))
        let invalidSample = try XCTUnwrap(V18Decoder.decode(invalid))
        XCTAssertEqual(emptySample.rrIntervalsMS, invalidSample.rrIntervalsMS)
        let replay = RespirationEmptySecondCandidate.rawReplayInputs([empty, invalid, empty])
        XCTAssertEqual(replay.quality[emptySample.unix], .undecodable)
        let clean = RespirationEmptySecondCandidate.rawReplayInputs([empty, empty])
        XCTAssertEqual(clean.quality[emptySample.unix], .observedEmpty)
    }

    func testRawReplayPreservesPartialInvalidBeatProvenance() throws {
        let bytes = inner(declared: 3, rr: [1000, 150, 900])
        let input = RespirationEmptySecondCandidate.rawReplayInputs([bytes])
        let sample = try XCTUnwrap(input.samples.first)
        XCTAssertEqual(sample.rrIntervalsMS, [1000, 900])
        XCTAssertEqual(input.quality[sample.unix], .beats(valid: 2, invalid: 1, paddingValid: true))
    }

    func testRRProvenanceRoundTripsWithoutChangingDecodedBeats() throws {
        let row = try XCTUnwrap(V18Decoder.decode(inner(declared: 3, rr: [1000, 150, 900])))
        XCTAssertEqual(row.rrIntervalsMS, [1000, 900])
        XCTAssertEqual(row.rrDeclaredCount, 3)
        XCTAssertEqual(row.rrInvalidSlotMask, 2)
        let data = try JSONEncoder().encode(row)
        let restored = try JSONDecoder().decode(V18Sample.self, from: data)
        XCTAssertEqual(restored, row)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "rrDeclaredCount")
        legacy.removeValue(forKey: "rrInvalidSlotMask")
        let oldData = try JSONSerialization.data(withJSONObject: legacy)
        let oldRow = try JSONDecoder().decode(V18Sample.self, from: oldData)
        XCTAssertNil(oldRow.rrDeclaredCount)
        XCTAssertNil(oldRow.rrInvalidSlotMask)
        XCTAssertEqual(oldRow.rrIntervalsMS, row.rrIntervalsMS)
    }

    func testRRProvenanceDistinguishesEmptyInvalidAndOverCapacity() throws {
        let empty = try XCTUnwrap(V18Decoder.decode(inner(declared: 0)))
        let invalid = try XCTUnwrap(V18Decoder.decode(inner(declared: 1, rr: [100])))
        let over = try XCTUnwrap(V18Decoder.decode(inner(declared: 5)))
        XCTAssertEqual(empty.rrIntervalsMS, invalid.rrIntervalsMS)
        XCTAssertEqual(empty.rrDeclaredCount, 0)
        XCTAssertEqual(empty.rrInvalidSlotMask, 0)
        XCTAssertEqual(invalid.rrDeclaredCount, 1)
        XCTAssertEqual(invalid.rrInvalidSlotMask, 1)
        XCTAssertEqual(over.rrDeclaredCount, 5)
        XCTAssertNil(over.rrInvalidSlotMask)
    }

    func testPersistedProvenanceRejectsInvalidRRInShadowSegmentation() throws {
        let row = try XCTUnwrap(V18Decoder.decode(inner(declared: 1, rr: [100])))
        let quiet = V18Sample(header: row.header, heartRate: 60, rrIntervalsMS: [],
            dynamicAccelG: 0.01, sleepState: 2, rrPaddingValid: true,
            rrDeclaredCount: row.rrDeclaredCount, rrInvalidSlotMask: row.rrInvalidSlotMask)
        let built = RespirationEmptySecondCandidate.buildSegments([quiet])
        XCTAssertEqual(built.report.count(.invalidRR), 1)
        XCTAssertTrue(built.segments.isEmpty)
    }

    func testInvalidRRSlotIsRestoredAsBoundaryNotMeasurement() throws {
        let row = try XCTUnwrap(V18Decoder.decode(inner(declared: 3, rr: [1000, 150, 900])))
        XCTAssertEqual(row.rrIntervalsMS, [1000, 900])
        XCTAssertEqual(row.rrWithInvalidBoundaries, [1000, 0, 900])
        let over = try XCTUnwrap(V18Decoder.decode(inner(declared: 5)))
        XCTAssertTrue(over.rrWithInvalidBoundaries.isEmpty)
    }

    func testShadowHRVDoesNotPairAcrossDecodedInvalidSlotsAndProductionIsUnchanged() throws {
        // Each record has two valid beats separated by an invalid slot. Different
        // values across slots create a nonzero delta only if the gap is bridged.
        // Timestamp gaps isolate each record, so neither side can seed a pair.
        var rows: [V18Sample] = []
        var legacyRows: [V18Sample] = []
        for i in 0..<12 {
            let unix = UInt32(1_800_000_000 + i * 3)
            var bytes = inner(declared: 3, rr: [1000, 150, 900])
            for j in 0..<4 { bytes[7 + j] = UInt8((unix >> UInt32(8 * j)) & 0xFF) }
            let row = try XCTUnwrap(V18Decoder.decode(bytes))
            rows.append(row)
            legacyRows.append(V18Sample(header: row.header, heartRate: row.heartRate,
                rrIntervalsMS: row.rrIntervalsMS))
        }
        let old = Hrv.fromSamples(legacyRows)
        let unchanged = Hrv.fromSamples(rows)
        let repaired = Hrv.shadowInvalidSlotBoundaryHRV(rows)
        let shadowLegacy = Hrv.shadowInvalidSlotBoundaryHRV(legacyRows)
        XCTAssertEqual(try XCTUnwrap(old.rmssdMS), 100, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(unchanged.rmssdMS), 100, accuracy: 0.001)
        XCTAssertEqual(unchanged.beats, old.beats)
        XCTAssertEqual(unchanged.nnBeats, old.nnBeats)
        XCTAssertEqual(try XCTUnwrap(shadowLegacy.rmssdMS), 100, accuracy: 0.001)
        XCTAssertEqual(shadowLegacy.beats, old.beats)
        XCTAssertEqual(shadowLegacy.nnBeats, old.nnBeats)
        XCTAssertEqual(repaired.beats, 36)
        XCTAssertNil(repaired.rmssdMS)
        XCTAssertEqual(repaired.nnBeats, 0)
    }

    func testTooShortRecordIsUndecodable() {
        let bytes = [UInt8](repeating: 0, count: 50)
        XCTAssertEqual(V18RRClassifier.classify(bytes), .undecodable)
        XCTAssertTrue(V18RRClassifier.classify(bytes).decodesToNoBeats)
    }
}
