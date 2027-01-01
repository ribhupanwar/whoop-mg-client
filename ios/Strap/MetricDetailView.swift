import SwiftUI

let strainBlue = Color.appStrain
let recoveryLineBlue = Color.appSleep
let zonePalette: [Color] = [Color(hex: 0x337099), Color(hex: 0x2D9CDB), Color(hex: 0x00B2FE), Color(hex: 0xF2994A), Color(hex: 0xEB5757)]

extension DetailMetric {
    var title: String {
        switch self {
        case .strain: return "Strain"
        case .vo2: return "VO₂ max"
        case .recovery: return "Recovery"
        case .hrv: return "Heart rate variability"
        case .rhr: return "Resting heart rate"
        case .respiration: return "Respiratory rate"
        case .sleepPerformance: return "Sleep performance"
        case .zonesLow: return "HR zones 1–3"
        case .zonesHigh: return "HR zones 4–5"
        case .steps: return "Steps"
        case .calories: return "Calories"
        case .strength: return "Strength activity time"
        }
    }
    var icon: String {
        switch self {
        case .hrv: return "waveform.path.ecg"
        case .rhr: return "heart"
        case .respiration, .vo2: return "lungs"
        case .sleepPerformance: return "moon"
        case .zonesLow, .zonesHigh: return "heart.text.square"
        case .strength: return "dumbbell"
        case .steps: return "figure.walk"
        case .calories: return "flame"
        default: return "chart.bar"
        }
    }
    var isLine: Bool { self == .hrv || self == .rhr || self == .respiration || self == .vo2 }
    var isTime: Bool { self == .zonesLow || self == .zonesHigh || self == .strength }
    func text(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        if isTime { return ActivityFormat.clock(minutes: value) }
        switch self {
        case .strain, .respiration, .vo2: return String(format: "%.1f", value)
        case .recovery, .sleepPerformance: return String(format: "%.0f%%", value)
        default: return Int(value.rounded()).formatted()
        }
    }
    func color(_ value: Double?) -> Color {
        if self == .recovery, let value {
            return value >= 67 ? Color.appRecoveryGreen : value >= 34 ? Color.appRecoveryYellow : Color.appRecoveryRed
        }
        return self == .sleepPerformance ? .appSleep : isLine ? recoveryLineBlue : strainBlue
    }
}

/// Dedicated daily Recovery/Strain pages, sharing dated inputs and chart slots.
struct MetricDetailView: View {
    @EnvironmentObject private var store: AppStore
    let recoveryMode: Bool
    @State private var dayOffset = 0
    @State private var detail: DetailMetric?
    @State private var showInfo = false
    @State private var expandedInsight = false
    @State private var scoreContentWidth: CGFloat = 388

    init(recoveryMode: Bool, initialDayOffset: Int = 0) {
        self.recoveryMode = recoveryMode
        _dayOffset = State(initialValue: min(0, initialDayOffset))
    }

