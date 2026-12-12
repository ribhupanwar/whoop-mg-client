import Foundation

/// Shared gen5 historical-record header, inner-relative.
struct BandRecordHeader: Equatable, Codable {
    let version: Int
    let flags: Int
    let recordIndex: UInt32
    let unix: UInt32
    let subsecQ15: Int

    var timestamp: Double { Double(unix) + Double(subsecQ15) / 32_768.0 }
    var ppgSampleRateHz: Int { flags & 0x80 != 0 ? 25 : 50 }
}

enum Spo2CandidateKind: String, Codable {
    case absent
    case pct
    case saturated
    case diagnostic
}

/// Fixed-layout auxiliary evidence, not new physiological measurements.
/// The compact byte vector is persisted with newly decoded V18 samples.
/// These offsets are inner-relative, excluding the eight-byte wire header.
struct V18AuxiliaryDiagnostics: Equatable, Codable {
    static let offsets = [24, 26, 27, 30, 31, 32, 53, 54, 56, 97, 98, 99]
    private let bytes: Data

    init?(inner: [UInt8]) {
        guard inner.count == 112, inner[0] == 0x2F, inner[1] == 18 else { return nil }
        bytes = Data(Self.offsets.map { inner[$0] })
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let data = try c.decode(Data.self)
        guard data.count == Self.offsets.count else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unexpected V18 auxiliary layout")
        }
        bytes = data
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(bytes)
    }

    func rawByte(at offset: Int) -> Int? {
        guard let index = Self.offsets.firstIndex(of: offset) else { return nil }
        return Int(bytes[index])
    }

    private func word(at offset: Int) -> Int? {
        guard let lo = rawByte(at: offset), let hi = rawByte(at: offset + 1) else { return nil }
        return lo | (hi << 8)
    }

    /// The complete 26–27 word is retained. Its bits 13–14 mirror the
    /// band-state group in byte 73 on the replayed 50.43.1.0 corpus.
    /// Neither the low 13 bits nor bit 15 has a qualified physiological unit.
    var packedCardiacStateWordRaw: Int? { word(at: 26) }
    var mirroredBandStateRaw: Int? { packedCardiacStateWordRaw.map { ($0 >> 13) & 3 } }
    var unmappedCardiacWordLow13Raw: Int? { packedCardiacStateWordRaw.map { $0 & 0x1FFF } }
    var cardiacWordHighBitRaw: Int? { packedCardiacStateWordRaw.map { ($0 >> 15) & 1 } }
    var cardiacByte24Bit6Raw: Int? { rawByte(at: 24).map { ($0 >> 6) & 1 } }
    var packedRRRaw: Int? { word(at: 30) }
    var cardiacStatusRaw: Int? { rawByte(at: 32) }
    var alternateStepCounterRaw: Int? { word(at: 53) }
    var stepOverrideRaw: Int? { rawByte(at: 56) }
    // NOOP reports exactly 0x10 as software override; other codes remain unknown.
    var stepOverrideCandidate: Bool? {
        switch stepOverrideRaw {
        case 0: return false
        case 0x10: return true
        default: return nil
        }
    }
    var photodiodeMeanBRaw: Int? { rawByte(at: 98) }
    var photodiodeMeanARaw: Int? { rawByte(at: 99) }
}

/// One second of v18 biometrics. Every field can be absent; an implausible
/// value is dropped on its own rather than discarding the whole second.
struct V18Sample: Equatable, Codable {
    let header: BandRecordHeader
    let heartRate: Int
    let rrIntervalsMS: [Int]
    let dynamicAccelG: Double?
    let gravityXG: Double?
    let gravityYG: Double?
    let gravityZG: Double?
    let stepCounter: Int?
    let stepCadence: Int?
    let activityClass: Int?
    let skinTempC: Double?
    let tempAux1C: Double?
    let tempAux2C: Double?
    let sleepStateByte: Int?
    /// Bits 4-5 of the sleep-state byte. The enum is NOT established, so it is
    /// reported but never named or used to decide sleep.
    let sleepState: Int?
    let cardiacFlags: Int?
    /// Diagnostic HR flags (inner[28]). In real physical WHOOP captures (32,663 records),
    /// bit 7 is unset (0) for 100% of samples while valid RR is present. Never gate RR on bit 7.
    let hrQualityFlags: Int?
    let spo2CandidateRaw: Int?
    let spo2CandidatePct: Int?
    let spo2CandidateKind: Spo2CandidateKind
    let signalQualityLogVariance: Double?
    /// Legacy signed views of the optical diagnostic bytes.
    let psnrB: Int?
    let psnrA: Int?

