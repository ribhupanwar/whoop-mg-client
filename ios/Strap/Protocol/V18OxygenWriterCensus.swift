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
            case .diagnosticMask: diagnosticMaskSeconds += 1
            case .opaque: opaqueSeconds += 1
            }
        }
    }

    var diagnosticText: String {
        "Raw R18 worn-candidate seconds: \(numericCandidateSeconds) (\(ambiguous98Seconds) code 98, computed/fallback ambiguous); range codes \(rangeDiagnosticSeconds), mask codes \(diagnosticMaskSeconds), opaque \(opaqueSeconds), absent/missing \(unavailableSeconds + missingSeconds), conflicts \(conflictingSeconds). These are raw counts, not qualified optical windows."
    }
}
