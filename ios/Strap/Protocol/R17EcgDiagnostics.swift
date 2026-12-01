import Foundation

/// Research-only R17 (filtered ECG / "Labrador") diagnostics.
///
/// Adds OpenStrap-verified field names (protocol/lib/src/labrador.dart, checked
/// on a WHOOP MG fw 50.41.1.0) as non-destructive aliases over the raw bytes
/// already stored in `NativeECGStatus`, plus an *independent* successive-
/// difference statistic over the ECG samples. Nothing here is promoted to
/// production HRV, RHR or Recovery, and no value is a validated WHOOP HRV
/// measurement. The native `variabilityRaw` unit is unresolved.
extension NativeECGStatus {
    /// inner[13] signal quality.
    var quality: Int { Int(qualityCode) }
    /// inner[14] S2-state / presence flags.
    var flags: Int { Int(stateBits) }
    /// inner[15] HeartKey result code.
    var result: Int { Int(classifierCode) }
    /// inner[16] S2 state (2 = terminal).
    var s2State: Int { Int(classifierState) }
    /// inner[17] progress (100 = terminal, 255 = invalid/abort).
    var progress: Int { Int(progressRaw) }
    /// inner[18] unreadable-reason mask.
    var unreadable: Int { Int(flagsRaw) }
    /// inner[19] average (final/stored) HR.
    var averageHR: Int { Int(hrRelatedRaw) }
    /// inner[20] live (current) HR.
    var liveHR: Int { Int(additionalHRRaw) }

    /// inner[14] bit 3 — electrode contact, debounced by the band.
    var presence: Bool { (stateBits & 0x08) != 0 }
    /// Reading complete.
    var isTerminal: Bool { progressRaw == 100 || classifierState == 2 }
    /// Progress completion is not itself proof of a valid rhythm verdict.
    /// Keep this separate from isTerminal so future session controllers cannot
    /// accidentally treat a progress-only packet as a diagnostic result.
    var hasCompletedProgress: Bool { progressRaw == 100 }
    /// Conservative classification gate: terminal classifier state, a
    /// nonzero/non-sentinel result code, and no explicit unreadable flags.
    /// Result-code semantics remain firmware-dependent; research-only.
    var hasCandidateRhythmVerdict: Bool {
        classifierState == 2 && classifierCode != 0 && classifierCode != 0xFF
            && flagsRaw == 0 && progressRaw != 255
    }
    /// Reading invalid or aborted.
    var isInvalid: Bool { progressRaw == 255 }

    /// Named unreadable reasons in bit order; unknown high bits are reported
    /// verbatim rather than given a meaning.
    var unreadableReasons: [String] {
        var reasons: [String] = []
        if flagsRaw & 0x01 != 0 { reasons.append("low_amplitude") }
        if flagsRaw & 0x02 != 0 { reasons.append("significant_noise") }
        if flagsRaw & 0x04 != 0 { reasons.append("unstable_signal") }
        if flagsRaw & 0x08 != 0 { reasons.append("not_enough_data") }
        let unknown = flagsRaw & 0xF0
        if unknown != 0 { reasons.append(String(format: "unknown_bits_0x%02x", Int(unknown))) }
        return reasons
    }
}

/// Research-only comparison of `variabilityRaw` against the documented
/// "twice the RMS successive difference over 30 callback values" candidate.
/// A mismatch does NOT mean the word is wrong — the unit/window are unresolved.
struct R17VariabilityCandidate: Equatable {
    let variabilityRaw: UInt16?
    let window: Int
    let candidateValue: Double?
    let matches: Bool
    static let note = "unresolved unit; not a validated WHOOP HRV value"
}

extension MGEcgPacket {
    /// Independent RMS of successive sample differences (the OpenStrap
    /// candidate basis). This is the RMS successive difference of the raw ECG
    /// sample stream, NOT the RMSSD of R-R intervals. nil for < 2 samples.
    var rmsSuccessiveDifference: Double? {
        guard samples.count >= 2 else { return nil }
        var acc = 0.0
        for i in 1..<samples.count {
            let d = Double(samples[i]) - Double(samples[i - 1])
            acc += d * d
        }
        return (acc / Double(samples.count - 1)).squareRoot()
    }

    /// Compare `variabilityRaw` to `scale * RMS successive difference` over the
    /// last `window` samples. Research-only; never a production HRV value.
    func variabilityCandidate(window: Int = 30, scale: Double = 2.0) -> R17VariabilityCandidate {
        let raw = status?.variabilityRaw
        // The documented comparison needs a complete requested window;
        // a short packet is not evidence of a matching callback statistic.
        guard window >= 2, scale.isFinite, scale > 0 else {
            return R17VariabilityCandidate(variabilityRaw: raw, window: 0,
                                           candidateValue: nil, matches: false)
        }
        let tail = Array(samples.suffix(window))
        guard raw != nil, tail.count == window else {
            return R17VariabilityCandidate(variabilityRaw: raw, window: tail.count,
                                           candidateValue: nil, matches: false)
        }
        var acc = 0.0
        for i in 1..<tail.count {
            let d = Double(tail[i]) - Double(tail[i - 1])
            acc += d * d
        }
        let rsd = (acc / Double(tail.count - 1)).squareRoot()
        let candidate = scale * rsd
        return R17VariabilityCandidate(variabilityRaw: raw, window: tail.count,
                                       candidateValue: candidate,
                                       matches: candidate.rounded() == Double(raw!))
    }
}