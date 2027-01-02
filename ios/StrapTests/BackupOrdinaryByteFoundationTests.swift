import Foundation
import XCTest
@testable import Strap

/// All inputs are generated; these tests verify serialization and byte
/// contracts, not native protection, creator ownership, or backup authority.
final class BackupOrdinaryByteFoundationTests: XCTestCase {
    private enum SyntheticFailure: Error { case write }

    func testPlistURLAndSinkWireBytesMatchAcrossUnevenDataAndScalars() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("strap-plist-wire-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("preferences.plist")
        let opaque = Data((0..<400_003).map { UInt8($0 % 251) })
        let longScalar = String(repeating: "A<&>", count: 80_000)

        func write(_ writer: StreamingPreferencePlistWriter) throws {
            try writer.write(key: "escaped<&>", value: "synthetic<&>")
            try writer.write(key: "enabled", value: true)
            try writer.write(key: "long", value: longScalar)
            try writer.beginData(key: "opaque")
            try writer.append(opaque.prefix(1))
            try writer.append(opaque.dropFirst(1).prefix(196_610))
            try writer.append(opaque.dropFirst(196_611))
            try writer.endData()
            try writer.write(key: "empty", value: Data())
            try writer.finish()
        }

        let legacy = try StreamingPreferencePlistWriter(url: url)
        try write(legacy)
        let expected = try Data(contentsOf: url)
        var actual = Data(), largest = 0
        let sink = try StreamingPreferencePlistWriter(sink: { piece in
            largest = max(largest, piece.count)
            actual.append(piece)
        })
        try write(sink)
        XCTAssertEqual(actual, expected)
        XCTAssertLessThanOrEqual(largest, 256 * 1024)
        let dictionary = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: actual, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(dictionary["escaped<&>"] as? String, "synthetic<&>")
        XCTAssertEqual(dictionary["enabled"] as? Bool, true)
        XCTAssertEqual(dictionary["long"] as? String, longScalar)
        XCTAssertEqual(dictionary["opaque"] as? Data, opaque)
        XCTAssertEqual(dictionary["empty"] as? Data, Data())
        XCTAssertEqual(try Data(contentsOf: url), expected)
    }

    func testPlistSinkFailureRetiresSerializerAndSubsequentWritesNeverEscape() throws {
        var received = Data(), reject = false
        let writer = try StreamingPreferencePlistWriter(sink: { piece in
            if reject { throw SyntheticFailure.write }
            received.append(piece)
        })
        try writer.beginData(key: "data")
        let before = received
        reject = true
        XCTAssertThrowsError(try writer.append(Data([1, 2, 3]))) {
            XCTAssertTrue($0 is SyntheticFailure)
        }
        reject = false
        XCTAssertEqual(received, before)
        XCTAssertThrowsError(try writer.append(Data([4, 5, 6])))
        XCTAssertThrowsError(try writer.endData())
        XCTAssertThrowsError(try writer.write(key: "another", value: "not admitted"))
        XCTAssertThrowsError(try writer.finish())
        writer.abandon()
        XCTAssertEqual(received, before)
    }

    func testPlistFinishAndAbandonPreventAdditionalSinkBytes() throws {
        var delivered = Data()
        let writer = try StreamingPreferencePlistWriter(sink: { delivered.append($0) })
        try writer.write(key: "count", value: 1)
        try writer.finish()
        let complete = delivered
        XCTAssertThrowsError(try writer.write(key: "unexpected", value: "no"))
        XCTAssertThrowsError(try writer.beginData(key: "another"))
        XCTAssertThrowsError(try writer.finish())
        writer.abandon()
        XCTAssertEqual(delivered, complete)

        var partial = Data()
        let abandoned = try StreamingPreferencePlistWriter(sink: { partial.append($0) })
        try abandoned.beginData(key: "incomplete")
        abandoned.abandon()
        let retained = partial
        XCTAssertThrowsError(try abandoned.append(Data([1, 2, 3])))
        XCTAssertThrowsError(try abandoned.endData())
        XCTAssertThrowsError(try abandoned.finish())
        XCTAssertEqual(partial, retained)
    }

