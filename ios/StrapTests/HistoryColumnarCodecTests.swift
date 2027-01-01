import Foundation
import XCTest
@testable import Strap

final class HistoryColumnarCodecTests: XCTestCase {
    func testRoundTripPreservesInterleavedRecordIndexAndBinaryPayloads() throws {
        let rows: [HistoryColumnarCodec.Row] = [
            .init(unix: 1_794_849_393, payload: Data(#"{"header":{"flags":128,"recordIndex":32428648,"subsecQ15":10485,"unix":1794849393,"version":18},"heartRate":72}"#.utf8)),
            .init(unix: 1_794_849_394, payload: Data(#"{"header":{"flags":128,"recordIndex":24098294,"subsecQ15":27852,"unix":1794849394,"version":18},"heartRate":73}"#.utf8)),
            .init(unix: 1_794_849_394, payload: Data([0x00, 0x01, 0xFE, 0xFF]))
        ]
        let block = try HistoryColumnarCodec.encodeBlock(rows, level: 6)
        XCTAssertEqual(block.prefix(8), HistoryColumnarCodec.magic)
        let restored = try HistoryColumnarCodec.decodeBlock(block)
        XCTAssertEqual(restored, rows)
    }

    func testDecodesPythonColJsonEnvelopeFormat() throws {
        // Cross-language parity: exact col_json envelope format emitted by whoop/history_columnar_codec.py
        let json = #"{"v":1,"mode":"col_json","unix_d":[1794849393,1],"cols":{"header.recordIndex":{"__d__":[32428648,-8330354]},"header.subsecQ15":{"__d__":[10485,17367]},"heartRate":{"__d__":[72,1]}}}"#
        let rows = try HistoryColumnarCodec.decodeEnvelope(Data(json.utf8))
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].unix, 1_794_849_393)
        XCTAssertEqual(rows[1].unix, 1_794_849_394)
        let obj1 = try XCTUnwrap(try JSONSerialization.jsonObject(with: rows[1].payload) as? [String: Any])
        let hdr1 = try XCTUnwrap(obj1["header"] as? [String: Any])
        XCTAssertEqual(hdr1["recordIndex"] as? Int, 24_098_294)
        XCTAssertEqual(hdr1["subsecQ15"] as? Int, 27_852)
        XCTAssertEqual(obj1["heartRate"] as? Int, 73)
    }

    func testRejectsCorruptMagicAndTruncatedHeader() throws {
        let block = try HistoryColumnarCodec.encodeBlock([.init(unix: 100, payload: Data("{}".utf8))])
        XCTAssertThrowsError(try HistoryColumnarCodec.decodeBlock(Data(block.prefix(8))))
        var bad = block
        bad[0] = 0x58
        XCTAssertThrowsError(try HistoryColumnarCodec.decodeBlock(bad))
        XCTAssertThrowsError(try HistoryColumnarCodec.decodeBlock(Data(block.dropLast())))
    }
}