    /// Unsigned diagnostic bytes at inner offsets 100/101 (frame offsets 108/109).
    var opticalRawB: Int? { psnrB.map { $0 & 0xFF } }
    var opticalRawA: Int? { psnrA.map { $0 & 0xFF } }

    /// Raw diagnostic relationships only. Preserve independent fields even
    /// when a future firmware record contradicts the observed convention.
    var cardiacContactBitCopyRaw: Int? { cardiacFlags.map { $0 & 1 } }
    var bandContactBitRaw: Int? { sleepStateByte.map { $0 & 1 } }
    var cardiacContactBitMatchesBand: Bool? {
        guard let a = cardiacContactBitCopyRaw, let b = bandContactBitRaw else { return nil }
        return a == b
    }
    var cardiacStateBitsMatchBand: Bool? {
        guard let a = auxiliaryDiagnostics?.mirroredBandStateRaw,
              let b = sleepStateByte.map({ ($0 >> 4) & 3 }) else { return nil }
        return a == b
    }
    var pairedOpticalBaselineZero: Bool? {
        guard let a = auxiliaryDiagnostics?.photodiodeMeanARaw,
              let b = auxiliaryDiagnostics?.photodiodeMeanBRaw else { return nil }
        return a == 0 && b == 0
    }
    var pairedOpticalSentinel128: Bool? {
        guard let a = opticalRawA, let b = opticalRawB else { return nil }
        return a == 128 && b == 128
    }

    /// Diagnostic quality flag: true when all unused trailing RR slots are zero-padded.
    /// Unused padding is never used to discard valid declared beats.
    let rrPaddingValid: Bool
    /// Raw declared count and rejected slot positions before filtering. Nil means
    /// provenance unavailable (legacy rows); over-capacity counts have no slot mask.
    let rrDeclaredCount: Int?
    let rrInvalidSlotMask: Int?
    /// Native respiratory rate only when independently mapped on hardware.
    /// V18 inner[35] overlaps dynamic acceleration float inner[33...36];
    /// treating it as breaths/minute creates false physiological readings.
    let nativeRespRateRPM: Int?
    let heartRateAlt: Int?
    let statusWord: Int?
    let statusWord1: Int?
    let statusWord2: Int?
    let auxiliaryDiagnostics: V18AuxiliaryDiagnostics?

    /// Signed diagnostic views exclude the firmware's unavailable sentinel.
    /// Legacy raw values are retained; do not use this as a new score gate.
    var availablePSNRB: Int? { psnrB.flatMap { $0 == -128 ? nil : $0 } }
    var availablePSNRA: Int? { psnrA.flatMap { $0 == -128 ? nil : $0 } }

