import Combine
import Foundation

/// Per-device discharge history & robust median-rate remaining battery forecast
/// (Phase 10, adapted from OpenStrap/edge battery intelligence concepts — AGPL-3.0).
/// Isolates curves per `deviceID`, rejects missing/out-of-order/future timestamps,
/// expires stale segments, and suppresses forecasts during charging.
final class BatteryIntelligenceStore: ObservableObject {
    struct Observation: Codable, Equatable {
        let unix: Int
        let percent: Int
        let isCharging: Bool
        var source: String? = nil

        init(unix: Int, percent: Int, isCharging: Bool, source: String? = nil) {
            self.unix = unix
            self.percent = percent
            self.isCharging = isCharging
            self.source = source
        }
    }

    struct Forecast: Equatable {
        let drainPctPerHour: Double
        let remainingHours: Double
        let segmentCount: Int
        let text: String
    }

    static let shared = BatteryIntelligenceStore()
    static let staleThresholdSeconds: TimeInterval = 4 * 3600
    static let maxHistoryAgeSeconds: TimeInterval = 14 * 24 * 3600
    static let maxClockFutureSkewSeconds: TimeInterval = 300
    private static let defaultsKey = "strap.battery.historyByDevice.v2"
    private static let maxStoredObservations = 240

    @Published private(set) var historiesByDevice: [String: [Observation]]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: [Observation]].self, from: data) {
            self.historiesByDevice = decoded
        } else {
            self.historiesByDevice = [:]
        }
    }

    func observations(for deviceID: String) -> [Observation] {
        historiesByDevice[normalizedDeviceKey(deviceID)] ?? []
    }

    func record(
        percent: Int?,
        isCharging: Bool,
        observedAt: Date?,
        deviceID: String,
        source: String? = nil,
        now: Date = Date()
    ) {
        guard let percent, (0...100).contains(percent), let observedAt else { return }
        let key = normalizedDeviceKey(deviceID)
        let unix = Int(observedAt.timeIntervalSince1970)
        let nowUnix = Int(now.timeIntervalSince1970)
        guard unix > 0, unix <= nowUnix + Int(Self.maxClockFutureSkewSeconds) else { return }

        var list = (historiesByDevice[key] ?? []).filter {
            Double(nowUnix - $0.unix) <= Self.maxHistoryAgeSeconds
        }
        if let last = list.last {
            // Reject out-of-order timestamps so delayed/replayed notifications
            // never invert discharge segments.
            if unix < last.unix { return }
            if unix == last.unix && last.percent == percent && last.isCharging == isCharging { return }
            if last.percent == percent && last.isCharging == isCharging && (unix - last.unix) < 300 {
                return
            }
        }
        list.append(Observation(unix: unix, percent: percent, isCharging: isCharging, source: source))
        if list.count > Self.maxStoredObservations {
            list.removeFirst(list.count - Self.maxStoredObservations)
        }
        historiesByDevice[key] = list
        if let encoded = try? JSONEncoder().encode(historiesByDevice) {
            defaults.set(encoded, forKey: Self.defaultsKey)
        }
    }

    /// Computes robust median discharge rate (%/hr) across strictly chronological
    /// non-charging intervals >= 30 minutes within retention bounds.
    static func forecast(
        from history: [Observation],
        currentPercent: Int,
        isCharging: Bool,
        now: Date = Date()
    ) -> Forecast? {
        guard !isCharging, (1...100).contains(currentPercent), history.count >= 2 else { return nil }
        let nowUnix = Int(now.timeIntervalSince1970)
        let recent = history
            .filter { $0.unix > 0 && $0.unix <= nowUnix + Int(maxClockFutureSkewSeconds) && Double(nowUnix - $0.unix) <= maxHistoryAgeSeconds }
            .sorted { $0.unix < $1.unix }
        guard recent.count >= 2 else { return nil }

        var rates: [Double] = []
        var anchor: Observation? = nil
        for curr in recent {
            // Break immediately across any charging observation; never bridge discharge across charge cycles.
            if curr.isCharging {
                anchor = nil
                continue
            }
            guard let start = anchor else {
                anchor = curr
                continue
            }
            guard curr.unix > start.unix else { continue }
            let dtHours = Double(curr.unix - start.unix) / 3600.0
            if dtHours > 72.0 {
                anchor = curr
                continue
            }
            // If percentage rose unexpectedly without charging flag, start fresh from curr.
            if curr.percent > start.percent {
                anchor = curr
                continue
            }
            // Aggregate dense (<30 min adjacent) or irregular readings until a >=30 min span closes.
            guard dtHours >= 0.5 else { continue }
            let drop = Double(start.percent - curr.percent)
            guard drop > 0 else {
                anchor = curr
                continue
            }
            let rate = drop / dtHours
            if rate.isFinite && (0.05...10.0).contains(rate) {
                rates.append(rate)
                anchor = curr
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

    func currentForecast(
        percent: Int?,
        isCharging: Bool?,
        observedAt: Date?,
        deviceID: String,
        now: Date = Date()
    ) -> (forecast: Forecast?, isStale: Bool) {
        guard let observedAt else {
            return (nil, true)
        }
        let age = now.timeIntervalSince(observedAt)
        let stale = age >= Self.staleThresholdSeconds || age < -Self.maxClockFutureSkewSeconds
        guard !stale, let percent, let charging = isCharging else {
            return (nil, stale)
        }
        return (Self.forecast(from: observations(for: deviceID), currentPercent: percent, isCharging: charging, now: now), false)
    }

    private func normalizedDeviceKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "default-band" : trimmed
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let mid = s.count / 2
        if s.count % 2 == 1 { return s[mid] }
        return (s[mid - 1] + s[mid]) * 0.5
    }
}
