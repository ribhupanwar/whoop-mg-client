import Foundation

/// Explicit research-only layout candidates from the pinned Maverick 50.41.1.0
/// image. A caller-supplied digest is not proof of a record's provenance.
/// Only the native diagnostic comparison consumes this view; no metric does.
enum Gen5V22FirmwareStaticEvidence: Equatable {
    static let pinnedSHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"

    struct OpticalWindow: Equatable {
        let anchorBits: UInt32
        let deltasRaw: [Int16]
        let unassignedWordRaw: UInt16
    }

    struct Tag6: Equatable {
        let prefixWordRaw: UInt16
        let prefixByteRaw: UInt8
        let axesRaw: [[Int16]]
        let axisCounterBytesRaw: [UInt8]
        let suffixByteRaw: UInt8
        let suffixWordRaw: UInt16
        let opaqueTail: [UInt8]
    }

    case tag3([OpticalWindow])
    case tag6(Tag6)

    static func decode(_ inner: [UInt8], firmwareSHA256: String) -> Self? {
        guard firmwareSHA256 == pinnedSHA256 else { return nil }
        return compareRawLayout(inner)
    }

    /// Compare a received record against the pinned writer's raw shape.
    /// This does not establish that the record originated on that firmware.
    static func compareRawLayout(_ inner: [UInt8]) -> Self? {
        guard inner.count == 176, inner[0] == 0x2F, inner[1] == 22,
              inner[14] == 0 else { return nil }
        let body = Array(inner[13...])
        func u16(_ offset: Int) -> UInt16 {
            UInt16(body[offset]) | (UInt16(body[offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(u16(offset)) | (UInt32(u16(offset + 2)) << 16)
        }
        func i16(_ offset: Int) -> Int16 { Int16(bitPattern: u16(offset)) }
        switch body[0] {
        case 3:
            let windows = [2, 54].map { offset in
                OpticalWindow(anchorBits: u32(offset),
                              deltasRaw: (0..<23).map { i16(offset + 4 + 2 * $0) },
                              unassignedWordRaw: u16(offset + 50))
            }
            return .tag3(windows)
        case 6:
            let axes = [5, 55, 105].map { start in
                (0..<25).map { i16(start + 2 * $0) }
            }
            return .tag6(Tag6(prefixWordRaw: u16(2), prefixByteRaw: body[4],
                              axesRaw: axes, axisCounterBytesRaw: Array(body[155..<158]),
                              suffixByteRaw: body[158], suffixWordRaw: u16(159),
                              opaqueTail: Array(body[161..<163])))
        default:
            return nil
        }
    }
}
