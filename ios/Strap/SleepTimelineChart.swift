import SwiftUI

/// Plot coordinates use the saved night as their domain, including gaps.
struct SleepTimeDomain: Equatable {
    let startUnix: Int
    let endUnix: Int

    func fraction(at unix: Int) -> Double {
        (Double(unix) - Double(startUnix)) / max(1, Double(endUnix) - Double(startUnix))
    }

    func time(at fraction: Double) -> Int {
        guard endUnix > startUnix else { return startUnix }
        let span = Double(endUnix) - Double(startUnix)
        return min(endUnix - 1, startUnix + Int(span * min(1, max(0, fraction))))
    }

    func clock(_ unix: Int) -> String {
        Date(timeIntervalSince1970: Double(unix)).formatted(date: .omitted, time: .shortened)
    }
}

/// Interaction and labeling shared by overnight plots. Touch selection stays
/// in the time domain so a cursor over a gap cannot claim a measurement.
struct SleepTimePlot<Axis: View, Plot: View>: View {
    let domain: SleepTimeDomain
    let title: String
    let identifier: String
    let height: CGFloat
    let showsHeading: Bool
    let axisWidth: CGFloat
    let reading: (Int) -> String
    let axis: Axis
    let plot: Plot

    @State private var selectedUnix: Int?

