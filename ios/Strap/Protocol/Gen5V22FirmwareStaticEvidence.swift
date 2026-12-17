import Foundation

/// Raw comparison to the pinned Maverick 50.41.1.0 writer. The reference
/// identity is not a claim about the firmware that emitted a record.
/// Kept separate from calibrated waveforms and physiological metrics.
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

        // The pinned writer reads the hardware pedometer tuple from
        // context +0x1A12/+0x1A14/+0x1A15. These are reference labels,
        // not a claim about the emitting firmware or a calibrated rate.
        var hardwareStepCountRaw: UInt16 { prefixWordRaw }
        var activityClassRaw: UInt8 { prefixByteRaw }
        var cadenceRegisterRaw: UInt8? {
            // The reference zero-extends the register byte into a word.
            // Keep mismatching words intact without masking the upper byte.
            UInt8(exactly: suffixWordRaw)
        }
        var activityClassReferenceLabel: String {
            switch activityClassRaw {
            case 0: return "unknown"
            case 1: return "walk"
            case 2: return "run"
            default: return "reserved"
            }
        }
    }

    case tag3([OpticalWindow])
    case tag6(Tag6)
    case optical1245(V22ReferenceWireFields)

    var diagnosticSummary: String {
        switch self {
        case .tag3(let windows):
            let counts = windows.map { String($0.deltasRaw.count) }.joined(separator: "+")
            let words = windows.map { String(format: "0x%04X", Int($0.unassignedWordRaw)) }.joined(separator: "/")
            return "Firmware reference: \(counts) signed deltas; additional words \(words)"
        case .optical1245(let reference):
            switch reference {
            case .wide(let fields):
                var summary = "Firmware reference tag \(fields.tag): \(fields.deltasRaw.count) signed deltas; \(fields.signalWordsRaw.count) raw signal words"
                if let extra = fields.extra {
                    summary += " · 4 converted words · zero writes " + (extra.zeroWritesMatch ? "match" : "differ")
                }
                if let tag4 = fields.tag4 {
                    summary += " · repeated word " + (tag4.repeatedWordsMatch ? "matches" : "differs")
                }
                return summary + " · \(fields.unwrittenTail.count) opaque tail bytes"
            case .embedded(let fields):
                return "Firmware reference tag 5: \(fields.deltasRaw.count) copied delta positions · \(fields.unwrittenTail.count) opaque tail bytes"
            }
        case .tag6(let fields):
            let counts = fields.axesRaw.map { String($0.count) }.joined(separator: "/")
            let counters = fields.axisCounterBytesRaw.map { String($0) }.joined(separator: "/")
            let cadence = fields.cadenceRegisterRaw.map { String($0) } ?? "word mismatch"
            return "Firmware reference: \(counts) raw axis samples; counter bytes \(counters) · pedometer count \(fields.hardwareStepCountRaw) · gait \(fields.activityClassReferenceLabel) (\(fields.activityClassRaw)) · cadence register \(cadence)"
        }
    }

    static func decode(_ inner: [UInt8], firmwareSHA256: String) -> Self? {
        guard firmwareSHA256 == pinnedSHA256 else { return nil }
        return compareToReference(inner)
    }

    /// Accept only the exact structural family. This does not require a
    /// device firmware version because it compares bytes to a reference,
    /// not because the emitting firmware's behavior is established.
    static func compareRawLayout(_ inner: [UInt8]) -> Self? {
        compareToReference(inner)
    }

    static func compareToReference(_ inner: [UInt8]) -> Self? {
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
        case 1, 2, 4, 5:
            guard let fields = V22ReferenceWireFields.inspectBody(body, tag: body[0]) else { return nil }
            return .optical1245(fields)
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