    private var endDate: Date {
        let now = StrapPreviewClock.now(isPreview: store.isPreview)
        return Calendar.current.date(byAdding: .day, value: dayOffset, to: now) ?? now
    }
    private var selectedKey: String { JournalStore.dayKey(for: endDate) }
    private var mainMetric: DetailMetric { recoveryMode ? .recovery : .strain }
    private var metrics: [DetailMetric] {
        recoveryMode ? [.recovery, .hrv, .rhr, .respiration, .sleepPerformance]
            : [.strain, .zonesLow, .zonesHigh, .steps, .calories, .strength]
    }
    private var energy: [String: Double] {
        var values: [String: Double] = [:]
        for record in store.liveActivities {
            if let kcal = store.activeKcal(for: record) { values[record.dateKey, default: 0] += kcal }
        }
        for session in store.detectedBandActivities {
            guard !store.liveActivities.contains(where: { $0.startedUnix <= session.endUnix && session.startUnix < $0.endedUnix }) else { continue }
            if let kcal = store.activeKcal(for: session) {
                let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: TimeInterval(session.startUnix)))
                values[key, default: 0] += kcal
            }
        }
        return values
    }
    private var points: [MetricDay] {
        if store.isPreview {
            var preview = MetricPreviewTimeline.make(ending: endDate, count: 37,
                referenceToday: StrapPreviewClock.now(isPreview: true))
            #if DEBUG
            // Isolated visual states, unavailable to production builds and
            // never written to the store or used for physiological tuning.
            if StrapMotion.capturingFixture,
               let option = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--preview-recovery-score=") }),
               let score = Double(option.dropFirst("--preview-recovery-score=".count)),
               [23.0, 53.0, 87.0].contains(score), let day = preview.last {
                preview[preview.count - 1] = MetricDay(date: day.date, key: day.key,
                    recorded: day.recorded, recovery: score, zones: day.zones,
                    calories: day.calories, strength: day.strength, vo2: day.vo2, imported: day.imported)
            }
            #endif
            return preview
        }
        return store.applyingLatestNight(to: MetricTimelineMemoizer.shared.timeline(
            days: store.band.days, live: store.liveActivities, manual: store.manualActivities,
            caloriesByDay: energy, ending: endDate, sleepNeedHours: store.settings.sleepNeedHours,
            maxHR: store.settings.profileMaxHeartRate(on: endDate),
            imported: store.whoopImportedDays,
            runningVO2Observations: store.qualifiedRunningVO2Observations))
    }

    var body: some View {
        let history = points
        let current = history.last
        Screen {
            VStack(alignment: .leading, spacing: 0) {
                hero(current, history: history)
                if current?.usesWHOOP(mainMetric) == true {
                    Hint("WHOOP imported · original source value for this date")
                }
                summary(current, history: history)
                if recoveryMode, !store.isPreview, let reference = store.whoopComparison,
                   reference.validate(), selectedKey == reference.date {
                    Panel {
                        SectionTitle("WHOOP reference · recovery")
                        WhoopComparisonCell(label: "Recovery", reference: reference.recovery, local: current?.usesWHOOP(.recovery) == false ? current?.value(.recovery) : nil, unit: "pts")
                        WhoopComparisonCell(label: "HRV", reference: reference.hrvMs, local: current?.usesWHOOP(.hrv) == false ? current?.value(.hrv) : nil, unit: "ms")
                        WhoopComparisonCell(label: "RHR", reference: reference.rhrBpm, local: current?.usesWHOOP(.rhr) == false ? current?.value(.rhr) : nil, unit: "bpm")
                    }
                }
                if recoveryMode { behaviorCard } else { activities }
                Text("Weekly Trends").font(StrapTypography.body(19, weight: .semibold)).padding(.vertical, 18)
                ForEach(metrics) { metric in
                    Panel(gradient: .dashboardCard) {
                        Button { detail = metric } label: {
                            HStack {
                                Text(metric.title.uppercased()).font(StrapTypography.body(11, weight: .bold)).tracking(0.8)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Color.appMuted)
                            }.foregroundStyle(Color.appFG)
                        }.buttonStyle(.plain).padding(.bottom, 20)
                        WeeklyMetricChart(metric: metric, points: Array(history.suffix(7)), selectedKey: selectedKey)

                    }
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                dateControl.frame(maxWidth: 240)
            }
            ToolbarItem(placement: .topBarTrailing) { Button { showInfo = true } label: { Image(systemName: "info.circle").foregroundStyle(Color.appMuted) } }
        }
        .alert("About these measurements", isPresented: $showInfo) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Band Recovery and Strain are local estimates. WHOOP imported scores fill missing chart values and are labelled separately. The white strain-ring marker is the previous 30-day recorded average. Recovery requires earlier baseline days. Zone time is recorded HR coverage; calories are active session estimates, not a full-day total. Missing data stays blank. Local estimates are not WHOOP scores; imported WHOOP values are preserved as reported.")
        }
        .navigationDestination(item: $detail) { metric in
            MetricHistoryView(metric: metric, initialDayOffset: dayOffset)
        }
        .onAppear {
            #if DEBUG
            if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--preview-chart=") }),
               let metric = DetailMetric(rawValue: String(argument.dropFirst("--preview-chart=".count))) { detail = metric }
            #endif
        }
        .safeAreaInset(edge: .bottom) { insight(current, history: history) }
    }

    private var dateControl: some View {
        HStack(spacing: 4) {
            Button { dayOffset -= 1 } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .accessibilityLabel("Previous day")
                .accessibilityIdentifier("metricDetail.previousDay")
            Text(dayOffset == 0 ? "TODAY" : endDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()).uppercased())
                .font(StrapTypography.body(12, weight: .bold)).tracking(1)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("metricDetail.date")
                .contextMenu {
                    Button("Previous day") { dayOffset -= 1 }
                    Button("Next day") { dayOffset = min(0, dayOffset + 1) }.disabled(dayOffset == 0)
                    Button("Today") { dayOffset = 0 }
                }
            Button { dayOffset = min(0, dayOffset + 1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .disabled(dayOffset == 0)
                .accessibilityLabel("Next day")
                .accessibilityIdentifier("metricDetail.nextDay")
        }.foregroundStyle(Color.appFG)
    }

    private func hero(_ day: MetricDay?, history: [MetricDay]) -> some View {
        let value = day?.value(mainMetric)
        let scale = recoveryMode ? 100.0 : 21.0
        let mean = MetricTimeline.comparison(mainMetric, before: selectedKey, in: history)
        let factor = StrapDesign.Ring.referenceScale(contentWidth: scoreContentWidth)
        let diameter = StrapDesign.Ring.scoreDetailDiameter(contentWidth: scoreContentWidth)
        let stroke = StrapDesign.Ring.referenceDetailStroke * factor
        return ZStack {
            Circle().strokeBorder(Color.appRingTrack, lineWidth: stroke)
            if let value {
                Circle().trim(from: 0, to: min(1, max(0, value / scale)))
                    .stroke(mainMetric.color(value), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .padding(stroke / 2)
                    .rotationEffect(.degrees(-90))
            }
            if !recoveryMode, let mean {
                Rectangle().fill(Color.appFG).frame(width: 3.5, height: stroke)
                    .offset(y: -(diameter - stroke) / 2).rotationEffect(.degrees(mean / 21 * 360))
            }
            VStack(spacing: 4) {
                Text("STRAP").font(StrapTypography.body(14, weight: .light)).tracking(3).foregroundStyle(Color.appMuted)
                ScoreValueText(value: mainMetric.text(value), size: StrapDesign.Ring.referenceDetailValueSize * factor)
                    .minimumScaleFactor(0.7).lineLimit(1)
                Text(mainMetric.title.uppercased()).font(StrapTypography.body(11, weight: .bold)).tracking(1)
                if recoveryMode, let value {
                    Text(value >= 67 ? "RECOVERED" : value >= 34 ? "ADEQUATE" : "REST & RECOVER")
                        .font(StrapTypography.body(10.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(value >= 67 ? Color.appRecoveryGreen : value >= 34 ? Color.appRecoveryYellow : Color.appRecoveryRed)
                }
            }.padding(16)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("metricDetail.score")
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            if width > 0 { scoreContentWidth = width }
        }
        .padding(.top, 24)
        .padding(.bottom, 34)
    }

    @ViewBuilder
    private func comparisonIndicator(_ metric: DetailMetric, day: MetricDay?, history: [MetricDay]) -> some View {
        if let value = day?.value(metric),
           let mean = MetricTimeline.comparison(metric, before: selectedKey, in: history) {
            let unchanged = metric.text(value) == metric.text(mean)
            let rises = value > mean
            let favourable = (metric == .rhr || metric == .respiration) ? !rises : rises
            Image(systemName: unchanged ? "circle.fill" : rises ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                .font(.system(size: unchanged ? 5 : 7))
                .foregroundStyle(unchanged ? Color.appMuted : favourable ? Color.appGood : Color.appWarn)
                .accessibilityLabel(unchanged ? "Same as comparison" : rises ? "Above comparison" : "Below comparison")
        }
    }

    private func summary(_ day: MetricDay?, history: [MetricDay]) -> some View {
        let rows: [DetailMetric] = recoveryMode ? [.hrv, .rhr, .respiration, .sleepPerformance] : [.zonesLow, .zonesHigh, .strength, .steps]
        return Panel {
            ForEach(rows) { metric in
                HStack(spacing: 10) {
                    Image(systemName: metric.icon).font(.system(size: 18, weight: .light)).foregroundStyle(Color.appMuted).frame(width: 24)
                    Text(metric.title.uppercased()).font(StrapTypography.body(11, weight: .bold)).tracking(0.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("metricDetail.summary.\(metric.rawValue).title")
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(metric.text(day?.value(metric))).font(StrapTypography.metric(21, weight: .bold))
                                .lineLimit(1)
                                .accessibilityIdentifier("metricDetail.summary.\(metric.rawValue).value")
                            comparisonIndicator(metric, day: day, history: history)
                        }
                        Text(metric.text(MetricTimeline.comparison(metric, before: selectedKey, in: history)))
                            .font(StrapTypography.metric(10, weight: .regular)).foregroundStyle(Color.appMuted)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                }.padding(.vertical, 14)
                if metric != rows.last { Divider().overlay(Color.appLine) }
            }
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    Image(systemName: "arrowtriangle.up.fill").foregroundStyle(Color.appGood)
                    Image(systemName: "arrowtriangle.down.fill").foregroundStyle(Color.appWarn)
                }.font(.system(size: 6))
                Text("Today vs. last 30 days").font(StrapTypography.body(10))
            }
            .foregroundStyle(Color.appMuted)
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6)).padding(.top, 10)
        }
        .overlay(alignment: .top) {
            SleepMetricNotch().fill(Color(hex: 0x2B3236)).frame(width: 20, height: 10).offset(y: -10)
        }
    }

    private var behaviorCard: some View {
        NavigationLink(value: Route.journal) {
            Panel {
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Behavior insights").font(StrapTypography.body(14, weight: .semibold))
                        Text("Review your daily journal alongside your recovery history.").font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                        Label("VIEW JOURNAL", systemImage: "arrow.right").font(StrapTypography.body(10, weight: .bold)).foregroundStyle(strainBlue)
                    }
                    Image(systemName: "checkmark.circle").font(.system(size: 78, weight: .light)).foregroundStyle(Color.appMuted)
                }
            }
        }.buttonStyle(.plain).foregroundStyle(Color.appFG)
    }

    private var activities: some View {
        let live = store.liveActivities(on: selectedKey)
        let detected = store.detectedActivities(on: selectedKey).filter { session in
            !live.contains { $0.startedUnix <= session.endUnix && session.startUnix < $0.endedUnix }
        }
        let manual = store.manualActivities(on: selectedKey)
        return VStack(alignment: .leading, spacing: 10) {
            Text(dayOffset == 0 ? "Today's Activities" : "Activities").font(StrapTypography.body(19, weight: .semibold)).padding(.top, 14)
            if store.isPreview {
                activityRow("Running · sample", icon: "figure.run", detail: "7:40 AM\n8:10 AM")
            }
            ForEach(detected) { session in
                activityRow(session.kind.capitalized, icon: session.kind == "run" ? "figure.run" : "figure.walk", detail: clockRange(session.startUnix, session.endUnix))
                    .contextMenu { Button("Delete Activity", role: .destructive) { store.deleteDetectedActivity(session) } }
            }
            ForEach(live) { record in
                activityRow("Live session", icon: "waveform.path.ecg", detail: clockRange(record.startedUnix, record.endedUnix))
                    .contextMenu { Button("Delete Activity", role: .destructive) { store.deleteLiveActivity(id: record.id) } }
            }
            ForEach(manual) { record in
                activityRow(record.name, icon: record.kind.icon, detail: record.summary)
                    .contextMenu { Button("Delete Activity", role: .destructive) { store.deleteActivity(id: record.id) } }
            }
            if !store.isPreview && live.isEmpty && detected.isEmpty && manual.isEmpty { Hint("No activities logged for this day.") }
        }
    }

    private func activityRow(_ title: String, icon: String, detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 26)).frame(width: 62, height: 48)
                .background(strainBlue, in: RoundedRectangle(cornerRadius: 9))
            Text(title.uppercased()).font(StrapTypography.body(12, weight: .bold))
            Spacer()
            Text(detail).font(StrapTypography.body(11)).foregroundStyle(Color.appMuted).multilineTextAlignment(.trailing)
        }.padding(8).background(LinearGradient.appCard, in: RoundedRectangle(cornerRadius: 15)).contentShape(Rectangle())
    }
    private func clockRange(_ start: Int, _ end: Int) -> String {
        let a = Date(timeIntervalSince1970: TimeInterval(start)).formatted(date: .omitted, time: .shortened)
        let b = Date(timeIntervalSince1970: TimeInterval(end)).formatted(date: .omitted, time: .shortened)
        return a + "\n" + b
    }
    private func sourceNote(_ metric: DetailMetric) -> String {
        switch metric {
        case .calories: return "Active calories estimated for recorded sessions; not a full-day calorie total. " + (store.settings.weightKG == nil || store.settings.heightCM == nil ? "To enable estimates, enter weight and height in Settings." : store.settings.sex == .unspecified ? "To enable estimates, select sex in Settings for the Keytel formula." : "Only sessions with recorded HR and a measured resting HR can contribute; missing data stays blank.")
        case .strength: return "Logged strength-session minutes. Sets without a recorded duration stay unknown."
        case .zonesLow, .zonesHigh: return "Recorded awake HR, with live-session zone time used when band history is unavailable. Missing coverage is not zero time."
        case .recovery: return "Local recovery estimate using earlier baseline days; missing inputs stay blank."
        case .sleepPerformance: return "The same local sleep performance report used by Sleep Analysis."
        case .respiration: return "Night-bound respiratory estimate from recorded R-R intervals."
        default: return "Recorded daily values. Missing days keep their dates and appear as gaps."
        }
    }
    private func insight(_ day: MetricDay?, history: [MetricDay]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { expandedInsight.toggle() } label: {
                HStack {
                    Image(systemName: "waveform.path.ecg").foregroundStyle(strainBlue)
                    Text(mainMetric.title + " · " + mainMetric.text(day?.value(mainMetric)))
                        .font(StrapTypography.body(12, weight: .bold))
                    Spacer()
                    Image(systemName: expandedInsight ? "chevron.down" : "chevron.up")
                }.foregroundStyle(Color.appFG)
            }.buttonStyle(.plain)
            if expandedInsight {
                Text("Previous 30-day comparison: " + mainMetric.text(MetricTimeline.comparison(mainMetric, before: selectedKey, in: history)))
                    .font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                Text(sourceNote(mainMetric)).font(StrapTypography.body(11)).foregroundStyle(Color.appMuted)
            }
        }.padding(14).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
            .padding(.horizontal, 16).padding(.bottom, 6)
    }
}

