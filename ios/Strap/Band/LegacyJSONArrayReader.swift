import Foundation

/// History archives produced by JSONEncoder are UTF-8 arrays of objects.
/// Read one bounded record/batch at a time, preserving input order. Invalid
/// tails must throw: callers importing into SQLite own the transaction.
enum LegacyJSONArrayReader {
    enum Failure: LocalizedError {
        case malformed
        case oversizedRecord

        var errorDescription: String? {
            switch self {
            case .malformed: return "Invalid legacy JSON array; original archive preserved."
            case .oversizedRecord: return "Legacy JSON record exceeds migration memory limit; original archive preserved."
            }
        }
    }

    static let maximumBatchRows = 1000
    static let maximumRecordBytes = 1024 * 1024
    private static let maximumBatchJSONBytes = 2 * 1024 * 1024

    private enum Phase: Equatable { case opening, firstOrEnd, next, object, separator, finished }

    static func forEachBatch<T: Decodable>(_ type: T.Type, at url: URL,
                                           _ accept: ([T]) throws -> Void) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try read(type, nextChunk: { try file.read(upToCount: 64 * 1024) }, accept)
    }

    /// Defaults already returns one encoded Data value. Decode bounded chunks
    /// directly from it, never materializing the full array of objects.
    static func forEachBatch<T: Decodable>(_ type: T.Type, data: Data,
                                           _ accept: ([T]) throws -> Void) throws {
        var offset = data.startIndex
        try read(type, nextChunk: {
            guard offset < data.endIndex else { return nil }
            let end = offset + min(64 * 1024, data.endIndex - offset)
            defer { offset = end }
            return data.subdata(in: offset..<end)
        }, accept)
    }

    private static func read<T: Decodable>(_ type: T.Type, nextChunk: () throws -> Data?,
                                           _ accept: ([T]) throws -> Void) throws {
        let decoder = JSONDecoder()
        var phase = Phase.opening
        var record = Data()
        var closers: [UInt8] = []
        var inString = false
        var escaped = false
        var batch: [T] = []
        var batchBytes = 0
        var firstChunk = true
        let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]

        func whitespace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
        }

        func startObject() {
            record.removeAll(keepingCapacity: true)
            record.append(0x7B)
            closers = [0x7D]
            inString = false
            escaped = false
            phase = .object
        }

        func flush() throws {
            guard !batch.isEmpty else { return }
            try accept(batch)
            batch.removeAll(keepingCapacity: true)
            batchBytes = 0
        }

        while let chunk = try autoreleasepool(invoking: { try nextChunk() }), !chunk.isEmpty {
            // JSONEncoder writes UTF-8 without a BOM, but tolerate one in
            // older manually copied UTF-8 archives.
            let input = firstChunk && chunk.starts(with: utf8BOM)
                ? Data(chunk.dropFirst(3)) : chunk
            firstChunk = false
            try autoreleasepool {
                for byte in input {
                    switch phase {
                    case .opening:
                        if whitespace(byte) { continue }
                        guard byte == 0x5B else { throw Failure.malformed }
                        phase = .firstOrEnd
                    case .firstOrEnd, .next:
                        if whitespace(byte) { continue }
                        if byte == 0x5D, phase == .firstOrEnd {
                            phase = .finished
                        } else {
                            guard byte == 0x7B else { throw Failure.malformed }
                            startObject()
                        }
                    case .object:
                        guard record.count < maximumRecordBytes else { throw Failure.oversizedRecord }
                        record.append(byte)
                        if inString {
                            if escaped { escaped = false }
                            else if byte == 0x5C { escaped = true }
                            else if byte == 0x22 { inString = false }
                        } else {
                            switch byte {
                            case 0x22: inString = true
                            case 0x7B: closers.append(0x7D)
                            case 0x5B: closers.append(0x5D)
                            case 0x7D, 0x5D:
                                guard closers.popLast() == byte else { throw Failure.malformed }
                            default: break
                            }
                        }
                        if closers.isEmpty {
                            let value: T
                            do {
                                value = try autoreleasepool { try decoder.decode(type, from: record) }
                            } catch is DecodingError {
                                throw Failure.malformed
                            }
                            batch.append(value)
                            batchBytes += record.count
                            record.removeAll(keepingCapacity: true)
                            phase = .separator
                            if batch.count >= maximumBatchRows || batchBytes >= maximumBatchJSONBytes {
                                try flush()
                            }
                        }
                    case .separator:
                        if whitespace(byte) { continue }
                        if byte == 0x2C { phase = .next }
                        else if byte == 0x5D { phase = .finished }
                        else { throw Failure.malformed }
                    case .finished:
                        guard whitespace(byte) else { throw Failure.malformed }
                    }
                }
            }
        }
        guard phase == .finished else { throw Failure.malformed }
        try flush()
    }
}
