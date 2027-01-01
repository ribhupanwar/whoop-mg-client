import Foundation

/// Independent class-conditional nearest-neighbor ranking. Research only.
/// No bundled exemplars, cross-domain inference or workout persistence.
extension MotionFamilyReference {
    struct NeighborModel: Codable {
        let domain: String
        let labels: [String]
        let center: [Double]
        let scale: [Double]
        let exemplars: [[[Double]]]
        let k: Int

        func rank(_ vector: [Double], domain expectedDomain: String) -> [RankedClass]? {
            func valid(_ v: [Double]) -> Bool { v.count == featureCount && v.allSatisfy(\.isFinite) }
            guard domain == expectedDomain, [basicDomain, r21Domain, mhealthDomain].contains(domain),
                  k > 0, valid(vector), valid(center), valid(scale), scale.allSatisfy({ $0 > 0 }),
                  labels.count >= 2, Set(labels).count == labels.count, labels.allSatisfy({ !$0.isEmpty }),
                  exemplars.count == labels.count,
                  exemplars.allSatisfy({ !$0.isEmpty && $0.allSatisfy(valid) }) else { return nil }
            let z = vector.indices.map { (vector[$0]-center[$0])/scale[$0] }
            var ranks: [RankedClass] = []
            for (label, group) in zip(labels, exemplars) {
                let distances = group.map { v in
                    zip(z,v).reduce(0.0) { total, pair in
                        let d = pair.0-pair.1
                        return total+d*d
                    } / Double(featureCount)
                }
                guard distances.allSatisfy(\.isFinite) else { return nil }
                let nearest = distances.sorted().prefix(k)
                let d = nearest.reduce(0,+)/Double(nearest.count)
                guard d.isFinite else { return nil }
                ranks.append(RankedClass(label: label, distance: d))
            }
            return ranks.sorted { $0.distance == $1.distance ? $0.label < $1.label : $0.distance < $1.distance }
        }
    }

    struct CalibratedNeighborModel: Codable {
        let model: NeighborModel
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
