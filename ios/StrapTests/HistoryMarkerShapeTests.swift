import XCTest
@testable import Strap

final class HistoryMarkerShapeTests: XCTestCase {
    // Identical generated vectors, lengths and sequence numbers to the
    // independent Python tests/test_history_marker_shapes.py contract.
    private func marker(_ subtype: UInt8, _ length: Int, sequence: UInt8 = 255) -> [UInt8] {
        Array([UInt8(0x31), sequence, subtype].prefix(length)) +
            [UInt8](repeating: 0, count: max(0, length - 3))
    }

    func testHeaderAndLegacyStartLengths() {
        XCTAssertEqual(HistoryMarkerShape.inspect([]), .notMetadata)
        XCTAssertEqual(HistoryMarkerShape.inspect([0x30, 0, 1]), .notMetadata)
        XCTAssertEqual(HistoryMarkerShape.inspect([0x31]), .truncatedHeader)
        XCTAssertEqual(HistoryMarkerShape.inspect([0x31, 255]), .truncatedHeader)
        for length in 3..<40 {
            XCTAssertEqual(HistoryMarkerShape.inspect(marker(1, length)), .startLegacyTruncated)
        }
        XCTAssertEqual(HistoryMarkerShape.inspect(marker(1, 40)), .startLegacyObservedLength)
        for length in [41, 44, 256, 65532] {
            XCTAssertEqual(HistoryMarkerShape.inspect(marker(1, length)), .startLegacyUnverifiedLength)
        }
    }

    func testEndPrefixLengthsAndPadding() {
        for length in 3..<21 {
            XCTAssertEqual(HistoryMarkerShape.inspect(marker(2, length)), .endTruncated)
        }
        XCTAssertEqual(HistoryMarkerShape.inspect(marker(2, 21)), .endPrefixWithoutWirePadding)
        for length in [22, 23, 25, 28, 256, 65532] {
            XCTAssertEqual(HistoryMarkerShape.inspect(marker(2, length)), .endUnverifiedLength)
        }
        XCTAssertEqual(HistoryMarkerShape.inspect(marker(2, 24)), .endObservedPaddedLength)
        for length in 22...24 {
            for offset in 21..<length {
                var broken = marker(2, length)
                broken[offset] = 1
                XCTAssertEqual(HistoryMarkerShape.inspect(broken), .endNonzeroPadding)
            }
        }
        var tooLong = marker(2, 28)
        tooLong[27] = 255
        XCTAssertEqual(HistoryMarkerShape.inspect(tooLong), .endUnverifiedLength)
    }

    func testUnsupportedLayoutsAndSequenceIndependence() {
        for subtype in UInt8.min...UInt8.max {
            let expected: HistoryMarkerShape
            switch subtype {
            case 1: expected = .startLegacyObservedLength
            case 2: expected = .endUnverifiedLength
            case 3: expected = .completeUnverified
            case 4: expected = .semverStartUnverified
            default: expected = .unknownSubtype
            }
            XCTAssertEqual(HistoryMarkerShape.inspect(marker(subtype, 40)), expected)
        }
        for length in [3, 4, 24, 40] {
            for revisionCandidate in [UInt8(0), 1, 2, 255] {
                var data = marker(4, length)
                if length > 3 { data[3] = revisionCandidate }
                XCTAssertEqual(HistoryMarkerShape.inspect(data), .semverStartUnverified)
            }
        }
        for sequence in UInt8.min...UInt8.max {
            XCTAssertEqual(HistoryMarkerShape.inspect(marker(2, 24, sequence: sequence)),
                           .endObservedPaddedLength)
        }
    }
}
