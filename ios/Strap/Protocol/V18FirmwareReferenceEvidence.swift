import Foundation

/// Passive observations compared with the statically verified 50.41.1.0 writer.
/// The connected band's firmware may differ. Neither an oxygen code nor these
/// comparisons establish validity, freshness, a sleep stage, or calibration.
/// Keep all existing physiological scoring and frame acceptance unchanged.
struct V18FirmwareReferenceEvidence: Equatable, Codable {
    static let referenceFirmware = "50.41.1.0"

    private(set) var frames = 0
    private(set) var sleepStateWordMatches = 0
    private(set) var contactWordMatches = 0
    private(set) var oxygenZero = 0
    private(set) var oxygen98EstimateOrFallback = 0
    private(set) var oxygen98WithEitherOpticalByteZero = 0
    private(set) var oxygen98WithEitherPSNRUnavailable = 0
    private(set) var oxygenOtherEstimateCodes = 0
    private(set) var oxygenBelowRangeCode = 0
    private(set) var oxygenAboveRangeCode = 0
    private(set) var oxygenDiagnosticFlagCodes = 0
    private(set) var oxygenDiagnosticBit7 = 0
    private(set) var oxygenOpaqueCodes = 0

    /// Optional for diagnostics exported before this comparison was added.
    /// The denominator covers only observations made by this version.
    struct ZeroFillEvidence: Equatable, Codable {
        private static let offsets = Array(75...95) + [102, 103, 104, 109, 110, 111]
        private(set) var frames = 0
        private(set) var framesWithConflicts = 0
        private(set) var nonzeroCountsByOffset: [Int: Int] = [:]

        mutating func observe(_ inner: [UInt8]) {
            frames += 1
            var conflict = false
            for offset in Self.offsets where inner[offset] != 0 {
                nonzeroCountsByOffset[offset, default: 0] += 1
                conflict = true
            }
            if conflict { framesWithConflicts += 1 }
        }
    }

    private(set) var zeroFill: ZeroFillEvidence? = nil

    /// Reference 50.41.1.0 strap-fit classifier output, not a sleep stage
    /// or a calibrated fit score. A different firmware can disagree.
    struct StrapFitEvidence: Equatable, Codable {
        private(set) var frames = 0
        private(set) var countsByCode: [Int: Int] = [:]
        private(set) var code2WithStatusBit11 = 0
        private(set) var code2WithoutStatusBit11 = 0
        private(set) var otherCodeWithStatusBit11 = 0

        mutating func observe(_ inner: [UInt8]) {
            frames += 1
            let code = Int((inner[73] >> 2) & 3)
            let bit11 = inner[25] & 0x08 != 0
            countsByCode[code, default: 0] += 1
            if code == 2 {
                if bit11 { code2WithStatusBit11 += 1 }
                else { code2WithoutStatusBit11 += 1 }
            } else if bit11 {
                otherCodeWithStatusBit11 += 1
            }
        }
    }

    // Independent denominator for older exports, and no acceptance gate.
    private(set) var strapFit: StrapFitEvidence? = nil

    mutating func observe(_ inner: [UInt8]) {
        guard inner.count == 112, inner[0] == 0x2F, inner[1] == 18 else { return }
        frames += 1
        if zeroFill == nil { zeroFill = ZeroFillEvidence() }
        zeroFill?.observe(inner)
        if strapFit == nil { strapFit = StrapFitEvidence() }
        strapFit?.observe(inner)
        if (inner[27] >> 5) & 3 == (inner[73] >> 4) & 3 {
            sleepStateWordMatches += 1
        }
        if inner[25] & 1 == inner[73] & 1 { contactWordMatches += 1 }

        let raw = inner[74]
        switch raw {
        case 0:
            oxygenZero += 1
        case 98:
            // The reference writer can emit 98 from its zero-baseline fallback.
            // These co-occurrences are not a reliable fallback detector.
            oxygen98EstimateOrFallback += 1
            if inner[98] == 0 || inner[99] == 0 { oxygen98WithEitherOpticalByteZero += 1 }
            if inner[100] == 0x80 || inner[101] == 0x80 { oxygen98WithEitherPSNRUnavailable += 1 }
        case 70...100:
            oxygenOtherEstimateCodes += 1
        case 1:
            oxygenBelowRangeCode += 1
        case 2, 3:
            oxygenAboveRangeCode += 1
        default:
            // Reference writer ORs 04/08/10/20/80. Do not label every bit-7
            // occurrence saturation or treat unknown combinations as valid.
            if raw & ~UInt8(0xBC) == 0 {
                oxygenDiagnosticFlagCodes += 1
                if raw & 0x80 != 0 { oxygenDiagnosticBit7 += 1 }
            } else {
                oxygenOpaqueCodes += 1
            }
        }
    }
}
