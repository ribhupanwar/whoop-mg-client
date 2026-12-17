import Foundation

/// Versioned capture envelope. The Gen5 checksums are still verified by the
/// protocol reassembler. This checksum also covers the local record header,
/// characteristic, and payload so torn or damaged disk records are detectable.
enum CaptureRecord {
    enum Kind: UInt8 { case chunk = 1, frame = 2, marker = 3 }
    static let fileHeader = Data("STRAPC01".utf8)
    static let fileExtension = "strapcap"
    static let maxPayloadBytes = 1_048_576
    static let maxChannelBytes = 64
    private static let headerSize = 16
    private static let recordStart: UInt16 = 0x4353

    struct Entry {
        let kind: Kind
        let channel: String
        let elapsedTicks: UInt64
        let payload: Data
    }

    enum ReadResult {
        case entry(Entry)
        case incomplete
        case invalid
    }

    static func supports(_ url: URL) -> Bool {
        url.pathExtension == "jsonl" || url.pathExtension == fileExtension
    }

    static func append(_ kind: Kind, channel: String, seconds: Double,
                       payload: Data, to buffer: inout Data) throws {
        let channelBytes = channel.utf8
        guard payload.count <= maxPayloadBytes, channelBytes.count <= maxChannelBytes,
              let ticks = UInt64(exactly: (max(0, seconds) * 10_000).rounded()) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let start = buffer.endIndex
        appendLE(recordStart, to: &buffer)
        buffer.append(kind.rawValue)
        buffer.append(UInt8(channelBytes.count))
        appendLE(UInt32(payload.count), to: &buffer)
        appendLE(ticks, to: &buffer)
        buffer.append(contentsOf: channelBytes)
        buffer.append(payload)
        let crc = BandChecksums.crc32(buffer[start..<buffer.endIndex])
        appendLE(crc, to: &buffer)
    }

    /// Advances past one record, or one candidate byte on a corrupt prefix.
    /// The caller retains an incomplete suffix across bounded block reads.
    static func read(_ data: Data, at offset: inout Int) -> ReadResult {
        guard data.endIndex - offset >= headerSize else { return .incomplete }
        guard readLE(UInt16.self, data, offset) == recordStart,
              let kind = Kind(rawValue: data[offset + 2]) else {
            offset += 1
            return .invalid
        }
        let channelCount = Int(data[offset + 3])
        let payloadCount = Int(readLE(UInt32.self, data, offset + 4))
        guard channelCount <= maxChannelBytes, payloadCount <= maxPayloadBytes else {
            offset += 1
            return .invalid
        }
        let channelStart = offset + headerSize
        let payloadStart = channelStart + channelCount
        let crcStart = payloadStart + payloadCount
        guard data.endIndex - crcStart >= 4 else { return .incomplete }
        guard readLE(UInt32.self, data, crcStart) == BandChecksums.crc32(data[offset..<crcStart]),
              let channel = String(data: data[channelStart..<payloadStart], encoding: .utf8) else {
            offset += 1
            return .invalid
        }
        let ticks = readLE(UInt64.self, data, offset + 8)
        offset = crcStart + 4
        return .entry(Entry(kind: kind, channel: channel, elapsedTicks: ticks,
                            payload: data[payloadStart..<crcStart]))
    }

    private static func appendLE<T: FixedWidthInteger>(_ number: T, to data: inout Data) {
        var value = number.littleEndian
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }

    private static func readLE<T: FixedWidthInteger>(_ type: T.Type, _ data: Data, _ offset: Int) -> T {
        var result: T = 0
        for index in 0..<MemoryLayout<T>.size {
            result |= T(data[offset + index]) << (index * 8)
        }
        return result
    }
}