    init(
        header: BandRecordHeader,
        heartRate: Int,
        rrIntervalsMS: [Int] = [],
        dynamicAccelG: Double? = nil,
        gravityXG: Double? = nil,
        gravityYG: Double? = nil,
        gravityZG: Double? = nil,
        stepCounter: Int? = nil,
        stepCadence: Int? = nil,
        activityClass: Int? = nil,
        skinTempC: Double? = nil,
        tempAux1C: Double? = nil,
        tempAux2C: Double? = nil,
        sleepStateByte: Int? = nil,
        sleepState: Int? = nil,
        cardiacFlags: Int? = nil,
        hrQualityFlags: Int? = nil,
        spo2CandidateRaw: Int? = nil,
        spo2CandidatePct: Int? = nil,
        spo2CandidateKind: Spo2CandidateKind = .absent,
        signalQualityLogVariance: Double? = nil,
        psnrB: Int? = nil,
        psnrA: Int? = nil,
        rrPaddingValid: Bool = true,
        rrDeclaredCount: Int? = nil,
        rrInvalidSlotMask: Int? = nil,
        nativeRespRateRPM: Int? = nil,
        heartRateAlt: Int? = nil,
        statusWord: Int? = nil,
        statusWord1: Int? = nil,
        statusWord2: Int? = nil,
        auxiliaryDiagnostics: V18AuxiliaryDiagnostics? = nil
    ) {
        self.header = header
        self.heartRate = heartRate
        self.rrIntervalsMS = rrIntervalsMS
        self.dynamicAccelG = dynamicAccelG
        self.gravityXG = gravityXG
        self.gravityYG = gravityYG
        self.gravityZG = gravityZG
        self.stepCounter = stepCounter
        self.stepCadence = stepCadence
        self.activityClass = activityClass
        self.skinTempC = skinTempC
        self.tempAux1C = tempAux1C
        self.tempAux2C = tempAux2C
        self.sleepStateByte = sleepStateByte
        self.sleepState = sleepState
        self.cardiacFlags = cardiacFlags
        self.hrQualityFlags = hrQualityFlags
        self.spo2CandidateRaw = spo2CandidateRaw
        self.spo2CandidatePct = spo2CandidatePct
        self.spo2CandidateKind = spo2CandidateKind
        self.signalQualityLogVariance = signalQualityLogVariance
        self.psnrB = psnrB
        self.psnrA = psnrA
        self.rrPaddingValid = rrPaddingValid
        self.rrDeclaredCount = rrDeclaredCount
        self.rrInvalidSlotMask = rrInvalidSlotMask
        self.nativeRespRateRPM = nativeRespRateRPM
        self.heartRateAlt = heartRateAlt
        self.statusWord = statusWord
        self.statusWord1 = statusWord1
        self.statusWord2 = statusWord2
        self.auxiliaryDiagnostics = auxiliaryDiagnostics
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.header = try container.decode(BandRecordHeader.self, forKey: .header)
        self.heartRate = try container.decode(Int.self, forKey: .heartRate)
        self.rrIntervalsMS = try container.decodeIfPresent([Int].self, forKey: .rrIntervalsMS) ?? []
        self.dynamicAccelG = try container.decodeIfPresent(Double.self, forKey: .dynamicAccelG)
        self.gravityXG = try container.decodeIfPresent(Double.self, forKey: .gravityXG)
        self.gravityYG = try container.decodeIfPresent(Double.self, forKey: .gravityYG)
        self.gravityZG = try container.decodeIfPresent(Double.self, forKey: .gravityZG)
        self.stepCounter = try container.decodeIfPresent(Int.self, forKey: .stepCounter)
        self.stepCadence = try container.decodeIfPresent(Int.self, forKey: .stepCadence)
        self.activityClass = try container.decodeIfPresent(Int.self, forKey: .activityClass)
        self.skinTempC = try container.decodeIfPresent(Double.self, forKey: .skinTempC)
        self.tempAux1C = try container.decodeIfPresent(Double.self, forKey: .tempAux1C)
        self.tempAux2C = try container.decodeIfPresent(Double.self, forKey: .tempAux2C)
        self.sleepStateByte = try container.decodeIfPresent(Int.self, forKey: .sleepStateByte)
        self.sleepState = try container.decodeIfPresent(Int.self, forKey: .sleepState)
        self.cardiacFlags = try container.decodeIfPresent(Int.self, forKey: .cardiacFlags)
        self.hrQualityFlags = try container.decodeIfPresent(Int.self, forKey: .hrQualityFlags)
        self.spo2CandidateRaw = try container.decodeIfPresent(Int.self, forKey: .spo2CandidateRaw)
        self.spo2CandidatePct = try container.decodeIfPresent(Int.self, forKey: .spo2CandidatePct)
        self.spo2CandidateKind = try container.decodeIfPresent(Spo2CandidateKind.self, forKey: .spo2CandidateKind) ?? .absent
        self.signalQualityLogVariance = try container.decodeIfPresent(Double.self, forKey: .signalQualityLogVariance)
        self.psnrB = try container.decodeIfPresent(Int.self, forKey: .psnrB)
        self.psnrA = try container.decodeIfPresent(Int.self, forKey: .psnrA)
        self.rrPaddingValid = try container.decodeIfPresent(Bool.self, forKey: .rrPaddingValid) ?? true
        self.rrDeclaredCount = try container.decodeIfPresent(Int.self, forKey: .rrDeclaredCount)
        self.rrInvalidSlotMask = try container.decodeIfPresent(Int.self, forKey: .rrInvalidSlotMask)
        self.nativeRespRateRPM = try container.decodeIfPresent(Int.self, forKey: .nativeRespRateRPM)
        self.heartRateAlt = try container.decodeIfPresent(Int.self, forKey: .heartRateAlt)
        self.statusWord = try container.decodeIfPresent(Int.self, forKey: .statusWord)
        self.statusWord1 = try container.decodeIfPresent(Int.self, forKey: .statusWord1)
        self.statusWord2 = try container.decodeIfPresent(Int.self, forKey: .statusWord2)
        self.auxiliaryDiagnostics = try container.decodeIfPresent(V18AuxiliaryDiagnostics.self, forKey: .auxiliaryDiagnostics)
    }

