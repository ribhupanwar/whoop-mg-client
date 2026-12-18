import Foundation

/// WHOOP Gen5 v22 research / diagnostic telemetry (OpenStrap gen5_records.dart).
/// Revision 22 emits a 176-byte inner payload with body byte 0 (inner[13]) selecting one of
/// six tagged layouts (wide optical, dual-window optical, embedded PIP ring record, or 3-axis accel).
/// This is research telemetry, NOT a 1 Hz biometric summary, and must never enter HRV or sleep analysis.
struct Gen5V22Record: Equatable {
    static let version = 22
    static let innerLength = 176
    static let knownTags: Set<UInt8> = [1, 2, 3, 4, 5, 6]
    static let tagOffset = 13

    let header: BandRecordHeader
    let tag: UInt8
    let rawBody: [UInt8]

    // A known tag alone does not establish a decodable layout: nonzero
    // subversions must remain opaque until independently validated.
    var hasKnownLayout: Bool { taggedFields != nil || queuedOptical != nil }

    /// R22 version 9/subversion 0: numeric channel identity, not wavelength.
    /// Reconstruction wraps modulo 2^32; rail deltas make the suffix ambiguous.
    struct QueuedOptical: Equatable {
        let channel: UInt8
        let sampleBits: [UInt32]
        let firstAmbiguousIndex: Int?
        let packedMetadata: UInt16
        var isRetainedChannel: Bool { channel != 0 }

        // Numeric bit fields documented for v9/sub0 only. No physical meaning,
        // availability or freshness is inferred from the packed word.
        var metadataGroupRaw: UInt16 { packedMetadata & 0x3 }
        var metadataBit2Raw: UInt16 { (packedMetadata >> 2) & 1 }
        var metadataBit3Raw: UInt16 { (packedMetadata >> 3) & 1 }
        var metadataBits4To5Raw: UInt16 { (packedMetadata >> 4) & 0x3 }
        var metadataBits6To7Raw: UInt16 { (packedMetadata >> 6) & 0x3 }
        var metadataBits8To11Raw: UInt16 { (packedMetadata >> 8) & 0xF }
        var metadataUpperNibbleRaw: UInt16 { (packedMetadata >> 12) & 0xF }
    }

    /// Remaining documented v9/sub0 fields. Raw words retain their full widths;
    /// the opaque tail is not treated as padding, samples, or a freshness flag.
    struct QueuedWireFields: Equatable {
        let prefixWordRaw: UInt32
        let prefixHalfwordRaw: UInt16
        let numericFieldRaw: UInt16
        let anchorBits: UInt32
        let deltasRaw: [Int16]
        let suffixWordRaw: UInt32
        let packedMetadataRaw: UInt16
        let flagRaw: UInt8
        let reservedByteRaw: UInt8
        let channelRaw: UInt8
        let opaqueTail: [UInt8]
    }

    var queuedWireFields: QueuedWireFields? {
        guard rawBody.count == 163, rawBody[0] == 9, rawBody[1] == 0,
              rawBody[120] <= 5 else { return nil }
        func u16(_ i: Int) -> UInt16 {
            UInt16(rawBody[i]) | UInt16(rawBody[i + 1]) << 8
        }
        func u32(_ i: Int) -> UInt32 {
            UInt32(u16(i)) | UInt32(u16(i + 2)) << 16
        }
        return QueuedWireFields(prefixWordRaw: u32(2), prefixHalfwordRaw: u16(6),
            numericFieldRaw: u16(8), anchorBits: u32(10),
            deltasRaw: (0..<49).map { Int16(bitPattern: u16(14 + 2 * $0)) },
            suffixWordRaw: u32(112), packedMetadataRaw: u16(116),
            flagRaw: rawBody[118], reservedByteRaw: rawBody[119],
            channelRaw: rawBody[120], opaqueTail: Array(rawBody[121..<163]))
    }

