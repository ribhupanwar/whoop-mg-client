import Foundation
import zlib

/// Versioned, lossless columnar delta codec (`SCOL0001`) with binary/JSON
/// parity against `whoop/history_columnar_codec.py`.
///
/// Wire format (little-endian):
///   - 8 bytes: `"SCOL0001"`
///   - 4 bytes: `UInt32` row count
///   - 4 bytes: `UInt32` zlib-compressed payload length
///   - N bytes: RFC 1950 `zlib`-compressed UTF-8 JSON envelope
enum HistoryColumnarCodec {
    static let magic = Data("SCOL0001".utf8)
    static let headerSize = 16
    static let envelopeVersion = 1

    struct Row: Equatable {
        let unix: Int64
        let payload: Data
    }

    enum CodecError: Error, Equatable {
        case truncatedHeader
        case invalidMagic
        case payloadLengthMismatch
        case compressionFailed
        case decompressionFailed
        case invalidEnvelope
        case rowCountMismatch
        case columnLengthMismatch
    }

    // MARK: - Public API

    static func encodeBlock(_ rows: [Row], level: Int32 = 6) throws -> Data {
        let envelope = try encodeEnvelope(rows)
        let compressed = try zlibCompress(envelope, level: max(1, min(9, level)))
        var out = Data(capacity: headerSize + compressed.count)
        out.append(magic)
        appendUInt32LE(UInt32(rows.count), to: &out)
        appendUInt32LE(UInt32(compressed.count), to: &out)
        out.append(compressed)
        return out
    }

    static func decodeBlock(_ data: Data) throws -> [Row] {
        guard data.count >= headerSize else { throw CodecError.truncatedHeader }
        guard data.prefix(8) == magic else { throw CodecError.invalidMagic }
        let rowCount = Int(readUInt32LE(data, offset: 8))
        let compLen = Int(readUInt32LE(data, offset: 12))
        guard data.count == headerSize + compLen else { throw CodecError.payloadLengthMismatch }
        let env = try zlibDecompress(Data(data.dropFirst(headerSize)))
        let rows = try decodeEnvelope(env)
        guard rows.count == rowCount else { throw CodecError.rowCountMismatch }
        return rows
    }

    // MARK: - Envelope

    static func encodeEnvelope(_ rows: [Row]) throws -> Data {
        let unixDeltas = deltaEncode(rows.map(\.unix))
        // Use guaranteed byte-exact raw_b64 envelope in Swift so arbitrary
        // JSON key order / float formatting / binary payloads round-trip 100%
        // identically, while decodeEnvelope handles both `col_json` and `raw_b64`.
        let env: [String: Any] = [
            "v": envelopeVersion,
            "mode": "raw_b64",
            "unix_d": unixDeltas,
            "payloads_b64": rows.map { $0.payload.base64EncodedString() }
        ]
        return try JSONSerialization.data(withJSONObject: env, options: [.sortedKeys])
    }