    var unix: Int { Int(header.unix) }

    /// Proposed replay input for continuity-sensitive HRV. A zero is a boundary
    /// token, never a measured interval. Keep accepted values in their original
    /// slot order so an invalid middle beat cannot create a new successive pair.
    /// Unknown legacy provenance preserves historical behavior; inconsistent
    /// metadata fails closed. Over-capacity counts do not synthesize beats.
    var rrWithInvalidBoundaries: [Int] {
        guard let declared = rrDeclaredCount else { return rrIntervalsMS }
        guard (0...V18Decoder.maxRRCount).contains(declared),
              let mask = rrInvalidSlotMask, mask >= 0, mask < (1 << declared),
              declared - mask.nonzeroBitCount == rrIntervalsMS.count else { return [] }
        var result: [Int] = []
        var acceptedIndex = 0
        for slot in 0..<declared {
            if mask & (1 << slot) != 0 {
                result.append(0)
            } else {
                result.append(rrIntervalsMS[acceptedIndex])
                acceptedIndex += 1
            }
        }
        return result
    }

    /// Non-destructive bitfield views of the already-decoded `hrQualityFlags`
    /// (inner[28]). The decode offset is unchanged (validated on 32,663 real
    /// captures); these only expose, for troubleshooting, the reported optical
    /// source and a coarse 4-bit quality counter. Inferred from OpenStrap/protocol
    /// and device-validation-required; never gate RR/HR on these.
    var irSourceSelected: Bool? {
        guard let flags = hrQualityFlags else { return nil }
        return (flags & 0x10) != 0
    }
    var hrQualityCounter: Int? {
        guard let flags = hrQualityFlags else { return nil }
        return flags & 0x0F
    }
    // NOOP reference source-selection/hold relationship. Diagnostic only:
    // a hold bit can persist after selection clears; neither is a quality gate.
    var alternateSourceHoldBit: Bool? { hrQualityFlags.map { ($0 & 0x20) != 0 } }
    var qualityBit6Raw: Int? { hrQualityFlags.map { ($0 >> 6) & 1 } }
    var additionalStateRaw: Int? { sleepStateByte.map { ($0 >> 6) & 3 } }

    /// Separate counter sources according to the documented override convention.
    /// An inconsistent inactive override/alternate word remains unclassified.
    /// Never use this view to add steps or change existing step totals.
    var hardwareStepCounterCandidate: Int? {
        guard let aux = auxiliaryDiagnostics, let override = aux.stepOverrideCandidate,
              let alternate = aux.alternateStepCounterRaw else { return nil }
        if override { return alternate }
        return alternate == 0 ? stepCounter : nil
    }
    var softwareStepCounterCandidate: Int? {
        guard auxiliaryDiagnostics?.stepOverrideCandidate == true else { return nil }
        return stepCounter
    }

    var opticalSaturated: Bool? {
        guard let word2 = statusWord2 else { return nil }
        return ((word2 >> 12) & 0x0F) != 0
    }
    var strapFitStateRaw: Int? {
        guard let byte = sleepStateByte else { return nil }
        return (byte >> 2) & 0x03
    }
    var primaryFlagsRaw: Int? {
        guard let byte = sleepStateByte else { return nil }
        return byte & 0x03
    }

    var wearing: Bool {
        if heartRate <= 0 { return false }
        // Filter confirmed tabletop artifacts: ambient cold temperature + complete stillness
        // Older archives may still contain decoded sentinel temperatures.
        // Missing or invalid motion is not evidence of tabletop stillness.
        if let temp = skinTempC, temp.isFinite, (-20.0..<25.0).contains(temp), temp != 0,
           let motion = dynamicAccelG, motion.isFinite, (0..<0.005).contains(motion) {
            return false
        }
        return true
    }
    var wristContactState: WristContactState {
        wearing ? .onWrist : .offWrist
    }
}

