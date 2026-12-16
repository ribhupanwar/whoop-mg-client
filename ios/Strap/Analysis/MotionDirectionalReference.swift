import Foundation

/// Native-rate directional motion descriptors. Independent research only.
/// No bundled model, exercise labels, repetitions or persistence.
enum MotionDirectionalReference {
    static let featureCount = 16
    static let r21Domain = "strap-r21-decoder-100hz-directional-v1"
    static let mhealthDomain = "mhealth-right-wrist-50hz-directional-v1"
    static let dsadsDomain = "dsads-right-arm-25hz-directional-v1"

    static func features(_ axes: [[Double]], hz: Int) -> [Double]? {
        guard [20,25,50,100].contains(hz), axes.count == 6 else { return nil }
        let n = 10*hz
        guard axes.allSatisfy({ $0.count == n && $0.allSatisfy(\.isFinite) }) else { return nil }
        var out: [Double] = []
        for k in [0,3] {
            let group = Array(axes[k..<(k+3)])
            let centered = group.map { a -> [Double] in
                let m = a.reduce(0,+)/Double(n)
                return a.map { $0-m }
            }
            let energy = centered.reduce(0.0) { $0 + $1.reduce(0.0) { $0+$1*$1 } }
            let total = group.reduce(0.0) { $0 + $1.reduce(0.0) { $0+$1*$1 } }
            var delta = 0.0
            for a in group {
                for i in 1..<n { let d = a[i]-a[i-1]; delta += d*d }
            }
            out += [log1p(sqrt(total/Double(n))), log1p(sqrt(energy/Double(n))),
                    log1p(Double(hz)*sqrt(delta/Double(n-1))),
                    total > 1e-12 ? sqrt(energy/total) : 0]
            for seconds in [0.25,0.5,1,2] {
                let lag = Int(seconds*Double(hz)+0.5)
                var cross = 0.0
                for a in centered {
                    for i in lag..<n { cross += a[i]*a[i-lag] }
                }
                out.append(energy > 1e-12 ? cross/energy : 0)
            }
        }
        return out.allSatisfy(\.isFinite) ? out : nil
    }

    /// Reuse existing strict R21 qualification; caller establishes frame CRC.
    /// Preserve decoded units and all nominal 100 Hz positions.
    static func qualifiedR21Features(_ blocks: [Gen5IMUBuffer]) -> [Double]? {
        guard MotionFamilyReference.qualifiedR21Features(blocks) != nil else { return nil }
        var axes = Array(repeating: [Double](), count: 6)
        for block in blocks {
            for (i, axis) in (block.accelerationG + block.angularVelocityDPS).enumerated() {
                axes[i].append(contentsOf: axis)
            }
        }
        return features(axes, hz: 100)
    }
}
