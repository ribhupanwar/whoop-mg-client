import XCTest
@testable import Strap

final class FirmwareNativePipelineTests: XCTestCase {
    func testR18SnapshotPreservesRawSentinelAndDoesNotRefreshWithContact() throws {
        var bytes = [UInt8](repeating: 0, count: 112)
        bytes[0] = 0x2F; bytes[1] = 18
        let unix: UInt32 = 1_700_000_000
        for i in 0..<4 { bytes[7 + i] = UInt8(truncatingIfNeeded: unix >> (8 * i)) }
        bytes[14] = 70
        bytes.replaceSubrange(67..<74, with: [0x34, 0x12, 0xCD, 0xAB, 0xFF, 0xFF, 0xE4])
        bytes.replaceSubrange(97..<102, with: [255, 254, 255, 128, 127])
        let sample = try XCTUnwrap(V18Decoder.decode(bytes))
        let measured = Date(timeIntervalSince1970: Double(unix))
        let now = measured.addingTimeInterval(1200)
        let snapshot = try XCTUnwrap(NativeSensorSnapshot.build(
            latestSample: sample, statusPacket: nil, statusObservedAt: nil,
            fallbackWristState: .onWrist, fallbackWristObservedAt: now))
        let raw = try XCTUnwrap(snapshot.writerFields)
        XCTAssertEqual(raw.byte97Raw, 255)
        XCTAssertEqual(raw.unsigned98Raw, 254)
        XCTAssertEqual(raw.unsigned99Raw, 255)
        XCTAssertEqual(raw.signed100Raw, -128)
        XCTAssertEqual(raw.signed101Raw, 127)
        XCTAssertEqual(raw.opticalLogEvidence[0]?.kind, .explicit80)
        XCTAssertEqual(raw.opticalLogEvidence[1]?.kind, .upperEdge)
        XCTAssertTrue(raw.opticalLogEvidence.allSatisfy { $0?.interval == nil })
        XCTAssertEqual(raw.statusWordsRaw, [0x1234, 0xABCD, 0xFFFF])
        XCTAssertEqual(raw.stateGroupsRaw, [0, 1, 2, 3])
        XCTAssertEqual(raw.opticalMeanQuantizations[0]?.sourceLowerInclusive, 31.75)
        XCTAssertEqual(raw.opticalMeanQuantizations[1]?.sourceLowerInclusive, 31.875)
        XCTAssertNil(raw.opticalMeanQuantizations[1]?.sourceUpperExclusive)
        XCTAssertEqual(raw.opticalSaturationAssessment, true)
        XCTAssertNil(snapshot.psnrB)
        XCTAssertEqual(snapshot.psnrA, 127)
        XCTAssertFalse(snapshot.isSampleFresh(at: now))
        XCTAssertTrue(snapshot.isContactFresh(at: now))
        let encoded = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(NativeSensorSnapshot.self, from: encoded), snapshot)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "writerFields")
        let previous = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertNil(try JSONDecoder().decode(NativeSensorSnapshot.self, from: previous).writerFields)
    }

    func testR18SnapshotDoesNotClaimClearOpticalStatusForNonReportingWords() throws {
        var bytes = [UInt8](repeating: 0, count: 112)
        bytes[0] = 0x2F; bytes[1] = 18; bytes[14] = 70
        bytes.replaceSubrange(67..<73, with: [0x40, 0x0B, 0x01, 0x0C, 0x06, 0x0C])
        let sample = try XCTUnwrap(V18Decoder.decode(bytes))
        let snapshot = try XCTUnwrap(NativeSensorSnapshot.build(
            latestSample: sample, statusPacket: nil, statusObservedAt: nil,
            fallbackWristState: .onWrist, fallbackWristObservedAt: Date()))
        let raw = try XCTUnwrap(snapshot.writerFields)
        XCTAssertEqual(raw.nonReportingCompatibleWordCount, 2)
        XCTAssertNil(raw.opticalSaturationAssessment)
        XCTAssertNil(sample.opticalSaturated)
    }

    func testR22NativeDrainUsesWriterBoundedWindows() throws {
        var bytes = [UInt8](repeating: 0, count: 176)
        bytes[0] = 0x2F; bytes[1] = 22; bytes[7] = 100; bytes[13] = 3
        bytes[65] = 0xFF; bytes[66] = 0x7F
        bytes[117] = 0; bytes[118] = 0x80
        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(bytes))
        guard case .tag3(let windows) = deep.tagged?.writerComparison else {
            return XCTFail("Expected raw tag 3 comparison")
        }
        XCTAssertEqual(windows.map { $0.deltasRaw.count }, [23, 23])
        XCTAssertEqual(windows.map(\.unassignedWordRaw), [0x7FFF, 0x8000])
        let decoded = try XCTUnwrap(Gen5V22Record.decode(bytes)?.taggedFields)
        XCTAssertEqual(decoded.windows.map { $0.deltas.count }, [23, 23])
        XCTAssertEqual(decoded.windows.map(\.unassignedTrailingWordRaw), [0x7FFF, 0x8000])
        XCTAssertTrue(decoded.windows.allSatisfy { $0.firstAmbiguousIndex == nil })
        XCTAssertEqual(deep.tagged?.ambiguousWindowCount, 0)
        var older = bytes
        older[7] = 99; older[13] = 6
        XCTAssertTrue(deep.ingest(older))
        XCTAssertEqual(deep.tagged?.writerComparison, .tag3(windows))
        var newer = bytes
        newer[7] = 101; newer[14] = 1
        XCTAssertTrue(deep.ingest(newer))
        XCTAssertNil(deep.tagged?.writerComparison)
        XCTAssertFalse(deep.tagged?.known ?? true)
        newer[7] = 102; newer[13] = 6; newer[14] = 0
        newer.replaceSubrange(168..<176, with: [1, 2, 3, 4, 0xCD, 0xAB, 0xBE, 0xEF])
        XCTAssertTrue(deep.ingest(newer))
        guard case .tag6(let fields) = deep.tagged?.writerComparison else {
            return XCTFail("Expected raw tag 6 comparison")
        }
        XCTAssertEqual(fields.axisCounterBytesRaw, [1, 2, 3])
        XCTAssertEqual(fields.suffixWordRaw, 0xABCD)
        XCTAssertEqual(deep.tagged?.accelSamplesPerAxis, 25)
    }
}
