import SwiftUI

/// One explicit source for the headline, chart and awake distributions.
/// A V2 minute is an estimate, not a direct measurement of psychological stress.
struct StressMonitorPresentation {
    let usesV2: Bool
    let series: [StressPoint]
    let index: Double?
    let isRecent: Bool
    let lastUnix: Int?
    let method: StressEngineV2.StressMethod?
    let confidence: StressEngineV2.Confidence?
    let reason: String?
    let isProvisionalLive: Bool

    init(v2: StressEngineV2.Result?,
         persistedMinutes: [StressEngineV2.StressMinute] = [],
         legacy: StressResult, legacySeries: [StressPoint],
         now: Date, calendar: Calendar = .current,
         provisionalLive: StressEngineV2.StressMinute? = nil) {
        let stamp = Int(now.timeIntervalSince1970)
        var mergedByUnix: [Int: StressEngineV2.StressMinute] = [:]
        for minute in persistedMinutes {
            mergedByUnix[minute.unix] = minute
        }
        for minute in v2?.minutes ?? [] {
            mergedByUnix[minute.unix] = minute
        }
        let valid = mergedByUnix.values.filter {
            $0.method != .unavailable && $0.confidence != .none
                && $0.index.isFinite && (0...3).contains($0.index) && $0.unix <= stamp
        }.sorted { $0.unix < $1.unix }
        let today = valid.filter {
            calendar.isDate(Date(timeIntervalSince1970: Double($0.unix)), inSameDayAs: now)
        }
        let fresh = v2?.live.flatMap { minute -> StressEngineV2.StressMinute? in
            guard minute.method != .unavailable, minute.confidence != .none,
                  minute.index.isFinite, (0...3).contains(minute.index),
                  (0...StressEngineV2.freshnessSeconds).contains(stamp - minute.unix)
            else { return nil }
            return minute
        } ?? valid.last.flatMap { minute -> StressEngineV2.StressMinute? in
            guard (0...StressEngineV2.freshnessSeconds).contains(stamp - minute.unix) else { return nil }
            return minute
        }
        let live = provisionalLive.flatMap { point -> StressEngineV2.StressMinute? in
            guard point.method != .unavailable, point.confidence == .low,
                  point.index.isFinite, (0...3).contains(point.index),
                  (0...90).contains(stamp - point.unix) else { return nil }
            return point
        }
        let selectedLive = live.flatMap { point in
            fresh.map { $0.unix > point.unix } == true ? nil : point
        }
        isProvisionalLive = selectedLive != nil
        let recentPersisted: StressEngineV2.StressMinute?
        if today.isEmpty, fresh == nil, selectedLive == nil,
           let lastValid = valid.last,
           (0...86_400).contains(stamp - lastValid.unix),
           (v2 != nil ? (v2?.reference != nil || !persistedMinutes.isEmpty) : !persistedMinutes.isEmpty) {
            recentPersisted = lastValid
        } else {
            recentPersisted = nil
        }
        // Use one engine for the entire awake presentation, not a V1 gauge
        // beside a V2 graph. A stale V2 estimate remains explicitly historical.
        usesV2 = selectedLive != nil || fresh != nil || !today.isEmpty || recentPersisted != nil
        if usesV2 {
            let point = selectedLive ?? fresh ?? today.last ?? recentPersisted
            series = today.map { StressPoint(unix: $0.unix, index: $0.index, unclampedScore: $0.unclampedScore) }
            index = point?.index
            isRecent = selectedLive != nil || fresh != nil
            lastUnix = point?.unix
            method = point?.method
            confidence = point?.confidence
            reason = v2?.reason
        } else {
            series = legacySeries
            let historical = legacy.lastMeasuredPoint(in: legacySeries, now: now, calendar: calendar)
            index = legacy.index ?? historical?.index
            isRecent = legacy.index != nil
            lastUnix = legacy.index != nil ? legacy.diagnostics?.lastUpdateUnix : historical?.unix
            method = nil
            confidence = nil
            reason = index == nil ? (v2?.reason ?? legacy.reason) : legacy.reason
        }
    }

    var band: String {
        guard let index else { return "UNAVAILABLE" }
        if !isRecent { return "LAST ESTIMATE" }
        if isProvisionalLive { return "LIVE ESTIMATE" }
        let medium = usesV2 ? StressEngineV2.lowBandMax : Recovery.stressElevatedSD
        let high = usesV2 ? StressEngineV2.mediumBandMax : Recovery.stressHighSD
        return index < medium ? "LOW" : (index < high ? "MEDIUM" : "HIGH")
    }

