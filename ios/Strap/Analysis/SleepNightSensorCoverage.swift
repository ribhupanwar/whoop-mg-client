import Foundation

/// Evidence-only coverage audit for one proposed sleep window. This does not
/// infer sleep, entitlement state or replace the production sleep detector.
enum SleepNightSensorCoverage {
    struct Summary: Equatable {
        let windowSeconds: Int
        let wornHRSeconds: Int
        let motionSeconds: Int
        let motionToHRRatio: Double
        let missingMotion: Bool
    }

    static func summarize(_ samples: [V18Sample], startUnix: Int,
                          endUnix: Int) -> Summary {
        guard endUnix >= startUnix else {
            return Summary(windowSeconds: 0, wornHRSeconds: 0,
                           motionSeconds: 0, motionToHRRatio: 0,
                           missingMotion: true)
        }
        // Unique timestamps prevent BLE replay from inflating coverage.
        var hr = Set<Int>()
        var motion = Set<Int>()
        for sample in samples where sample.unix >= startUnix && sample.unix <= endUnix {
            guard sample.wearing && (35...220).contains(sample.heartRate) else { continue }
            hr.insert(sample.unix)
            if let accel = sample.dynamicAccelG, accel.isFinite, accel >= 0 {
                motion.insert(sample.unix)
            }
        }
        let ratio = hr.isEmpty ? 0 : Double(motion.count) / Double(hr.count)
        return Summary(windowSeconds: endUnix - startUnix + 1,
                       wornHRSeconds: hr.count, motionSeconds: motion.count,
                       motionToHRRatio: ratio, missingMotion: hr.count > 0 && motion.isEmpty)
    }
}
