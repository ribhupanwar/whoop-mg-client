import SwiftUI

/// Fixed calendar slots preserve missing dates in weekly and longer views.
struct SleepTrendChart: View {
    enum Style { case bars, line, stacked, range }

    let dates: [Date]
    let values: [Double?]
    var secondary: [Double?] = []
    var tertiary: [Double?] = []
    var style: Style = .bars
    var maximum: Double = 100
    var minimum: Double = 0
    var color: Color = .appSleep
    var secondaryColor: Color = .appGood
    var tertiaryColor: Color = .appWarn
    var format: (Double) -> String = { "\(Int($0.rounded()))%" }
    var secondaryFormat: ((Double) -> String)? = nil

    @State private var selectedIndex: Int?

    var body: some View {
        let selected = selectedIndex ?? dates.indices.last
        VStack(alignment: .leading, spacing: 8) {
            if let selected, dates.indices.contains(selected) {
                Text("\(dates[selected].formatted(.dateTime.month(.abbreviated).day())) · \(reading(at: selected))")
                    .font(StrapTypography.body(12, weight: .semibold))
                    .foregroundStyle(Color.appFG)
                    .accessibilityHidden(true)
            }
            HStack(spacing: AppLayout.sleepChartAxisGap) {
                VStack(alignment: .trailing) {
                    Text(format(style == .range ? minimum : maximum))
                    Spacer()
                    Text(format((minimum + maximum) / 2))
                    Spacer()
                    Text(format(style == .range ? maximum : minimum))
                }
                .font(StrapTypography.metric(10))
                .foregroundStyle(Color.appMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: AppLayout.sleepChartAxisWidth, alignment: .trailing)
                .accessibilityHidden(true)

                GeometryReader { geometry in
                    let slot = geometry.size.width / CGFloat(max(1, dates.count))
                    Canvas { context, size in
                        var grid = Path()
                        for fraction in [0.0, 0.5, 1.0] {
                            let y = size.height * fraction
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        context.stroke(grid, with: .color(.appChartGrid.opacity(StrapDesign.Chart.gridOpacity)), lineWidth: StrapDesign.Chart.gridLineWidth)
                        if style == .line {
                            drawLine(values, color: color, slot: slot, height: size.height, context: context)
                            drawLine(secondary, color: secondaryColor, slot: slot, height: size.height, context: context)
                        } else {
                            for index in dates.indices {
                                drawColumn(at: index, slot: slot, height: size.height, context: context)
                            }
                        }
                    }
                    .overlay(alignment: .leading) {
                        if let selected {
                            Rectangle().fill(Color.appFG.opacity(0.72)).frame(width: StrapDesign.Chart.selectedLineWidth)
                                .offset(x: slot * (CGFloat(selected) + 0.5))
                                .allowsHitTesting(false)
                        }
                    }
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { select(x: $0.location.x, slot: slot) })
                    .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        select(x: value.location.x, slot: slot)
                    })
                }
            }
            .frame(height: AppLayout.sleepHeartRatePlotHeight)
            HStack {
                if let first = dates.first {
                    Text(first.formatted(.dateTime.month(.abbreviated).day()))
                }
                Spacer()
                if let last = dates.last {
                    Text(last.formatted(.dateTime.month(.abbreviated).day()))
                }
            }
            .font(StrapTypography.metric(11))
            .foregroundStyle(Color.appMuted)
            .padding(.leading, AppLayout.sleepChartAxisWidth + AppLayout.sleepChartAxisGap)
            .accessibilityHidden(true)
        }
        .padding(.top, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Daily readings")
        .accessibilityValue(selected.map { index in
            guard dates.indices.contains(index) else { return "No readings" }
            return "\(dates[index].formatted(date: .abbreviated, time: .omitted)), \(reading(at: index))"
        } ?? "No readings")
        .accessibilityHint("Swipe up or down to explore by day")
        .accessibilityAdjustableAction { direction in
            guard let selected, !dates.isEmpty else { return }
            switch direction {
            case .increment: selectedIndex = min(dates.count - 1, selected + 1)
            case .decrement: selectedIndex = max(0, selected - 1)
            @unknown default: break
            }
        }
        .onChange(of: dates) { _, _ in selectedIndex = nil }
    }

    private func select(x: CGFloat, slot: CGFloat) {
        guard slot > 0, !dates.isEmpty else { return }
        let index = min(dates.count - 1, max(0, Int(x / slot)))
        if selectedIndex != index { selectedIndex = index }
    }

    private func value(_ series: [Double?], _ index: Int) -> Double? {
        guard series.indices.contains(index), let value = series[index], value.isFinite else { return nil }
        return value
    }

    private func reading(at index: Int) -> String {
        let first = value(values, index)
        let second = value(secondary, index)
        let third = value(tertiary, index)
        let otherFormat = secondaryFormat ?? format
        switch style {
        case .stacked:
            if let first, let parts = stackedValues(primary: first, index: index) {
                return "\(format(parts.reduce(0, +))) total"
            }
            return first != nil || second != nil || third != nil ? "Partial data" : "No reading"
        case .range:
            guard let first, let second else { return "No reading" }
            return "\(format(first)) – \(otherFormat(second))"
        case .line:
            if !secondary.isEmpty && (first != nil || second != nil) {
                return "\(first.map(format) ?? "No reading") / \(second.map(otherFormat) ?? "No reading")"
            }
            return first.map(format) ?? "No reading"
        case .bars:
            return first.map(format) ?? "No reading"
        }
    }

    private func stackedValues(primary: Double, index: Int) -> [Double]? {
        var values = [primary]
        if !secondary.isEmpty {
            guard let secondary = value(secondary, index) else { return nil }
            values.append(secondary)
        }
        if !tertiary.isEmpty {
            guard let tertiary = value(tertiary, index) else { return nil }
            values.append(tertiary)
        }
        return values
    }

    private func y(_ value: Double, height: CGFloat) -> CGFloat {
        let fraction = min(1, max(0, (value - minimum) / max(0.001, maximum - minimum)))
        return height * (style == .range ? fraction : 1 - fraction)
    }

    private func drawLine(_ series: [Double?], color: Color, slot: CGFloat, height: CGFloat, context: GraphicsContext) {
        var path = Path()
        var dots = Path()
        var previous: CGPoint?
        for index in dates.indices {
            guard let value = value(series, index) else {
                previous = nil
                continue
            }
            let point = CGPoint(x: slot * (CGFloat(index) + 0.5), y: y(value, height: height))
            if previous != nil { path.addLine(to: point) }
            else { path.move(to: point) }
            let radius: CGFloat = dates.count <= 10 ? 2.4 : 1.3
            dots.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
            previous = point
        }
        context.stroke(path, with: .color(color), lineWidth: StrapDesign.Chart.lineWidth)
        context.fill(dots, with: .color(color))
    }

    private func drawColumn(at index: Int, slot: CGFloat, height: CGFloat, context: GraphicsContext) {
        guard let value = value(values, index) else { return }
        let width = min(16, slot * 0.64)
        let x = slot * (CGFloat(index) + 0.5) - width / 2
        let upper = y(value, height: height)
        if style == .range {
            guard let end = self.value(secondary, index) else { return }
            let lower = y(end, height: height)
            context.fill(Path(CGRect(x: x, y: min(upper, lower), width: width, height: abs(lower - upper))), with: .color(color))
        } else if style == .stacked {
            guard let values = stackedValues(primary: value, index: index) else { return }
            var sum = 0.0
            for (part, tint) in zip(values, [color, secondaryColor, tertiaryColor]) {
                let bottom = y(sum, height: height)
                sum += part
                let top = y(sum, height: height)
                context.fill(Path(CGRect(x: x, y: top, width: width, height: max(0, bottom - top))), with: .color(tint))
            }
        } else {
            context.fill(Path(CGRect(x: x, y: upper, width: width, height: height - upper)), with: .color(color))
        }
    }
}

