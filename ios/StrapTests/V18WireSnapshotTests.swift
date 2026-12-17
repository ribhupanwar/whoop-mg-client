import Foundation
import XCTest
@testable import Strap

final class V18WireSnapshotTests: XCTestCase {
    private let unix: UInt32 = 1_796_000_000

    private func put16(_ word: UInt16, at i: Int, into bytes: inout [UInt8]) {
        bytes[i] = UInt8(truncatingIfNeeded: word)
        bytes[i + 1] = UInt8(truncatingIfNeeded: word >> 8)
    }

    private func put32(_ word: UInt32, at i: Int, into bytes: inout [UInt8]) {
        put16(UInt16(truncatingIfNeeded: word), at: i, into: &bytes)
        put16(UInt16(truncatingIfNeeded: word >> 16), at: i + 2, into: &bytes)
    }

    func testWireSnapshotRetainsExactRawEvidenceWithoutPromotingMetrics() throws {
        var bytes = [UInt8](repeating: 0, count: 112)
        bytes[0] = 47; bytes[1] = 18; bytes[2] = 0x80
        put32(7, at: 3, into: &bytes)
        put32(unix, at: 7, into: &bytes)
        put16(123, at: 11, into: &bytes)
        bytes[14] = 60
        bytes[24] = 0x40; bytes[25] = 1; bytes[26] = 0x23; bytes[27] = 0x91
        bytes[28] = 0x80; bytes[29] = 65; bytes[30] = 66; bytes[31] = 67; bytes[32] = 255
        put16(12, at: 49, into: &bytes)
        put16(99, at: 53, into: &bytes)
        bytes[56] = 0x10
        put16(0, at: 67, into: &bytes)
        put16(1, at: 69, into: &bytes)
        put16(2, at: 71, into: &bytes)
        bytes[74] = 98; bytes[97] = 0; bytes[98] = 17; bytes[99] = 0
        bytes[100] = 0x80; bytes[101] = 42
        let sample = try XCTUnwrap(V18Decoder.decode(bytes))
        let measuredAt = Date(timeIntervalSince1970: Double(unix))
        let now = measuredAt.addingTimeInterval(1200)
        let snapshot = try XCTUnwrap(NativeSensorSnapshot.build(
            latestSample: sample, statusPacket: nil, statusObservedAt: nil,
            fallbackWristState: .onWrist, fallbackWristObservedAt: now))
        let evidence = try XCTUnwrap(snapshot.wireEvidence)
        XCTAssertEqual(evidence.recordIndex, 7)
        XCTAssertEqual(evidence.unix, unix)
        XCTAssertEqual(evidence.subsecQ15, 123)
        XCTAssertEqual(evidence.cardiacWordRaw, 0x91230140)
        XCTAssertEqual(evidence.secondCardiacWordRaw, 0x43424180)
        XCTAssertEqual(evidence.cardiacStatusRaw, 255)
        XCTAssertEqual(evidence.primaryStepCounterRaw, 12)
        XCTAssertEqual(evidence.hardwareStepCounterCandidate, 99)
        XCTAssertEqual(evidence.softwareStepCounterCandidate, 12)
        XCTAssertEqual(evidence.stepOverrideRaw, 0x10)
        XCTAssertEqual(evidence.signalByte97Raw, 0)
        XCTAssertEqual(evidence.opticalBRaw98, 17)
        XCTAssertEqual(evidence.opticalARaw99, 0)
        XCTAssertEqual(evidence.psnrBRaw100, 128)
        XCTAssertEqual(evidence.psnrARaw101, 42)
        XCTAssertEqual(evidence.statusWordsRaw, [0, 1, 2])
        XCTAssertEqual(evidence.oxygenRaw74, 98)
        XCTAssertNil(snapshot.psnrB)
        XCTAssertTrue(evidence.opticalSummary.contains("0x80 (unavailable)"))
        XCTAssertEqual(snapshot.sampleObservedAt, measuredAt)
        XCTAssertTrue(snapshot.isContactFresh(at: now))
        XCTAssertFalse(snapshot.isSampleFresh(at: now))
        XCTAssertNil(snapshot.recentStepCadence(at: now, connected: true))
        XCTAssertEqual(try JSONDecoder().decode(NativeSensorSnapshot.self,
            from: JSONEncoder().encode(snapshot)), snapshot)
        var old = snapshot
        old.wireEvidence = nil
        XCTAssertNil(try JSONDecoder().decode(NativeSensorSnapshot.self,
            from: JSONEncoder().encode(old)).wireEvidence)
    }

    func testLegacyAndStatusOnlyEvidenceDoNotInventMissingWireFields() throws {
        let sample = V18Sample(header: BandRecordHeader(version: 18, flags: 0,
            recordIndex: 1, unix: unix, subsecQ15: 0), heartRate: 60, psnrB: -128)
        let legacy = try XCTUnwrap(NativeSensorSnapshot.build(latestSample: sample,
            statusPacket: nil, statusObservedAt: nil, fallbackWristState: .unknown))
        let evidence = try XCTUnwrap(legacy.wireEvidence)
        XCTAssertNil(evidence.auxiliary)
        XCTAssertNil(evidence.cardiacWordRaw)
        XCTAssertNil(evidence.signalByte97Raw)
        XCTAssertNil(evidence.opticalARaw99)
        XCTAssertNil(evidence.psnrARaw101)
        XCTAssertEqual(evidence.psnrBRaw100, 128)
        XCTAssertNil(evidence.hardwareStepCounterCandidate)
        XCTAssertTrue(evidence.opticalSummary.contains("missing"))
        let statusOnly = try XCTUnwrap(NativeSensorSnapshot.build(latestSample: nil,
            statusPacket: nil, statusObservedAt: nil, fallbackWristState: .onWrist,
            fallbackWristObservedAt: Date(timeIntervalSince1970: Double(unix))))
        XCTAssertNil(statusOnly.wireEvidence)
        XCTAssertNil(statusOnly.sampleObservedAt)
    }
}
