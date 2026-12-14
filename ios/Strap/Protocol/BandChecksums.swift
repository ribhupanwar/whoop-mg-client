import Foundation

/// Checksums for the gen5 wire format. Polynomials are protocol facts, not
/// implementation choices: crc16/modbus guards the 8-byte header and crc32
/// guards the payload.
///
/// Slicing-by-4 IEEE 802.3 CRC-32 optimization adapted from OpenStrap/protocol#114
/// (`lib/src/crc.dart`, AGPL-3.0).
enum BandChecksums {
    private static let crc32Table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
        return value
    }

    // Slicing-by-4 lookup tables: sliceTable[k * 256 + n] is crc32Table[n]
    // advanced k further zero bytes (4 * 256 = 1024 entries).
    private static let crc32SliceTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 1024)
        for n in 0..<256 {
            var c = crc32Table[n]
            table[n] = c
            for k in 1..<4 {
                c = crc32Table[Int(c & 0xFF)] ^ (c >> 8)
                table[k * 256 + n] = c
            }
        }
        return table
    }()

    private static let crc16Table: [UInt16] = (0..<256).map { index in
        var value = UInt16(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (value >> 1) ^ 0xA001 : value >> 1
        }
        return value
    }

    /// CRC-32 (zlib polynomial, reflected, init/xorout 0xFFFFFFFF) with slicing-by-4 fast path.
    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        crc32(bytes[...])
    }

    static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        let count = bytes.count
        guard count > 0 else { return 0 }
        return bytes.withUnsafeBufferPointer { buf in
            var crc: UInt32 = 0xFFFF_FFFF
            var i = 0
            let aligned = count & ~3
            while i < aligned {
                let word = UInt32(buf[i])
                    | (UInt32(buf[i + 1]) << 8)
                    | (UInt32(buf[i + 2]) << 16)
                    | (UInt32(buf[i + 3]) << 24)
                crc ^= word
                crc = crc32SliceTable[768 + Int(crc & 0xFF)]
                    ^ crc32SliceTable[512 + Int((crc >> 8) & 0xFF)]
                    ^ crc32SliceTable[256 + Int((crc >> 16) & 0xFF)]
                    ^ crc32SliceTable[Int(crc >> 24)]
                i += 4
            }
            while i < count {
                crc = crc32Table[Int((crc ^ UInt32(buf[i])) & 0xFF)] ^ (crc >> 8)
                i += 1
            }
            return crc ^ 0xFFFF_FFFF
        }
    }

    static func crc32(_ data: Data) -> UInt32 {
        guard !data.isEmpty else { return 0 }
        return data.withUnsafeBytes { raw in
            let buf = raw.bindMemory(to: UInt8.self)
            var crc: UInt32 = 0xFFFF_FFFF
            var i = 0
            let aligned = buf.count & ~3
            while i < aligned {
                let word = UInt32(buf[i])
                    | (UInt32(buf[i + 1]) << 8)
                    | (UInt32(buf[i + 2]) << 16)
                    | (UInt32(buf[i + 3]) << 24)
                crc ^= word
                crc = crc32SliceTable[768 + Int(crc & 0xFF)]
                    ^ crc32SliceTable[512 + Int((crc >> 8) & 0xFF)]
                    ^ crc32SliceTable[256 + Int((crc >> 16) & 0xFF)]
                    ^ crc32SliceTable[Int(crc >> 24)]
                i += 4
            }
            while i < buf.count {
                crc = crc32Table[Int((crc ^ UInt32(buf[i])) & 0xFF)] ^ (crc >> 8)
                i += 1
            }
            return crc ^ 0xFFFF_FFFF
        }
    }

    static func crc32<Bytes: Sequence>(_ bytes: Bytes) -> UInt32 where Bytes.Element == UInt8 {
        if let array = bytes as? [UInt8] { return crc32(array[...]) }
        if let slice = bytes as? ArraySlice<UInt8> { return crc32(slice) }
        if let data = bytes as? Data { return crc32(data) }
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc = crc32Table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    /// CRC-16/MODBUS: reflected poly 0xA001, init 0xFFFF, no xorout.
    /// Evaluated via precomputed 256-entry table for O(1) single-cycle byte processing.
    static func crc16Modbus(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            let index = Int((crc ^ UInt16(byte)) & 0xFF)
            crc = (crc >> 8) ^ crc16Table[index]
        }
        return crc
    }

    static func crc16Modbus(_ bytes: [UInt8]) -> UInt16 {
        crc16Modbus(bytes[...])
    }
}
