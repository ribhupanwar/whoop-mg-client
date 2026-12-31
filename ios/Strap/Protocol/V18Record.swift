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

/// Reference-derived optical status. Preserve the raw word; the writer packs
/// two independent 2-bit groups at 4...5 and 6...7, not one 4-bit index.
struct V18OpticalStatusWord: Equatable {
    let raw: UInt16

    init?(_ value: Int?) {
        guard let value, let word = UInt16(exactly: value) else { return nil }
        raw = word
    }

    var channelIndex: Int { Int(raw & 3) }
    var auxiliaryBitsRaw: Int { Int((raw >> 2) & 3) }
    // Retain the legacy combined view for callers and archived diagnostics.
    var agcOffsetIndexRaw: Int { Int((raw >> 4) & 15) }
    var writerBits4To5Raw: Int { Int((raw >> 4) & 3) }
    var writerBits6To7Raw: Int { Int((raw >> 6) & 3) }
    var ledCurrentIndexRaw: Int { Int((raw >> 8) & 15) }
    var saturationBitsRaw: Int { Int((raw >> 12) & 15) }

    /// The writer's non-reporting branch returns 0x0C00 | channel, with
    /// optional bit 2 for channel 2. An active word could share those bits;
    /// this pattern alone cannot prove either activity or absence.
    var writerNonReportingPatternCompatible: Bool {
        guard channelIndex <= 2 else { return false }
        return raw == (0x0C00 | UInt16(channelIndex)) || raw == 0x0C06
    }

    /// Preserve positive reference flags. A negative requires all three
    /// channel identities and no ambiguous non-reporting-compatible word.
    static func saturationAssessment(_ words: [Self?]) -> Bool? {
        let qualified = words.enumerated().compactMap { index, word -> Self? in
            guard let word, word.channelIndex == index, index < 3 else { return nil }
            return word
        }
        if qualified.contains(where: { $0.saturationBitsRaw != 0 }) { return true }
        guard words.count == 3, qualified.count == 3,
              !qualified.contains(where: { $0.writerNonReportingPatternCompatible }) else { return nil }
        return false
    }
}

/// Inverse bounds for finite source values of the pinned writer's unsigned
/// optical quantizer: truncate(clamp(source * 8, 0, 255)). Endpoints are
/// censored; the source's physical units and calibration remain unverified.
struct V18OpticalMeanQuantization: Equatable {
    let rawCode: UInt8

    init?(_ value: Int?) {
        guard let value, let code = UInt8(exactly: value) else { return nil }
        rawCode = code
    }

    var sourceLowerInclusive: Double? { rawCode == 0 ? nil : Double(rawCode) / 8 }
    var sourceUpperExclusive: Double? { rawCode == 255 ? nil : Double(Int(rawCode) + 1) / 8 }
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
    // These are raw views, not proof of a diagnostic stream or its beginning.
    // The reference writer uses the nibble and may overwrite byte 26.
    var cardiacWordNibbleRaw: Int? { rawByte(at: 27).map { $0 & 0x0F } }
    var cardiacWordBit12Raw: Int? { rawByte(at: 27).map { ($0 >> 4) & 1 } }
    var cardiacWordByte26Raw: Int? { rawByte(at: 26) }
    var cardiacByte24Bit6Raw: Int? { rawByte(at: 24).map { ($0 >> 6) & 1 } }
    // The producer writes bytes 28...31 from an auxiliary status word.
    // The old name is a compatibility alias, not an RR interval.
    var packedAuxiliaryStatusWordRaw: Int? { word(at: 30) }
    var packedRRRaw: Int? { packedAuxiliaryStatusWordRaw }
    var cardiacCandidateSlot0Raw: Int? { rawByte(at: 30) }
    var cardiacCandidateSlot1Raw: Int? { rawByte(at: 31) }
    var cardiacStatusRaw: Int? { rawByte(at: 32) }
    var alternateStepCounterRaw: Int? { word(at: 53) }
    var stepOverrideRaw: Int? { rawByte(at: 56) }
    // Writer 0x4f34c..0x4f49e selects the two step sources and writes
    // exactly 0x10 for override, 0 for normal. Keep other codes unknown.
    var stepOverrideCandidate: Bool? {
        switch stepOverrideRaw {
        case 0: return false
        case 0x10: return true
        default: return nil
        }
    }
    var photodiodeMeanBRaw: Int? { rawByte(at: 98) }
    var photodiodeMeanARaw: Int? { rawByte(at: 99) }
    var writerMeanBQuantization: V18OpticalMeanQuantization? { V18OpticalMeanQuantization(photodiodeMeanBRaw) }
    var writerMeanAQuantization: V18OpticalMeanQuantization? { V18OpticalMeanQuantization(photodiodeMeanARaw) }

    /// Firmware 0x000ae404 -> 0x000b4074 -> 0x000a8b24 optical motion-harmonic FFT bin
    /// (250x 25 Hz -> 2048-pt RFFT, clamped uint8 [0, 255]; 0.732421875 cpm/bin).
    var spectralPeakBinRaw: Int? { rawByte(at: 97) }
    var spectralPeakCPM: Double? {
        guard let bin = spectralPeakBinRaw, bin > 0 else { return nil }
        return Double(bin) * (25.0 / 2048.0) * 60.0
    }
}

