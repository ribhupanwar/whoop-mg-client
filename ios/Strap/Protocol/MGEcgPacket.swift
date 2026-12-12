import Foundation

/// Wire signal shape only, not clinical readability or rhythm assessment.
/// An empty block, one sample, or constant ADC codes must not count as a
/// varying waveform. Raw samples remain available for forensic replay.
enum ECGWireSignalShape: String, Equatable {
    case empty, flatline, varying

    static func classify<T: Equatable>(_ codes: [T]) -> Self {
        guard let first = codes.first else { return .empty }
        return codes.contains { $0 != first } ? .varying : .flatline
    }
}

/// Passive filtered R17 observations. Layout documented in NOOP PROTOCOL_ECG.md
/// at 2a1de7609843b095505274ad6fc811757210be80. Values retain native units.
struct MGEcgPacket: Equatable {
    let samples: [Int16]
    /// Preserve the exact wire words without changing existing waveform interpretation.
    var rawSampleWords: [UInt16] { samples.map { UInt16(bitPattern: $0) } }
    var wireSignalShape: ECGWireSignalShape { .classify(samples) }
    let status: NativeECGStatus?
    let packetType: UInt8
    let headerSecondary: UInt8
    let sequence: UInt32
    let strapSeconds: UInt32
    let subseconds: UInt16
    let tail: [UInt8]

    init(
        samples: [Int16],
        status: NativeECGStatus? = nil,
        packetType: UInt8 = 43,
        headerSecondary: UInt8 = 0,
        sequence: UInt32 = 0,
        strapSeconds: UInt32 = 0,
        subseconds: UInt16 = 0,
        tail: [UInt8] = []
    ) {
        self.samples = samples
        self.status = status
        self.packetType = packetType
        self.headerSecondary = headerSecondary
        self.sequence = sequence
        self.strapSeconds = strapSeconds
        self.subseconds = subseconds
        self.tail = tail
    }

    static func isMG(model: String?) -> Bool {
        model?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "MG"
    }

    /// Strict 228-byte verified inner decoder retaining compatibility invariants.
    static func decodeVerifiedInner(_ bytes: [UInt8]) -> Self? {
        guard bytes.count == 228, bytes[1] == 17,
              bytes[0] == 43 || bytes[0] == 47,
              bytes[226] == 0, bytes[227] == 0 else { return nil }
        return decodeFlexibleInner(bytes, allowStored: true)
    }

    /// Variable-length R17 inner decoder preserving header metadata and trailing bytes.
    static func decodeFlexibleInner(_ bytes: [UInt8], allowStored: Bool = false) -> Self? {
        guard bytes.count >= 26, bytes[1] == 17,
              bytes[0] == 43 || (allowStored && bytes[0] == 47) else { return nil }
        let count = Int(bytes[24]) | Int(bytes[25]) << 8
        let end = 26 + count * 2
        guard count <= 100, bytes.count >= end else { return nil }

        func u32(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }
        let samples = (0..<count).map { index -> Int16 in
            let offset = 26 + index * 2
            return Int16(bitPattern: UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8)
        }
        return Self(
            samples: samples,
            status: NativeECGStatus(inner: bytes),
            packetType: bytes[0],
            headerSecondary: bytes[2],
            sequence: u32(3),
            strapSeconds: u32(7),
            subseconds: UInt16(bytes[11]) | (UInt16(bytes[12]) << 8),
            tail: Array(bytes[end...])
        )
    }
}


/// Uncalibrated ECG status at inner offsets 13...25. Never use the raw
/// HRV-related word as milliseconds or as overnight recovery HRV.
struct NativeECGStatus: Equatable {
    let qualityCode: UInt8
    let stateBits: UInt8
    let classifierCode: UInt8
    let classifierState: UInt8
    let progressRaw: UInt8
    let flagsRaw: UInt8
    let hrRelatedRaw: UInt8
    let additionalHRRaw: UInt8
    let hrvRelatedRaw: UInt16
    let reserved: UInt8
    // Independent state bits; names describe the reference protocol, not a
    // clinical rhythm verdict. Preserve unexpected high bits.
    var enteredStateOneBitRaw: Bool { (stateBits & 0x01) != 0 }
    var stateOneBitRaw: Bool { (stateBits & 0x02) != 0 }
    var oneToTwoTransitionBitRaw: Bool { (stateBits & 0x04) != 0 }
    var presenceBitRaw: Bool { (stateBits & 0x08) != 0 }
    var stateReservedBitsRaw: UInt8 { stateBits & 0xF0 }