    /// Raw tag-5 reference writer view. The writer copies ring bytes 4..<72
    /// into body bytes 2..<70. No physical freshness or validity claim.
    struct Tag5WireFields: Equatable {
        let embeddedWordRaw: UInt32
        let prefixHalfwordsRaw: [UInt16]
        let anchorBits: UInt32
        let deltasRaw: [Int16]
        let suffixWordRaw: UInt32
        let suffixHalfwordRaw: UInt16
        let sourceFlagRaw: UInt8
        let sourceProcessingResultRaw: UInt8
        let copiedRingSuffixRaw: [UInt8]
        let opaqueTail: [UInt8]
    }

    var tag5WireFields: Tag5WireFields? {
        guard rawBody.count == 163, tag == 5, rawBody[0] == 5,
              rawBody[1] == 0 else { return nil }
        func u16(_ i: Int) -> UInt16 {
            UInt16(rawBody[i]) | UInt16(rawBody[i + 1]) << 8
        }
        func u32(_ i: Int) -> UInt32 {
            UInt32(u16(i)) | UInt32(u16(i + 2)) << 16
        }
        return Tag5WireFields(embeddedWordRaw: u32(2),
            prefixHalfwordsRaw: [u16(6), u16(8)], anchorBits: u32(10),
            deltasRaw: (0..<24).map { Int16(bitPattern: u16(14 + 2 * $0)) },
            suffixWordRaw: u32(62), suffixHalfwordRaw: u16(66),
            sourceFlagRaw: rawBody[68], sourceProcessingResultRaw: rawBody[69],
            copiedRingSuffixRaw: Array(rawBody[2..<70]),
            opaqueTail: Array(rawBody[70..<163]))
    }

    /// Raw tag-6 offsets corroborated by the pinned 50.41.1.0 writer.
    /// No new calibration, timestamps or availability rules are inferred.
    /// The last two body bytes remain opaque, not assumed zero padding.
    struct Tag6WireFields: Equatable {
        let prefixHalfwordRaw: UInt16
        let prefixByteRaw: UInt8
        let accelerationAxesRaw: [[Int16]]
        let axisActivityCountersRaw: [UInt8]
        let suffixByteRaw: UInt8
        let suffixHalfwordRaw: UInt16
        let opaqueTail: [UInt8]

        /// The inspected writer zero-extends an input byte. Diagnostic only.
        var suffixHighByteZero: Bool { suffixHalfwordRaw <= 0xFF }

        /// 25 Hz 3-axis acceleration scaled at verified 1/4096 g/LSB.
        var accelerationG: [[Double]] {
            let scale = 1.0 / 4096.0
            return accelerationAxesRaw.map { axis in axis.map { Double($0) * scale } }
        }

        var meanGravityG: (x: Double, y: Double, z: Double)? {
            let axes = accelerationG
            guard axes.count == 3, !axes[0].isEmpty, !axes[1].isEmpty, !axes[2].isEmpty else {
                return nil
            }
            func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
            return (mean(axes[0]), mean(axes[1]), mean(axes[2]))
        }

        /// Firmware 0x000b1b04..0x000b1b50 stores X/Y/Z sign-change zero-crossings
        /// around the 25-sample window mean at rawBody[155..157].
        var axisZeroCrossings: (x: Int, y: Int, z: Int)? {
            guard axisActivityCountersRaw.count == 3 else { return nil }
            return (Int(axisActivityCountersRaw[0]),
                    Int(axisActivityCountersRaw[1]),
                    Int(axisActivityCountersRaw[2]))
        }

        /// Peak adjacent sample-to-sample magnitude delta |mag[i] - mag[i-1]| in g.
        var dynamicAccelPeakJerkG: Double? {
            let axes = accelerationG
            guard axes.count == 3, axes[0].count >= 2,
                  axes[0].count == axes[1].count, axes[1].count == axes[2].count else {
                return nil
            }
            var prevMag: Double? = nil
            var peak: Double = 0
            for idx in 0..<axes[0].count {
                let x = axes[0][idx]
                let y = axes[1][idx]
                let z = axes[2][idx]
                let mag = (x * x + y * y + z * z).squareRoot()
                if let prev = prevMag {
                    peak = max(peak, abs(mag - prev))
                }
                prevMag = mag
            }
            return peak
        }
    }

