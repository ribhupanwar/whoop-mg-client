import Combine
import Foundation

/// Discharge history & robust median-rate remaining battery forecast (Phase 10,
/// adapted from OpenStrap/edge battery intelligence concepts — AGPL-3.0 attribution).
/// Preserves existing charging suppression semantics on low-battery alerts.
final class BatteryIntelligenceStore: ObservableObject {
    struct Observation: Codable, Equatable {
        let unix: Int
        let percent: Int
        let isCharging: Bool
    }

    struct Forecast: Equatable {
        let drainPctPerHour: Double
        let remainingHours: Double
        let segmentCount: Int
        let text: String
    }

    static let shared = BatteryIntelligenceStore()
    static let staleThresholdSeconds: TimeInterval = 4 * 3600
    private static let defaultsKey = "strap.battery.history.v1"
    private static let maxStoredObservations = 240

    @Published private(set) var observations: [Observation]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([Observation].self, from: data) {
            self.observations = decoded
        } else {
            self.observations = []
        }
    }

    func record(percent: Int?, isCharging: Bool, at date: Date = Date()) {
        guard let percent, (0...100).contains(percent) else { return }
        let unix = Int(date.timeIntervalSince1970)
        guard unix > 0 else { return }
        if let last = observations.last {
            if unix <= last.unix && last.percent == percent && last.isCharging == isCharging { return }
            // Coalesce identical back-to-back readings within 5 minutes.
            if last.percent == percent && last.isCharging == isCharging && (unix - last.unix) < 300 {
                return
            }
        }
        var next = observations
        next.append(Observation(unix: unix, percent: percent, isCharging: isCharging))
        if next.count > Self.maxStoredObservations {
            next.removeFirst(next.count - Self.maxStoredObservations)
        }
        observations = next
        if let encoded = try? JSONEncoder().encode(next) {
            defaults.set(encoded, forKey: Self.defaultsKey)
        }
    }

    /// Computes robust median discharge rate (%/hr) across continuous non-charging
    /// intervals >= 30 minutes where battery strictly decreased.
    static func forecast(from history: [Observation], currentPercent: Int, isCharging: Bool) -> Forecast? {
        guard !isCharging, (1...100).contains(currentPercent), history.count >= 2 else { return nil }
        var rates: [Double] = []
        for idx in 1..<history.count {
            let prev = history[idx - 1]
            let curr = history[idx]
            guard !prev.isCharging, !curr.isCharging else { continue }
            let dtHours = Double(curr.unix - prev.unix) / 3600.0
            let drop = Double(prev.percent - curr.percent)
            // Ignore short quantization steps (< 30 min) or battery charge jumps.
            guard dtHours >= 0.5, dtHours <= 72.0, drop > 0 else { continue }
            let rate = drop / dtHours
            if rate.isFinite && (0.05...10.0).contains(rate) {
                rates.append(rate)
            }
        }
        guard let medianRate = median(rates), medianRate > 0 else { return nil }
        let hours = Double(currentPercent) / medianRate
        let text: String
        if hours >= 36.0 {
            text = String(format: "~%.1f days remaining (%.2f%%/h)", hours / 24.0, medianRate)
        } else {
            text = String(format: "~%.0fh remaining (%.2f%%/h)", max(1.0, hours.rounded()), medianRate)
        }
        return Forecast(drainPctPerHour: medianRate, remainingHours: hours, segmentCount: rates.count, text: text)
    }

    func currentForecast(percent: Int?, isCharging: Bool?, observedAt: Date?, now: Date = Date()) -> (forecast: Forecast?, isStale: Bool) {
        let stale: Bool
        if let observedAt {
            stale = now.timeIntervalSince(observedAt) >= Self.staleThresholdSeconds
        } else {
            stale = false
        }
        guard let percent, let charging = isCharging else { return (nil, stale) }
        return (Self.forecast(from: observations, currentPercent: percent, isCharging: charging), stale)
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let mid = s.count / 2
        if s.count % 2 == 1 { return s[mid] }
        return (s[mid - 1] + s[mid]) * 0.5
    }
}