struct WeeklyMetricChart: View {
    let metric: DetailMetric
    let points: [MetricDay]
    let selectedKey: String

    private var limits: (low: Double, high: Double) {
        let values = points.compactMap { $0.value(metric) }
        if metric == .recovery || metric == .sleepPerformance { return (0, 100) }
        if metric == .strain { return (0, 21) }
        if metric.isLine, let low = values.min(), let high = values.max() {
            let padding = max(metric == .respiration ? 0.5 : 2, (high - low) * 0.35)
            return (max(0, low - padding), high + padding)
        }
        return (0, max(1, (values.max() ?? 0) * 1.25))
    }
    private var zoneIndices: [Int] { metric == .zonesHigh ? [3, 4] : [0, 1, 2] }

    var body: some View {
        VStack(spacing: 12) {
            if metric == .zonesLow || metric == .zonesHigh {
                HStack(spacing: 12) {
                    Spacer()
                    ForEach(zoneIndices, id: \.self) { zone in
                        HStack(spacing: 4) {
                            Rectangle().fill(zonePalette[zone]).frame(width: 7, height: 7)
                            Text("ZONE \(zone + 1)").font(StrapTypography.body(9, weight: .bold))
                        }
                    }
                }
            }
            GeometryReader { geometry in
                let width = geometry.size.width
                let height: CGFloat = 200
                let slot = width / CGFloat(max(1, points.count))
                let low = limits.low
                let range = max(0.001, limits.high - low)
                ZStack(alignment: .topLeading) {
                    if metric.isLine {
                        areaPath(width: width, height: height, low: low, range: range)
                            .fill(LinearGradient(colors: [recoveryLineBlue.opacity(0.14), recoveryLineBlue.opacity(0.01)],
                                                 startPoint: .top, endPoint: .bottom))
                    }
                    Path { path in
                        for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
                            let y = height * CGFloat(fraction)
                            path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: width, y: y))
                        }
                    }.stroke(Color.appChartGrid.opacity(StrapDesign.Chart.gridOpacity), lineWidth: StrapDesign.Chart.gridLineWidth)
                    ForEach(Array(points.enumerated()), id: \.element.key) { index, day in
                        let x = slot * (CGFloat(index) + 0.5)
                        if day.key == selectedKey {
                            RoundedRectangle(cornerRadius: 5).fill(Color.appFG.opacity(0.08))
                                .frame(width: slot * 0.62, height: height + 50).position(x: x, y: (height + 50) / 2)
                        }
                        if let value = day.value(metric), value.isFinite, range.isFinite, range > 0, low.isFinite {
                            let ratio = min(1, max(0, (value - low) / range))
                            let barHeight = height * CGFloat(ratio.isFinite ? ratio : 0)
                            if !metric.isLine {
                                if let zones = day.zones, zones.count >= zonePalette.count, zones.allSatisfy({ $0.isFinite }),
                                   metric == .zonesLow || metric == .zonesHigh {
                                    ForEach(zoneIndices, id: \.self) { zone in
                                        let preceding = zoneIndices.filter { $0 < zone }.reduce(0.0) { acc, idx in let v = zones[idx]; return acc + (v.isFinite ? max(0, v) : 0) / 60 }
                                        let partRatio = max(0, zones[zone] / 60 / range)
                                        let part = height * CGFloat(partRatio.isFinite ? partRatio : 0)
                                        Rectangle().fill(zonePalette[zone]).frame(width: min(15, slot * 0.38), height: part)
                                            .position(x: x, y: height - height * CGFloat(preceding / range) - part / 2)
                                    }
                                } else {
                                    RoundedRectangle(cornerRadius: 2).fill(metric.color(value))
                                        .frame(width: min(15, slot * 0.38), height: barHeight)
                                        .position(x: x, y: height - barHeight / 2)
                                }
                            } else {
                                Circle().fill(LinearGradient.appCard).frame(width: 7, height: 7)
                                    .overlay(Circle().stroke(recoveryLineBlue, lineWidth: 1.8)).position(x: x, y: height - barHeight)
                            }
                            Text(metric.text(value)).font(StrapTypography.metric(12, weight: .bold))
                                .foregroundStyle(metric.isTime ? Color.appFG : metric.color(value)).position(x: x, y: max(7, height - barHeight - 12))
                        }
                        VStack(spacing: 3) {
                            Text(day.date.formatted(.dateTime.weekday(.abbreviated)))
                            Text(day.date.formatted(.dateTime.day()))
                        }.font(StrapTypography.body(10, weight: day.key == selectedKey ? .bold : .regular)).foregroundStyle(day.key == selectedKey ? Color.appFG : Color.appMuted)
                            .position(x: x, y: height + 27)
                    }
                    if metric.isLine {
                        linePath(width: width, height: height, low: low, range: range)
                            .stroke(recoveryLineBlue.opacity(0.75), lineWidth: 1.5)
                    }
                }
            }.frame(height: 250)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metric.title + ". " + points.map {
            $0.date.formatted(date: .abbreviated, time: .omitted) + ": " + metric.text($0.value(metric))
        }.joined(separator: ". "))
    }
    private func areaPath(width: CGFloat, height: CGFloat, low: Double, range: Double) -> Path {
        Path { path in
            var last: CGPoint?
            for (index, day) in points.enumerated() {
                guard let value = day.value(metric) else {
                    if let point = last { path.addLine(to: CGPoint(x: point.x, y: height)); path.closeSubpath() }
                    last = nil
                    continue
                }
                let x = width * (CGFloat(index) + 0.5) / CGFloat(max(1, points.count))
                let point = CGPoint(x: x, y: height * CGFloat(1 - (value - low) / range))
                if last == nil { path.move(to: CGPoint(x: x, y: height)) }
                path.addLine(to: point)
                last = point
            }
            if let point = last { path.addLine(to: CGPoint(x: point.x, y: height)); path.closeSubpath() }
        }
    }

    private func linePath(width: CGFloat, height: CGFloat, low: Double, range: Double) -> Path {
        Path { path in
            var previous = false
            for (index, day) in points.enumerated() {
                guard let value = day.value(metric) else { previous = false; continue }
                let x = width * (CGFloat(index) + 0.5) / CGFloat(max(1, points.count))
                let y = height * CGFloat(1 - (value - low) / range)
                if previous { path.addLine(to: CGPoint(x: x, y: y)) } else { path.move(to: CGPoint(x: x, y: y)) }
                previous = true
            }
        }
    }
}

private struct SleepMetricNotch: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: 0))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
