import Foundation

/// Static producer compatibility, not a physical oxygen measurement or a
/// new admission rule. The examined writer may also return 98 without a
/// computed optical ratio; byte 74 alone cannot distinguish those paths.
struct V18OxygenWriterCensus: Equatable, Codable {
    enum Kind: String, CaseIterable {
        case missing, unavailable, numericCandidate, ambiguous98
        case rangeDiagnostic, diagnosticMask, opaque
    }

    static func classify(_ raw: Int?) -> Kind {
        guard let raw else { return .missing }
        guard (0...255).contains(raw) else { return .opaque }
        switch raw {
        case 0: return .unavailable
        case 1...3: return .rangeDiagnostic
        case 98: return .ambiguous98
        case 70...100: return .numericCandidate
        default: return raw & ~0xBC == 0 ? .diagnosticMask : .opaque
        }
    }

    /// Raw flag counts, not named sensor faults. Bit 0x04 clears 0x08 in
    /// the pinned 50.41.1.0 producer; a combined value is retained as
    /// reference-inconsistent evidence, not rejected as invalid telemetry.
    struct DiagnosticFlags: Equatable, Codable {
        private(set) var bit04 = 0
        private(set) var bit08 = 0
        private(set) var bit10 = 0
        private(set) var bit20 = 0
        private(set) var bit80 = 0
        private(set) var referenceInconsistent0408 = 0

        mutating func observe(_ raw: Int) {
            guard V18OxygenWriterCensus.classify(raw) == .diagnosticMask else { return }
            if raw & 0x04 != 0 { bit04 += 1 }
            if raw & 0x08 != 0 { bit08 += 1 }
            if raw & 0x10 != 0 { bit10 += 1 }
            if raw & 0x20 != 0 { bit20 += 1 }
            if raw & 0x80 != 0 { bit80 += 1 }
            if raw & 0x0C == 0x0C { referenceInconsistent0408 += 1 }
        }

        var diagnosticText: String {
            "Raw masks 04/08/10/20/80: \(bit04)/\(bit08)/\(bit10)/\(bit20)/\(bit80); 04+08 inconsistent with pinned writer: \(referenceInconsistent0408)."
        }
    }

    struct Observation: Equatable {
        let unix: Int
        let raw: Int?
        let wearing: Bool
    }

    private struct Slot {
        let first: Observation
        var hasWear: Bool
        var conflicting = false
    }

    private(set) var observedSeconds = 0
    private(set) var numericCandidateSeconds = 0
    private(set) var ambiguous98Seconds = 0
    private(set) var rangeDiagnosticSeconds = 0
    private(set) var diagnosticMaskSeconds = 0
    private(set) var opaqueSeconds = 0
    private(set) var unavailableSeconds = 0
    private(set) var missingSeconds = 0
    private(set) var conflictingSeconds = 0
    // nil distinguishes older saved censuses from a new zero-count census.
    private(set) var diagnosticFlags: DiagnosticFlags? = nil

    /// Count unique seconds within the caller's selected session. Exact
    /// repeats do not count twice. Conflicting raw bytes or wear states
    /// are reported separately, never selected as a convenient candidate.
    init<S: Sequence>(observations: S) where S.Element == Observation {
        var slots: [Int: Slot] = [:]
        for observation in observations {
            if var slot = slots[observation.unix] {
                slot.hasWear = slot.hasWear || observation.wearing
                slot.conflicting = slot.conflicting || slot.first != observation
                slots[observation.unix] = slot
            } else {
                slots[observation.unix] = Slot(first: observation, hasWear: observation.wearing)
            }
        }
        var flags = DiagnosticFlags()
        for slot in slots.values where slot.hasWear {
            observedSeconds += 1
            if slot.conflicting {
                conflictingSeconds += 1
                continue
            }
            switch Self.classify(slot.first.raw) {
            case .missing: missingSeconds += 1
            case .unavailable: unavailableSeconds += 1
            case .numericCandidate: numericCandidateSeconds += 1
            case .ambiguous98:
                numericCandidateSeconds += 1
                ambiguous98Seconds += 1
            case .rangeDiagnostic: rangeDiagnosticSeconds += 1
            case .diagnosticMask:
                diagnosticMaskSeconds += 1
                if let raw = slot.first.raw { flags.observe(raw) }
            case .opaque: opaqueSeconds += 1
            }
        }
        diagnosticFlags = flags
    }

    var diagnosticText: String {
        let summary = "Raw R18 worn-candidate seconds: \(numericCandidateSeconds) (\(ambiguous98Seconds) code 98, computed/fallback ambiguous); range codes \(rangeDiagnosticSeconds), mask codes \(diagnosticMaskSeconds), opaque \(opaqueSeconds), absent/missing \(unavailableSeconds + missingSeconds), conflicts \(conflictingSeconds). These are raw counts, not qualified optical windows."
        return diagnosticFlags.map { summary + " " + $0.diagnosticText } ?? summary
    }
}
