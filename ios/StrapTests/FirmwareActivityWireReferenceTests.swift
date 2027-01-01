import XCTest
@testable import Strap

final class FirmwareActivityWireReferenceTests: XCTestCase {
    private func fixture(_ tag: UInt8) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 176)
        b[0] = 47; b[1] = 22; b[13] = tag
        return b
    }

    func testTag4MirrorMismatchIsRetainedInDiagnostics() throws {
        var b = fixture(4)
        b[139] = 0x34; b[140] = 0x12
        b[159] = 0x34; b[160] = 0x12; b[163] = 0x7e
        let record = try XCTUnwrap(Gen5V22Record.decode(b))
        let ref = try XCTUnwrap(FirmwareActivityWireReference.read(record))
        XCTAssertEqual(ref.mirrorMatches, true)
        XCTAssertEqual(ref.contextStateRaw, 0x7e)
        XCTAssertNil(ref.gaitCodeRaw)
        b[159] ^= 1
        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(b))
        XCTAssertEqual(deep.taggedActivityReference?.mirrorMatches, false)
        XCTAssertEqual(deep.taggedActivityReference?.mirrorWordRaw, 0x1235)
        XCTAssertTrue(deep.ingest(fixture(1)))
        XCTAssertNil(deep.taggedActivityReference)
    }

    func testTag6RawMetadataDoesNotBecomeValidityGate() throws {
        var b = fixture(6)
        b[15] = 0xef; b[16] = 0xbe; b[17] = 0xff
        b.replaceSubrange(168..<174, with: [1, 5, 24, 0x9a, 0xfe, 0xab])
        let record = try XCTUnwrap(Gen5V22Record.decode(b))
        let ref = try XCTUnwrap(FirmwareActivityWireReference.read(record))
        XCTAssertEqual(ref.contextWordRaw, 0xbeef)
        XCTAssertEqual(ref.gaitCodeRaw, 0xff)
        XCTAssertEqual(ref.axisCountersRaw, [1, 5, 24])
        XCTAssertEqual(ref.contextStateRaw, 0x9a)
        XCTAssertEqual(ref.cadenceWordRaw, 0xabfe)
        XCTAssertEqual(ref.cadenceHighByteZero, false)
        XCTAssertNil(ref.mirrorMatches)
        var deep = NativeDeepTelemetry()
        XCTAssertTrue(deep.ingest(b))
        XCTAssertEqual(deep.taggedActivityReference, ref)
        b[14] = 1
        XCTAssertTrue(deep.ingest(b))
        XCTAssertNil(deep.taggedActivityReference)
    }
}
