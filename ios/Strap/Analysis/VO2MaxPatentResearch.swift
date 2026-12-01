import Foundation

/// Research-only reconstruction of the PUBLIC mode-selection framework in
/// US20260263002A1. This does NOT recreate WHOOP's trained regressions.
/// The caller must supply independently computed candidate estimates.
enum VO2MaxPatentResearch {
    enum Mode: String, Equatable {
        case insufficientData
        case passive
        case gpsAugmented
        case passivePlusGPS
        case labCalibrated
    }

    struct Candidate: Equatable {
        let value: Double
        let mode: Mode
        /// Indicates a candidate supplied by an independent, non-WHOOP model.
        let provenance: String
    }

    struct Inputs {
        let recoveriesInLast21Days: Int
        let passiveEstimate: Double?
        let gpsEstimate: Double?
        let gpsRunAgeDays: Int?
        let gpsRunDurationMinutes: Double?
        /// Most recent offset measured when BOTH estimators were available.
        let lastPairedGPSMinusPassive: Double?
        /// Actual laboratory gas-exchange measurement supplied by the user.
        let labMeasuredVO2Max: Double?
        /// Passive estimate made at the same time as the lab measurement.
        let passiveAtLabMeasurement: Double?
    }

    private static func valid(_ value: Double?) -> Double? {
        guard let value, value.isFinite, (10...100).contains(value) else { return nil }
        return value
    }

    static func estimate(_ input: Inputs) -> Candidate? {
        // Eligibility follows WHOOP's published product guidance. The patent
        // describes options and examples, not immutable proprietary code.
        guard (14...21).contains(input.recoveriesInLast21Days),
              let passive = valid(input.passiveEstimate) else { return nil }

        // A direct lab observation is an observation, not a model prediction.
        // Its date/quality must be checked by the caller.
        if let lab = valid(input.labMeasuredVO2Max) {
            if let paired = valid(input.passiveAtLabMeasurement) {
                let adjusted = passive + (lab - paired)
                if let adjusted = valid(adjusted) {
                    return Candidate(value: adjusted, mode: .labCalibrated,
                                     provenance: "lab-offset research candidate")
                }
            }
            return Candidate(value: lab, mode: .labCalibrated,
                             provenance: "direct laboratory observation")
        }

        if let age = input.gpsRunAgeDays, (0...90).contains(age),
           let duration = input.gpsRunDurationMinutes, duration.isFinite, duration >= 15,
           let active = valid(input.gpsEstimate) {
            return Candidate(value: active, mode: .gpsAugmented,
                             provenance: "independent GPS/HR estimator")
        }

        if let offset = input.lastPairedGPSMinusPassive, offset.isFinite,
           let adjusted = valid(passive + offset) {
            return Candidate(value: adjusted, mode: .passivePlusGPS,
                             provenance: "last paired GPS minus passive offset")
        }

        return Candidate(value: passive, mode: .passive,
                         provenance: "independent passive estimator")
    }
}
