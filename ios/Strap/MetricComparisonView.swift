import SwiftUI

/// Analytical helpers & dual-series/two-day comparisons (Phase 16, OpenStrap edge/analytics).
enum MetricComparisonStats {
    struct TwoMetricSummary: Equatable {
        let metricA: DetailMetric
        let metricB: DetailMetric
        let alignedCount: Int
        let meanA: Double?
        let meanB: Double?
        let pearsonR: Double?
    }

    struct DayPairDelta: Identifiable, Equatable {
        let metric: DetailMetric
        let valueA: Double?
        let valueB: Double?
        var id: String { metric.id }

        var delta: Double? {
            guard let a = valueA, let b = valueB else { return nil }
            return b - a
        }
    }

    static func compareMetrics(
        _ metricA: DetailMetric,
        and metricB: DetailMetric,
        across points: [MetricDay]
    ) -> TwoMetricSummary {
        var xs: [Double] = []
        var ys: [Double] = []
        for point in points {
            guard let a = point.value(metricA), a.isFinite,
                  let b = point.value(metricB), b.isFinite else { continue }
            xs.append(a)
            ys.append(b)
        }
        let meanA = xs.isEmpty ? nil : Stats.mean(xs)
        let meanB = ys.isEmpty ? nil : Stats.mean(ys)
        return TwoMetricSummary(
            metricA: metricA,
            metricB: metricB,
            alignedCount: xs.count,
            meanA: meanA,
            meanB: meanB,
            pearsonR: pearsonR(xs, ys)
        )
    }

    static func pearsonR(_ xs: [Double], _ ys: [Double]) -> Double? {
        guard xs.count >= 3, xs.count == ys.count else { return nil }
        let n = Double(xs.count)
        let mx = xs.reduce(0, +) / n
        let my = ys.reduce(0, +) / n
        var num = 0.0, dx2 = 0.0, dy2 = 0.0
        for (x, y) in zip(xs, ys) {
            let dx = x - mx
            let dy = y - my
            num += dx * dy
            dx2 += dx * dx
            dy2 += dy * dy
        }
        let denom = sqrt(dx2 * dy2)
        guard denom > 1e-12 else { return nil }
        return max(-1.0, min(1.0, num / denom))
    }

    static func compareDays(_ dayA: MetricDay?, _ dayB: MetricDay?) -> [DayPairDelta] {
        let metrics: [DetailMetric] = [.recovery, .hrv, .rhr, .sleepPerformance, .strain, .respiration, .steps, .calories]
        return metrics.map { metric in
            DayPairDelta(metric: metric, valueA: dayA?.value(metric), valueB: dayB?.value(metric))
        }
    }
}

struct MetricComparisonView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case twoMetrics = "Two Metrics"
        case twoDays = "Two Days"
        var id: String { rawValue }
    }

    let points: [MetricDay]
    let initialMetric: DetailMetric

    @State private var mode: Mode = .twoMetrics
    @State private var metricA: DetailMetric
    @State private var metricB: DetailMetric
    @State private var dayAKey: String
    @State private var dayBKey: String

    init(points: [MetricDay], initialMetric: DetailMetric) {
        self.points = points
        self.initialMetric = initialMetric
        _metricA = State(initialValue: initialMetric)
        _metricB = State(initialValue: initialMetric == .hrv ? .rhr : .hrv)
        let keys = points.map(\.key)
        _dayBKey = State(initialValue: keys.last ?? "")
        _dayAKey = State(initialValue: keys.dropLast().last ?? keys.last ?? "")
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 14) {
                Picker("Comparison mode", selection: $mode) {
                    ForEach(Mode.allCases) { m in Text(m.rawValue).tag(m) }
                }
                .pickerStyle(.segmented)

                if mode == .twoMetrics {
                    twoMetricPanel
                } else {
                    twoDayPanel
                }
            }
            .foregroundStyle(Color.appFG)
        }
        .navigationTitle("Compare")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var twoMetricPanel: some View {
        let summary = MetricComparisonStats.compareMetrics(metricA, and: metricB, across: points)
        return VStack(alignment: .leading, spacing: 14) {
            Panel {
                Picker("First metric", selection: $metricA) {
                    ForEach(DetailMetric.allCases) { m in Text(m.title).tag(m) }
                }
                Picker("Second metric", selection: $metricB) {
                    ForEach(DetailMetric.allCases) { m in Text(m.title).tag(m) }
                }
                Divider().overlay(Color.appLine)
                LabeledContent("Aligned days", value: "\(summary.alignedCount)")
                LabeledContent(metricA.title + " avg", value: metricA.text(summary.meanA))
                LabeledContent(metricB.title + " avg", value: metricB.text(summary.meanB))
                LabeledContent(
                    "Pearson correlation (r)",
                    value: summary.pearsonR.map { String(format: "%+.2f", $0) } ?? "Need >= 3 overlapping days"
                )
            }
            Panel {
                SectionTitle("Daily paired observations")
                ForEach(points.suffix(14).reversed()) { pt in
                    HStack {
                        Text(pt.date.formatted(date: .abbreviated, time: .omitted))
                            .font(StrapTypography.body(12))
                        Spacer()
                        Text(metricA.text(pt.value(metricA)))
                            .font(StrapTypography.metric(13))
                        Text("vs")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                        Text(metricB.text(pt.value(metricB)))
                            .font(StrapTypography.metric(13))
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private var twoDayPanel: some View {
        let dayA = points.first { $0.key == dayAKey }
        let dayB = points.first { $0.key == dayBKey }
        let rows = MetricComparisonStats.compareDays(dayA, dayB)
        return VStack(alignment: .leading, spacing: 14) {
            Panel {
                Picker("Baseline Day A", selection: $dayAKey) {
                    ForEach(points.reversed()) { pt in
                        Text(pt.date.formatted(date: .abbreviated, time: .omitted)).tag(pt.key)
                    }
                }
                Picker("Compare Day B", selection: $dayBKey) {
                    ForEach(points.reversed()) { pt in
                        Text(pt.date.formatted(date: .abbreviated, time: .omitted)).tag(pt.key)
                    }
                }
            }
            Panel {
                SectionTitle("Day B vs Day A deltas")
                ForEach(rows) { row in
                    HStack {
                        Text(row.metric.title)
                            .font(StrapTypography.body(12))
                        Spacer()
                        Text("\(row.metric.text(row.valueA)) -> \(row.metric.text(row.valueB))")
                            .font(StrapTypography.metric(13))
                            .monospacedDigit()
                        if let delta = row.delta {
                            Text(String(format: " (%+.1f)", delta))
                                .font(StrapTypography.body(11, weight: .semibold))
                                .foregroundStyle(Color.appAccent)
                        }
                    }
                    .padding(.vertical, 4)
                    Divider().overlay(Color.appLine)
                }
            }
        }
    }
}
