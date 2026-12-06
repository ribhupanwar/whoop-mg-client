import Foundation

/// RESEARCH / SHADOW ONLY. No production call site.
///
/// `V18Decoder.decode` is unchanged. It returns an empty `rrIntervalsMS` for three
/// different raw states: a genuinely empty second, a declared RR block whose values
/// are all out of range, and a declared count above the four-slot capacity. This
/// classifier reads the same raw bytes and reports which state a record is in, so
/// shadow code can tell an observed empty second from a lost or invalid one.
enum V18RRDisposition: Equatable {
    /// Too short, wrong signature, or wrong version. Production returns nil.
    case undecodable
    /// Declared zero beats and the RR block is zero-padded: positive evidence of no beat.
    case observedEmpty
    /// Declared zero beats but unused RR bytes are nonzero, so the record is not trusted.
    case emptyWithInvalidPadding
    /// Declared beats, none within the valid range. Production decodes these as empty.
    case allRRInvalid(declared: Int)
    /// Declared count above the RR capacity. Production drops the RR block entirely.
    case declaredOverCapacity(declared: Int)
    /// At least one valid beat. `invalid` counts declared slots rejected by range.
    case beats(valid: Int, invalid: Int, paddingValid: Bool)

    /// True when production `V18Decoder.decode` yields no RR values for this record.
    var decodesToNoBeats: Bool {
        switch self {
        case .beats: return false
        default: return true
        }
    }

    /// True only for positive evidence of no beat in that second.
    var isTrustedEmptySecond: Bool { self == .observedEmpty }
}

enum V18RRClassifier {
    static func classify(_ inner: [UInt8]) -> V18RRDisposition {
        guard inner.count >= V18Decoder.minReadable, inner[0] == 0x2F,
              Int(inner[1]) == V18Decoder.version else { return .undecodable }

        let declared = Int(inner[15])
        guard declared <= V18Decoder.maxRRCount else {
            return .declaredOverCapacity(declared: declared)
        }

        var valid = 0
        var invalid = 0
        for index in 0..<declared {
            let value = readInt16(inner, 16 + 2 * index)
            if (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains(value) {
                valid += 1
            } else {
                invalid += 1
            }
        }

        // Same padding window as production: unused RR slots through byte 23.
        var paddingValid = true
        for offset in (16 + 2 * declared)..<24 where inner[offset] != 0 {
            paddingValid = false
        }

        if declared == 0 {
            return paddingValid ? .observedEmpty : .emptyWithInvalidPadding
        }
        if valid == 0 {
            return .allRRInvalid(declared: declared)
        }
        return .beats(valid: valid, invalid: invalid, paddingValid: paddingValid)
    }

    private static func readInt16(_ bytes: [UInt8], _ offset: Int) -> Int {
        let raw = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
        return raw >= 0x8000 ? raw - 0x1_0000 : raw
    }
}