    var tag6WireFields: Tag6WireFields? {
        guard rawBody.count == 163, tag == 6, rawBody[0] == 6,
              rawBody[1] == 0 else { return nil }
        func u16(_ i: Int) -> UInt16 {
            UInt16(rawBody[i]) | UInt16(rawBody[i + 1]) << 8
        }
        let axes = [5, 55, 105].map { start in
            (0..<25).map { Int16(bitPattern: u16(start + 2 * $0)) }
        }
        return Tag6WireFields(prefixHalfwordRaw: u16(2), prefixByteRaw: rawBody[4],
            accelerationAxesRaw: axes, axisActivityCountersRaw: Array(rawBody[155..<158]),
            suffixByteRaw: rawBody[158], suffixHalfwordRaw: u16(159),
            opaqueTail: Array(rawBody[161..<163]))
    }

    var queuedOptical: QueuedOptical? {
        // rawBody begins at inner 13 (frame absolute 21).
        guard rawBody.count == 163, rawBody[0] == 9, rawBody[1] == 0,
              rawBody[120] <= 5 else { return nil }
        func u16(_ i: Int) -> UInt16 {
            UInt16(rawBody[i]) | UInt16(rawBody[i + 1]) << 8
        }
        var value = UInt32(u16(10)) | UInt32(u16(12)) << 16
        var samples = [value]
        var ambiguous: Int?
        for i in 0..<49 {
            let d = Int16(bitPattern: u16(14 + i * 2))
            if ambiguous == nil && (d == Int16.min || d == Int16.max) { ambiguous = i + 1 }
            value = value &+ UInt32(bitPattern: Int32(d))
            samples.append(value)
        }
        return QueuedOptical(channel: rawBody[120], sampleBits: samples,
                             firstAmbiguousIndex: ambiguous, packedMetadata: u16(116))
    }

    struct OpticalWindow: Equatable {
        let innerOffset: Int
        let firstADC: Int32
        let deltas: [Int16]
        // Outside the tag-3 writer's delta loop; preserve without interpreting.
        var unassignedTrailingWordRaw: UInt16? = nil
        var firstAmbiguousIndex: Int? {
            deltas.firstIndex { $0 == Int16.min || $0 == Int16.max }.map { $0 + 1 }
        }
        var approximateCodes: [Int64] {
            var code = Int64(firstADC)
            var result = [code]
            for delta in deltas {
                code += Int64(delta)
                result.append(code)
            }
            return result
        }
    }

    /// Candidate layout from the pinned 50.41.1.0 tag-3 writer. The
    /// writer stores 23 deltas per anchor; intervening words are not written
    /// by that routine. Research-only until packet and version linkage.
    struct Tag3FirmwareLayout: Equatable {
        let windows: [OpticalWindow]
        let unwrittenWordsRaw: [UInt16]
        let signalWordsRaw: [UInt32]
        let metadataWordsRaw: [UInt16]
        let flagsRaw: [UInt8]
        let opaqueTail: [UInt8]
    }

    var tag3FirmwareLayout: Tag3FirmwareLayout? {
        guard rawBody.count == 163, tag == 3, rawBody[0] == 3,
              rawBody[1] == 0 else { return nil }
        func u16(_ i: Int) -> UInt16 {
            UInt16(rawBody[i]) | UInt16(rawBody[i + 1]) << 8
        }
        func u32(_ i: Int) -> UInt32 {
            UInt32(u16(i)) | UInt32(u16(i + 2)) << 16
        }
        let windows = [2, 54].map { offset in
            OpticalWindow(innerOffset: offset + Self.tagOffset,
                          firstADC: Int32(bitPattern: u32(offset)),
                          deltas: (0..<23).map { Int16(bitPattern: u16(offset + 4 + 2 * $0)) })
        }
        return Tag3FirmwareLayout(windows: windows,
            unwrittenWordsRaw: [u16(52), u16(104)],
            signalWordsRaw: (0..<5).map { u32(106 + 4 * $0) },
            metadataWordsRaw: [u16(126), u16(128), u16(130)],
            flagsRaw: [rawBody[132], rawBody[133]],
            opaqueTail: Array(rawBody[134..<163]))
    }