    static func decodeEnvelope(_ data: Data) throws -> [Row] {
        guard let env = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = env["v"] as? Int, version == envelopeVersion,
              let unixNums = env["unix_d"] as? [NSNumber],
              let mode = env["mode"] as? String else {
            throw CodecError.invalidEnvelope
        }
        let unixVals = deltaDecode(unixNums.map(\.int64Value))

        if mode == "raw_b64" {
            guard let b64s = env["payloads_b64"] as? [String], b64s.count == unixVals.count else {
                throw CodecError.columnLengthMismatch
            }
            var out: [Row] = []
            out.reserveCapacity(unixVals.count)
            for i in 0..<unixVals.count {
                guard let payload = Data(base64Encoded: b64s[i]) else { throw CodecError.invalidEnvelope }
                out.append(Row(unix: unixVals[i], payload: payload))
            }
            return out
        }

        guard mode == "col_json", let cols = env["cols"] as? [String: Any] else {
            throw CodecError.invalidEnvelope
        }
        let hdrKeys = cols.keys.filter { $0.hasPrefix("header.") }.map { String($0.dropFirst(7)) }.sorted()
        let topKeys = cols.keys.filter { !$0.hasPrefix("header.") }.sorted()

        func decodeCol(_ name: String) throws -> [Any] {
            if let dict = cols[name] as? [String: Any], let deltas = dict["__d__"] as? [NSNumber] {
                let ints = deltaDecode(deltas.map(\.int64Value))
                guard ints.count == unixVals.count else { throw CodecError.columnLengthMismatch }
                return ints
            }
            if let arr = cols[name] as? [Any] {
                guard arr.count == unixVals.count else { throw CodecError.columnLengthMismatch }
                return arr
            }
            throw CodecError.invalidEnvelope
        }

        var hmap: [String: [Any]] = [:]
        for hk in hdrKeys { hmap[hk] = try decodeCol("header." + hk) }
        var tmap: [String: [Any]] = [:]
        for tk in topKeys { tmap[tk] = try decodeCol(tk) }

        let ex = env["ex"] as? [String: String] ?? [:]
        var rows: [Row] = []
        rows.reserveCapacity(unixVals.count)
        for i in 0..<unixVals.count {
            if let ov = ex[String(i)] {
                guard let payload = Data(base64Encoded: ov) else { throw CodecError.invalidEnvelope }
                rows.append(Row(unix: unixVals[i], payload: payload))
                continue
            }
            var obj: [String: Any] = [:]
            if !hdrKeys.isEmpty {
                var hdr: [String: Any] = [:]
                for hk in hdrKeys {
                    if let v = hmap[hk]?[i], !(v is NSNull) { hdr[hk] = v }
                }
                obj["header"] = hdr
            }
            for tk in topKeys {
                if let v = tmap[tk]?[i], !(v is NSNull) { obj[tk] = v }
            }
            let payload = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
            rows.append(Row(unix: unixVals[i], payload: payload))
        }
        return rows
    }

    // MARK: - Helpers

    private static func deltaEncode(_ vals: [Int64]) -> [Int64] {
        guard let first = vals.first else { return [] }
        var out = [first]
        out.reserveCapacity(vals.count)
        for i in 1..<vals.count { out.append(vals[i] - vals[i - 1]) }
        return out
    }

    private static func deltaDecode(_ deltas: [Int64]) -> [Int64] {
        guard let first = deltas.first else { return [] }
        var out = [first]
        out.reserveCapacity(deltas.count)
        for i in 1..<deltas.count { out.append(out[i - 1] + deltas[i]) }
        return out
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        var val: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &val) { dst in
            data.copyBytes(to: dst, from: offset..<(offset + 4))
        }
        return UInt32(littleEndian: val)
    }

    private static func zlibCompress(_ data: Data, level: Int32) throws -> Data {
        var length = compressBound(uLong(data.count))
        var out = [UInt8](repeating: 0, count: Int(length))
        let status = data.withUnsafeBytes { src in
            out.withUnsafeMutableBufferPointer { dst in
                compress2(dst.baseAddress!, &length,
                          src.bindMemory(to: UInt8.self).baseAddress!, uLong(data.count), level)
            }
        }
        guard status == Z_OK else { throw CodecError.compressionFailed }
        return Data(out[0..<Int(length)])
    }

    private static func zlibDecompress(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw CodecError.decompressionFailed
        }
        defer { inflateEnd(&stream) }
        var out = Data()
        let chunk = 64 * 1024
        var buf = [UInt8](repeating: 0, count: chunk)
        let status: Int32 = data.withUnsafeBytes { src in
            stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(data.count)
            while true {
                let res: Int32 = buf.withUnsafeMutableBufferPointer { dst in
                    stream.next_out = dst.baseAddress
                    stream.avail_out = uInt(chunk)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunk - Int(stream.avail_out)
                if produced > 0 { out.append(buf, count: produced) }
                if res == Z_STREAM_END { return Z_OK }
                if res != Z_OK { return res }
            }
        }
        guard status == Z_OK else { throw CodecError.decompressionFailed }
        return out
    }
}