    init(domain: SleepTimeDomain, title: String, identifier: String, height: CGFloat,
         showsHeading: Bool = true, axisWidth: CGFloat = AppLayout.sleepChartAxisWidth,
         reading: @escaping (Int) -> String, @ViewBuilder axis: () -> Axis, @ViewBuilder plot: () -> Plot) {
        self.domain = domain
        self.title = title
        self.identifier = identifier
        self.height = height
        self.showsHeading = showsHeading
        self.axisWidth = axisWidth
        self.reading = reading
        self.axis = axis()
        self.plot = plot()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsHeading {
                Text(title)
                    .font(StrapTypography.body(14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Text(selectedUnix.map { "\(domain.clock($0)) · \(reading($0))" }
                 ?? (showsHeading ? "Touch and drag to explore" : " "))
                .font(StrapTypography.body(12, weight: .medium))
                .frame(minHeight: 16, alignment: .leading)
                .foregroundStyle(Color.appMuted)
                .accessibilityIdentifier("\(identifier).reading")
                .accessibilityHidden(true)

            HStack(spacing: AppLayout.sleepChartAxisGap) {
                axis.frame(width: axisWidth, height: height, alignment: .trailing)
                    .accessibilityHidden(true)
                GeometryReader { geometry in
                    plot
                        .overlay(alignment: .leading) {
                            if let selectedUnix {
                                Rectangle()
                                    .fill(Color.appFG.opacity(0.72))
                                    .frame(width: StrapDesign.Chart.selectedLineWidth)
                                    .offset(x: min(max(0, geometry.size.width - 1),
                                                   geometry.size.width * domain.fraction(at: selectedUnix)))
                                    .allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { value in
                            select(at: value.location.x, width: geometry.size.width)
                        })
                        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { value in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            select(at: value.location.x, width: geometry.size.width)
                        })
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(selectedUnix.map { "\(domain.clock($0)), \(reading($0))" }
                    ?? "\(domain.clock(domain.startUnix)) to \(domain.clock(domain.endUnix))")
                .accessibilityHint("Swipe up or down to explore by fifteen minutes")
                .accessibilityIdentifier(identifier)
                .accessibilityAdjustableAction { direction in
                    let unix = selectedUnix ?? domain.startUnix
                    switch direction {
                    case .increment: select(at: domain.fraction(at: unix + 900), width: 1)
                    case .decrement: select(at: domain.fraction(at: unix - 900), width: 1)
                    @unknown default: break
                    }
                }
            }
            .frame(height: height)

            HStack {
                Text(domain.clock(domain.startUnix))
                Spacer()
                Text(domain.clock(domain.endUnix))
            }
            .font(StrapTypography.metric(11))
            .foregroundStyle(Color.appMuted)
            .padding(.leading, axisWidth + AppLayout.sleepChartAxisGap)
            .accessibilityHidden(true)
        }
        .foregroundStyle(Color.appFG)
        .onChange(of: domain) { _, _ in selectedUnix = nil }
    }

    private func select(at x: CGFloat, width: CGFloat) {
        guard width > 0 else { return }
        let unix = domain.time(at: x / width)
        if selectedUnix != unix { selectedUnix = unix }
    }
}

extension SleepStage {
    var color: Color {
        switch self {
        case .wake: return .appSleepAwake
        case .light: return .appSleepLight
        case .deep: return .appSleepDeep
        case .rem: return .appSleepREM
        }
    }
}

/// Each row represents exactly one saved stage. Missing spans are drawn on a
/// separate row, so their width and location are legible even in partial data.
struct StageHypnogram: View {
    let domain: SleepTimeDomain
    let segments: [SleepStageSegment]

    private static let rows: [SleepStage] = [.wake, .light, .deep, .rem]

    init(domain: SleepTimeDomain, segments: [SleepStageSegment]) {
        self.domain = domain
        self.segments = Self.clippedSegments(segments, in: domain)
    }

    static func clippedSegments(_ segments: [SleepStageSegment], in domain: SleepTimeDomain) -> [SleepStageSegment] {
        segments.compactMap { segment in
            let start = max(segment.startUnix, domain.startUnix)
            let end = min(segment.endUnix, domain.endUnix)
            guard end > start else { return nil }
            return SleepStageSegment(startUnix: start, endUnix: end, stage: segment.stage)
        }.sorted { $0.startUnix < $1.startUnix }
    }

    var body: some View {
        let gaps = Self.unclassifiedIntervals(in: domain, segments: segments)
        let rowCount = Self.rows.count + (gaps.isEmpty ? 0 : 1)
        SleepTimePlot(domain: domain, title: "Sleep timeline", identifier: "sleep.timeline",
                      height: CGFloat(rowCount) * AppLayout.sleepStageRowHeight) { unix in
            Self.stage(at: unix, segments: segments)?.title ?? "Unclassified"
        } axis: {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(Self.rows) { stage in
                    axisLabel(stage == .deep ? "Deep (SWS)" : stage.title)
                }
                if !gaps.isEmpty { axisLabel("Unknown") }
            }
        } plot: {
            Canvas { context, size in
                let rowHeight = AppLayout.sleepStageRowHeight
                var guides = Path()
                for index in 0..<rowCount {
                    let y = (CGFloat(index) + 0.5) * rowHeight
                    guides.move(to: CGPoint(x: 0, y: y))
                    guides.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(guides, with: .color(.appChartGrid.opacity(StrapDesign.Chart.gridOpacity)), lineWidth: StrapDesign.Chart.gridLineWidth)

                for segment in segments {
                    guard let row = Self.rows.firstIndex(of: segment.stage) else { continue }
                    let rect = segmentRect(segment.startUnix..<segment.endUnix, row: row, width: size.width)
                    context.fill(Path(rect), with: .color(segment.stage.color))
                }
                for gap in gaps {
                    let rect = segmentRect(gap, row: Self.rows.count, width: size.width)
                    context.fill(Path(rect), with: .color(.appSleepUnclassified.opacity(0.15)))
                    var dashes = Path()
                    dashes.move(to: CGPoint(x: rect.minX, y: rect.midY))
                    dashes.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                    context.stroke(dashes, with: .color(.appSleepUnclassified),
                                   style: StrokeStyle(lineWidth: 2, dash: [2, 2]))
                }
            }
        }
    }

    static func stage(at unix: Int, segments: [SleepStageSegment]) -> SleepStage? {
        var lower = 0
        var upper = segments.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if segments[middle].startUnix <= unix { lower = middle + 1 }
            else { upper = middle }
        }
        guard lower > 0, unix < segments[lower - 1].endUnix else { return nil }
        return segments[lower - 1].stage
    }

    static func unclassifiedIntervals(in domain: SleepTimeDomain, segments: [SleepStageSegment]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var coveredUntil = domain.startUnix
        for segment in segments {
            if segment.startUnix > coveredUntil { result.append(coveredUntil..<segment.startUnix) }
            coveredUntil = max(coveredUntil, segment.endUnix)
        }
        if coveredUntil < domain.endUnix { result.append(coveredUntil..<domain.endUnix) }
        return result
    }

    private func axisLabel(_ title: String) -> some View {
        Text(title)
            .font(StrapTypography.body(10, weight: .medium))
            .foregroundStyle(Color.appMuted)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(height: AppLayout.sleepStageRowHeight)
    }

    private func segmentRect(_ interval: Range<Int>, row: Int, width: CGFloat) -> CGRect {
        let start = width * domain.fraction(at: interval.lowerBound)
        let end = width * domain.fraction(at: interval.upperBound)
        let mid = (CGFloat(row) + 0.5) * AppLayout.sleepStageRowHeight
        return CGRect(x: start, y: mid - AppLayout.sleepStageTrackHeight / 2,
                      width: end - start, height: AppLayout.sleepStageTrackHeight)
    }
}
