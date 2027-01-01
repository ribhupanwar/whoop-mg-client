import XCTest
@testable import Strap

final class FirmwareMotionReferenceTests: XCTestCase {
    private func fixture(count: Int = 2, gyro: Int = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 1232)
        bytes[0] = 43
        bytes[1] = 21
        bytes.replaceSubrange(13..<20, with: [4, 100, 0, UInt8(count), 0, 3, 0])
        bytes[622] = UInt8(gyro)
        bytes[21] = 0x10 // 1 g
        bytes[23] = 0x20 // 2 g
        bytes[25] = 0x80 // stale unused rail, must not affect comparison
        return bytes
    }

    func testReferencePaddingDoesNotCreateMeasuredSamplesAndNeedsNoGyro() throws {
        let record = try XCTUnwrap(Gen5IMUBuffer.decode(fixture()))
        let ref = try XCTUnwrap(FirmwareMotionReference.compare(record))
        XCTAssertEqual(ref.measuredSamples, 2)
        XCTAssertEqual(ref.repeatedPositions, 98)
        XCTAssertEqual(ref.axes[0].minimum, 1)
        XCTAssertEqual(ref.axes[0].maximum, 2)
        XCTAssertEqual(ref.axes[0].range, 1)
        XCTAssertEqual(ref.axes[0].mean, 1.99, accuracy: 0.00001)
        XCTAssertEqual(ref.magnitude.mean, 1.99, accuracy: 0.00001)
        XCTAssertEqual(ref.maxAdjacentMagnitudeDelta, 1)
        XCTAssertEqual(record.accelerationG[0].count, 2)
        XCTAssertEqual(NativeDeepTelemetry.Motion(record).firmwareMotionReference, ref)
        XCTAssertNil(record.blockFeatures)
    }

    func testUnknownConfigurationAndDeclaredRailRemainUnavailable() throws {
        let changes: [(Int, UInt8)] = [(13, 3), (14, 50), (18, 5), (19, 1), (21, 0x80)]
        for (offset, value) in changes {
            var bytes = fixture()
            bytes[offset] = value
            let record = try XCTUnwrap(Gen5IMUBuffer.decode(bytes))
            XCTAssertNil(FirmwareMotionReference.compare(record))
        }
        let record = try XCTUnwrap(Gen5IMUBuffer.decode(fixture(count: 1)))
        XCTAssertNil(FirmwareMotionReference.compare(record))
    }

    func testFullBlockDoesNotPad() throws {
        var bytes = fixture(count: 100)
        for i in 0..<100 {
            bytes[20 + 2*i] = 0
            bytes[21 + 2*i] = 0x10
        }
        let record = try XCTUnwrap(Gen5IMUBuffer.decode(bytes))
        let ref = try XCTUnwrap(FirmwareMotionReference.compare(record))
        XCTAssertEqual(ref.measuredSamples, 100)
        XCTAssertEqual(ref.repeatedPositions, 0)
        XCTAssertEqual(ref.magnitude.mean, 1)
        XCTAssertEqual(ref.maxAdjacentMagnitudeDelta, 0)
    }
}