enum V18StepSourceProvenance: String, Equatable, Codable {
    case hardwareEDMP
    case softwareMLP
    case unknown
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
    /// Diagnostic HR flags (inner[28]). Earlier physical capture cohort had
    /// bit 7 clear; the writer can set it in alternate status branches.
    /// Neither state independently determines RR validity.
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
    var opticalQualityRaw: Int? { auxiliaryDiagnostics?.cardiacStatusRaw }
    var spectralPeakBinRaw: Int? { auxiliaryDiagnostics?.spectralPeakBinRaw }
    var spectralPeakCPM: Double? { auxiliaryDiagnostics?.spectralPeakCPM }
    var stepSourceProvenance: V18StepSourceProvenance {
        switch auxiliaryDiagnostics?.stepOverrideCandidate {
        case true: return .softwareMLP
        case false: return .hardwareEDMP
        case nil: return .unknown
        }
    }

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

    var opticalStatusWords: [V18OpticalStatusWord?] {
        [statusWord, statusWord1, statusWord2].map { V18OpticalStatusWord($0) }
    }

    /// Positive flags remain positive. Non-reporting-compatible words,
    /// missing words and identity mismatches do not establish a negative.
    var opticalSaturated: Bool? {
        V18OpticalStatusWord.saturationAssessment(opticalStatusWords)
    }
    var strapFitStateRaw: Int? {
        guard let byte = sleepStateByte else { return nil }
        return (byte >> 2) & 0x03
    }
    /// Mirrors firmware `STRAP_FIT_DETECTOR == 2` flag (`inner[25]` bit 3, `0x08`).
    /// Confirmed 2,503,129 / 2,503,129 match on retained archive; does not assign loose/tight labels.
    var strapFitState2Flag: Bool? {
        cardiacFlags.map { ($0 & 0x08) != 0 }
    }
    /// Non-gating diagnostic views of `inner[25]` traced in Maverick 50.41.1.0.
    var ppgGateBit0Flag: Bool? { cardiacFlags.map { ($0 & 0x01) != 0 } }
    var ch1SpectralRatioLowFlag: Bool? { cardiacFlags.map { ($0 & 0x10) != 0 } }
    var ch2SpectralRatioLowFlag: Bool? { cardiacFlags.map { ($0 & 0x20) != 0 } }
    var multimodalPeaksFlag: Bool? { cardiacFlags.map { ($0 & 0x40) != 0 } }
    var fftHRDisagreementFlag: Bool? { cardiacFlags.map { ($0 & 0x80) != 0 } }
    /// Exact 1-second burst-start marker (`inner[27]` bit 7) for the 0x0af910 spectral-peak stream.
    var spectralBurstStartFlag: Bool? {
        auxiliaryDiagnostics?.rawByte(at: 27).map { ($0 & 0x80) != 0 }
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

// The superseded HistoricalOpticalK21 prototype mislabelled the R21 six-axis
// motion arrays as optical channels. Use Gen5IMUBuffer with verified framing,
// route and declared counts. No optical evidence is derived from those arrays.

extension V18Sample {
    // Reference 50.41.1.0 serializer copies two complete internal words.
    // Reconstruct from existing persisted fields; no new storage or score gates.
    // These are distinct from the older statusWord/1/2 at inner[67...72].
    private func referenceWord(_ bytes: [Int?]) -> UInt32? {
        guard bytes.count == 4 else { return nil }
        var word: UInt32 = 0
        for (index, raw) in bytes.enumerated() {
            guard let raw, (0...255).contains(raw) else { return nil }
            word |= UInt32(raw) << (index * 8)
        }
        return word
    }

    var sigprocStatusWordRaw: UInt32? {
        referenceWord([auxiliaryDiagnostics?.rawByte(at: 24), cardiacFlags,
                       auxiliaryDiagnostics?.rawByte(at: 26), auxiliaryDiagnostics?.rawByte(at: 27)])
    }
    var sigprocSecondStatusWordRaw: UInt32? {
        referenceWord([hrQualityFlags, heartRateAlt,
                       auxiliaryDiagnostics?.rawByte(at: 30), auxiliaryDiagnostics?.rawByte(at: 31)])
    }
    var sigprocSleepCodeRaw: Int? { sigprocStatusWordRaw.map { Int(($0 >> 29) & 3) } }
    var sigprocSignalByteRaw: Int? { auxiliaryDiagnostics?.rawByte(at: 97) }
    var quantizedOpticalBRaw: Int? { auxiliaryDiagnostics?.rawByte(at: 98) }
    var quantizedOpticalARaw: Int? { auxiliaryDiagnostics?.rawByte(at: 99) }

    /// Reference firmware may emit 98 as an estimate or a zero-baseline fallback.
    /// This flags ambiguity only, not an invalid sample or a verified fallback.
    var spo2Reference98Ambiguous: Bool? { spo2CandidateRaw.map { $0 == 98 } }
}
