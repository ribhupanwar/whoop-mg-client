import Foundation

/// Research-only paired descriptor. No fitted model or workout persistence.
enum MotionHybridReference {
    static let r21Domain = "strap-r21-decoder-100hz-hybrid-v1"
    static let featureCount = 32

    static func combine(_ magnitude: [Double]?, _ directional: [Double]?) -> [Double]? {
        guard let m = magnitude, let d = directional, m.count == 16, d.count == 16,
              m.allSatisfy(\.isFinite), d.allSatisfy(\.isFinite) else { return nil }
        return m + d
    }

    /// Caller must establish CRC; both descriptors retain their existing gates.
    static func qualifiedR21Features(_ blocks: [Gen5IMUBuffer]) -> [Double]? {
        guard let m = MotionFamilyReference.qualifiedR21Features(blocks) else { return nil }
        return combine(m, MotionDirectionalReference.qualifiedR21Features(blocks))
    }
}
