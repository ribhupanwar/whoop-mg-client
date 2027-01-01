import Foundation

/// Frames the UTF-8 array of objects produced by the legacy JSONEncoder.
/// Each object's full JSON syntax is subsequently checked by JSONDecoder.
/// Only one encoded object and one fixed-size input chunk are retained here.
enum LegacyJSONObjectArray {
    private enum State { case arrayStart, firstOrEnd, objectRequired, object, separatorOrEnd, finished }

    static func read(_ url: URL, chunkBytes: Int = 64 * 1024,
                     maximumRecordBytes: Int = 8 * 1024 * 1024,
                     consume: (Data) throws -> Void) throws {
        precondition(chunkBytes > 0 && maximumRecordBytes > 0)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // JSONEncoder writes UTF-8. Also accept the optional UTF-8 BOM.
        let prefix = try handle.read(upToCount: 3) ?? Data()
        if prefix != Data([0xEF, 0xBB, 0xBF]) { try handle.seek(toOffset: 0) }
        try readChunks(maximumRecordBytes: maximumRecordBytes, next: {
            try handle.read(upToCount: chunkBytes)
        }, consume: consume)
    }

    /// UserDefaults has already materialized the raw Data. Scan it in slices;
    /// never create a second full Data or a full decoded object array.
    static func read(_ data: Data, chunkBytes: Int = 64 * 1024,
                     maximumRecordBytes: Int = 8 * 1024 * 1024,
                     consume: (Data) throws -> Void) throws {
        precondition(chunkBytes > 0 && maximumRecordBytes > 0)
        var offset = data.startIndex
        if data.prefix(3).elementsEqual([0xEF, 0xBB, 0xBF]) { offset += 3 }
        try readChunks(maximumRecordBytes: maximumRecordBytes, next: {
            guard offset < data.endIndex else { return nil }
            let end = offset + min(chunkBytes, data.endIndex - offset)
            defer { offset = end }
            return data[offset..<end]
        }, consume: consume)
    }

    private static func readChunks(maximumRecordBytes: Int,
                                   next: () throws -> Data?,
                                   consume: (Data) throws -> Void) throws {
        var state = State.arrayStart
        var object = Data()
        var depth = 0
        var inString = false
        var escaped = false
        func malformed(_ message: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: [], debugDescription: message))
        }
        func beginObject() {
            object = Data([0x7B])
            depth = 1
            inString = false
            escaped = false
            state = .object
        }
        while let chunk = try next(), !chunk.isEmpty {
            for byte in chunk {
                let whitespace = byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
                switch state {
                case .arrayStart:
                    if whitespace { continue }
                    guard byte == 0x5B else { throw malformed("Expected legacy JSON array") }
                    state = .firstOrEnd
                case .firstOrEnd:
                    if whitespace { continue }
                    if byte == 0x5D { state = .finished }
                    else if byte == 0x7B { beginObject() }
                    else { throw malformed("Expected legacy record object") }
                case .objectRequired:
                    if whitespace { continue }
                    guard byte == 0x7B else { throw malformed("Expected object after comma") }
                    beginObject()
                case .object:
                    guard object.count < maximumRecordBytes else {
                        throw malformed("Legacy record exceeds streaming size budget; original file retained")
                    }
                    object.append(byte)
                    if inString {
                        if escaped { escaped = false }
                        else if byte == 0x5C { escaped = true }
                        else if byte == 0x22 { inString = false }
                    } else {
                        if byte == 0x22 { inString = true }
                        else if byte == 0x7B || byte == 0x5B { depth += 1 }
                        else if byte == 0x7D || byte == 0x5D { depth -= 1 }
                        if depth == 0 {
                            guard byte == 0x7D else { throw malformed("Expected end of record object") }
                            try consume(object)
                            object = Data()
                            state = .separatorOrEnd
                        }
                    }
                case .separatorOrEnd:
                    if whitespace { continue }
                    if byte == 0x2C { state = .objectRequired }
                    else if byte == 0x5D { state = .finished }
                    else { throw malformed("Expected comma or end of array") }
                case .finished:
                    guard whitespace else { throw malformed("Unexpected trailing JSON data") }
                }
            }
        }
        guard state == .finished else { throw malformed("Incomplete legacy JSON array") }
    }
}
