import Foundation

/// RESEARCH / SHADOW ONLY. Pure spectral and autocorrelation diagnostics for the
/// respiratory spectral path. No production call site. No gate, threshold or
/// estimator in Respiration.swift is changed.
enum RespirationShadowSpectralDiagnostics {
    /// Direct DFT power at one frequency. Research use only, not a hot path.
    static func power(_ x: [Double], hz: Double, sampleHz: Double) -> Double {
        var re = 0.0
        var im = 0.0
        for (index, value) in x.enumerated() {
            let phase = 2.0 * Double.pi * hz * Double(index) / sampleHz
            re += value * cos(phase)
            im -= value * sin(phase)
        }
        return re * re + im * im
    }

    /// Peak-to-median power ratio over [loHz, hiHz]. The median is far less
    /// sensitive than the mean to a few large bins, so one strong line stands out
    /// against a noise floor while broadband noise stays near a modest ratio.
    static func peakToMedian(
        _ x: [Double], sampleHz: Double, loHz: Double, hiHz: Double, stepHz: Double
    ) -> (hz: Double, ratio: Double)? {
        var bins: [(hz: Double, power: Double)] = []
        var hz = loHz
        while hz <= hiHz + 1e-9 {
            bins.append((hz: hz, power: power(x, hz: hz, sampleHz: sampleHz)))
            hz += stepHz
        }
        guard let peak = bins.max(by: { $0.power < $1.power }) else { return nil }
        let median = Stats.median(bins.map { $0.power })
        guard median > 0 else { return nil }
        return (hz: peak.hz, ratio: peak.power / median)
    }

    /// Lag of the largest normalized autocorrelation inside the rate band, in
    /// breaths/min. The lag grid is one sample, so resolution is sampleHz-limited.
    static func acfRPM(_ x: [Double], sampleHz: Double, minRPM: Double, maxRPM: Double) -> Double? {
        guard x.count > 2, sampleHz > 0, minRPM > 0, maxRPM > minRPM else { return nil }
        let mean = Stats.mean(x)
        let centered = x.map { $0 - mean }
        let energy = centered.reduce(0.0) { $0 + $1 * $1 }
        guard energy > 0 else { return nil }
        let lagMin = max(1, Int((sampleHz * 60.0 / maxRPM).rounded(.up)))
        let lagMax = min(x.count - 1, Int((sampleHz * 60.0 / minRPM).rounded(.down)))
        guard lagMin <= lagMax else { return nil }
        var bestLag = lagMin
        var bestValue = -Double.infinity
        for lag in lagMin...lagMax {
            var sum = 0.0
            for index in 0..<(centered.count - lag) {
                sum += centered[index] * centered[index + lag]
            }
            let value = sum / energy
            if value > bestValue {
                bestValue = value
                bestLag = lag
            }
        }
        return sampleHz * 60.0 / Double(bestLag)
    }

    /// Power at 2f divided by power at f. A value near 1 means a harmonic cannot be
    /// separated from its fundamental by power alone.
    static func harmonicRatio(_ x: [Double], fundamentalHz: Double, sampleHz: Double) -> Double? {
        let fundamental = power(x, hz: fundamentalHz, sampleHz: sampleHz)
        guard fundamental > 0 else { return nil }
        return power(x, hz: 2 * fundamentalHz, sampleHz: sampleHz) / fundamental
    }
}
