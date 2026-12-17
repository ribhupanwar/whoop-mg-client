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

    /// Exact bit slices and shapes from the reference sensor-word producer.
    /// The 0x0c00 pattern is emitted by its disabled path, but is not proof
    /// of disabled hardware on a captured frame. Upper bits remain raw flags.
    struct SensorWordEvidence: Equatable, Codable {
        struct Group: Equatable, Codable {
            private(set) var selectorMatches = 0
            private(set) var referencePrefixMatches = 0
            private(set) var disabledPathPatternFrames = 0
            private(set) var upperNibbleNonzeroFrames = 0
            private(set) var bits4To5Counts: [Int: Int] = [:]
            private(set) var bits6To7Counts: [Int: Int] = [:]
            private(set) var bits8To11Counts: [Int: Int] = [:]
            private(set) var bits12To15Counts: [Int: Int] = [:]

            mutating func observe(_ word: UInt16, expectedGroup: Int) {
                let prefix = Int(word & 0x0f)
                if Int(word & 3) == expectedGroup { selectorMatches += 1 }
                if prefix == expectedGroup || (expectedGroup == 2 && prefix == 6) {
                    referencePrefixMatches += 1
                }
                if word & 0xfff0 == 0x0c00 { disabledPathPatternFrames += 1 }
                if word & 0xf000 != 0 { upperNibbleNonzeroFrames += 1 }
                bits4To5Counts[Int((word >> 4) & 3), default: 0] += 1
                bits6To7Counts[Int((word >> 6) & 3), default: 0] += 1
                bits8To11Counts[Int((word >> 8) & 15), default: 0] += 1
                bits12To15Counts[Int(word >> 12), default: 0] += 1
            }
        }

        private(set) var frames = 0
        private(set) var group0 = Group()
        private(set) var group1 = Group()
        private(set) var group2 = Group()

        mutating func observe(_ inner: [UInt8]) {
            guard inner.count == 112, inner[0] == 0x2f, inner[1] == 18 else { return }
            func word(_ offset: Int) -> UInt16 {
                UInt16(inner[offset]) | (UInt16(inner[offset + 1]) << 8)
            }
            frames += 1
            group0.observe(word(67), expectedGroup: 0)
            group1.observe(word(69), expectedGroup: 1)
            group2.observe(word(71), expectedGroup: 2)
        }
    }

    /// Quantized signal-classifier output (reference byte 32), not a
    /// calibrated probability. The reference model compares against 240
    /// only on a specific internal path; never gate HR or RR on this byte.
    struct ClassifierEvidence: Equatable, Codable {
        struct Group: Equatable, Codable {
            private(set) var frames = 0
            private(set) var framesWithDeclaredRRInRange = 0
            private(set) var framesWithBothPSNRAvailable = 0
            private(set) var framesWithNonzeroHR = 0

            mutating func observe(_ inner: [UInt8]) {
                frames += 1
                let count = Int(inner[15])
                if (1...4).contains(count) {
                    for index in 0..<count {
                        let offset = 16 + index * 2
                        let raw = UInt16(inner[offset]) | (UInt16(inner[offset + 1]) << 8)
                        if (200...3000).contains(Int(raw)) {
                            framesWithDeclaredRRInRange += 1
                            break
                        }
                    }
                }
                if inner[100] != 0x80 && inner[101] != 0x80 { framesWithBothPSNRAvailable += 1 }
                if inner[14] != 0 { framesWithNonzeroHR += 1 }
            }
        }

        private(set) var countsByCode: [Int: Int] = [:]
        private(set) var below240 = Group()
        private(set) var atLeast240 = Group()
        var frames: Int { below240.frames + atLeast240.frames }

        mutating func observe(_ inner: [UInt8]) {
            guard inner.count == 112, inner[0] == 0x2f, inner[1] == 18 else { return }
            let code = Int(inner[32])
            countsByCode[code, default: 0] += 1
            if code < 240 { below240.observe(inner) }
            else { atLeast240.observe(inner) }
        }
    }

    // Optional, preserving legacy exports and an independent denominator.
    private(set) var classifier: ClassifierEvidence? = nil

    /// The pinned reference writer has two paths for inner[28...31].
    /// Bit 7 is not a validity or source discriminator when set. Never interpret
    /// bytes 30/31 as an RR interval or a qualified respiration measurement.
    struct CardiacCandidateEvidence: Equatable, Codable {
        struct Group: Equatable, Codable {
            private(set) var frames = 0
            private(set) var primaryAndCandidateNonzero = 0
            private(set) var candidateEqualsPrimary = 0
            private(set) var candidateDiffersFromPrimary = 0
            private(set) var byte30Nonzero = 0
            private(set) var byte31Nonzero = 0

            mutating func observe(_ inner: [UInt8]) {
                frames += 1
                if inner[14] != 0 && inner[29] != 0 {
                    primaryAndCandidateNonzero += 1
                    if inner[14] == inner[29] { candidateEqualsPrimary += 1 }
                    else { candidateDiffersFromPrimary += 1 }
                }
                if inner[30] != 0 { byte30Nonzero += 1 }
                if inner[31] != 0 { byte31Nonzero += 1 }
            }
        }

        private(set) var bit7Clear = Group()
        private(set) var bit7Set = Group()
        var frames: Int { bit7Clear.frames + bit7Set.frames }

        mutating func observe(_ inner: [UInt8]) {
            guard inner.count == 112, inner[0] == 0x2f, inner[1] == 18 else { return }
            if inner[28] & 0x80 == 0 { bit7Clear.observe(inner) }
            else { bit7Set.observe(inner) }
        }
    }

    // Independent denominator; older exports have no candidate-slot evidence.
    private(set) var cardiacCandidates: CardiacCandidateEvidence? = nil

    /// One reference writer multiplexes diagnostic data into bits 24...27
    /// and optionally 16...23 of the first cardiac word. Bit 31 is set at
    /// the start of that path, but a raw set bit does not prove a stream start.
    /// Sampled frames cannot reconstruct a continuous diagnostic stream.
    struct CardiacSidebandEvidence: Equatable, Codable {
        struct Group: Equatable, Codable {
            private(set) var frames = 0
            private(set) var nibbleCounts: [Int: Int] = [:]
            private(set) var byte26Nonzero = 0
            private(set) var bit12Set = 0

            mutating func observe(_ inner: [UInt8]) {
                frames += 1
                nibbleCounts[Int(inner[27] & 0x0f), default: 0] += 1
                if inner[26] != 0 { byte26Nonzero += 1 }
                if inner[27] & 0x10 != 0 { bit12Set += 1 }
            }
        }

        private(set) var bit15Clear = Group()
        private(set) var bit15Set = Group()
        var frames: Int { bit15Clear.frames + bit15Set.frames }

        mutating func observe(_ inner: [UInt8]) {
            guard inner.count == 112, inner[0] == 0x2f, inner[1] == 18 else { return }
            if inner[27] & 0x80 == 0 { bit15Clear.observe(inner) }
            else { bit15Set.observe(inner) }
        }
    }

    private(set) var cardiacSideband: CardiacSidebandEvidence? = nil

    // The reference writer copies bit 6 before a later conditional set.
    // This optional census has an independent denominator for legacy exports.
    private(set) var cardiacBit6: V18ReferenceCardiacBit6Evidence? = nil

    // Own denominator: older diagnostic exports did not collect this evidence.
    private(set) var sensorWords: SensorWordEvidence? = nil

    // Independent denominator for older exports, and no acceptance gate.
    private(set) var strapFit: StrapFitEvidence? = nil

    mutating func observe(_ inner: [UInt8]) {
        guard inner.count == 112, inner[0] == 0x2F, inner[1] == 18 else { return }
        frames += 1
        if zeroFill == nil { zeroFill = ZeroFillEvidence() }
        zeroFill?.observe(inner)
        if strapFit == nil { strapFit = StrapFitEvidence() }
        strapFit?.observe(inner)
        if sensorWords == nil { sensorWords = SensorWordEvidence() }
        sensorWords?.observe(inner)
        if cardiacCandidates == nil { cardiacCandidates = CardiacCandidateEvidence() }
        cardiacCandidates?.observe(inner)
        if cardiacSideband == nil { cardiacSideband = CardiacSidebandEvidence() }
        cardiacSideband?.observe(inner)
        if cardiacBit6 == nil { cardiacBit6 = V18ReferenceCardiacBit6Evidence() }
        cardiacBit6?.observe(inner)
        if classifier == nil { classifier = ClassifierEvidence() }
        classifier?.observe(inner)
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
