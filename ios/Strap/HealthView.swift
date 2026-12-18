import Foundation
import SwiftUI

private struct HealthMetricSelection: Identifiable {
    let vital: HealthVital
    var id: String { vital.rawValue }
}

/// Health detail — live HR, the capture series and the recoverable-metric grid.
/// Respiratory rate is an RSA estimate from R-R timing (v18 carries no
/// respiration ADC) and SpO₂ is only the band's unvalidated candidate byte,
/// never a clinical percentage.
struct HealthView: View {
    @EnvironmentObject private var store: AppStore

    private var demo: Bool { store.isPreview }
    @State private var clock = Date()
    @State private var selectedMetric: HealthMetricSelection?

    var body: some View {
        Screen(canvas: .appDeepCanvas) {
            VStack(alignment: .leading, spacing: 0) {
                hrPanel.padding(.horizontal, -AppLayout.screenInset)
                if !demo && !store.band.isConnected {
                    NavigationLink {
                        DeviceSettingsView()
                    } label: {
                        BandConnectionIndicator(connection: store.band.connectionPresentation)
                            .frame(minHeight: AppLayout.actionMinHeight, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Open band connection details")
                    .accessibilityIdentifier("health.connection.status")
                }
                if !demo && monitor.freshness == .recalculating {
                    Label("Updating health metrics…", systemImage: "arrow.triangle.2.circlepath")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                        .padding(.bottom, 10)
                        .accessibilityIdentifier("health.metrics.updating")
                }
                fiveMetricGrid
                if !demo { nightlyBandOxygenEstimate }
                shareSummary
                NavigationLink {
                    healthInformation
                } label: {
                    Label("About health metrics", systemImage: "info.circle")
                        .font(StrapTypography.body(13))
                        .frame(minHeight: AppLayout.actionMinHeight)
                }
                if !demo {
                    NavigationLink {
                        Screen { rrDiagnosticPanel }
                            .navigationTitle("R–R diagnostics")
                    } label: {
                        Label("R–R signal diagnostics", systemImage: "waveform.path.ecg")
                            .font(StrapTypography.body(13))
                    }
                    .padding(.bottom, 14)
                }
            }
        }
        .navigationTitle("HEALTH MONITOR")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selectedMetric) { selection in
            NavigationStack {
                metricDetails(for: selection.vital)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { selectedMetric = nil }
                        }
                    }
            }
        }
        .task {
            // A one-second timer invalidated the entire health screen, including charts and\n            // the diagnostics panel. BLE updates still publish live HR independently;\n            // check staleness at a lower cadence to reduce main-thread rendering.
            while !Task.isCancelled {
                clock = Date()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private var fiveMetricGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
            healthMetric("RESPIRATORY RATE", symbol: StrapIcon.Metric.respiration, value: demo ? "18.4" : monitor[.respiration].monitorValueText ?? "—",
                         unit: "rpm", reading: monitor[.respiration])
            // Use the same large metric typography for the qualified band estimate,
            // without making it a measured percentage or a verified range reading.
            let oxygen = monitor[.oxygen]
            let oxygenEstimate = demo ? nil : oxygen.roundedOxygenCandidateDisplayText
            healthMetric("BLOOD OXYGEN (SpO₂)", symbol: StrapIcon.Metric.bloodOxygen,
                         value: oxygenEstimate ?? "—",
                         unit: "", reading: oxygen,
                         status: oxygenEstimate.map { _ in "Band estimate · unverified" },
                         valueIdentifier: oxygenEstimate == nil ? nil : "health.oxygen.estimatedValue")
            healthMetric("RHR", symbol: StrapIcon.Metric.restingHeartRate, value: demo ? "62" : monitor[.rhr].monitorValueText ?? "—",
                         unit: "bpm", reading: monitor[.rhr])
            healthMetric("HRV", symbol: StrapIcon.Metric.hrv, value: demo ? "58" : monitor[.hrv].monitorValueText ?? "—",
                         unit: "ms", reading: monitor[.hrv])
            skinTemperatureCard
        }
        .padding(.bottom, 18)
    }

    // Match the signed baseline-relative card once seven qualifying prior
    // nights exist. Until then, explicitly distinguish the nightly estimate.
    // #525: separate unvalidated band oxygen burst estimate panel below.
        // A separate, unvalidated wearable estimate, not the measured SpO2
    // tile. Preserve the existing safety contract and measured vital counts.
    private var nightlyBandOxygenEstimate: some View {
        let evidence = monitor[.oxygen].nightlyOxygenBurstSummary
        let updating = monitor.freshness == .recalculating
        return Panel {
            CardHead(title: "Nightly band oxygen estimate")
            if updating {
                Text("Updating the saved night…")
                    .font(StrapTypography.body(13))
                    .foregroundStyle(Color.appMuted)
            } else if let evidence, let estimate = evidence.displayEstimate {
                Text(String(format: "%.1f%%", estimate))
                    .font(StrapTypography.metric(28, weight: .bold))
                    .foregroundStyle(Color.appFG)
                    .monospacedDigit()
                    .accessibilityLabel("Unvalidated band oxygen estimate " + String(format: "%.1f percent", estimate))
                    .accessibilityIdentifier("health.oxygen.bandEstimate")
                Text("\(evidence.qualifyingWindows) of \(evidence.observedWindows) bursts · \(evidence.validSeconds) valid seconds")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            } else {
                Text("Not enough qualifying nighttime bursts")
                    .font(StrapTypography.body(13))
                    .foregroundStyle(Color.appMuted)
                if let evidence {
                    Text("\(evidence.qualifyingWindows) qualifying bursts · at least two needed")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
            }
            Text("V18 band estimate · median of burst medians. Unvalidated; not a calibrated oxygen measurement or for medical decisions.")
                .font(StrapTypography.body(11))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 14)
    }

    // Show a baseline-relative *candidate* only after seven qualifying prior
    // nights. Raw v18 skin temperature is not clinically calibrated.

    private var skinTemperatureCard: some View {    private var skinTemperatureCard: some View {
        let reading = monitor[.temperature]
        let hasDelta = reading.temperatureDeltaDisplayText != nil
        let hasNightlyEstimate = !hasDelta && temperatureValue(reading) != "—"
        return healthMetric(hasNightlyEstimate ? "SKIN TEMP\n(NIGHTLY ESTIMATE)" : "SKIN TEMP\n(FROM BASELINE)",
                            symbol: "thermometer", value: temperatureValue(reading), unit: "°C", reading: reading,
                            status: hasNightlyEstimate ? "Baseline \(reading.baselineDays)/7" : nil,
                            valueIdentifier: "health.skinTemperature.delta")
    }

    private func temperatureValue(_ reading: HealthReading) -> String {
        if let delta = reading.temperatureDeltaDisplayText { return delta }
        guard let nightly = reading.nightlyTemperatureCandidate, nightly.isFinite,
              (20...43).contains(nightly) else { return "—" }
        return String(format: "%.1f", nightly)
    }

    private var shareSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            ShareLink(item: healthSummaryText, subject: Text("STRAP health summary")) {
                Label("SHARE HEALTH SUMMARY", systemImage: "square.and.arrow.up")
                    .font(StrapTypography.body(13, weight: .bold))
                    .tracking(0.6)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .padding(.horizontal, 16)
                    .foregroundStyle(Color.appFG)
                    .background(Color.appCanvasCard, in: RoundedRectangle(cornerRadius: AppLayout.controlRadius))
            }
            .buttonStyle(.plain)
            .disabled(demo)
            .accessibilityIdentifier("health.shareSummary")
            Text(demo ? "Sharing is available outside design preview."
                 : "Share recorded readings, their status and availability.")
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 16)
    }

