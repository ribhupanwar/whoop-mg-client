import Foundation

/// User-imported, ephemeral, comparison-only reference. Never used in scoring.
struct WhoopComparisonSnapshot: Codable, Equatable {
    static let maxBytes = 128_000
    let date: String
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
        guard date == Self.dayString(now, calendar: calendar) else { return false }
        func within(_ value: Double?, _ range: ClosedRange<Double>) -> Bool {
            value.map { $0.isFinite && range.contains($0) } ?? true
        }
        guard within(recovery, 0...100), within(sleepPerformance, 0...100),
              within(strain, 0...21), within(stress, 0...3),
              within(hrvMs, 0...1000), within(rhrBpm, 20...250),
              (stress == nil) == (stressTimestamp == nil),
              (sleepStart == nil) == (sleepEnd == nil) else { return false }
        guard [recovery, sleepPerformance, strain, stress, hrvMs, rhrBpm].contains(where: { $0 != nil })
                || sleepStart != nil else { return false }
        if let timestamp = stressTimestamp {
            guard timestamp <= now, Self.dayString(timestamp, calendar: calendar) == date else { return false }
        }
        if let start = sleepStart, let end = sleepEnd {
            guard end > start, end <= now, end.timeIntervalSince(start) <= 86400,
                  Self.dayString(end, calendar: calendar) == date else { return false }
        }
        return true
    }

    /// Sleep sessions have an exclusive end; use the last recorded second,
    /// consistent with DatedRecovery, rather than the next day at midnight.
    func nightIsAligned(endUnixExclusive: Int?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let end = endUnixExclusive, end > 0,
              Double(end - 1) <= now.timeIntervalSince1970 else { return false }
        return Self.dayString(Date(timeIntervalSince1970: Double(end - 1)), calendar: calendar) == date
    }

    func stressIsAligned(localUnix: Int?) -> Bool {
        guard let timestamp = stressTimestamp, let localUnix else { return false }
        return abs(timestamp.timeIntervalSince1970 - Double(localUnix)) <= 60
    }

    static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func decode(_ data: Data) throws -> WhoopComparisonSnapshot {
        guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }
}
