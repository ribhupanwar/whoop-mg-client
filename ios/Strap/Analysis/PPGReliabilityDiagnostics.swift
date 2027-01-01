import Foundation

/// Non-gating diagnostic reliability tier combining R18 `signalQualityLogVariance`
/// (PDAF log-variance) with `inner[25]` bit 5 (`cardiacFlags & 0x20`).
///
/// Mirrors `whoop/accuracy/ppg_reliability.py`. Validated on strict chronological
/// 50/50 holdout (n = 207,330) against the separate Type-40 `live_rr_record` stream
/// (NOT clinical ECG). Never gates or modifies physiological scoring.
enum PPGReliabilityDiagnostics {
    static let sqCalibratedMax = -5.2
    static let sqExpandedMax = -3.5
    static let bit4Ch1SpectralRatioLow = 0x10
    static let bit5Ch2SpectralRatioLow = 0x20
    static let bit6MultimodalGT5Peaks = 0x40

    enum Tier: String, Equatable, Codable {
        case ultraClean = "ultra_clean"
        case cleanExpanded = "clean_expanded"
        case degradedB5 = "degraded_b5"
        case poorSQ = "poor_sq"
        case unavailable = "unavailable"
    }

    struct Assessment: Equatable, Codable {
        let tier: Tier
        let ch2SpectralRatioLow: Bool?
        let multimodalGT5Peaks: Bool?
        let ch1SpectralRatioLow: Bool?
    }

    static func classify(
        signalQualityLogVariance sq: Double?,
        cardiacFlags: Int?
    ) -> Assessment {
        guard let cardiacFlags else {
            return Assessment(
                tier: .unavailable,
                ch2SpectralRatioLow: nil,
                multimodalGT5Peaks: nil,
                ch1SpectralRatioLow: nil
            )
        }
        let cf = cardiacFlags & 0xFF
        let b4 = (cf & bit4Ch1SpectralRatioLow) != 0
        let b5 = (cf & bit5Ch2SpectralRatioLow) != 0
        let b6 = (cf & bit6MultimodalGT5Peaks) != 0

        guard let sq, sq.isFinite else {
            return Assessment(
                tier: .unavailable,
                ch2SpectralRatioLow: b5,
                multimodalGT5Peaks: b6,
                ch1SpectralRatioLow: b4
            )
        }

        let tier: Tier
        if sq <= sqCalibratedMax {
            tier = b5 ? .cleanExpanded : .ultraClean
        } else if sq <= sqExpandedMax {
            tier = b5 ? .degradedB5 : .cleanExpanded
        } else {
            tier = .poorSQ
        }
        return Assessment(
            tier: tier,
            ch2SpectralRatioLow: b5,
            multimodalGT5Peaks: b6,
            ch1SpectralRatioLow: b4
        )
    }
}
