import XCTest
@testable import Strap

/// Shared synthetic calendar, day anchors and graph for the metric engine tests.
struct MetricEngineFixture {
    let calendar: Calendar
    let anchors: [MetricDayAnchor]
    let graph: MetricDependencyGraph

    /// `endDay` is the December 2026 day of month of the latest anchor, so two
    /// fixtures with different `endDay` model a midnight rollover.
    init(days: Int = 12, baselineDays: Int = 5, timeZone: String = "UTC", endDay: Int = 9) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: timeZone) ?? .current
        calendar = cal
        let end = cal.date(from: DateComponents(year: 2026, month: 12, day: endDay, hour: 12))
            ?? Date(timeIntervalSince1970: 1_796_817_600)
        anchors = MetricDayAnchor.trailing(endingAt: end, count: days, calendar: cal)
        graph = MetricDependencyGraph(anchors: anchors, calendar: cal, baselineWindowDays: baselineDays)
    }

    /// `offset` 0 is the latest day, -1 the day before, and so on.
    func anchor(_ offset: Int) -> MetricDayAnchor { anchors[anchors.count - 1 + offset] }

    func node(_ kind: MetricNodeKind, _ offset: Int) -> MetricNodeID {
        MetricNodeID(kind: kind, dayKey: anchor(offset).key)
    }

    func unix(_ offset: Int, hour: Double) -> Int {
        anchor(offset).start + Int(hour * 3600)
    }

    func nodes(_ kinds: [MetricNodeKind], _ offsets: [Int]) -> Set<MetricNodeID> {
        var result = Set<MetricNodeID>()
        for kind in kinds { for offset in offsets { result.insert(node(kind, offset)) } }
        return result
    }
}