    /// Legacy alias only. Current reference firmware emits a zero placeholder
    /// here (inner 23); all 44 paired R16/R17 observations on 50.44.1.0 did
    /// likewise. Preserve nonzero codes without interpreting them as stress.
    var heartKeyStressRaw: UInt8 { reserved }
    var heartKeyHRVRaw: UInt16 { hrvRelatedRaw }
    /// OpenStrap Labrador R17 reserves 0xFFFF for unavailable variability.
    /// Non-sentinel values remain raw, not RMSSD or milliseconds.
    var variabilityRaw: UInt16? {
        hrvRelatedRaw == UInt16.max ? nil : hrvRelatedRaw
    }

    init(inner: [UInt8]) {
        qualityCode = inner[13]
        stateBits = inner[14]
        classifierCode = inner[15]
        classifierState = inner[16]
        progressRaw = inner[17]
        flagsRaw = inner[18]
        hrRelatedRaw = inner[19]
        additionalHRRaw = inner[20]
        hrvRelatedRaw = UInt16(inner[21]) | UInt16(inner[22]) << 8
        reserved = inner[23]
    }
}

/// R16 native waveform codes. No voltage, clinical quality, or sample
/// frequency inferred. Caller must use the CRC-validated Gen5 inner frame.
struct MGRawECGPacket: Equatable {
    struct Sample: Equatable {
        let code: Int32
        let flagsAndReserved: UInt8

        // The raw sample flag and slower lead-state flag are independent.
        // Neither establishes electrical contact or clinical signal quality.
        var sampleFlag6Raw: Bool { (flagsAndReserved & 0x40) != 0 }
        var leadStateFlag7Raw: Bool { (flagsAndReserved & 0x80) != 0 }
        var reservedBitsRaw: UInt8 { flagsAndReserved & 0x3C }
    }
    let status: NativeECGStatus
    let samples: [Sample]
    var wireSignalShape: ECGWireSignalShape {
        guard let first = samples.first else { return .empty }
        // Flags alone can change while every native ADC code stays constant.
        return samples.contains { $0.code != first.code } ? .varying : .flatline
    }
    let leadI: [Int16]
    let leadQ: [Int16]
    let packetType: UInt8
    let headerSecondary: UInt8
    let sequence: UInt32
    let strapSeconds: UInt32
    let subseconds: UInt16
    let tail: [UInt8]

    init(
        status: NativeECGStatus,
        samples: [Sample],
        leadI: [Int16],
        leadQ: [Int16],
        packetType: UInt8 = 43,
        headerSecondary: UInt8 = 0,
        sequence: UInt32 = 0,
        strapSeconds: UInt32 = 0,
        subseconds: UInt16 = 0,
        tail: [UInt8] = []
    ) {
        self.status = status
        self.samples = samples
        self.leadI = leadI
        self.leadQ = leadQ
        self.packetType = packetType
        self.headerSecondary = headerSecondary
        self.sequence = sequence
        self.strapSeconds = strapSeconds
        self.subseconds = subseconds
        self.tail = tail
    }

    static func decodeVerifiedInner(_ b: [UInt8]) -> Self? {
        guard b.count == 1572, b[1] == 16,
              b[0] == 43 || b[0] == 47, b[1571] == 0 else { return nil }
        return decodeFlexibleInner(b, allowStored: true)
    }

    static func decodeFlexibleInner(_ b: [UInt8], allowStored: Bool = false) -> Self? {
        guard b.count >= 1571, b[1] == 16,
              b[0] == 43 || (allowStored && b[0] == 47) else { return nil }
        func word(_ index: Int) -> UInt16 {
            UInt16(b[index]) | UInt16(b[index + 1]) << 8
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(b[offset])
                | (UInt32(b[offset + 1]) << 8)
                | (UInt32(b[offset + 2]) << 16)
                | (UInt32(b[offset + 3]) << 24)
        }
        let count = Int(word(24))
        let leadCount = Int(b[1526])
        guard count <= 500, leadCount <= 11 else { return nil }
        var samples: [Sample] = []
        samples.reserveCapacity(count)
        for index in 0..<count {
            let i = 26 + 3 * index
            let high = Int32(b[i] & 3) << 16
            let middle = Int32(b[i + 1]) << 8
            let raw = high | middle | Int32(b[i + 2])
            let signed = raw >= 131_072 ? raw - 262_144 : raw
            samples.append(Sample(code: signed, flagsAndReserved: b[i] & 0xFC))
        }
        let iWords = (0..<leadCount).map { Int16(bitPattern: word(1527 + 2 * $0)) }
        let qWords = (0..<leadCount).map { Int16(bitPattern: word(1549 + 2 * $0)) }
        return Self(
            status: NativeECGStatus(inner: b),
            samples: samples,
            leadI: iWords,
            leadQ: qWords,
            packetType: b[0],
            headerSecondary: b[2],
            sequence: u32(3),
            strapSeconds: u32(7),
            subseconds: word(11),
            tail: Array(b[1571...])
        )
    }
}
