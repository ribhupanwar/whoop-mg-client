import Foundation

/// Explicitly user-imported, read-only WHOOP reference. No network requests or credentials.
/// Schema is deliberately normalized rather than accepting private API tokens or cookies.
struct WhoopComparisonSnapshot: Codable {
    let date: String // yyyy-MM-dd in the user's local calendar
    let recovery: Double?
    let sleepPerformance: Double?
    let strain: Double?
    let stress: Double?
    let stressTimestamp: Date?
    let hrvMs: Double?
    let rhrBpm: Double?
    let sleepStart: Date?
    let sleepEnd: Date?

    func validate(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        let today = Self.dayString(now, calendar: calendar)
        guard date == today else { return false }
        func within(_ value: Double?, _ range: ClosedRange<Double>) -> Bool {
            value.map { $0.isFinite && range.contains($0) } ?? true
        }
        guard within(recovery, 0...100), within(sleepPerformance, 0...100),
              within(strain, 0...21), within(stress, 0...3),
              within(hrvMs, 0...1000), within(rhrBpm, 20...250) else { return false }
        guard [recovery, sleepPerformance, strain, stress, hrvMs, rhrBpm].contains(where: { $0 != nil })
                || sleepStart != nil || sleepEnd != nil else { return false }
        if let timestamp = stressTimestamp, abs(timestamp.timeIntervalSince(now)) > 86400 { return false }
        if let start = sleepStart, let end = sleepEnd, end <= start || end.timeIntervalSince(start) > 86400 { return false }
        return true
    }

    static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func decode(_ data: Data) throws -> WhoopComparisonSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }
}
