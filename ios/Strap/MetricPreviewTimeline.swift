import Foundation

/// Stable UI preview dates shared by Home, daily detail and trends. The existing
/// preview generator is anchored to the same "today" and a fixed 730-day span;
/// changing the selected date/window never regenerates that date as "today".
/// Calls are restricted to each view's explicit design-preview branch. Nothing
/// here is persisted or passed to the live MetricTimeline.make pipeline.
enum MetricPreviewTimeline {
    static let sampleSpan = 730

    static func make(ending: Date, count: Int, referenceToday: Date,
                     calendar: Calendar = .current) -> [MetricDay] {
        guard count > 0 else { return [] }
        let window = min(count, sampleSpan)
        let sample = MetricTimeline.preview(ending: referenceToday, count: sampleSpan, calendar: calendar)
        let byKey = Dictionary(uniqueKeysWithValues: sample.map { ($0.key, $0) })
        let end = calendar.startOfDay(for: ending)
        return (0..<window).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset - window + 1, to: end) else {
                return nil
            }
            let key = JournalStore.dayKey(for: date, calendar: calendar)
            // Outside the bounded sample span, retain an empty dated slot.
            // Never slide the latest preview values onto the requested date.
            return byKey[key] ?? MetricDay(date: date, key: key, recorded: nil,
                recovery: nil, zones: nil, calories: nil, strength: nil)
        }
    }
}