/// Asleep and awake each occupy their own row. The unclassified row only
/// contains uncovered intervals from the recorded time-in-bed window.
struct SleepEfficiencyTimeline: View {
    let domain: SleepTimeDomain
    let segments: [SleepStageSegment]

    var body: some View {
        let staged = StageHypnogram.clippedSegments(segments, in: domain)
        let asleep = staged.filter { $0.stage != .wake }.map { $0.startUnix..<$0.endUnix }
        let awake = staged.filter { $0.stage == .wake }.map { $0.startUnix..<$0.endUnix }
        let unclassified = StageHypnogram.unclassifiedIntervals(in: domain, segments: staged)
        VStack(spacing: 12) {
            timeline("Asleep", color: .appSleep, intervals: asleep)
            timeline("Awake", color: .appSleepAwake, intervals: awake)
            if !unclassified.isEmpty {
                timeline("Unknown", color: .appSleepUnclassified, intervals: unclassified, dashed: true)
            }
        }
        .accessibilityHidden(true)
    }

    private func timeline(_ title: String, color: Color, intervals: [Range<Int>], dashed: Bool = false) -> some View {
        HStack(spacing: AppLayout.sleepChartAxisGap) {
            Text(title)
                .font(StrapTypography.body(10, weight: .medium))
                .foregroundStyle(Color.appMuted)
                .frame(width: AppLayout.sleepChartAxisWidth, alignment: .trailing)
            Canvas { context, size in
                for interval in intervals {
                    let start = size.width * domain.fraction(at: interval.lowerBound)
                    let end = size.width * domain.fraction(at: interval.upperBound)
                    let rect = CGRect(x: start, y: 0, width: end - start, height: size.height)
                    context.fill(Path(rect), with: .color(color.opacity(dashed ? 0.20 : 1)))
                    if dashed {
                        var line = Path()
                        line.move(to: CGPoint(x: rect.minX, y: rect.midY))
                        line.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: [2, 2]))
                    }
                }
            }
            .frame(height: AppLayout.sleepStageTrackHeight)
            .background(Color.appRaised, in: Capsule())
            .clipShape(Capsule())
        }
    }
}

struct SleepHatchedTrack: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.appRaised.opacity(0.5)))
            var path = Path()
            stride(from: -size.height, to: size.width, by: 7).forEach { x in
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            context.stroke(path, with: .color(Color.appMuted.opacity(0.2)), lineWidth: 3)
        }
    }
}