    func testPlistSinkRejectsReentrantWriteAndStopsAfterReentrantAbandon() throws {
        var bytes = Data(), attempt = false, blocked = false, abandon = false
        weak var writerReference: StreamingPreferencePlistWriter? = nil
        let writer = try StreamingPreferencePlistWriter(sink: { piece in
            bytes.append(piece)
            if attempt {
                attempt = false
                do {
                    try writerReference?.write(key: "injected", value: "not admitted")
                } catch { blocked = true }
            }
            if abandon {
                abandon = false
                writerReference?.abandon()
            }
        })
        writerReference = writer
        attempt = true
        try writer.write(key: "first", value: "synthetic")
        XCTAssertTrue(blocked)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("injected"))
        abandon = true
        XCTAssertThrowsError(try writer.write(key: "long", value: String(repeating: "x", count: 600_000)))
        let retired = bytes
        XCTAssertThrowsError(try writer.finish())
        XCTAssertThrowsError(try writer.write(key: "after", value: "no"))
        XCTAssertEqual(bytes, retired)
    }

    func testOrdinaryCopyExactByteIdentityAcrossShortReadBoundaries() throws {
        let input = Data((0..<700_013).map { UInt8($0 % 251) })
        let known = PersistenceDiagnostics.digest(input)
        var result = Data(), offset = 0, largest = 0, eofReads = 0
        let fingerprint = try BackupOrdinaryByteCopy.stream(
            expectedBytes: Int64(input.count), maximumBytes: 800_000,
            expectedSHA256: known,
            read: { maximum in
                if offset == input.count {
                    XCTAssertEqual(maximum, 1)
                    eofReads += 1
                    return Data()
                }
                let count = min(maximum, min(77_777, input.count - offset))
                let range = offset..<(offset + count)
                offset += count
                return Data(input[range])
            },
            consume: { piece in
                largest = max(largest, piece.count)
                result.append(piece)
            })
        XCTAssertEqual(fingerprint.bytes, Int64(input.count))
        XCTAssertEqual(fingerprint.sha256, known)
        XCTAssertEqual(result, input)
        XCTAssertEqual(offset, input.count)
        XCTAssertEqual(eofReads, 1)
        XCTAssertLessThanOrEqual(largest, BackupOrdinaryByteCopy.chunkBytes)
    }

    func testOrdinaryCopyZeroAndBudgetOrMalformedIdentityBeforeAnyRead() throws {
        var readCalls = 0, consumeCalls = 0
        let read: (Int) throws -> Data = { _ in readCalls += 1; return Data() }
        let consume: (Data) throws -> Void = { _ in consumeCalls += 1 }
        let empty = try BackupOrdinaryByteCopy.stream(expectedBytes: 0, maximumBytes: 0,
            expectedSHA256: PersistenceDiagnostics.digest(Data()), read: read, consume: consume)
        XCTAssertEqual(empty.bytes, 0)
        XCTAssertEqual(empty.sha256, PersistenceDiagnostics.digest(Data()))
        XCTAssertEqual(readCalls, 1)
        XCTAssertEqual(consumeCalls, 0)
        XCTAssertThrowsError(try BackupOrdinaryByteCopy.stream(expectedBytes: 2, maximumBytes: 1,
            read: read, consume: consume))
        XCTAssertThrowsError(try BackupOrdinaryByteCopy.stream(expectedBytes: -1, maximumBytes: 1,
            read: read, consume: consume))
        XCTAssertThrowsError(try BackupOrdinaryByteCopy.stream(expectedBytes: 1, maximumBytes: Int64.max,
            read: read, consume: consume))
        XCTAssertThrowsError(try BackupOrdinaryByteCopy.stream(expectedBytes: 1, maximumBytes: 1,
            expectedSHA256: "unknown", read: read, consume: consume))
        XCTAssertEqual(readCalls, 1)
        XCTAssertEqual(consumeCalls, 0)
    }

    func testOrdinaryCopyShortReadOrChangedLengthCannotComplete() throws {
        var offset = 0, copied = Data()
        let input = Data([1, 2, 3])
        func read(_ maximum: Int) throws -> Data {
            let count = min(maximum, input.count - offset)
            let range = offset..<(offset + count)
            offset += count
            return Data(input[range])
        }
        XCTAssertThrowsError(try BackupOrdinaryByteCopy.stream(expectedBytes: 4, maximumBytes: 4,
            read: read, consume: { copied.append($0) }))
        XCTAssertEqual(copied, input)
        offset = 0
        copied.removeAll()
        XCTAssertThrowsError(try BackupOrdinaryByteCopy.stream(expectedBytes: 2, maximumBytes: 3,
            read: read, consume: { copied.append($0) }))
        XCTAssertEqual(copied, Data([1, 2]))
        XCTAssertEqual(input, Data([1, 2, 3]))
        copied.removeAll()
        XCTAssertThrowsError(try BackupOrdinaryByteCopy.stream(expectedBytes: 2, maximumBytes: 3,
            read: { _ in input }, consume: { copied.append($0) }))
        XCTAssertTrue(copied.isEmpty)
    }

    func testOrdinaryCopyKnownDigestMismatchOrCancellationOrSinkFailureNeverCompletes() throws {
        let input = Data([1, 2, 3, 4])
        var offset = 0, output = Data()
        func read(_ maximum: Int) throws -> Data {
            let count = min(maximum, min(2, input.count - offset))
            let range = offset..<(offset + count)
            offset += count
            return Data(input[range])
        }
        XCTAssertThrowsError(try BackupOrdinaryByteCopy.stream(expectedBytes: 4, maximumBytes: 4,
            expectedSHA256: PersistenceDiagnostics.digest(Data([1, 2, 3, 5])),
            read: read, consume: { output.append($0) }))
        XCTAssertEqual(output, input)
        output.removeAll()
        offset = 0
        XCTAssertThrowsError(try BackupOrdinaryByteCopy.stream(expectedBytes: 4, maximumBytes: 4,
            read: read, consume: { output.append($0) },
            check: { if !output.isEmpty { throw CancellationError() } })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertEqual(output, Data([1, 2]))
        offset = 0
        XCTAssertThrowsError(try BackupOrdinaryByteCopy.stream(expectedBytes: 4, maximumBytes: 4,
            read: read, consume: { _ in throw SyntheticFailure.write })) {
            XCTAssertTrue($0 is SyntheticFailure)
        }
        XCTAssertEqual(input, Data([1, 2, 3, 4]))
    }
}
