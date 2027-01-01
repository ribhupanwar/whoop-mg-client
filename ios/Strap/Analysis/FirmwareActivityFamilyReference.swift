import Foundation

/// Independent learned motion-family baseline, not a vendor classifier.
/// No bundled weights, probabilities or automatic workout decisions.
enum MotionFamilyReference {
    static let basicDomain = "basic-motions-archive-10hz-v1"
    static let r21Domain = "strap-r21-decoder-100hz-mean10-v1"
    static let mhealthDomain = "mhealth-right-wrist-50hz-mean5-v1"
    static let featureCount = 16

    private static func mean(_ values: [Double]) -> Double {
        values.reduce(0, +) / Double(values.count)
    }

    static func features(_ axes: [[Double]]) -> [Double]? {
        guard axes.count == 6, axes.allSatisfy({ $0.count == 100 && $0.allSatisfy(\.isFinite) }) else { return nil }
        var result: [Double] = []
        for k in [0, 3] {
            let m = (0..<100).map { i -> Double in
                let x = axes[k][i], y = axes[k+1][i], z = axes[k+2][i]
                return sqrt(x*x + y*y + z*z)
            }
            let avg = mean(m)
            let c = m.map { $0 - avg }
            let energy = c.reduce(0) { $0 + $1*$1 }
            let differences = (1..<100).map { i -> Double in
                let d = m[i]-m[i-1]
                return d*d
            }
            let rms = sqrt(mean(m.map { $0*$0 }))
            result += [log1p(avg), log1p(sqrt(energy/100)), log1p(sqrt(mean(differences))),
                       (m.max() ?? 0)/(rms+1e-9)]
            for lag in [3, 5, 10, 20] {
                let cross = (lag..<100).reduce(0.0) { $0 + c[$1]*c[$1-lag] }
                result.append(energy > 1e-12 ? cross/energy : 0)
            }
        }
        return result.allSatisfy(\.isFinite) ? result : nil
    }

    /// Ten CRC-qualified R21 blocks in acquisition order. Interleaved
    /// revisions may advance the shared record index. Do not require +1.
    /// Full nominal arrays, stable config, no rails. Existing decoder units,
    /// not a new physical calibration; boxcar means are a research transform.
    static func qualifiedR21Features(_ blocks: [Gen5IMUBuffer]) -> [Double]? {
        guard blocks.count == 10 else { return nil }
        var axes = Array(repeating: [Double](), count: 6)
        var previous: Gen5IMUBuffer?
        var indices = Set<UInt32>()
        for b in blocks {
            guard b.version == 21, b.rawSubsecond < 32768,
                  let m = b.rawMetadata, m.accelPrefix.count == 7, m.gyroPrefix.count == 12,
                  m.imuPeripheral == 4, m.accelODRHz == 100, m.accelCountRaw == 100,
                  m.accelRangeRaw == 3, m.accelFlagsRaw == 0,
                  m.gyroODRHz == 100, m.gyroCountRaw == 100,
                  b.accelRailSampleCount == 0, b.gyroRailSampleCount == 0,
                  b.accelerationG.count == 3, b.angularVelocityDPS.count == 3,
                  indices.insert(b.recordIndex).inserted else { return nil }
            if let p = previous {
                guard UInt64(b.unix) == UInt64(p.unix)+1, b.rawSubsecond == p.rawSubsecond,
                      m.accelPrefix == p.rawMetadata?.accelPrefix,
                      Array(m.gyroPrefix.prefix(6)) == p.rawMetadata.map({ Array($0.gyroPrefix.prefix(6)) }) else { return nil }
            }
            previous = b
            for (j, axis) in (b.accelerationG + b.angularVelocityDPS).enumerated() {
                guard axis.count == 100, axis.allSatisfy(\.isFinite) else { return nil }
                for i in stride(from: 0, to: 100, by: 10) {
                    axes[j].append(axis[i..<(i+10)].reduce(0,+)/10)
                }
            }
        }
        return features(axes)
    }

    struct RankedClass: Equatable {
        let label: String
        let distance: Double
    }

    /// JSON-compatible with the independent Python fitter. Distances are
    /// not calibrated probabilities. A separate validated deployment policy
    /// must decide whether to label or abstain; no such policy is installed.
    struct Model: Codable {
        let domain: String
        let labels: [String]
        let center: [Double]
        let scale: [Double]
        let centroids: [[Double]]

        func rank(_ vector: [Double], domain expectedDomain: String) -> [RankedClass]? {
            func valid(_ v: [Double]) -> Bool { v.count == featureCount && v.allSatisfy(\.isFinite) }
            guard domain == expectedDomain, [basicDomain, r21Domain, mhealthDomain].contains(domain),
                  valid(vector), valid(center), valid(scale), scale.allSatisfy({ $0 > 0 }),
                  labels.count >= 2, Set(labels).count == labels.count,
                  labels.allSatisfy({ !$0.isEmpty }), centroids.count == labels.count,
                  centroids.allSatisfy(valid) else { return nil }
            let z = vector.indices.map { (vector[$0]-center[$0])/scale[$0] }
            let ranks = zip(labels, centroids).map { label, c in
                RankedClass(label: label, distance: mean(zip(z,c).map { a,b in let d = a-b; return d*d }))
            }
            guard ranks.allSatisfy({ $0.distance.isFinite }) else { return nil }
            return ranks.sorted { $0.distance == $1.distance ? $0.label < $1.label : $0.distance < $1.distance }
        }
    }
}