    struct TaggedFields: Equatable {
        let windows: [OpticalWindow]
        let embeddedUnix: UInt32?
        let motionDeltaRaw: Double?
        let channelStateRaw: UInt16?
        let primaryFlagsRaw: UInt8?
        let accelerationAxesG: [[Double]]
    }

    /// Additional capture-backed metadata, kept separate from physiological
    /// units. A carrier's stale bytes must not be interpreted as new fields.
    struct Metadata: Equatable {
        let flagsSnapshotRaw: UInt8?
        let unnamedFloats: [Double?]
        let extendedMetricsRaw: [UInt8]
        let accelerationTailRaw: [UInt8]
        let embeddedPIPCounter: UInt16?
        let embeddedMorphologyRaw: UInt8?
    }

    var metadata: Metadata? {
        guard rawBody.count == 163, rawBody[0] == tag, rawBody[1] == 0,
              Self.knownTags.contains(tag) else { return nil }
        func byte(_ inner: Int) -> UInt8 { rawBody[inner - 13] }
        func u16(_ inner: Int) -> UInt16 {
            UInt16(byte(inner)) | UInt16(byte(inner + 1)) << 8
        }
        func f32(_ inner: Int) -> Double? {
            let word = UInt32(u16(inner)) | UInt32(u16(inner + 2)) << 16
            let value = Double(Float(bitPattern: word))
            return value.isFinite ? value : nil
        }
        func bytes(_ lower: Int, _ upper: Int) -> [UInt8] {
            Array(rawBody[(lower - 13)..<(upper - 13)])
        }
        switch tag {
        case 1, 2, 4, 3:
            let base = tag == 3 ? 119 : 117
            return Metadata(flagsSnapshotRaw: byte(base + 1),
                unnamedFloats: [f32(base + 8), f32(base + 12), f32(base + 16)],
                extendedMetricsRaw: tag == 2 || tag == 4 ? bytes(144, 155) : [],
                accelerationTailRaw: [], embeddedPIPCounter: nil, embeddedMorphologyRaw: nil)
        case 5:
            return Metadata(flagsSnapshotRaw: nil, unnamedFloats: [], extendedMetricsRaw: [],
                accelerationTailRaw: [], embeddedPIPCounter: u16(21), embeddedMorphologyRaw: byte(82))
        case 6:
            return Metadata(flagsSnapshotRaw: nil, unnamedFloats: [], extendedMetricsRaw: [],
                accelerationTailRaw: bytes(168, 176), embeddedPIPCounter: nil, embeddedMorphologyRaw: nil)
        default:
            return nil
        }
    }

    /// Capture-backed layouts 1...6 from OpenStrap. Treat a nonzero
    /// subversion as opaque. In particular, tag 5 carries the earlier PIP
    /// record's timestamp and must not reuse metadata from its stale tail.
    /// Alternate historical 24-delta interpretation, retained only for raw
    /// research comparisons. The existing writer-prefix view remains primary.
    var legacyTag3Windows: [OpticalWindow]? {
        guard tag == 3, rawBody.count == 163, rawBody[1] == 0 else { return nil }
        func u16(_ offset: Int) -> UInt16 {
            let i = offset - 13
            return UInt16(rawBody[i]) | UInt16(rawBody[i + 1]) << 8
        }
        return [15, 67].map { offset in
            let bits = UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
            return OpticalWindow(innerOffset: offset, firstADC: Int32(bitPattern: bits),
                deltas: (0..<24).map { Int16(bitPattern: u16(offset + 4 + 2 * $0)) })
        }
    }

