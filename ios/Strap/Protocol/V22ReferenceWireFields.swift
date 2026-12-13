import Foundation

/// Static writer footprint in the pinned 50.41.1.0 image, not a claim of
/// capture firmware, wavelength, calibrated values, or payload freshness.
/// The caller supplies an already transport-validated historical inner.
enum V22ReferenceWireFields: Equatable {
    struct Extra: Equatable {
        let cappedBytesRaw: [UInt8]
        let convertedHalfwordsRaw: [UInt16]
        let zeroWrittenBytesRaw: [UInt8]
        var zeroWritesMatch: Bool { zeroWrittenBytesRaw.allSatisfy { $0 == 0 } }
    }

    struct Tag4Fields: Equatable {
        let repeatedWordRaw: UInt16
        let suffixByteRaw: UInt8
        let interveningUnwrittenBytes: [UInt8]
        let wordInSharedMetadataRaw: UInt16
        var repeatedWordsMatch: Bool { repeatedWordRaw == wordInSharedMetadataRaw }
    }

    struct Wide: Equatable {
        let tag: UInt8
        let anchorBits: UInt32
        let deltasRaw: [Int16]
        let signalWordsRaw: [UInt32]
        let metadataWordsRaw: [UInt16]
        let flagBytesRaw: [UInt8]
        let extra: Extra?
        let tag4: Tag4Fields?
        let unwrittenTail: [UInt8]
    }

    struct Embedded: Equatable {
        let prefixWordRaw: UInt32
        let prefixHalfwordsRaw: [UInt16]
        let anchorBits: UInt32
        let deltasRaw: [Int16]
        let suffixWordRaw: UInt32
        let suffixHalfwordRaw: UInt16
        let flagBytesRaw: [UInt8]
        let unwrittenTail: [UInt8]
    }

    case wide(Wide)
    case embedded(Embedded)

    static func inspect(_ inner: [UInt8]) -> Self? {
        guard inner.count == 176, inner[0] == 0x2F, inner[1] == 22 else { return nil }
        return inspectBody(Array(inner[13..<176]), tag: inner[13])
    }

    /// Body offsets are relative to inner[13]. Keep even contradictory
    /// writer-specific invariants and unwritten bytes as diagnostic evidence.
    static func inspectBody(_ body: [UInt8], tag: UInt8) -> Self? {
        guard body.count == 163, body[0] == tag, body[1] == 0 else { return nil }
        func u16(_ i: Int) -> UInt16 {
            UInt16(body[i]) | UInt16(body[i + 1]) << 8
        }
        func u32(_ i: Int) -> UInt32 {
            UInt32(u16(i)) | UInt32(u16(i + 2)) << 16
        }
        func deltas(_ i: Int, count: Int) -> [Int16] {
            (0..<count).map { Int16(bitPattern: u16(i + 2 * $0)) }
        }
        switch tag {
        case 1, 2, 4:
            let extra: Extra? = tag == 1 ? nil : Extra(
                cappedBytesRaw: Array(body[132..<134]),
                convertedHalfwordsRaw: (0..<4).map { u16(134 + 2 * $0) },
                zeroWrittenBytesRaw: Array(body[142..<146]))
            let tag4: Tag4Fields? = tag == 4 ? Tag4Fields(
                repeatedWordRaw: u16(146), suffixByteRaw: body[150],
                interveningUnwrittenBytes: Array(body[148..<150]),
                wordInSharedMetadataRaw: u16(126)) : nil
            let tailStart = tag == 1 ? 132 : (tag == 2 ? 146 : 151)
            return .wide(Wide(tag: tag, anchorBits: u32(2), deltasRaw: deltas(6, count: 49),
                signalWordsRaw: (0..<5).map { u32(104 + 4 * $0) },
                metadataWordsRaw: (0..<3).map { u16(124 + 2 * $0) },
                flagBytesRaw: Array(body[130..<132]), extra: extra, tag4: tag4,
                unwrittenTail: Array(body[tailStart..<163])))
        case 5:
            return .embedded(Embedded(prefixWordRaw: u32(2), prefixHalfwordsRaw: [u16(6), u16(8)],
                anchorBits: u32(10), deltasRaw: deltas(14, count: 24),
                suffixWordRaw: u32(62), suffixHalfwordRaw: u16(66),
                flagBytesRaw: Array(body[68..<70]), unwrittenTail: Array(body[70..<163])))
        default:
            return nil
        }
    }
}

extension Gen5V22Record {
    /// Additive raw fields; never substitute for taggedFields or validate an
    /// unsupported revision. Other tags keep their existing decoder paths.
    var referenceWriterWireFields: V22ReferenceWireFields? {
        V22ReferenceWireFields.inspectBody(rawBody, tag: tag)
    }
}