    // Formatting only: sharing consumes the same qualified snapshot as the
    // cards. It never calculates a vital from raw data or exports a candidate
    // oxygen byte as a measured percentage. The user chooses the destination.
    private var healthSummaryText: String {
        var lines = ["STRAP health summary",
                     "Generated: \(Date().formatted(date: .abbreviated, time: .shortened))",
                     "Times shown in \(TimeZone.current.identifier)."]
        if let session = store.band.latestSleepSession {
            let start = Date(timeIntervalSince1970: Double(session.startUnix))
            let end = Date(timeIntervalSince1970: Double(session.endUnix))
            lines.append("Selected sleep window: \(start.formatted(date: .abbreviated, time: .shortened)) – \(end.formatted(date: .abbreviated, time: .shortened))")
        } else {
            lines.append("Selected sleep window: unavailable")
        }
        lines.append("Analysis: \(monitor.freshness == .recalculating ? "Updating; some readings may remain unavailable" : "Current selected-night snapshot")")
        lines.append("Source: STRAP Health Monitor's selected-night analysis.")
        for vital in HealthVital.allCases {
            let reading = monitor[vital]
            let value: String
            switch vital {
            case .oxygen: value = "—"
            case .temperature:
                let basis = reading.temperatureDeltaDisplayText != nil
                    ? "from personal baseline; band estimate" : "nightly band estimate"
                value = temperatureValue(reading) == "—" ? "—" : temperatureValue(reading) + " °C (\(basis))"
            case .respiration, .rhr, .hrv:
                let unit = vital == .respiration ? "rpm" : (vital == .rhr ? "bpm" : "ms")
                value = reading.monitorValueText.map { $0 + " " + unit } ?? "—"
            }
            lines.append("")
            lines.append("\(metricName(vital)): \(value)")
            lines.append("Status: \(reading.monitorStatusText)")
            lines.append(reading.referenceText)
        }
        lines.append("")
        lines.append("Respiratory rate is an estimate from R–R timing. SpO₂ has no validated percentage here; temperature remains an unverified sensor estimate. Personal ranges describe recorded history, not clinical limits.")
        lines.append("This text summary is not a clinical report or a PDF.")
        return lines.joined(separator: "\n")
    }

    private func healthIcon(for vital: HealthVital) -> String {
        switch vital {
        case .respiration: return "lungs"
        case .oxygen: return "drop"
        case .rhr: return "heart.pulse"
        case .hrv: return "waveform.path.ecg"
        case .temperature: return "thermometer"
        }
    }

