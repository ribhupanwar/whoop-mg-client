import Foundation

/// Independent implementation of the observed Maverick 50.41.1.0
/// acceleration feature path (0x591dc...0x592d4, 0x57fdc).
/// Reference arithmetic, not a recovered sport classifier or evidence of
/// the executing firmware. Never feed padded positions to a measured
/// cadence, sleep, step or physiological consumer.
struct FirmwareMotionReference: Equatable {
    struct Statistics: Equatable {
        let minimum: Float
        let maximum: Float
        let range: Float
        let mean: Float
    }

    static let pinnedSHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
    let measuredSamples: Int
    var repeatedPositions: Int { 100 - measuredSamples }
    let axes: [Statistics]
    let magnitude: Statistics
    let maxAdjacentMagnitudeDelta: Float

    static func compare(_ record: Gen5IMUBuffer) -> Self? {
        // Restrict comparisons to the observed R21 configuration. This is
        // not a claim that other configurations are invalid motion.
        guard record.version == 21, record.rawSubsecond < 32768,
              let meta = record.rawMetadata, meta.accelPrefix.count == 7,
              meta.imuPeripheral == 4, meta.accelODRHz == 100,
              meta.accelRangeRaw == 3, meta.accelFlagsRaw == 0,
              let declared = meta.accelCountRaw, (2...100).contains(declared),
              record.accelerationG.count == 3,
              record.accelerationG.allSatisfy({ $0.count == Int(declared) }),
              record.accelRailSampleCount == 0 else { return nil }
        let n = Int(declared)
        // Real wire values are exact multiples of 1/4096. Do not compare
        // rounded or fabricated inputs as raw-code reference features.
        guard record.accelerationG.allSatisfy({ axis in
            axis.allSatisfy { value in
                let code = value * 4096
                return code.isFinite && code == code.rounded(.towardZero)
            }
        }) else { return nil }
        let a = record.accelerationG.map { axis in
            (0..<100).map { Float(axis[min($0, n - 1)]) }
        }
        func statistics(_ values: [Float]) -> Statistics {
            var low = values[0], high = values[0], sum = values[0]
            for value in values.dropFirst() {
                low = min(low, value)
                high = max(high, value)
                sum += value
            }
            return Statistics(minimum: low, maximum: high, range: high - low,
                              mean: sum / Float(values.count))
        }
        var norms: [Float] = []
        var maxDelta: Float = 0
        for i in 0..<100 {
            let x = a[0][i], y = a[1][i], z = a[2][i]
            let squared = (y * y).addingProduct(x, x).addingProduct(z, z)
            let norm = squared.squareRoot()
            if let previous = norms.last {
                maxDelta = max(maxDelta, abs(norm - previous))
            }
            norms.append(norm)
        }
        return Self(measuredSamples: n, axes: a.map(statistics),
                    magnitude: statistics(norms), maxAdjacentMagnitudeDelta: maxDelta)
    }

    var diagnosticSummary: String {
        String(format: "50.41 motion reference: %d measured / %d repeated positions · max magnitude change %.3f g · mean magnitude %.3f g",
               measuredSamples, repeatedPositions, Double(maxAdjacentMagnitudeDelta), Double(magnitude.mean))
    }
}