    var status: String {
        guard index != nil else { return reason ?? "No qualifying stress estimate yet." }
        if isProvisionalLive { return "Live RR · low confidence · motion unverified" }
        let source = usesV2 ? "V2 · \(confidence?.rawValue.capitalized ?? "Unknown") confidence" : "Legacy R-R fallback"
        let evidence = method.map { " · \($0.rawValue)" } ?? ""
        if let lastUnix {
            let time = Date(timeIntervalSince1970: Double(lastUnix)).formatted(date: .omitted, time: .shortened)
            return "\(source)\(evidence) · \(isRecent ? "Recent" : "Last estimate") at \(time)"
        }
        return "\(source)\(evidence)"
    }
}

struct StressView: View {
    @EnvironmentObject private var store: AppStore
    private var demo: Bool { store.isPreview }
    @State private var showsMethod = false

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 30)) { context in
            let v2 = store.band.stressEngineV2
            let display = StressMonitorPresentation(v2: v2,
                persistedMinutes: store.band.persistedStressMinutes,
                legacy: store.band.stress,
                legacySeries: store.band.summary?.stressSeries ?? [], now: context.date,
                provisionalLive: store.band.liveStressConnected ? store.band.liveStressEstimate : nil)
            Screen {
                VStack(alignment: .leading, spacing: 0) {
                    gaugePanel(display)
                    seriesPanel(display, now: context.date)
                    distributionPanel("Awake (outside workouts)", display: display,
                        v2: v2?.awakeSplit, legacy: store.band.summary?.awakeStress,
                        demoFractions: [0.47, 0.27, 0.26])
                    distributionPanel("Outside workouts", display: display,
                        v2: v2?.outsideWorkoutSplit, legacy: store.band.summary?.outsideWorkoutStress,
                        demoFractions: [0.30, 0.40, 0.30])
                    nocturnalStressPanel(v2?.sleepSplit)
                    if !demo, let reference = store.whoopComparison, reference.validate(now: context.date), let timestamp = reference.stressTimestamp, let score = reference.stress {
                        Panel {
                            SectionTitle("WHOOP reference · stress")
                            WhoopComparisonCell(label: "Stress", reference: score,
                                local: reference.stressIsAligned(localUnix: display.lastUnix) ? display.index : nil, unit: "")
                            Hint("Reference at " + timestamp.formatted(date: .omitted, time: .shortened) + " · differences only for estimates within 60 seconds.")
                        }
                    }
                    if !demo {
                        Panel {
                            DisclosureGroup("Stress research") {
                                v3ResearchPanel(now: context.date)
                                    .padding(.top, 12)
                            }
                            .font(StrapTypography.body(14, weight: .medium))
                            .tint(Color.appMuted)
                        }
                    }
                    if !demo { sleepStressPanel; stressDiagnosticsPanel }
                }
            }
            .sheet(isPresented: $showsMethod) {
                NavigationStack {
                    methodInformation(display)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showsMethod = false }
                            }
                        }
                }
            }
        }
        .task {
            guard !demo else { return }
            store.band.setLiveStressMonitorActive(true)
            defer { store.band.setLiveStressMonitorActive(false) }
            while !Task.isCancelled {
                store.band.refreshStressHistoryIfNeeded()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        .navigationTitle("STRESS MONITOR")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsMethod = true } label: {
                    Image(systemName: "info.circle")
                }
                .accessibilityLabel("About stress estimates")
            }
        }
    }

    private func methodInformation(_ display: StressMonitorPresentation) -> some View {
        Screen {
            Panel {
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle("About this estimate")
                    if demo {
                        Text("The design preview shows sample values and a sample trace, not a measured stress result.")
                    } else {
                        Text(display.status)
                        Text(display.usesV2
                             ? "Hybrid HRV / HR estimate, not WHOOP's algorithm. Recent means qualifying retained evidence, not continuous live measurement."
                             : "Legacy awake R-R estimate — used when V2 has no eligible current-day evidence.")
                    }
                    Text("This is an estimate of physiological stress. Missing intervals remain gaps. A last estimate is historical; a provisional live estimate remains low confidence with motion unverified.")
                    Text("V2 distributions describe scored minutes, not elapsed duration. Research results are separate from the production stress score.")
                }
                .font(StrapTypography.body(14))
                .foregroundStyle(Color.appMuted)
            }
        }
        .navigationTitle("About stress")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func v3ResearchPanel(now: Date) -> some View {
        let report = store.band.summary?.stressEngineV3
        let stamp = Int(now.timeIntervalSince1970)
        let points = (report?.points ?? []).filter {
            $0.unix <= stamp && $0.unix >= stamp - StressEngineV3.horizon &&
                $0.index.isFinite && (0...3).contains($0.index)
        }.map { StressPoint(unix: $0.unix, index: $0.index, unclampedScore: $0.index) }
        let live = store.band.liveStressV3Estimate.flatMap { point -> StressEngineV3.Point? in
            guard store.band.liveStressConnected,
                  (0...90).contains(stamp - point.unix),
                  point.index.isFinite, (0...3).contains(point.index) else { return nil }
            return point
        }
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Stress V3 · research only")
            if let live {
                Text(String(format: "%.1f", live.index) + " · provisional live estimate")
                    .font(StrapTypography.body(12))
                Hint("Motion unverified; not included in historical estimates.")
            }
            if !points.isEmpty {
                StressDayChart(points: points, height: 130,
                    cadenceSeconds: StressEngineV3.cadence, rolling24Hours: true)
                HStack {
                    Text("24h ago")
                    Spacer()
                    Text("Now")
                }
                .font(StrapTypography.body(10))
                .foregroundStyle(Color.appMuted)
                Hint("Historical research estimates; missing intervals remain gaps.")
            } else {
                EmptyState(title: "No V3 historical estimates", detail: report?.reason ?? "Waiting for eligible reference and motion evidence.")
            }
            Hint("Independent research candidate. V2 remains the production stress score.")
        }
    }

    private func gaugePanel(_ display: StressMonitorPresentation) -> some View {
        let value: Double? = demo ? SampleData.stressGauge : display.index
        let band = demo ? "HIGH · SAMPLE" : display.band
        return VStack(spacing: 8) {
            ZStack {
                StressGauge(value: value)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Stress dial")
                    .accessibilityIdentifier("stress.gauge")
                VStack(spacing: 5) {
                    Text(value.map { String(format: "%.1f", $0) } ?? "—")
                        .font(StrapTypography.metric(49))
                        .foregroundStyle(Color.appFG)
                    Text(band)
                        .font(StrapTypography.body(13, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(stressDialTint(band))
                }
                .offset(y: 18)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("stress.readout")
            }
            HStack {
                Text("0.0")
                Spacer()
                Text("3.0")
            }
            .font(StrapTypography.metric(11))
            .foregroundStyle(Color.appMuted)
            .padding(.horizontal, 12)
            .frame(width: StressGauge.width)
            if !demo {
                Text(display.status)
                    .font(StrapTypography.body(12, weight: .medium))
                    .foregroundStyle(display.isRecent ? Color.appGood : Color.appWarn)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppLayout.cardSpacing)
    }

    private func stressDialTint(_ band: String) -> Color {
        switch band {
        case "LOW": return StressGauge.lowTint
        case "MEDIUM": return .appGood
        case "HIGH", "HIGH · SAMPLE": return StressGauge.highTint
        default: return .appMuted
        }
    }

    private func seriesPanel(_ display: StressMonitorPresentation, now: Date) -> some View {
        Panel {
            SectionTitle("Stress through the day")
            if demo {
                LineChart(values: SampleData.stressDaySeries, color: .appGood, minY: 0, maxY: 3,
                    height: 130, yLabels: ["3.0", "1.5", "0.0"], xLabels: ["00:00", "12:00", "24:00"])
            } else if !StressDayChart.todayPoints(display.series, now: now).isEmpty {
                StressDayChart(points: display.series, height: 130,
                    cadenceSeconds: display.usesV2 ? StressEngineV2.scoringCadenceSeconds : StressWindows.windowSeconds,
                    mediumThreshold: display.usesV2 ? StressEngineV2.lowBandMax : Recovery.stressElevatedSD,
                    highThreshold: display.usesV2 ? StressEngineV2.mediumBandMax : Recovery.stressHighSD)
                HStack {
                    Text("00:00")
                    Spacer()
                    Text("12:00")
                    Spacer()
                    Text("24:00")
                }
                .font(StrapTypography.body(10))
                .foregroundStyle(Color.appMuted)
                Hint(display.usesV2
                     ? "V2 qualifying minute estimates on the local calendar day, including sleep and activity when scored. Missing intervals remain gaps."
                     : "Legacy qualifying awake R-R windows only. Missing intervals are not measured.")
            } else {
                EmptyState(title: "No stress series yet", detail: display.reason ?? "No qualifying points for today.")
            }
        }
    }

    private func distributionPanel(_ title: String, display: StressMonitorPresentation,
                                   v2: StressEngineV2.StressSplitV2?, legacy: StressSplit?,
                                   demoFractions: [Double]) -> some View {
        Panel {
            SectionTitle(title)
            if demo {
                SplitBar(segments: segments(demoFractions[0] * 100, demoFractions[1] * 100, demoFractions[2] * 100))
            } else if display.usesV2 {
                if let v2, let low = v2.lowPct, let medium = v2.mediumPct, let high = v2.highPct {
                    v2Distribution(v2, low: low, medium: medium, high: high)
                } else {
                    EmptyState(title: "No qualifying V2 stress minutes", detail: v2?.reason ?? "Waiting for eligible evidence.")
                }
            } else if let legacy, let low = legacy.lowPct, let medium = legacy.mediumPct, let high = legacy.highPct {
                SplitBar(segments: segments(low, medium, high)).padding(.bottom, 10)
                HStack(spacing: 8) {
                    splitValue(durationText(low, in: legacy), label: "low")
                    splitValue(durationText(medium, in: legacy), label: "medium")
                    splitValue(durationText(high, in: legacy), label: "high")
                }
                Hint("Legacy R-R fallback · \(legacy.windows) scored windows.")
            } else {
                EmptyState(title: "No qualifying stress windows", detail: legacy?.reason ?? "Waiting for eligible R-R evidence.")
            }
        }
    }

    private func nocturnalStressPanel(_ split: StressEngineV2.StressSplitV2?) -> some View {
        Panel {
            SectionTitle("Nocturnal stress (in bed)")
            if demo {
                SplitBar(segments: segments(50, 30, 20))
            } else if let split, let low = split.lowPct, let medium = split.mediumPct, let high = split.highPct {
                v2Distribution(split, low: low, medium: medium, high: high)
            } else {
                EmptyState(title: "No nocturnal stress yet", detail: split?.reason ?? "Waiting for eligible in-bed V2 evidence.")
            }
        }
    }

    private func v2Distribution(_ split: StressEngineV2.StressSplitV2, low: Double,
                                medium: Double, high: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SplitBar(segments: segments(low, medium, high))
            HStack(spacing: 8) {
                splitValue(percent(low), label: "low")
                splitValue(percent(medium), label: "medium")
                splitValue(percent(high), label: "high")
            }
            // V2 splits count scored minutes, not proven elapsed seconds.
            // Do not multiply these percentages by measured + smoothed time.
            Hint("V2 · physiological day \(split.dateKey) · \(split.windows) scored minutes. Percentages describe scored estimates, not elapsed duration.")
        }
    }

    private var sleepStressPanel: some View {
        Panel {
            SectionTitle("Sleep stress")
            if store.band.summary?.latestSleepPublicationPending != true,
               let split = store.band.lastSleepAnalysis?.stress, split.lowPct != nil {
                SplitBar(segments: segments(for: split))
                HStack(spacing: 8) {
                    splitValue(durationText(split.lowPct, in: split), label: "low")
                    splitValue(durationText(split.mediumPct, in: split), label: "medium")
                    splitValue(durationText(split.highPct, in: split), label: "high")
                }
                Hint("Latest confirmed sleep: share of qualifying local RR windows. Not WHOOP stress time.")
            } else {
                EmptyState(title: "Sleep stress unavailable", detail: store.band.lastSleepAnalysis?.stress.reason
                    ?? "Needs a confirmed sleep session and qualifying sleep-baseline RR windows.")
            }
        }
    }

    private var stressDiagnosticsPanel: some View {
        Panel {
            DisclosureGroup("Signal diagnostics") {
                VStack(alignment: .leading, spacing: 8) {
                    let v2 = store.band.stressEngineV2
                    if let v2Diag = v2?.diagnostics {
                        let refDays = v2?.reference?.calibrationDays ?? v2Diag.eligibleCalibrationDays
                        Text("V2 awake calibration: \(refDays) / \(StressEngineV2.minCalibrationDays) minimum days")
                            .font(StrapTypography.body(12))
                        Text("V2 scored minutes: \(v2Diag.totalMinutes - v2Diag.rejectedMinutes) · persisted: \(store.band.persistedStressMinutes.count)")
                            .font(StrapTypography.body(12))
                        if let reason = v2?.reason { Hint(reason) }
                    } else {
                        let result = store.band.stress
                        let baseline = result.diagnostics?.baselineDays ?? 0
                        Text("Awake baseline: \(baseline) / \(Recovery.minBaselineDays) minimum days")
                            .font(StrapTypography.body(12))
                        Text("Historical scored windows: \(store.band.summary?.stressSeries?.count ?? 0)")
                            .font(StrapTypography.body(12))
                        if let reason = result.reason { Hint(reason) }
                    }
                    if let sync = store.band.lastHistorySyncAt {
                        Hint("Last history sync: " + sync.formatted(date: .abbreviated, time: .shortened))
                    }
                    Hint(store.band.liveRRQualityDiagnostic)
                    Button("Refresh band history") { store.band.retryHistorySync() }
                        .disabled(!store.band.isConnected || store.band.isAnalyzingHistory)
                }
                .padding(.top, 12)
            }
            .font(StrapTypography.body(14, weight: .medium))
            .tint(Color.appMuted)
        }
    }

    private func segments(_ low: Double, _ medium: Double, _ high: Double) -> [SplitBar.Segment] {
        [
            SplitBar.Segment(fraction: low / 100, color: .appGood),
            SplitBar.Segment(fraction: medium / 100, color: .appAccent),
            SplitBar.Segment(fraction: high / 100, color: .appWarn)
        ]
    }

    private func segments(for split: StressSplit) -> [SplitBar.Segment] {
        let low = split.lowPct ?? 0
        let medium = split.mediumPct ?? 0
        let high = split.highPct ?? 0
        return segments(low, medium, high)
    }

    private func percent(_ value: Double) -> String { String(format: "%.0f%%", value) }

    private func durationText(_ pct: Double?, in split: StressSplit) -> String {
        guard let pct, pct.isFinite, (0...100).contains(pct) else { return "—" }
        // A partial qualifying window supports a distribution, not elapsed time.
        // Previously all three values appeared blank if any window was partial.
        guard let seconds = StressWindows.scoredSeconds(split) else { return String(format: "%.1f%%", pct) }
        let hours = seconds * pct / 100.0 / 3600.0
        return CoachFormat.duration(hours)
}

    private func splitValue(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(StrapTypography.body(15, weight: .medium))
                .foregroundStyle(Color.appFG)
            Text(label)
                .font(StrapTypography.body(10))
                .foregroundStyle(Color.appMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Local-day, timestamp-positioned series. Do not interpolate unmeasured gaps.
struct StressDayChart: View {
    let points: [StressPoint]
    var height: CGFloat = 60
    var cadenceSeconds: Int = StressWindows.windowSeconds
    var mediumThreshold: Double = Recovery.stressElevatedSD
    var highThreshold: Double = Recovery.stressHighSD
    var rolling24Hours = false

    static func todayPoints(_ points: [StressPoint], now: Date = Date(),
                            calendar: Calendar = .current) -> [StressPoint] {
        guard let day = calendar.dateInterval(of: .day, for: now) else { return [] }
        return points.filter {
            let stamp = Double($0.unix)
            return stamp >= day.start.timeIntervalSince1970 && stamp <= now.timeIntervalSince1970
                && stamp < day.end.timeIntervalSince1970 && $0.index.isFinite
                && (0...3).contains($0.index)
        }.sorted { $0.unix < $1.unix }
    }

    var body: some View {
        Canvas { context, size in
            let now = Date()
            guard let localDay = Calendar.current.dateInterval(of: .day, for: now) else { return }
            let day = rolling24Hours ? DateInterval(start: now.addingTimeInterval(-86400), end: now) : localDay
            let visible = rolling24Hours ? points.filter {
                let t = Double($0.unix)
                return t >= day.start.timeIntervalSince1970 && t <= now.timeIntervalSince1970 &&
                    $0.index.isFinite && (0...3).contains($0.index)
            }.sorted { $0.unix < $1.unix } : Self.todayPoints(points, now: now)
            var previous: StressPoint?
            var previousPosition: CGPoint?
            for reading in visible {
                let x = size.width * CGFloat((Double(reading.unix) - day.start.timeIntervalSince1970) / day.duration)
                let y = 3 + max(0, size.height - 6) * CGFloat(1 - reading.index / 3)
                let position = CGPoint(x: x, y: y)
                let color: Color = reading.index >= highThreshold ? .appWarn :
                    (reading.index >= mediumThreshold ? .appAccent : .appGood)
                if let previous, let previousPosition,
                   reading.unix - previous.unix == cadenceSeconds {
                    var line = Path()
                    line.move(to: previousPosition)
                    line.addLine(to: position)
                    context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: StrapDesign.Chart.lineWidth, lineCap: .round))
                }
                context.fill(Path(ellipseIn: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)), with: .color(color))
                previous = reading
                previousPosition = position
            }
        }
        .frame(height: height)
        .accessibilityLabel(rolling24Hours ? "Past 24 hours recorded stress windows, with gaps" : "Today's recorded stress windows, with gaps for missing data")
    }
}