    private func healthMetric(_ title: String, symbol: String, value: String,
                              unit: String, reading: HealthReading, status: String? = nil,
                              valueIdentifier: String? = nil) -> some View {
        Button {
            selectedMetric = HealthMetricSelection(vital: reading.vital)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .top, spacing: 6) {
                    DashboardMetricIcon(symbol: healthIcon(for: reading.vital))
                        .accessibilityHidden(true)
                    Text(title)
                        .font(StrapTypography.body(10, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(Color.appMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("health.metric.\(reading.vital.rawValue).title")
                }
                .frame(minHeight: 24, alignment: .topLeading)
                HStack(alignment: .firstTextBaseline, spacing: unit == "%" ? 1 : 4) {
                    Text(value)
                        .font(StrapTypography.metric(32, weight: .bold))
                        .foregroundStyle(Color.appFG)
                        .monospacedDigit()
                        .minimumScaleFactor(0.75)
                        .lineLimit(1)
                        .accessibilityIdentifier(valueIdentifier ?? "health.metric.\(reading.vital.rawValue).value")
                    if value != "—", !unit.isEmpty {
                        Text(unit)
                            .font(unit == "%" ? StrapTypography.metric(25, weight: .bold) : StrapTypography.body(12))
                            .foregroundStyle(Color.appFG)
                            .baselineOffset(unit == "%" ? 0 : 1)
                    }
                }
                .frame(minHeight: 36, alignment: .bottomLeading)
                metricStatus(reading, override: status)
                    .frame(minHeight: 20, alignment: .leading)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: 122, alignment: .topLeading)
            .background(Color.appCanvasCard, in: RoundedRectangle(cornerRadius: AppLayout.controlRadius))
            .contentShape(RoundedRectangle(cornerRadius: AppLayout.controlRadius))
        }
        .buttonStyle(.plain)
        // Keep the heading/value children available to VoiceOver and layout
        // inspection, while the containing card remains an actionable button.
        // `contain` creates a group, so its role/action must be explicit.
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(reading.vital == .oxygen && !demo && reading.oxygenCandidateDisplayText != nil
                            ? "Blood oxygen, unverified band estimate" : metricName(reading.vital))
        .accessibilityAction {
            selectedMetric = HealthMetricSelection(vital: reading.vital)
        }
        .accessibilityIdentifier("health.metric.\(reading.vital.rawValue).open")
        .accessibilityHint("Show \(metricName(reading.vital)) details")
    }

    private func metricStatus(_ reading: HealthReading, override: String? = nil) -> some View {
        let positive = reading.verifiedWithinRange || reading.monitorShowsPositiveDirection
            || reading.monitorTemperatureWithinRange
        let tint = demo ? Color.appMuted : (positive ? Color.healthMonitorGood :
            ((reading.monitorShowsWarning || reading.monitorTemperatureOutsideRange) ? Color.appWarn : Color.appMuted))
        return HStack(spacing: 5) {
            if !demo && positive {
                Image(systemName: "checkmark")
            } else {
                Circle().fill(tint).frame(width: 7, height: 7)
            }
            Text(demo ? "SAMPLE" : override ?? reading.monitorStatusText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("health.metric.\(reading.vital.rawValue).status")
        }
        .font(StrapTypography.body(10, weight: .semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metricName(_ vital: HealthVital) -> String {
        switch vital {
        case .respiration: return "Respiratory rate"
        case .oxygen: return "Blood oxygen"
        case .rhr: return "Resting heart rate"
        case .hrv: return "Heart rate variability"
        case .temperature: return "Skin temperature"
        }
    }

    private func metricDetails(for vital: HealthVital) -> some View {
        let reading = monitor[vital]
        return Screen {
            Panel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(metricName(vital))
                        .font(StrapTypography.body(20, weight: .bold))
                    metricStatus(reading)
                    Text(demo ? "Design preview only. Sample cards are not your measurements." : reading.referenceText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("health.metric.\(vital.rawValue).detail")
                    if !demo, vital == .temperature, reading.value == nil {
                        Text("Personal baseline: \(reading.baselineDays)/7 prior nights")
                    }
                    switch vital {
                    case .respiration:
                        Text("Estimated from recorded R–R timing. A value appears only when the overnight signal passes its existing quality checks.")
                    case .oxygen:
                        if !demo, let candidate = reading.oxygenCandidateDisplayText {
                            Text("Band oxygen estimate: \(candidate)")
                                .accessibilityIdentifier("health.oxygen.researchCandidate")
                        }
                        Text("A validated oxygen percentage is unavailable. The band estimate is the median of qualifying V18 frame byte 82 burst medians after signal-quality checks. Its exact physiological meaning and accuracy are not independently validated; do not use it as a measured oxygen value. Additional nights do not establish calibration.")
                    case .temperature:
                        if !demo, let nightly = reading.nightlyTemperatureCandidate {
                            Text(String(format: "Nightly skin temperature: %.2f °C", nightly))
                                .accessibilityIdentifier("health.skinTemperature.nightly")
                        }
                        if !demo, let delta = reading.temperatureDeltaDisplayText {
                            Text("From personal baseline: \(delta) °C")
                                .accessibilityIdentifier("health.skinTemperature.baselineDetail")
                        }
                        Text("Band-derived skin temperature from the selected sleep window. The signed deviation and range compare your own qualifying prior nights, not clinical temperature limits. At least seven prior nights are required for a baseline.")
                    case .rhr:
                        Text("Resting heart rate uses qualifying data from the selected sleep window. A personal range describes recorded history.")
                    case .hrv:
                        Text("HRV is reported as RMSSD from qualifying overnight intervals. A personal range describes recorded history.")
                    }
                    if !demo, monitor.freshness == .recalculating {
                        Label("Updating health metrics…", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .font(StrapTypography.body(14))
                .foregroundStyle(Color.appMuted)
            }
        }
        .navigationTitle(metricName(vital))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var healthInformation: some View {
        Screen {
            Panel {
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle("Personal ranges")
                    Text("Personal ranges need seven qualifying prior nights. Green checks indicate a personal in-range reading or a favourable HRV/RHR direction, not clinical normality.")
                    Text("Respiratory rate is an RSA estimate; SpO₂ and skin temperature are unverified sensor estimates.")
                    Text("Tap a metric card for its range, availability and signal details.")
                }
                .font(StrapTypography.body(14))
                .foregroundStyle(Color.appMuted)
            }
        }
        .navigationTitle("About health metrics")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var hrPanel: some View {
        let segments = liveChartSegments
        let bpm = demo ? previewBPM : segments.last?.last?.heartRate
        let blue = Color(hex: 0x0093E7)
        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                drawHeartRateGrid(in: context, size: size)
                if let latest = segments.last?.last {
                    drawHeartRateTrace(segments, latest: latest, color: blue, in: context, size: size)
                }
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Text("HEART RATE")
                    .font(StrapTypography.body(13, weight: .bold))
                    .tracking(1.15)
                    .padding(.bottom, 8)
                Image(systemName: "heart.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(blue)
                    .accessibilityHidden(true)
                    .padding(.bottom, 4)
                Text(bpm.map(String.init) ?? "—")
                    .font(StrapTypography.metric(36))
                    .lineLimit(1)
                    .accessibilityIdentifier("health.live.bpm")
                    .foregroundStyle(Color.appFG)
                Text("BPM")
                    .font(StrapTypography.body(11, weight: .bold))
                    .tracking(0.65)
                    .foregroundStyle(Color.appMuted)
                    .padding(.top, 2)
                Text(zoneText(for: bpm))
                    .font(StrapTypography.body(13, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
                    .padding(.top, 7)
                HStack(spacing: 2) {
                    ForEach(0..<5, id: \.self) { _ in
                        Rectangle()
                            .fill(Color.appMuted.opacity(0.16))
                            .frame(width: 20, height: 2)
                    }
                }
                .padding(.top, 7)
                .accessibilityHidden(true)
            }
            .padding(.leading, 24)
            .padding(.top, 9)
        }
        .frame(height: 154)
        .overlay(alignment: .bottomTrailing) {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Heart rate indicator")
                .accessibilityValue(bpm == nil ? "unavailable" : "live")
                .accessibilityIdentifier("health.live.indicator")
        }
        .overlay(alignment: .bottomLeading) {
            if let first = segments.first?.first, let last = segments.last?.last {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Heart rate timeline")
                    .accessibilityValue(Self.clock(first.unix) + " to " + Self.clock(last.unix))
                    .accessibilityIdentifier("health.live.timeline")
            }
        }
        .padding(.bottom, 10)
    }

    private func drawHeartRateGrid(in context: GraphicsContext, size: CGSize) {
        var grid = Path()
        let gridStep: CGFloat = 14
        for x in stride(from: CGFloat(0), through: size.width, by: gridStep) {
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: size.height))
        }
        for y in stride(from: CGFloat(0), through: size.height, by: gridStep) {
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
        }
        let ink = Color.appMuted
        context.stroke(grid, with: .linearGradient(
            Gradient(stops: [
                .init(color: ink.opacity(0), location: 0),
                .init(color: ink.opacity(0.15), location: 0.25),
                .init(color: ink.opacity(0.15), location: 0.70),
                .init(color: ink.opacity(0), location: 1)
            ]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)
        ), lineWidth: 0.65)
    }

    private func drawHeartRateTrace(_ segments: [[LiveSample]], latest: LiveSample, color: Color,
                                    in context: GraphicsContext, size: CGSize) {
        let markerX = size.width * 0.925
        let traceWidth = size.width * 0.64
        let bottom = size.height * 0.96
        func point(for sample: LiveSample) -> CGPoint {
            let elapsed = CGFloat(latest.unix - sample.unix) / CGFloat(HealthChartReadings.windowSeconds)
            let y = HealthChartReadings.normalizedY(for: sample.heartRate, relativeTo: latest.heartRate)
            return CGPoint(x: markerX - traceWidth * elapsed, y: size.height * y)
        }

        var guide = Path()
        guide.move(to: CGPoint(x: markerX, y: 12))
        guide.addLine(to: CGPoint(x: markerX, y: size.height - 16))
        context.stroke(guide, with: .color(Color.appMuted.opacity(0.65)),
                       style: StrokeStyle(lineWidth: 0.8, dash: [2, 2]))

        for segment in segments {
            let points = segment.map(point(for:))
            guard let first = points.first, let last = points.last else { continue }
            if points.count == 1 {
                let dot = CGRect(x: first.x - 1.4, y: first.y - 1.4, width: 2.8, height: 2.8)
                context.fill(Path(ellipseIn: dot), with: .color(color))
                continue
            }
            var trace = Path()
            trace.addLines(points)
            var fill = trace
            fill.addLine(to: CGPoint(x: last.x, y: bottom))
            fill.addLine(to: CGPoint(x: first.x, y: bottom))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [color.opacity(0.16), color.opacity(0)]),
                startPoint: CGPoint(x: 0, y: first.y), endPoint: CGPoint(x: 0, y: bottom)
            ))
            context.stroke(trace, with: .linearGradient(
                Gradient(colors: [color.opacity(0), color, color]),
                startPoint: CGPoint(x: markerX - traceWidth, y: 0),
                endPoint: CGPoint(x: markerX - traceWidth * 0.6, y: 0)
            ), style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round))
        }

        let marker = point(for: latest)
        let halo = CGRect(x: marker.x - 7, y: marker.y - 7, width: 14, height: 14)
        let dot = CGRect(x: marker.x - 3.8, y: marker.y - 3.8, width: 7.6, height: 7.6)
        context.fill(Path(ellipseIn: halo), with: .color(Color.appBG.opacity(0.7)))
        context.fill(Path(ellipseIn: dot), with: .color(.white))
    }

    private var rrDiagnosticPanel: some View {
        Panel {
            SectionTitle("R–R signal diagnostics")
            Text(liveHRDiagnostic)
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
            let routes = store.band.remainingNativeRoutes
            Text("Connection-local native routes · 0x2B: \(routes.type43Frames) · 0x33: \(routes.type51Frames) · 0x34: \(routes.type52Frames)")
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
            let pipeline = store.band.rawPipelineDiagnostics
            if let coverage = pipeline.targetedWireCoverage {
                if coverage.total.observed == 0 {
                    Text("Targeted sensor wire layouts: none observed among \(coverage.parsedFrames) parsed frames")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                } else {
                    Text("Targeted sensor wire layouts (writer reported admission / observed): \(coverage.targetSummary)")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                    Text("Tracked layouts: \(coverage.layouts.count) · overflow observations: \(coverage.omittedLayouts.observed) · writer admission does not prove disk durability")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
            }
            if let optical = pipeline.liveOpticalEvidence {
                let quality = optical.quality
                Text("Live R20 (raw counts) · frames: \(quality.frames) · clean driven 25 Hz: \(optical.cleanDriven25HzFrames) · dark blocks: \(quality.darkActiveBlocks) · valid samples: \(quality.validSamples)/\(quality.declaredSamples)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                if let pulse = optical.pulseVerification {
                    Text("Live optical verification: \(pulse.acceptedWindows)/\(pulse.attemptedWindows) accepted windows")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                    if let candidate = pulse.lastAccepted {
                        let age = clock.timeIntervalSince1970 - Double(candidate.endUnix)
                        let recent = store.band.isConnected && age >= 0 && age <= 15
                        if recent {
                            Text("Optical pulse cross-check: \(Int(candidate.bpm.rounded())) bpm · \(candidate.agreeingBlocks) blocks · candidate only")
                                .font(StrapTypography.body(11))
                                .foregroundStyle(Color.appMuted)
                        }
                    }
                }
                if let readiness = optical.acquisitionReadiness {
                    Text("Live R20 structural pair support: \(readiness.framesWithSameDetectorPair)/\(readiness.observedFrames) frames · longest stable raw pair \(readiness.longestPairSeconds)s · wavelengths and DC mapping unverified")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
            }
            if let dedicated = pipeline.dedicatedIMUWireEvidence {
                Text("Type 51 count-span hypotheses: \(dedicated.type51.summary)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                Text("Type 52 count-span hypotheses: \(dedicated.type52.summary)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                Text("Exact spans only · band timestamps and physical scale unverified")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                if let received = dedicated.type51.lastAcceptedPhoneUnix {
                    Text("Type 51 last candidate receipt (phone): \(Date(timeIntervalSince1970: Double(received)).formatted())")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
                if let received = dedicated.type52.lastAcceptedPhoneUnix {
                    Text("Type 52 last candidate receipt (phone): \(Date(timeIntervalSince1970: Double(received)).formatted())")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
            }
            Text("Raw IMU pipeline stage: \(pipeline.diagnoseRawIMUPipeline().rawValue) · chunks: \(pipeline.totalDataNotifications) · drops: \(pipeline.totalDataReassemblyDrops) · JSONL frames: \(pipeline.jsonlWrittenFrames)")
                .font(StrapTypography.body(11))
                .foregroundStyle(Color.appMuted)
            Text("Memfault notifications: \(routes.memfaultChunks) · bytes: \(routes.memfaultBytes) (not biometric data)")
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
            if routes.characteristicsChecked {
                Text("GATT discovery only · 0008: \(routes.advertised08 ? "present" : "not observed") · 0009: \(routes.advertised09 ? "present" : "not observed")")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            Text("Hardware events: \(routes.hardwareEvents) · unknown: \(routes.unknownHardwareEvents)")
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
            if let opcode = routes.lastEventOpcode {
                Text("Latest hardware event: 0x" + String(format: "%02X", opcode))
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let count = routes.lastECGSampleCount, let received = routes.lastECGReceivedAt {
                Text("Passive MG ECG: \(routes.ecgPackets) packets · latest \(count) raw samples · received \(received.formatted())")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Hint("Passive ECG only; no ECG diagnosis or native overnight HRV inference.")
            }
            if let capture = summary {
                Text("R–R source packets · Type-40: \(store.band.type40RRPackets) · BLE 2A37: \(store.band.standardRRPackets) · history: \(store.band.historyRRRecords)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Text("History R–R declared: \(store.band.historyRRDeclared) · accepted: \(store.band.historyRRAccepted) · rejected: \(store.band.historyRRRejected)\n                History frames undecodable: \(store.band.historyUndecodableFrames) · versions: \(store.band.historyVersionCounts.sorted { $0.key < $1.key }.map { "v\($0.key):\($0.value)" }.joined(separator: ", "))")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Text(store.band.liveRRQualityDiagnostic)
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Text("Live R–R beats buffered: \(store.band.liveRRIntervalsMS.count)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Text("Historical samples: \(capture.sampleCount) · HRV quiet window: \(capture.hrvWindowSeconds)s")
                Text(store.band.historicalRestQualityReason)
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appFG)
                Text("Clean R–R beats: \(capture.hrv.nnBeats) / \(capture.hrv.beats) · respiratory beats: \(capture.respiration.beats)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                if capture.sampleCount < 60 {
                    Hint("Only \(capture.sampleCount) historical records captured. The HRV algorithm requires at least 60 consecutive quiet seconds with valid motion data; 0/0 here does not mean the band sent zero R–R beats. Check source counters above and complete the overnight history sync.")
                } else if capture.hrv.nnBeats == 0 {
                    Hint("No decoded R–R beats in the qualifying quiet window. Check historical offload, v18 R–R offset and signal quality; live BPM alone does not provide beat intervals.")
                } else if capture.hrvWindowSeconds < 300 {
                    Hint("R–R data exists but a continuous 5-minute quiet window is not yet available for the overnight metric.")
                }
            } else {
                Text(store.band.liveRRQualityDiagnostic)
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Text(store.band.historicalRestQualityReason)
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Hint("Read stored history to inspect R–R coverage.")
            }
            if let sensor = store.band.nativeSensorSnapshot {
                Divider().overlay(Color.appLine).padding(.vertical, 6)
                SectionTitle("Native sensor quality & contact")
                let freshText = store.band.isConnected && sensor.isContactFresh(at: clock) ? "FRESH" : "STALE"
                Text("Wrist contact: \(sensor.wristContact.rawValue) (\(freshText)) · source: \(sensor.source)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                if let cap = sensor.capacitiveTouch, let opt = sensor.opticalReflectance, let body = sensor.onBodyPlacement {
                    Text("Contact bits · cap: \(cap ? "on" : "off") · optical: \(opt ? "on" : "off") · placement: \(body ? "ok" : "off")")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                let opticalA = sensor.opticalRawA.map(String.init) ?? "unavailable"
                let opticalB = sensor.opticalRawB.map(String.init) ?? "unavailable"
                let logVar = sensor.signalQualityLogVariance.map { String(format: "%.2f", $0) } ?? "—"
                let qualityFresh = store.band.isConnected && sensor.isSampleFresh(at: clock) ? "FRESH" : "STALE"
                Text("Available pSNR codes A/B: \(opticalA) / \(opticalB) · logVar: \(logVar) · \(qualityFresh)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                if let raw = sensor.writerFields {
                    Text("R18 raw writer bytes 97–101 · \(raw.byte97Raw) · \(raw.unsigned98Raw)/\(raw.unsigned99Raw) · \(raw.signed100Raw.map(String.init) ?? "—")/\(raw.signed101Raw.map(String.init) ?? "—") · \(qualityFresh)")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                    let logEvidence = raw.opticalLogEvidence.map { $0?.diagnosticText ?? "—" }.joined(separator: " / ")
                    Text("R18 log reference 100/101: " + logEvidence + " · uncalibrated")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                    let status = raw.opticalSaturationAssessment.map { $0 ? "flagged" : "no flags" } ?? "indeterminate"
                    Text("Optical status: \(status) · \(raw.nonReportingCompatibleWordCount)/3 non-reporting-compatible words")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
                if let evidence = sensor.wireEvidence {
                    Text("V18 raw diagnostic evidence · \(Date(timeIntervalSince1970: Double(evidence.unix)).formatted()) · \(qualityFresh)")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                    Text(evidence.cardiacSummary)
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                    Text(evidence.opticalSummary)
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                    Text(evidence.stepSummary)
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                    if evidence.oxygenRaw74 == 98 {
                        Hint("Raw oxygen code 98 is ambiguous in the reference firmware; it does not independently establish a calibrated oxygen value.")
                    }
                }
                if let stepReference = sensor.stepWireReference {
                    Text(stepReference.diagnosticSummary + " · " + qualityFresh)
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                if let cadence = sensor.recentStepCadence(at: clock, connected: store.band.isConnected) {
                    Text("Native cadence raw: \(cadence) · activityClass: \(sensor.activityClass.map(String.init) ?? "—")")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
            }
            let deep = store.band.nativeDeepTelemetry
            Divider().overlay(Color.appLine).padding(.vertical, 6)
            SectionTitle("Native deep records · last history sync")
            Text("Received frames (may include replay) · V20: \(deep.v20Frames) · IMU: \(deep.imuFrames) · V22: \(deep.v22Frames) · V26: \(deep.v26Frames) · R16/R17 ECG: \(deep.rawECGFrames)/\(deep.filteredECGFrames)")
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
            if deep.rawECGFrames > 0 {
                Text("R16 raw ECG observations: \(deep.rawECGFrames) · last received \(deep.rawECGSampleCount ?? 0) waveform / \(deep.rawECGLeadCount ?? 0) lead slots (uncalibrated)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let ecg = deep.ecgSummary {
                let contact = ecg.electrodePresent ? "contact" : "no contact"
                let verdict = ecg.hasCandidateRhythmVerdict ? "candidate code \(ecg.classifierCode)" : "no candidate verdict"
                let reasons = ecg.unreadableReasons.isEmpty ? "" : " · flags: \(ecg.unreadableReasons.joined(separator: ", "))"
                let progress = ecg.progressRaw == 255 ? "invalid/aborted" : (ecg.progressRaw <= 100 ? "\(ecg.progressRaw)%" : "raw \(ecg.progressRaw)")
                let byte20 = ecg.liveHR.map { "HR-related raw \($0)" } ?? "opaque \(ecg.statusByte20Raw)"
                Text("R\(ecg.revision) ECG status: quality code \(ecg.qualityCode) · \(contact) · progress \(progress) · HR-related raw \(ecg.averageHR) · byte 20: \(byte20) · \(verdict)\(reasons) (uncalibrated)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let raw = deep.latestRawECGSummary {
                Text("R16 raw ECG: \(raw.sampleCount) samples · \(raw.leadSlotCount) lead pairs · \(raw.wireSignalShape?.rawValue ?? "unknown") · \(Date(timeIntervalSince1970: Double(raw.unix)).formatted())")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
            if let filtered = deep.latestFilteredECGSummary {
                Text("R17 filtered ECG: \(filtered.sampleCount) samples · \(filtered.wireSignalShape?.rawValue ?? "unknown") · variability raw \(filtered.variabilityRaw.map { String($0) } ?? "unavailable") · \(Date(timeIntervalSince1970: Double(filtered.unix)).formatted())")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
            if let motion = deep.motion {
                Text("IMU v\(motion.version) · \(motion.accelerationSamples) accel / \(motion.gyroSamples) gyro samples · \(Date(timeIntervalSince1970: Double(motion.unix)).formatted())")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                let gyroText = motion.qualifiedAngularVelocityRMSDPS.map { String(format: "%.1f °/s", $0) }
                    ?? (motion.gyroRailSampleCount.map { $0 > 0 } == true ? "unqualified (rail samples)" : "unavailable")
                let accelText = motion.qualifiedCenteredAccelerationRMSG.map { String(format: "%.3f g", $0) }
                    ?? (motion.accelRailSampleCount.map { $0 > 0 } == true ? "unqualified (rail samples)" : "unavailable")
                Text("Centered acceleration RMS " + accelText + " · gyro RMS " + gyroText)
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                if let metadata = motion.rawMetadata {
                    let fixedFields = metadata.writerFixedFieldsMatch.map { $0 ? "writer shape match" : "writer shape differs" } ?? "writer shape unknown"
                    Text("IMU raw metadata: " + metadata.summary + " · " + fixedFields)
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
                if let reference = motion.firmwareMotionReference {
                    Text(reference.diagnosticSummary)
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
                if let features = motion.accelerationFeatures {
                    let change = features.adjacentMagnitudeChangeRMSG.map { String(format: "%.3f g/sample", $0) } ?? "—"
                    let rotation = motion.features.map { String(format: "%.1f °/s", $0.meanAngularSpeedDPS) } ?? "unavailable"
                    Text(String(format: "Magnitude variation %.3f g", features.magnitudeVariationG) + " · mean rotation " + rotation + " · adjacent change " + change)
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
            }
            if let rhythm = deep.rhythm.candidate {
                Text(String(format: "Historical IMU rhythm candidate %.2f Hz · correlation %.2f", rhythm.frequencyHz, rhythm.correlation))
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let optical = deep.optical {
                let rateLabel = optical.sampleRateHz.map { " · \($0) Hz" } ?? ""
                Text("V20 raw optical payload: \(optical.bytes) bytes\(rateLabel) · \(optical.activeBlockCount) active blocks · \(optical.distinctEmitterConfigs) emitter configs · \(Date(timeIntervalSince1970: Double(optical.unix)).formatted())")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                let quality = deep.opticalQuality
                let validFraction = quality.validSampleFraction.map { String(format: "%.1f%% valid", $0 * 100) } ?? "—"
                Text("V20 sample quality (\(validFraction)) · invalid: \(quality.invalidSamples) · at ADC rails: \(quality.saturatedSamples) · flatline slots: \(quality.flatlineSlots)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                let readiness = deep.v20AcquisitionReadiness
                Text("V20 calibration input evidence: \(readiness.framesWithSameDetectorPair)/\(readiness.observedFrames) raw pair frames · longest \(readiness.longestPairSeconds)s · identical pair observations \(readiness.equalWaveformPairObservations) · calibration unverified")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
            if deep.opticalPulseEvidence.attemptedWindows > 0 {
                Text("V20 research pulse windows: \(deep.opticalPulseEvidence.acceptedWindows)/\(deep.opticalPulseEvidence.attemptedWindows) accepted")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                if let candidate = deep.opticalPulseEvidence.lastAccepted {
                    Text(String(format: "V20 last optical pulse %.1f bpm · %d agreeing blocks (unvalidated)", candidate.bpm, candidate.agreeingBlocks))
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                    Text(Date(timeIntervalSince1970: Double(candidate.endUnix)).formatted())
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
            }
            if deep.respiratoryEvidence.attemptedBursts > 0 {
                Text("V26 morphology research: \(deep.respiratoryEvidence.morphologyBursts)/\(deep.respiratoryEvidence.attemptedBursts) clean bursts with pulse shape evidence")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            let writer = deep.v22WriterCoverage
            if let latest = writer.latestTag6 {
                let counters = latest.fields.axisActivityCountersRaw.map { String($0) }.joined(separator: "/")
                let prefix = String(format: "%04X/%02X", latest.fields.prefixHalfwordRaw, latest.fields.prefixByteRaw)
                let suffix = String(format: "%02X/%04X", latest.fields.suffixByteRaw, latest.fields.suffixHalfwordRaw)
                Text("R22 tag-6 raw metadata: \(prefix) · \(suffix) · axis counters \(counters)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Text("R22 tag-6: \(writer.tag6Frames) observations · suffix high-byte nonzero: \(writer.tag6SuffixHighByteNonzeroFrames) · latest \(Date(timeIntervalSince1970: Double(latest.unix)).formatted())")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            let referenceOptical = deep.v22ReferenceOpticalCoverage
            if referenceOptical.observations > 0 {
                Text("R22 reference writer 50.41.1.0: \(referenceOptical.unambiguousPrefixPositions)/\(referenceOptical.writtenPositions) unambiguous prefix positions · \(referenceOptical.ambiguousWindows) rail-ambiguous windows · \(referenceOptical.observations) observations · firmware equivalence unverified")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                ForEach(referenceOptical.byTag.keys.sorted(), id: \.self) { tag in
                    if let coverage = referenceOptical.byTag[tag] {
                        let counts = (0...3).map { String(coverage.statusCodeCounts[UInt8($0)] ?? 0) }.joined(separator: "/")
                        Text("R22 tag-\(tag) internal status bits 29–30 (0/1/2/3): \(counts) · not sleep stages")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                    }
                }
            }
            if writer.tag3Frames > 0 {
                Text("R22 tag-3 reference writer (50.41.1.0): \(writer.tag3Frames) observations · \(writer.tag3WriterCandidateSamples) candidate positions · other slots nonzero/rail: \(writer.tag3UnwrittenNonzeroWords)/\(writer.tag3UnwrittenRailWords) · version unverified")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if deep.pipReferenceOverlap.tag5Observations > 0 {
                let comparison = deep.pipReferenceOverlap.coverage
                Text("PIP reference overlap (68 raw bytes, retained origins): \(comparison.exactPairs) exact · \(comparison.differentPairs) different · \(comparison.conflictingOrigins) conflicting")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                if comparison.differentPairs > 0 {
                    Text("Same 52 waveform bytes, different metadata: \(comparison.sameWaveformDifferentMetadataPairs) · waveform differs: \(comparison.differentWaveformPairs) · assessment byte differs: \(comparison.assessmentCodeDifferentPairs)")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
                Text("R26 only: \(comparison.r26Only) · R22 tag 5 only: \(comparison.tag5Only) · evicted: \(deep.pipReferenceOverlap.evictedOrigins) · diagnostic, not independent measurements")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
            if let tagged = deep.tagged {
                Text("V22 latest tag: \(tagged.tag) (\(tagged.known ? "known tag" : "unknown tag")) · unknown frames: \(deep.unknownV22Frames)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                if let activityReference = deep.taggedActivityReference {
                    Text(activityReference.diagnosticSummary)
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                if let count = tagged.windowCount {
                    Text("R22 typed optical windows: \(count) · ambiguous: \(tagged.ambiguousWindowCount ?? 0)")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                if let reference = tagged.writerComparison {
                    Text(reference.diagnosticSummary + " · provenance unverified")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                if let unix = tagged.embeddedUnix {
                    Text("R22 embedded PIP time: \(Date(timeIntervalSince1970: Double(unix)).formatted())")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                if let count = tagged.accelSamplesPerAxis {
                    let rmsLabel = tagged.accelCenteredRMSG.map { String(format: " · centered RMS %.3f g", $0) } ?? ""
                    Text("R22 acceleration: \(count) samples per axis\(rmsLabel)")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                if let delta = tagged.motionDeltaRaw {
                    let chHex = tagged.channelStateRaw.map { String(format: "0x%04X", $0) } ?? "—"
                    let flagsHex = tagged.primaryFlagsRaw.map { String(format: "0x%02X", $0) } ?? "—"
                    Text("R22 metadata: motion Δ \(String(format: "%.4f", delta)) · channel state \(chHex) · flags \(flagsHex)")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                if let channel = tagged.queuedChannel, let count = tagged.queuedSampleCount {
                    let suffix = tagged.firstAmbiguousIndex.map { " · ambiguous from sample \($0)" } ?? ""
                    let metaLabel = tagged.queuedPackedMetadata.map { String(format: " · meta 0x%04X", $0) } ?? ""
                    Text("V22 v9: channel \(channel) · \(count) reconstructed bit patterns" + (channel == 0 ? "" : " · retained channel") + metaLabel + suffix)
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
            }
            if let evidence = store.band.nativeIMUClassifierReport {
                let error = evidence.motionMeanAbsoluteDifferenceG.map { String(format: "%.4f g", $0) } ?? "—"
                Text("Paired dense acceleration/R18: \(evidence.pairedSeconds)s · motion difference \(error) (\(evidence.motionComparisonSeconds) pairs) · qualified gyro \(evidence.pairedGyroSeconds)s")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Text("Sleep evidence: \(evidence.sleepPairedSeconds) paired seconds · \(evidence.inactiveSleepWindows)/\(evidence.sleepAngleWindows) stable acceleration-angle windows (not proof of stillness)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Text("Activity evidence: \(evidence.activityHRAndMotionSeconds)/\(evidence.activityPairedSeconds) paired HR + movement seconds · research only")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let fusion = store.band.opticalRRFusion {
                let rate = fusion.candidateRPM.map { String(format: "%.1f rpm", $0) } ?? "unavailable"
                Text("Same-night optical/RR fusion candidate: \(rate) · \(fusion.agreedWindows)/\(fusion.attemptedWindows) agreeing windows · unvalidated")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let comparison = store.band.opticalRRComparison {
                let rr = comparison.rrRPM.map { String(format: "%.1f", $0) } ?? "unavailable"
                let agreement = comparison.agrees.map { $0 ? "agreement" : "disagreement" } ?? "insufficient overlap"
                Text(String(format: "Optical %.1f rpm / RR ", comparison.opticalRPM) + rr + " · " + agreement + " · shadow only")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let oxygen = store.band.oxygenWindowEvidence {
                let value = oxygen.candidateMean.map { String(format: "%.1f", $0) } ?? "—"
                Text("Oxygen burst median: \(value) · \(oxygen.acceptedWindows)/\(oxygen.observedWindows) qualifying/observed bursts · \(oxygen.acceptedSeconds) accepted seconds · latest sync, uncalibrated; separate from the quality-gated nightly estimate above")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let oxyAssessment = store.band.oxygenPipelineAssessment {
                Text("SpO₂ pipeline: \(oxyAssessment.calibrationProvenance.rawValue) · emitter configurations \(oxyAssessment.v20DistinctEmitterConfigs) · quiet optical \(oxyAssessment.quietContactConfirmedSeconds)s · \(oxyAssessment.blocker)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                if let evidence = oxyAssessment.evidenceCounts {
                    Text("Oxygen evidence: V18 \(evidence.v18AcceptedWindows)/\(evidence.v18ObservedWindows) accepted bursts · \(oxyAssessment.v18QualifiedSeconds)s in qualified bursts · V20 \(evidence.v20QualifiedSeconds)/\(oxyAssessment.v20ActiveSeconds)s qualified · quiet multi-config \(evidence.quietMultiConfigSeconds)s · V26 structural 25 Hz \(evidence.v26Structural25HzSeconds)s")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                    if let eligible = evidence.v26MorphologyEligible25HzSeconds {
                        Text("V26 morphology-eligible 25 Hz \(eligible)s · not a calibrated oxygen or respiration result")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                    }
                    if evidence.v18ObservedRaw98Seconds > 0 {
                        Text("Raw oxygen code 98 observed in \(evidence.v18ObservedRaw98Seconds)s; wire code alone cannot distinguish the reference firmware fallback from a computed estimate.")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                    }
                }
            }
            if let respSummary = store.band.respiratoryEvidenceSummary {
                let rrLabel = respSummary.v18ProductionRPM.map { String(format: "%.1f", $0) } ?? "—"
                let v26Label = respSummary.v26OpticalRPM.map { String(format: "%.1f", $0) } ?? "—"
                let v20Label = respSummary.v20OpticalRPM.map { String(format: "%.1f", $0) } ?? "—"
                Text("Respiration pipeline: \(respSummary.agreement.rawValue) (\(respSummary.confidence.rawValue)) · V18 \(rrLabel) / V26 \(v26Label) / V20 \(v20Label) rpm · non-25Hz rejected: \(respSummary.rejectedNon25HzFrames)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
            if let sleepShadow = store.band.multimodalSleepReport {
                Text("Sleep shadow features: \(sleepShadow.totalEpochs) epochs · IMU \(sleepShadow.epochsWithV21IMU) · V22 \(sleepShadow.epochsWithV22Motion) · opt \(sleepShadow.epochsWithOpticalQuality) · quietWake \(sleepShadow.quietWakeCandidateCount)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
            if let actMotion = store.band.activityMotionReport, !actMotion.assessedActivities.isEmpty {
                let summaryText = actMotion.assessedActivities.map {
                    let support = $0.v21QualifiedAccelerationSeconds.map { " · \($0) qualified accel s" } ?? ""
                    return "\($0.kind): \($0.profile.rawValue)" + support
                }.joined(separator: ", ")
                Text("Activity motion intelligence: \(summaryText)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
            if let r10 = store.band.gen5R10Candidate {
                Text("Gen5 R10 candidate: \(r10.accelerometer.first?.count ?? 0) accel / \(r10.gyroscope.first?.count ?? 0) gyro words per axis · unverified wire layout")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let raw = store.band.dedicatedIMURaw {
                if let packet = raw.revisionOne {
                    Text("Type-\(packet.packetType) revision 1: \(packet.acceleration.first?.count ?? 0) accel / \(packet.gyroscope.first?.count ?? 0) gyro signed samples per axis")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                    Text("Rate word \(packet.sampleRateRaw) · range words \(packet.accelerationRangeRaw)/\(packet.gyroRangeRaw) · physical units unverified")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                } else {
                    Text("Type-\(raw.packetType) raw IMU candidate: \(raw.accelerometer.first?.count ?? 0) accel / \(raw.gyroscope.first?.count ?? 0) gyro words per axis · scale unverified")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
            }
            if let motion = store.band.liveIMUTelemetry {
                let measuredAt = Date(timeIntervalSince1970: Double(motion.unix))
                let age = clock.timeIntervalSince(measuredAt)
                let recent = store.band.isConnected && age >= 0 && age <= 15
                Text("Type-43 IMU: \(motion.accelerationSamples) accel / \(motion.gyroSamples) gyro samples · \(recent ? "recent" : "stale")")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                if recent, let features = motion.accelerationFeatures {
                    let change = features.adjacentMagnitudeChangeRMSG.map { String(format: "%.3f g/sample", $0) } ?? "—"
                    Text(String(format: "Live acceleration variation %.3f g", features.magnitudeVariationG) + " · adjacent change " + change)
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                if let metadata = motion.rawMetadata {
                    let fixedFields = metadata.writerFixedFieldsMatch.map { $0 ? "writer shape match" : "writer shape differs" } ?? "writer shape unknown"
                    Text("IMU raw metadata: " + metadata.summary + " · " + fixedFields)
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
            }
            if let candidate = deep.respiratoryEvidence.candidate {
                Text(String(format: "V26 optical respiration candidate %.1f rpm · RIIV/RIAV agreement (unvalidated)", candidate.breathsPerMinute))
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Text(Date(timeIntervalSince1970: Double(candidate.endUnix)).formatted())
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let candidate = deep.pulseEvidence.candidate {
                Text(String(format: "V26 shadow pulse %.0f bpm · correlation %.2f (unvalidated)", candidate.bpm, candidate.correlation))
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            if let pip = deep.pip {
                let rms = pip.deltaRMSADC.map { String(format: "%.1f", $0) } ?? "—"
                let non25 = deep.v26Non25HzFrames > 0 ? " · \(deep.v26Non25HzFrames) non-25Hz frames" : ""
                Text("V26 PIP (\(pip.sampleRateHz) Hz · burst \(pip.pipStateCounter)): \(pip.deltaCount) optical deltas · delta RMS \(rms) ADC units · \(Date(timeIntervalSince1970: Double(pip.unix)).formatted())\(non25)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                let suffix = pip.firstAmbiguousIndex.map { " · ambiguous from sample \($0)" } ?? ""
                Text("Approximate waveform: \(pip.reconstructedCount) codes · prefix \(pip.unambiguousPrefixCount) before delta ambiguity · \(pip.outOfRangeCount) out of range · \(pip.railCodeCount) rail codes" + suffix)
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                Text("V26 waveform coverage: \(pip.clean25HzWaveform ? "qualified" : "unqualified") · morphology raw \(pip.morphologyByte) · flatline \(pip.isFlatline ? "yes" : "no") · primary raw \(pip.primaryFlagsByte) · tail raw \(pip.alignedTailByte)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                let readiness = deep.v26AcquisitionReadiness
                Text("V26 structural waveform: \(readiness.structuralFrames)/\(readiness.observedFrames) frames · longest stable run \(readiness.longestSeconds)s · rails \(readiness.railFrames) · flatlines \(readiness.flatlineFrames) · single waveform, not wavelength pair")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                Text("V26 morphology prerequisite: \(readiness.morphologyEligibleFrames)/\(readiness.structuralFrames) structural frames · longest eligible run \(readiness.longestMorphologySeconds)s · raw code 0 observations \(readiness.morphologyCodeCounts[0, default: 0])")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
            Hint("Historical research telemetry, not live or calibrated health metrics. Raw optical and motion frames remain separate from R–R and sleep scores.")
            if let cmd = store.band.lastCommandResponse {
                Text("Last band command: \(cmd.commandName) · \(cmd.isSuccess ? "ACK" : "NACK (\(cmd.resultCode))") · failures: \(store.band.commandFailureCount)")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
        }
    }

    private var metricGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
            MetricTile(
                label: "HRV · RMSSD",
                value: demo ? String(format: "%.0f", SampleData.hrvMS)
                             : ActivityFormat.whole(latestNightHRV) ?? "—",
                unit: (demo || latestNightHRV != nil) ? "ms" : nil,
                chip: demo ? "↑ favourable · sample" : hrvTrendChip,
                chipGood: demo || hrvFavourable
            )
            MetricTile(
                label: "Resting HR",
                value: demo ? String(format: "%.0f", SampleData.rhr)
                             : ActivityFormat.whole(displayedNightRHR) ?? "—",
                unit: (demo || displayedNightRHR != nil) ? "bpm" : nil,
                chip: demo ? "↓ favourable · sample" : rhrTrendChip,
                chipGood: demo || rhrFavourable
            )
            MetricTile(
                label: "HR range",
                value: demo ? "\(SampleData.hrRangeLow)–\(SampleData.hrRangeHigh)" : hrRangeText,
                unit: (demo || summary?.heartRateMin != nil) ? "bpm" : nil,
                chip: demo ? "today · sample" : captureChip,
                chipGood: false
            )
            MetricTile(
                label: "Steps",
                value: demo ? SampleData.steps.formatted() : stepsText,
                chip: demo ? "today · sample" : "today · recorded minimum",
                chipGood: false
            )
            MetricTile(
                label: "VO₂ max",
                value: demo ? String(format: "%.1f", SampleData.vo2) : vo2Text,
                unit: (demo || store.vo2Estimate != nil) ? "ml/kg/min" : nil,
                chip: demo ? "Uth 2004 · sample" : store.vo2Basis ?? "needs a resting HR",
                chipGood: false
            )
            MetricTile(
                label: "Respiratory rate",
                value: demo ? String(format: "%.0f", SampleData.respRate)
                             : ActivityFormat.whole(summary?.respiration.breathsPerMinute) ?? "—",
                unit: (demo || summary?.respiration.available == true) ? "br/min" : nil,
                chip: demo ? "RSA estimate · sample" : respirationChip,
                chipGood: false
            )
            MetricTile(
                label: "SpO₂ (unvalidated)",
                value: "—",
                unit: nil,
                chip: demo ? "candidate telemetry only · sample" : spo2Chip,
                chipGood: false
            )
            MetricTile(
                label: "Band skin temperature",
                value: demo ? "33.4" : ActivityFormat.whole(summary?.skinTempMean) ?? "—",
                unit: (demo || summary?.skinTempMean != nil) ? "°C" : nil,
                chip: demo ? "absolute · sample" : skinChip,
                chipGood: false
            )
        }
    }

    // MARK: Live values

    private var summary: CaptureSummary? { store.band.summary }
    private var monitor: HealthMonitorSnapshot { store.healthMonitor }

    private var latestNightHRV: Double? { monitor[.hrv].value }
    private var displayedNightRHR: Double? { monitor[.rhr].value }

    private var freshLiveHR: Int? {
        LiveHeartRateState.fresh(store.band.liveHeartRate, receivedAt: store.band.lastLiveHRAt,
                                 connected: store.band.isConnected, now: max(clock, Date()))
    }

    private var previewBPM: Int? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--preview-hr-stale") { return nil }
        if let argument = args.first(where: { $0.hasPrefix("--preview-live-bpm=") }),
           let bpm = Int(argument.dropFirst("--preview-live-bpm=".count)) {
            return (25...230).contains(bpm) ? bpm : nil
        }
        #endif
        return 82
    }

    private var liveHRDiagnostic: String {
        guard store.band.isConnected else { return "Strap disconnected · connect to stream live HR" }
        let count = store.band.liveHRNotificationCount
        guard let last = store.band.lastLiveHRAt else {
            return "HR packets: 0 · \(store.band.hrConnectionDiagnostic)"
        }
        let seconds = max(0, Int(clock.timeIntervalSince(last)))
        return "HR packets: \(count) · last packet \(seconds)s ago"
    }

    private var usingLiveSeries: Bool {
        guard let last = store.band.recentLiveHR.last else { return false }
        return store.band.isConnected && clock.timeIntervalSince1970 - Double(last.unix) <= 15
            && store.band.recentLiveHR.count >= 2
    }

    // The LIVE monitor must never plot historical offload values as though
    // they were current heart-rate observations.
    private var liveChartSegments: [[LiveSample]] {
        if demo {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--preview-hr-trace"), let bpm = previewBPM {
                let samples = (0...HealthChartReadings.windowSeconds).filter { !(36...42).contains($0) }
                    .map { offset in
                        let drift = [0, -1, -2, -1, 0, 1][(offset / 5) % 6]
                        return LiveSample(unix: 1_700_000_000 + offset,
                                          heartRate: min(230, max(25, bpm + drift)), rrIntervalsMS: [])
                    }
                return HealthChartReadings.segments(samples)
            }
            #endif
            return []
        }
        guard let connection = store.band.hrConnectedAt, let bpm = freshLiveHR else { return [] }
        return HealthChartReadings.liveSegments(store.band.recentLiveHR, connection: connection, currentBPM: bpm)
    }

    private var series: [Double] {
        if usingLiveSeries { return store.band.recentLiveHR.map { Double($0.heartRate) } }
        return summary?.heartRateSeries ?? []
    }

    private var baselineChip: String {
        store.hasRecoveryBaseline
            ? "vs personal norm"
            : "baseline \(store.recoveryBaselineDayCount)/\(Recovery.minBaselineDays) days"
    }

    // A favourable trend means better than the person's own baseline, not
    // that the reading is clinically normal. No arrows without evidence.
    private var hrvFavourable: Bool {
        guard store.hasRecoveryBaseline,
              let baseline = store.dailyComparison(on: Date())?.0,
              let current = latestNightHRV.map({ log($0) }),
              current.isFinite else { return false }
        return current > baseline.lnRMSSDMean
    }

    private var rhrFavourable: Bool {
        guard store.hasRecoveryBaseline,
              let baseline = store.dailyComparison(on: Date())?.0,
              let current = displayedNightRHR,
              current.isFinite else { return false }
        return current < baseline.rhrMean
    }

    private var hrvTrendChip: String {
        guard store.hasRecoveryBaseline,
              let baseline = store.dailyComparison(on: Date())?.0,
              let current = latestNightHRV.map({ log($0) }),
              current.isFinite else { return baselineChip }
        let difference = (exp(current) / exp(baseline.lnRMSSDMean) - 1) * 100
        guard difference.isFinite else { return baselineChip }
        if abs(difference) < 1 { return "→ near personal norm" }
        return String(format: "%@ %.0f%% vs baseline%@",
                      difference > 0 ? "↑" : "↓", abs(difference),
                      difference > 0 ? " · favourable" : "")
    }

    private var rhrTrendChip: String {
        guard store.hasRecoveryBaseline,
              let baseline = store.dailyComparison(on: Date())?.0,
              let current = displayedNightRHR,
              current.isFinite else { return baselineChip }
        let difference = current - baseline.rhrMean
        if abs(difference) < 0.5 { return "→ near personal norm" }
        return String(format: "%@ %.0f bpm vs baseline%@",
                      difference < 0 ? "↓" : "↑", abs(difference),
                      difference < 0 ? " · favourable" : "")
    }

    private var captureChip: String {
        guard let summary, summary.sampleCount > 0 else { return "needs a capture" }
        return "last capture · \(summary.sampleCount) s"
    }

    private var hrRangeText: String {
        guard let summary, let low = summary.heartRateMin, let high = summary.heartRateMax else {
            return "—"
        }
        return "\(low)–\(high)"
    }

    private var stepsText: String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        let today = formatter.string(from: Date())
        guard let steps = store.band.days.first(where: { $0.dateKey == today })?.steps else {
            return "—"
        }
        return steps.formatted()
    }

    private var vo2Text: String {
        store.vo2Estimate.map { String(format: "%.1f", $0) } ?? "—"
    }

    private func zoneText(for bpm: Int?) -> String {
        guard let hr = bpm else { return "Waiting for live HR" }
        guard let zones = store.liveZones else {
            return "zone needs resting + max HR"
        }
        guard let zone = Karvonen.zoneIndex(heartRate: Double(hr), zones: zones) else { return "Above configured max HR" }
        return "Zone \(zone)"
    }

    private var yLabels: [String] {
        guard let low = series.min(), let high = series.max() else { return [] }
        return [String(format: "%.0f", high), String(format: "%.0f", (high + low) / 2), String(format: "%.0f", low)]
    }

    private var xLabels: [String] {
        if usingLiveSeries, let first = store.band.recentLiveHR.first,
           let last = store.band.recentLiveHR.last {
            return [Self.clock(first.unix), Self.clock(last.unix)]
        }
        guard let summary, let first = summary.firstUnix, let last = summary.lastUnix else {
            return []
        }
        return [Self.clock(first), Self.clock(last)]
    }

    private var respirationChip: String {
        guard let respiration = summary?.respiration else { return "needs a still R-R window" }
        if respiration.available { return "RSA · \(respiration.windows) windows" }
        return respiration.reason ?? "needs a still R-R window"
    }

    private var spo2Chip: String {
        guard let spo2 = summary?.spo2 else { return "sleep capture only" }
        if spo2.pct != nil { return "\(spo2.readings) raw candidates · no calibrated %" }
        return spo2.reason ?? "no in-band candidate"
    }

    private var skinChip: String {
        guard let summary, let low = summary.skinTempMin, let high = summary.skinTempMax else {
            return "needs a capture"
        }
        return String(format: "absolute · %.1f–%.1f", low, high)
    }

    private static func clock(_ unix: Int) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }
}


/// Pure chart-input validation. The live chart only renders actual plausible
/// sensor observations; unavailable or malformed points never become a line.
enum HealthChartReadings {
    static let windowSeconds = 90
    static let maximumGapSeconds = 3

    // Use the same vertical scale for every trace. A few beats of drift should
    // move the line only slightly, while sustained changes remain visible.
    static func normalizedY(for bpm: Int, relativeTo latest: Int) -> CGFloat {
        0.60 + CGFloat(latest - bpm) * 0.34 / (230 - 25)
    }

    static func liveSegments(_ samples: [LiveSample], connection: Date, currentBPM: Int) -> [[LiveSample]] {
        guard let latest = samples.last, latest.heartRate == currentBPM,
              (25...230).contains(currentBPM) else { return [] }
        let connectionSecond = Int(connection.timeIntervalSince1970)
        let lowerBound = latest.unix >= connectionSecond ? connectionSecond : Int.min
        var reversedCurrent: [LiveSample] = []
        var previousSecond = latest.unix
        // A backwards wall-clock adjustment starts a new contiguous plotting window.
        for sample in samples.suffix(windowSeconds + 1).reversed() {
            guard sample.unix <= previousSecond, sample.unix >= lowerBound else { break }
            reversedCurrent.append(sample)
            previousSecond = sample.unix
        }
        let result = segments(Array(reversedCurrent.reversed()))
        return result.last?.last == latest ? result : [[latest]]
    }

    static func segments(_ samples: [LiveSample]) -> [[LiveSample]] {
        guard let latest = samples.last else { return [] }
        var runs: [[LiveSample]] = []
        var current: [LiveSample] = []
        for sample in samples.suffix(windowSeconds + 1) {
            guard sample.unix >= latest.unix - windowSeconds else { continue }
            let previous = current.last
            if let previous, sample.unix <= previous.unix { continue }
            if !(25...230).contains(sample.heartRate) ||
                previous.map({ sample.unix - $0.unix > maximumGapSeconds }) == true {
                if !current.isEmpty { runs.append(current) }
                current = []
            }
            if (25...230).contains(sample.heartRate) { current.append(sample) }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    static func valid(_ values: [Double]) -> [Double] {
        values.filter { $0.isFinite && (35...220).contains($0) }
    }
}