/// Stable choice when replayed history contains multiple records in one second.
/// Preserve a usable HR value before preferring richer auxiliary channels.
enum HistoricalRecordSelection {
    static func prefers(_ candidate: V18Sample, over current: V18Sample) -> Bool {
        let candidateHRValid = (V18Decoder.minHR...V18Decoder.maxHR).contains(candidate.heartRate)
        let currentHRValid = (V18Decoder.minHR...V18Decoder.maxHR).contains(current.heartRate)
        if candidateHRValid != currentHRValid { return candidateHRValid }
        // Both records lack a valid HR (off-skin / optical dropout): prefer
        // the one carrying richer auxiliary channels (motion, steps, skin temp).
        if candidate.heartRate == 0 && current.heartRate == 0 {
            let candidateRichness = (candidate.dynamicAccelG != nil ? 1 : 0)
                + (candidate.stepCadence != nil ? 1 : 0)
                + (candidate.skinTempC != nil ? 1 : 0)
            let currentRichness = (current.dynamicAccelG != nil ? 1 : 0)
                + (current.stepCadence != nil ? 1 : 0)
                + (current.skinTempC != nil ? 1 : 0)
            if candidateRichness != currentRichness { return candidateRichness > currentRichness }
        }
        // Match the HRV replay selector: invalid/padding RR words must not
        // displace a shorter record containing more usable beat intervals.
        let candidateValidRR = candidate.rrIntervalsMS.filter {
            (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0)
        }.count
        let currentValidRR = current.rrIntervalsMS.filter {
            (V18Decoder.minRRMS...V18Decoder.maxRRMS).contains($0)
        }.count
        if candidateValidRR != currentValidRR { return candidateValidRR > currentValidRR }
        let candidateInvalidRR = candidate.rrIntervalsMS.count - candidateValidRR
        let currentInvalidRR = current.rrIntervalsMS.count - currentValidRR
        if candidateInvalidRR != currentInvalidRR { return candidateInvalidRR < currentInvalidRR }
        let candidateHasMotion = candidate.dynamicAccelG != nil
        let currentHasMotion = current.dynamicAccelG != nil
        if candidateHasMotion != currentHasMotion { return candidateHasMotion }
        // Preserve an eligible oxygen candidate only when the physiological
        // priorities above are equivalent. Never trade valid HR/RR evidence
        // for an unvalidated candidate or promote off-wrist/diagnostic codes.
        let candidateHasOxygen = candidate.wearing && candidate.spo2CandidateKind == .pct
            && candidate.spo2CandidatePct.map { (V18Decoder.spo2CandidateMin...V18Decoder.spo2CandidateMax).contains($0) } == true
        let currentHasOxygen = current.wearing && current.spo2CandidateKind == .pct
            && current.spo2CandidatePct.map { (V18Decoder.spo2CandidateMin...V18Decoder.spo2CandidateMax).contains($0) } == true
        if candidateHasOxygen != currentHasOxygen { return candidateHasOxygen }
        if candidate.header.recordIndex != current.header.recordIndex {
            return candidate.header.recordIndex < current.header.recordIndex
        }
        return false
    }
}

enum V18Decoder {
    static let version = 18
    static let minReadable = 109
    static let minRRMS = 200
    static let maxRRMS = 3000
    static let maxRRCount = 4  // V18 RR block capacity: 8 bytes (offsets 16..<24)
    static let minHR = 25
    static let maxHR = 230
    static let fullScaleG = 16.0
    static let spo2CandidateMin = 70
    static let spo2CandidateMax = 100
    static let spo2SaturatedBit = 0x80

    /// Tri-mode byte: 70-100 is the band's own candidate percentage, bit 7 is
    /// a saturation sentinel, any other nonzero value is a diagnostic code.
    /// It is a candidate, never a clinical SpO2 and never a score input.
    static func spo2Candidate(raw: Int?) -> (pct: Int?, kind: Spo2CandidateKind) {
        guard let raw, raw != 0 else { return (nil, .absent) }
        if raw >= spo2CandidateMin && raw <= spo2CandidateMax {
            return (raw, .pct)
        }
        if raw & spo2SaturatedBit != 0 {
            return (nil, .saturated)
        }
        return (nil, .diagnostic)
    }

