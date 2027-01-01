import Foundation

/// Comparison with the pinned 50.41.1.0 writer: word 1 bit 6 is copied
/// into word 2 before a later conditional OR can set word 1 bit 6 alone.
/// A compatible shape does not establish firmware identity or physiological
/// validity. Never use this relation to reject data or qualify HR/RR.
enum V18ReferenceCardiacBit6: String, Codable, Equatable {
    case bothClear
    case bothSet
    case firstOnly
    case secondOnly

    static func classify(firstWord: UInt32?, secondWord: UInt32?) -> Self? {
        guard let firstWord, let secondWord else { return nil }
        switch (firstWord & 0x40 != 0, secondWord & 0x40 != 0) {
        case (false, false): return .bothClear
        case (true, true): return .bothSet
        case (true, false): return .firstOnly
        case (false, true): return .secondOnly
        }
    }

    var matchesReferenceShape: Bool { self != .secondOnly }

    var diagnosticLabel: String {
        switch self {
        case .bothClear: return "both clear"
        case .bothSet: return "both set"
        case .firstOnly: return "first word only (reference-compatible)"
        case .secondOnly: return "second word only (reference disagreement)"
        }
    }
}

/// Counts observations, not globally unique records. Preserve the old
/// equality counter separately; older reports lack this new denominator.
struct V18ReferenceCardiacBit6Evidence: Equatable, Codable {
    private(set) var bothClear = 0
    private(set) var bothSet = 0
    private(set) var firstOnly = 0
    private(set) var secondOnly = 0

    var frames: Int { bothClear + bothSet + firstOnly + secondOnly }
    var referenceCompatibleFrames: Int { bothClear + bothSet + firstOnly }

    mutating func observe(_ inner: [UInt8]) {
        guard inner.count == 112, inner[0] == 0x2F, inner[1] == 18,
              let relation = V18ReferenceCardiacBit6.classify(
                firstWord: UInt32(inner[24]), secondWord: UInt32(inner[28])) else { return }
        switch relation {
        case .bothClear: bothClear += 1
        case .bothSet: bothSet += 1
        case .firstOnly: firstOnly += 1
        case .secondOnly: secondOnly += 1
        }
    }
}
