import Foundation

/// Non-gating shadow provenance summary for resting RR/HRV windows.
///
/// Mirrors `whoop/accuracy/hrv_rr_quality_audit.py`. Never filters, alters,
/// or replaces STRAP's protected HRV/RMSSD scoring algorithms.
/// Caveat: without clinical ECG, `inner[25].bit0` flags PPG IBI clamping or
/// spread, NOT proof that an interval cannot be a true ectopic beat.
struct HRVQualityProvenance: Equatable {
    static let sqCalibratedMax = -5.2
    static let jumpMSThreshold = 250.0

    let totalPairs: Int
    let b0FlaggedPairs: Int
    let ultraCleanB0ClearPairs: Int
    let jumpGT250MSPairs: Int
    let b0JumpGT250MSPairs: Int
    let rawRMSSDMS: Double?
    let trimmedLE250RMSSDMS: Double?

    var b0PairShare: Double? {
        totalPairs == 0 ? nil : Double(b0FlaggedPairs) / Double(totalPairs)
    }

    var b0JumpShare: Double? {
        jumpGT250MSPairs == 0 ? nil : Double(b0JumpGT250MSPairs) / Double(jumpGT250MSPairs)
    }

    static func audit(_ samples: [V18Sample]) -> HRVQualityProvenance {
        let ordered = samples.sorted { $0.unix < $1.unix }
        var totalPairs = 0
        var b0FlaggedPairs = 0
        var ultraCleanB0ClearPairs = 0
        var jumpGT250 = 0
        var b0JumpGT250 = 0
        var sqSumAll = 0.0
        var sqSumTrim = 0.0
        var nTrim = 0

        var prevUnix: Int? = nil
        var prevRR: Double? = nil
        var prevB0 = false
        var prevUC0 = false

        func record(delta: Double, flaggedB0: Bool, cleanUC0: Bool) {
            totalPairs += 1
            sqSumAll += delta * delta
            if flaggedB0 { b0FlaggedPairs += 1 }
            if cleanUC0 { ultraCleanB0ClearPairs += 1 }
            if delta > jumpMSThreshold {
                jumpGT250 += 1
                if flaggedB0 { b0JumpGT250 += 1 }
            } else {
                sqSumTrim += delta * delta
                nTrim += 1
            }
        }

        for row in ordered {
            let rrs = row.rrIntervalsMS.filter { (300...2000).contains($0) }.map(Double.init)
            guard let first = rrs.first, let last = rrs.last else {
                prevUnix = nil
                prevRR = nil
                continue
            }
            let cfKnown = row.cardiacFlags != nil
            let cf = (row.cardiacFlags ?? 0) & 0xFF
            let b0 = (cf & 0x01) != 0
            let b5 = (cf & 0x20) != 0
            let sq = row.signalQualityLogVariance.flatMap { $0.isFinite ? $0 : nil }
            let uc0 = cfKnown && (sq.map { $0 <= sqCalibratedMax } == true) && !b5 && !b0

            if let pu = prevUnix, pu == row.unix - 1, let pr = prevRR {
                record(delta: abs(first - pr), flaggedB0: b0 || prevB0, cleanUC0: uc0 && prevUC0)
            }
            for k in 1..<rrs.count {
                record(delta: abs(rrs[k] - rrs[k - 1]), flaggedB0: b0, cleanUC0: uc0)
            }
            prevUnix = row.unix
            prevRR = last
            prevB0 = b0
            prevUC0 = uc0
        }

        return HRVQualityProvenance(
            totalPairs: totalPairs,
            b0FlaggedPairs: b0FlaggedPairs,
            ultraCleanB0ClearPairs: ultraCleanB0ClearPairs,
            jumpGT250MSPairs: jumpGT250,
            b0JumpGT250MSPairs: b0JumpGT250,
            rawRMSSDMS: totalPairs > 0 ? (sqSumAll / Double(totalPairs)).squareRoot() : nil,
            trimmedLE250RMSSDMS: nTrim > 0 ? (sqSumTrim / Double(nTrim)).squareRoot() : nil
        )
    }
}