    var taggedFields: TaggedFields? {
        guard rawBody.count == 163, rawBody[1] == 0, Self.knownTags.contains(tag) else { return nil }
        func byte(_ inner: Int) -> UInt8 { rawBody[inner - 13] }
        func u16(_ inner: Int) -> UInt16 {
            UInt16(byte(inner)) | UInt16(byte(inner + 1)) << 8
        }
        func u32(_ inner: Int) -> UInt32 {
            UInt32(u16(inner)) | UInt32(u16(inner + 2)) << 16
        }
        func float(_ inner: Int) -> Double? {
            let value = Double(Float(bitPattern: u32(inner)))
            return value.isFinite ? value : nil
        }
        func window(_ offset: Int, _ count: Int, unassignedWord: UInt16? = nil) -> OpticalWindow {
            let deltas = (0..<count).map { Int16(bitPattern: u16(offset + 4 + 2 * $0)) }
            return OpticalWindow(innerOffset: offset, firstADC: Int32(bitPattern: u32(offset)),
                                 deltas: deltas, unassignedTrailingWordRaw: unassignedWord)
        }
        switch tag {
        case 1, 2, 4:
            return TaggedFields(windows: [window(15, 49)], embeddedUnix: nil,
                                motionDeltaRaw: float(121), channelStateRaw: u16(137),
                                primaryFlagsRaw: byte(143), accelerationAxesG: [])
        case 3:
            // Firmware 0x6893e/0x6896e writes 23 deltas per window;
            // 0x4f7e0 copies the full tagged body into the R22 envelope.
            // Decode only the written prefix; keep the two extra words raw.
            return TaggedFields(windows: [window(15, 23, unassignedWord: u16(65)),
                                          window(67, 23, unassignedWord: u16(117))], embeddedUnix: nil,
                                motionDeltaRaw: float(123), channelStateRaw: u16(139),
                                primaryFlagsRaw: byte(145), accelerationAxesG: [])
        case 5:
            return TaggedFields(windows: [window(23, 24)], embeddedUnix: u32(15),
                                motionDeltaRaw: float(75), channelStateRaw: u16(79),
                                primaryFlagsRaw: byte(81), accelerationAxesG: [])
        case 6:
            let axes = [18, 68, 118].map { start in
                (0..<25).map { Double(Int16(bitPattern: u16(start + 2 * $0))) / 4096.0 }
            }
            return TaggedFields(windows: [], embeddedUnix: nil, motionDeltaRaw: nil,
                                channelStateRaw: nil, primaryFlagsRaw: nil, accelerationAxesG: axes)
        default:
            return nil
        }
    }

    static func decode(_ bytes: [UInt8]) -> Gen5V22Record? {
        guard bytes.count == innerLength, bytes[0] == 0x2F, bytes[1] == version,
              let header = V18Decoder.header(of: bytes) else { return nil }
        return Gen5V22Record(
            header: header,
            tag: bytes[tagOffset],
            rawBody: Array(bytes[tagOffset..<innerLength])
        )
    }

    /// True when this R22 record is Tag 5 (0x000b19fa PIP ring copy of the same
    /// 72-byte buffer emitted natively by R26 0x0009879e). Consumers must suppress
    /// duplicate optical attribution when R26 covers that epoch/second.
    var isOpticalRingCopyOfR26: Bool { tag == 5 && rawBody.count == 163 && rawBody[1] == 0 }

    /// Maverick 50.41.1.0 enables the R22 v8 packet emitter via `enable_r22_v8_packets`,
    /// while 0x000b17ec..0x000b1be4 writes only body tags 1..6 and 9 (with saturating
    /// uint8 queue counters in 0x000b1bec). Any hypothetical tag == 8 body stays opaque.
    var isUnsupportedOpaqueTag8: Bool { tag == 8 }
}
