import Foundation

/// Comparison to the pinned 50.41.1.0 optical diagnostic writer, not a
/// calibrated measurement or a physiological quality gate.
struct V18OpticalLogEvidence: Equatable {
    enum Kind: String {
        case explicit80, interior, upperEdge
    }

    struct Interval: Equatable {
        let lower: Int
        let upper: Int
        let includesLower: Bool
        let includesUpper: Bool
    }

    let raw: Int

    init?(_ value: Int?) {
        guard let value, (-128...127).contains(value) else { return nil }
        raw = value
    }

    var kind: Kind {
        switch raw {
        case -128: return .explicit80
        case 127: return .upperEdge
        default: return .interior
        }
    }

    /// Bounds in the writer's log-code domain, before truncation toward zero.
    /// Direct reference literals at 0x5FBD0/0x5FBD4 are +127 and -128.
    /// 0x80 can be the lower clamp or the explicit unavailable store.
    /// Withhold both endpoint codes; -127 is an interior truncation bin.
    var interval: Interval? {
        guard kind == .interior else { return nil }
        if raw < 0 { return .init(lower: raw - 1, upper: raw, includesLower: false, includesUpper: true) }
        if raw > 0 { return .init(lower: raw, upper: raw + 1, includesLower: true, includesUpper: false) }
        return .init(lower: -1, upper: 1, includesLower: false, includesUpper: false)
    }

    var diagnosticText: String {
        switch kind {
        case .explicit80: return "-128 (0x80; unavailable or lower rail)"
        case .upperEdge: return "127 (upper rail compatible)"
        case .interior:
            guard let interval else { return String(raw) }
            return "\(raw) (\(interval.includesLower ? "[" : "(")\(interval.lower), \(interval.upper)\(interval.includesUpper ? "]" : ")"))"
        }
    }
}
