import SwiftUI

/// A timestamped plot: no line joins missing minute buckets.
struct SleepHeartRateChart: View {
    let domain: SleepTimeDomain
    private let readings: [SleepHRPoint]
    private let segments: [[SleepHRPoint]]
    private let low: Double
    private let high: Double
    private let compact: Bool

    init(domain: SleepTimeDomain, heartRate: [SleepHRPoint], compact: Bool = false) {
        self.domain = domain
        self.compact = compact
        let points = heartRate.map { (unix: $0.unix, bpm: $0.bpm) }
        let indices = Self.sanitizedIndices(points, start: domain.startUnix, end: domain.endUnix - 1)
        readings = indices.map { heartRate[$0] }
        segments = Self.plotSegments(points, indices: indices).map { $0.map { heartRate[$0] } }
        let bounds = indices.reduce(into: (low: 30.0, high: 110.0)) { range, index in
            range.low = min(range.low, points[index].bpm - 2)
            range.high = max(range.high, points[index].bpm + 2)
        }
        low = floor(bounds.low)
        high = ceil(bounds.high)
    }

    static func sanitizedIndices(_ points: [(unix: Int, bpm: Double)], start: Int, end: Int) -> [Int] {
        guard end >= start else { return [] }
        return points.indices.filter { index in
            let point = points[index]
            return point.unix >= start && point.unix <= end
                && point.bpm.isFinite && point.bpm > 0
        }.sorted { a, b in
            if points[a].unix == points[b].unix { return a < b }
            return points[a].unix < points[b].unix
        }
    }

    /// Presentation only. Segment before reducing points so missing intervals
    /// cannot be connected. Preserve extrema and endpoints, including flat HR.
    /// Unlike the reported legacy decimator, zero-area buckets are not gaps.
    static func plotSegments(_ points: [(unix: Int, bpm: Double)], indices: [Int],
                             maxPointsPerSegment: Int = 320) -> [[Int]] {
        var segments: [[Int]] = []
        for index in indices {
            if let previous = segments.last?.last,
               Double(points[index].unix) - Double(points[previous].unix) <= 90 {
                segments[segments.count - 1].append(index)
            } else {
                segments.append([index])
            }
        }
        let cap = max(4, maxPointsPerSegment)
        return segments.map { segment in
            guard segment.count > cap else { return segment }
            let interior = segment.count - 2
            let buckets = (cap - 2) / 2
            var selected = [segment[0]]
            for bucket in 0..<buckets {
                let lo = 1 + bucket * interior / buckets
                let hi = 1 + (bucket + 1) * interior / buckets
                var minIndex = lo, maxIndex = lo
                for j in lo..<hi {
                    if points[segment[j]].bpm < points[segment[minIndex]].bpm { minIndex = j }
                    if points[segment[j]].bpm > points[segment[maxIndex]].bpm { maxIndex = j }
                }
                selected.append(segment[min(minIndex, maxIndex)])
                if minIndex != maxIndex { selected.append(segment[max(minIndex, maxIndex)]) }
            }
            selected.append(segment[segment.count - 1])
            return selected
        }
    }

    /// Saved timestamps mark the beginning of observed minute buckets. Look up
    /// the original bucket rather than the nearest drawn or reduced point.
    static func bpm(at unix: Int, readings: [SleepHRPoint]) -> Double? {
        var lower = 0
        var upper = readings.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if readings[middle].unix <= unix { lower = middle + 1 }
            else { upper = middle }
        }
        guard lower > 0, readings[lower - 1].unix / 60 == unix / 60 else { return nil }
        return readings[lower - 1].bpm
    }

    var body: some View {
        if readings.isEmpty {
            EmptyState(title: "Overnight heart rate unavailable", detail: "Heart rate appears when recorded samples cover the sleep window.")
        } else {
            SleepTimePlot(domain: domain, title: "Overnight heart rate", identifier: "sleep.heartRate",
                          height: compact ? AppLayout.sleepMainHeartRatePlotHeight : AppLayout.sleepHeartRatePlotHeight,
                          showsHeading: !compact,
                          axisWidth: compact ? AppLayout.sleepHeartRateAxisWidth : AppLayout.sleepChartAxisWidth) { unix in
                Self.bpm(at: unix, readings: readings).map { "\(Int($0.rounded())) bpm" } ?? "No reading"
            } axis: {
                VStack(alignment: .trailing) {
                    Text(compact ? "\(Int(high))" : "\(Int(high)) bpm")
                    Spacer()
                    Text("\(Int((high + low) / 2))")
                    Spacer()
                    Text("\(Int(low))")
                }
                .font(StrapTypography.metric(10))
                .foregroundStyle(Color.appMuted)
            } plot: {
                Canvas { context, size in
                    var guides = Path()
                    for fraction in [0.0, 0.5, 1.0] {
                        let y = size.height * fraction
                        guides.move(to: CGPoint(x: 0, y: y))
                        guides.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    context.stroke(guides, with: .color(.appChartGrid.opacity(StrapDesign.Chart.gridOpacity)), lineWidth: StrapDesign.Chart.gridLineWidth)

                    if compact {
                        var bounds = Path()
                        for x in [0.0, size.width] {
                            bounds.move(to: CGPoint(x: x, y: 0))
                            bounds.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        context.stroke(bounds, with: .color(Color.appMuted.opacity(0.6)),
                                       style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    }

                    var path = Path()
                    var dots = Path()
                    for segment in segments {
                        for (index, point) in segment.enumerated() {
                            let x = size.width * domain.fraction(at: point.unix)
                            let y = size.height * (1 - (point.bpm - low) / (high - low))
                            let position = CGPoint(x: x, y: y)
                            if segment.count == 1 {
                                dots.addEllipse(in: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3))
                            } else if index == 0 { path.move(to: position) }
                            else { path.addLine(to: position) }
                        }
                    }
                    context.stroke(path, with: .color(.appSleep), lineWidth: StrapDesign.Chart.lineWidth)
                    context.fill(dots, with: .color(.appSleep))
                }
            }
        }
    }
}