    static func decode(_ inner: [UInt8]) -> V18Sample? {
        guard inner.count >= minReadable, inner[0] == 0x2F, inner[1] == version else {
            return nil
        }
        guard let header = header(of: inner) else { return nil }

        let hrRaw = Int(inner[14])
        let hr = (minHR...maxHR).contains(hrRaw) ? hrRaw : 0

        var rr: [Int] = []
        let declared = Int(inner[15])
        var paddingValid = true
        var invalidSlotMask = 0
        // Only the declared RR slots are beats. Unused trailing bytes are not
        // independently verified as zero padding on every firmware revision.
        // Frame checksums are validated by Gen5Frame before this decoder runs;
        // do not discard valid declared beats because of opaque unused bytes.
        if declared <= maxRRCount {
            for index in 0..<declared {
                if let value = i16(inner, 16 + 2 * index),
                   (minRRMS...maxRRMS).contains(value) {
                    rr.append(value)
                } else {
                    invalidSlotMask |= (1 << index)
                }
            }
            let unusedStart = 16 + 2 * declared
            for offset in unusedStart..<24 {
                if offset < inner.count && inner[offset] != 0 {
                    paddingValid = false
                    break
                }
            }
        } else {
            paddingValid = false
        }

        var dyn = f32(inner, 33)
        if let value = dyn, !(0...fullScaleG).contains(value) {
            dyn = nil
        }

        let axes = (f32(inner, 37), f32(inner, 41), f32(inner, 45))
        var gravity: (Double, Double, Double)?
        if let x = axes.0, let y = axes.1, let z = axes.2,
           abs(x) <= fullScaleG, abs(y) <= fullScaleG, abs(z) <= fullScaleG {
            gravity = (round4(x), round4(y), round4(z))
        }

        let sleepByte = inner.count > 73 ? Int(inner[73]) : nil
        // inner[74] is frame byte 82 (8-byte Format-1 header + 74).
        let spo2Raw = inner.count > 74 ? Int(inner[74]) : nil
        let spo2 = spo2Candidate(raw: spo2Raw)
        // Byte 35 is exponent/mantissa byte 2 of f32 dynamicAccelG at inner[33..<37]
        // (134,016/775,385 false positives on real captures); never emit as respiration.
        let nativeResp: Int? = nil

        return V18Sample(
            header: header,
            heartRate: hr,
            rrIntervalsMS: rr,
            dynamicAccelG: dyn.map { round4($0) },
            gravityXG: gravity?.0,
            gravityYG: gravity?.1,
            gravityZG: gravity?.2,
            stepCounter: u16(inner, 49),
            stepCadence: inner.count > 51 ? Int(inner[51]) : nil,
            activityClass: inner.count > 55 ? Int(inner[55]) : nil,
            skinTempC: temp(inner, 65, scale: 100.0),
            tempAux1C: temp(inner, 61, scale: 10.0),
            tempAux2C: temp(inner, 63, scale: 10.0),
            sleepStateByte: sleepByte,
            sleepState: sleepByte.map { ($0 >> 4) & 0x03 },
            cardiacFlags: inner.count > 25 ? Int(inner[25]) : nil,
            hrQualityFlags: inner.count > 28 ? Int(inner[28]) : nil,
            spo2CandidateRaw: spo2Raw,
            spo2CandidatePct: spo2.pct,
            spo2CandidateKind: spo2.kind,
            signalQualityLogVariance: f32(inner, 105).map { round4($0) },
            psnrB: signedByte(inner, 100),
            psnrA: signedByte(inner, 101),
            rrPaddingValid: paddingValid,
            rrDeclaredCount: declared,
            rrInvalidSlotMask: declared <= maxRRCount ? invalidSlotMask : nil,
            nativeRespRateRPM: nativeResp,
            heartRateAlt: inner.count > 29 ? Int(inner[29]) : nil,
            statusWord: u16(inner, 67),
            statusWord1: u16(inner, 69),
            statusWord2: u16(inner, 71),
            auxiliaryDiagnostics: V18AuxiliaryDiagnostics(inner: inner)
        )
    }

    static func header(of inner: [UInt8]) -> BandRecordHeader? {
        guard inner.count >= 13, inner[0] == 0x2F else { return nil }
        guard let index = u32(inner, 3), let unix = u32(inner, 7),
              let subsec = u16(inner, 11) else { return nil }
        return BandRecordHeader(
            version: Int(inner[1]),
            flags: Int(inner[2]),
            recordIndex: index,
            unix: unix,
            subsecQ15: subsec
        )
    }

