import Foundation

/// Explicit calibrated rejection in research only. No probabilities or
/// auto-save decisions. Domain matching does not certify model provenance.
extension MotionFamilyReference {
    struct ClassLimit: Codable {
        let n: Int
        let maxDistance: Double
        let minMargin: Double
        enum CodingKeys: String, CodingKey {
            case n
            case maxDistance = "max_distance"
            case minMargin = "min_margin"
        }
        var valid: Bool {
            n >= 3 && maxDistance.isFinite && maxDistance >= 0 &&
            minMargin.isFinite && (0...1).contains(minMargin)
        }
    }

    struct CalibratedModel: Codable {
        let model: Model
        let limits: [String: ClassLimit]

        func decide(_ vector: [Double], domain: String) -> String? {
            guard let ranks = model.rank(vector, domain: domain), ranks.count >= 2,
                  let limit = limits[ranks[0].label], limit.valid,
                  ranks[0].distance < ranks[1].distance,
                  ranks[0].distance <= limit.maxDistance else { return nil }
            let margin = (ranks[1].distance-ranks[0].distance)/max(ranks[1].distance, 1e-12)
            return margin >= limit.minMargin ? ranks[0].label : nil
        }
    }
}