    private static func signedByte(_ bytes: [UInt8], _ offset: Int) -> Int? {
        guard bytes.indices.contains(offset) else { return nil }
        let raw = Int(bytes[offset])
        return raw >= 128 ? raw - 256 : raw
    }

    // MARK: - Little-endian readers

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> Int? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        return Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
    }

    private static func i16(_ bytes: [UInt8], _ offset: Int) -> Int? {
        guard let raw = u16(bytes, offset) else { return nil }
        return raw >= 0x8000 ? raw - 0x1_0000 : raw
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    static func f32(_ bytes: [UInt8], _ offset: Int) -> Double? {
        guard let raw = u32(bytes, offset) else { return nil }
        let value = Float(bitPattern: raw)
        guard value.isFinite else { return nil }
        return Double(value)
    }

    private static func temp(_ bytes: [UInt8], _ offset: Int, scale: Double) -> Double? {
        guard let raw = i16(bytes, offset) else { return nil }
        // A disconnected or unavailable thermistor can emit an integer sentinel.
        // Never let it masquerade as cold skin and trigger a false off-wrist state.
        // These are broad sensor-validity bounds, NOT a calibrated body-temperature range.
        guard raw != Int16.min, raw != Int16.max, raw != 0 else { return nil }
        let celsius = Double(raw) / scale
        guard celsius.isFinite, (-20.0...80.0).contains(celsius) else { return nil }
        return round2(celsius)
    }

    static func round4(_ value: Double) -> Double {
        (value * 10_000.0).rounded() / 10_000.0
    }

    private static func round2(_ value: Double) -> Double {
        (value * 100.0).rounded() / 100.0
    }

    private static func round(_ value: Double, _ digits: Int) -> Double {
        let scale: Double
        switch digits {
        case 1: scale = 10.0
        case 2: scale = 100.0
        case 3: scale = 1_000.0
        case 4: scale = 10_000.0
        default: scale = pow(10.0, Double(digits))
        }
        return (value * scale).rounded() / scale
    }
}


/// Research-only decoder for OpenWHOOP's historical optical k=21 array layout.
/// Input is the unwrapped 1244-byte optical record body, NOT the BLE frame.
/// This does not identify a red wavelength or calculate calibrated SpO2.
struct HistoricalOpticalK21: Equatable {
    let green: [[Int16]]
    let infrared: [[Int16]]
}

/// Optical signal diagnostics only. These raw ADC counts cannot be converted
/// into calibrated SpO2 without verified wavelength mapping and calibration.
enum OpticalSignalValidity: Equatable {
    case missing, flatline, clipped, variable
}

extension HistoricalOpticalK21 {
    var signalValidity: OpticalSignalValidity {
        let channels = green + infrared
        guard channels.count == 6, channels.allSatisfy({ $0.count == 100 }) else { return .missing }
        // Signed ADC rails are not valid oxygen saturation measurements.
        if channels.contains(where: { $0.contains(Int16.min) || $0.contains(Int16.max) }) {
            return .clipped
        }
        if channels.allSatisfy({ channel in
            guard let first = channel.first else { return true }
            return channel.allSatisfy { $0 == first }
        }) { return .flatline }
        return .variable
    }
}

enum HistoricalOpticalK21Decoder {
    static let expectedBodyBytes = 1244
    static let samplesPerChannel = 100
    private static let greenOffsets = [20, 220, 420]
    private static let infraredOffsets = [632, 832, 1032]

    static func decode(body: [UInt8]) -> HistoricalOpticalK21? {
        guard body.count == expectedBodyBytes else { return nil }
        func channel(at offset: Int) -> [Int16]? {
            guard offset >= 0, offset + samplesPerChannel * 2 <= body.count else { return nil }
            return (0..<samplesPerChannel).map { index in
                let position = offset + index * 2
                let bits = UInt16(body[position]) | (UInt16(body[position + 1]) << 8)
                return Int16(bitPattern: bits)
            }
        }
        let green = greenOffsets.compactMap { channel(at: $0) }
        let infrared = infraredOffsets.compactMap { channel(at: $0) }
        guard green.count == 3, infrared.count == 3 else { return nil }
        return HistoricalOpticalK21(green: green, infrared: infrared)
    }
}
