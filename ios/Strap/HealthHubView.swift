import Foundation
import SwiftUI

/// Daily vitals, stress and longer-term health trends.
struct HealthHubView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingECGArchive = false
    @State private var showingFoodDiary = false

    private var demo: Bool { store.isPreview }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 0) {
                healthspanHero
                healthMonitorCard
                stressMonitorCard
                if !demo {
                    NavigationLink(value: Route.dataQuality) {
                        Panel {
                            Label("Data Quality Center", systemImage: "checkmark.shield")
                                .font(StrapTypography.body(14, weight: .semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("healthHub.dataQuality.open")
                    .padding(.bottom, 11)
                }
                foodDiaryCard
                if !demo, MGEcgPacket.isMG(model: store.band.currentBandModel)
                    || store.band.durableRevisionFrameCounts[16, default: 0] > 0
                    || store.band.durableRevisionFrameCounts[17, default: 0] > 0 {
                    passiveECGCard
                }
                Panel {
                    DisclosureGroup("Available health measurements") {
                        Text("Blood pressure and laboratory results are unavailable in STRAP.")
                            .font(.footnote)
                            .foregroundStyle(Color.appMuted)
                            .padding(.top, StrapDesign.Layout.itemSpacing)
                    }
                    .font(.subheadline.weight(.medium))
                    .tint(.appAccent)
                }
            }
        }
        .strapTabTypography("Health")
        .sheet(isPresented: $showingFoodDiary) {
            NavigationStack { FoodDiaryView() }
        }
        .sheet(isPresented: $showingECGArchive) {
            NavigationStack {
                ECGArchiveView { try await store.band.archivedECGSegments() }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showingECGArchive = false }
                        }
                    }
            }
        }
    }

    private var foodDiaryCard: some View {
        Button { showingFoodDiary = true } label: {
            Panel {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionTitle("FOOD DIARY")
                        Text("Scan a label, barcode or meal photo")
                            .font(StrapTypography.body(14, weight: .semibold))
                            .foregroundStyle(Color.appFG)
                        Text("Private intake estimates · no subscription")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(Color.appMuted)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(demo)
        .accessibilityIdentifier("healthHub.foodDiary")
        .padding(.bottom, AppLayout.cardSpacing)
    }

    private var passiveECGCard: some View {
        Panel {
            SectionTitle("ECG waveform")
            if let packet = store.band.passiveECG, packet.samples.count > 1 {
                Canvas { context, size in
                    let low = Double(packet.samples.min() ?? 0)
                    let range = max(1, Double(packet.samples.max() ?? 0) - low)
                    var trace = Path()
                    for (index, sample) in packet.samples.enumerated() {
                        let x = size.width * CGFloat(index) / CGFloat(packet.samples.count - 1)
                        let y = size.height * (0.9 - 0.8 * CGFloat((Double(sample) - low) / range))
                        let point = CGPoint(x: x, y: y)
                        if index == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
                    }
                    context.stroke(trace, with: .color(.appSleep), lineWidth: 1.5)
                }
                .frame(height: 90)
                .accessibilityLabel("Received ECG waveform segment")
                Text("Latest segment · sample index · uncalibrated amplitude")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            } else {
                Text("Waiting for ECG waveform data from the connected band.")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
            }
            Button("Review saved ECG segments") { showingECGArchive = true }
                .foregroundStyle(Color.appAccent)
        }
        .padding(.bottom, 14)
    }

    private var healthspanHero: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: Route.healthspan) {
                VStack(spacing: 8) {
                    HStack {
                        Text("HEALTHSPAN")
                            .font(StrapTypography.body(15, weight: .bold))
                            .tracking(StrapTypography.headingTracking)
                        Spacer()
                        Image(systemName: StrapIcon.Navigation.chevronRight)
                            .foregroundStyle(Color.appMuted)
                            .accessibilityHidden(true)
                    }
                    HealthspanOrb(years: demo ? 25 : fitnessSnapshot?.years,
                                  chronologicalYears: demo ? 30 : fitnessSnapshot?.comparisonAge,
                                  showsComparison: false)
                        .frame(height: typeSize.isAccessibilitySize ? 280 : 310)
                    if !demo && fitnessSnapshot == nil {
                        Text("Building your baseline")
                            .font(StrapTypography.body(16, weight: .semibold))
                        Text(fitnessStatus)
                            .font(StrapTypography.body(12))
                            .foregroundStyle(Color.appMuted)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Your fitness-age estimate")
                            .font(StrapTypography.body(14, weight: .semibold))
                        Text("STRAP’s independent estimate · not a clinical biological-age measurement")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.appFG)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens Healthspan details")
            .accessibilityIdentifier("healthspan.open")

            NavigationLink(value: Route.healthspan) {
                Panel {
                    HStack {
                        Text("PACE OF AGING")
                            .font(StrapTypography.body(12, weight: .bold))
                            .tracking(StrapTypography.headingTracking)
                        Spacer()
                        Image(systemName: StrapIcon.Navigation.chevronRight)
                            .foregroundStyle(Color.appMuted)
                            .accessibilityHidden(true)
                    }
                    Text("—")
                        .font(StrapTypography.metric(36))
                    Text("Pending validation")
                        .font(StrapTypography.body(13, weight: .semibold))
                        .foregroundStyle(Color.appMuted)
                    Text("A validated long-term trend is required.")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.appFG)
            .accessibilityIdentifier("healthHub.pace")
        }
        .padding(.bottom, AppLayout.cardSpacing)
    }

    private var fitnessStatus: String {
        if case let .blocked(reason)? = store.fitnessEvaluation { return reason.detail }
        return "Checking the last seven days of recorded data."
    }

    private var fitnessSnapshot: FitnessAgeSnapshot? { store.fitnessSnapshot }

    // MARK: Health Monitor card (drill-in)

    private var healthMonitorCard: some View {
        let summary = HealthMonitorPresentationSummary(store.healthMonitor)
        return NavigationLink(value: Route.health) {
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    Text("HEALTH MONITOR")
                        .font(StrapTypography.body(12, weight: .bold)).tracking(1)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(Color.appMuted)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: StrapDesign.Layout.itemSpacing),
                                           count: typeSize.isAccessibilitySize ? 2 : 3),
                          spacing: AppLayout.cardSpacing) {
                    TimelineView(.periodic(from: .now, by: 3)) { context in
                        let bpm = LiveHeartRateState.fresh(store.band.liveHeartRate, receivedAt: store.band.lastLiveHRAt,
                            connected: store.band.isConnected, now: context.date)
                        monitorCheck("HR", icon: "heart.fill", reading: HealthReading(vital: .rhr,
                            value: bpm.map(Double.init), status: bpm == nil ? .unavailable : .calibrating,
                            baselineDays: 0, reference: nil), status: bpm == nil ? "UNAVAILABLE" : "LIVE")
                    }
                    monitorCheck("RESP", icon: StrapIcon.Metric.respiration, reading: store.healthMonitor[.respiration])
                    monitorCheck("SPO₂", icon: StrapIcon.Metric.bloodOxygen, reading: store.healthMonitor[.oxygen])
                    monitorCheck("RHR", icon: StrapIcon.Metric.restingHeartRate, reading: store.healthMonitor[.rhr])
                    monitorCheck("HRV", icon: StrapIcon.Metric.hrv, reading: store.healthMonitor[.hrv])
                    monitorCheck("Skin temp", icon: StrapIcon.Metric.skinTemp, reading: store.healthMonitor[.temperature])
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(demo ? "Sample metrics" : summary.comparedText)
                        .font(StrapTypography.body(12, weight: .semibold))
                    if !demo {
                        if summary.freshness == .recalculating {
                            Text("Updating health metrics…").font(StrapTypography.body(11))
                        }
                        if let comparison = summary.comparisonText {
                            Text(comparison).font(StrapTypography.body(11))
                        }
                        if let availability = summary.availabilityText {
                            Text(availability).font(StrapTypography.body(11))
                                .foregroundStyle(Color.appMuted)
                        }
                        Text(summary.observation.compactText)
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.appRaised))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(demo ? "Sample metrics" : summary.accessibilityText)
                .accessibilityIdentifier("healthHub.monitor.comparisonSummary")
                Text("Personal ranges are not clinical limits. SpO₂ and skin temperature are unverified estimates; respiratory rate is an RSA estimate.")
                    .font(StrapTypography.body(10))
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient.appCard, in: RoundedRectangle(cornerRadius: AppLayout.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: AppLayout.cardRadius).strokeBorder(Color.appLine, lineWidth: AppLayout.cardStroke))
        }
        .accessibilityIdentifier("healthHub.monitor")
        .buttonStyle(.plain)
        .padding(.bottom, 11)
    }

    private func monitorCheck(_ label: String, icon: String, reading: HealthReading, status: String? = nil) -> some View {
        let presentation = HealthMonitorReadingPresentation(reading)
        let updating = store.healthMonitor.freshness == .recalculating
        // The live-HR tile is separate from all five overnight comparisons.
        let present = demo || (status != nil ? reading.value != nil : presentation.category.isPresent)
        let tone = demo || updating || status != nil ? HealthMonitorPresentationTone.neutral : presentation.category.tone
        let color: Color
        switch tone {
        case .positive: color = .appGood
        case .caution: color = .appWarn
        case .neutral: color = .appMuted
        }
        let symbol = demo || status != nil ? "minus.circle" :
            (updating ? "clock" : presentation.category.symbol)
        return VStack(spacing: 9) {
            ZStack {
                Circle()
                    .fill(present ? Color.appAccent.opacity(0.14) : Color.appRaised)
                    .frame(width: 43, height: 43)
                Circle()
                    .strokeBorder(present ? Color.appAccent : Color.appLine,
                                  lineWidth: 1)
                    .frame(width: 43, height: 43)
                StrapIconView(icon, asset: StrapIconView.healthAsset(for: reading.vital),
                              size: 19, frameWidth: 23, color: present ? .appAccent : .appMuted)
                    .accessibilityHidden(true)
            }
            Text(label)
                .font(StrapTypography.body(10, weight: .bold))
                .tracking(0.4)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(Color.appFG)
            Image(systemName: symbol)
                .font(.system(size: 17))
                .foregroundStyle(color)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(demo ? "sample" : status ?? presentation.status)")
    }

    // MARK: Stress Monitor card (drill-in)

    private var stressMonitorCard: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let display = store.band.stressPresentation(now: context.date)
            NavigationLink(value: Route.stress) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("STRESS MONITOR")
                            .font(StrapTypography.body(11, weight: .bold)).tracking(0.8)
                            .foregroundStyle(Color.appFG)
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(Color.appMuted)
                    }
                    HStack(alignment: .bottom, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("STRESS INDEX")
                                .font(StrapTypography.body(9.5)).tracking(0.6)
                                .foregroundStyle(Color.appMuted)
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(demo ? String(format: "%.1f", SampleData.stressGauge) : stressText(display))
                                    .font(StrapTypography.metric(26, weight: .bold))
                                    .foregroundStyle(Color.appFG)
                                Text("/ 3")
                                    .font(StrapTypography.body(11)).foregroundStyle(Color.appMuted)
                            }
                        }
                        Spacer()
                        if demo {
                            LineChart(values: SampleData.stressMiniSeries, color: .appGood,
                                      minY: 0, maxY: 3, height: 60)
                                .frame(width: 150)
                        } else if !display.rollingSeries.isEmpty {
                            display.chart(now: context.date, height: 60)
                                .frame(width: 120)
                        }
                    }
                    if !demo {
                        Text(display.status)
                            .font(StrapTypography.body(11)).foregroundStyle(Color.appMuted)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient.appCard, in: RoundedRectangle(cornerRadius: AppLayout.cardRadius))
                .overlay(RoundedRectangle(cornerRadius: AppLayout.cardRadius).strokeBorder(Color.appLine, lineWidth: AppLayout.cardStroke))
            }
            .accessibilityIdentifier("healthHub.stress")
            .buttonStyle(.plain)
            .padding(.bottom, 11)
        }
    }

    private func stressText(_ display: StressMonitorPresentation) -> String {
        guard let index = display.index else { return "—" }
        return String(format: "%.1f", index)
    }

    // MARK: Honest limitations

    private var notMeasuredPanel: some View {
        Panel {
            CardHead(title: "Not measured by this client")
            Text("Blood pressure is not produced here. Respiratory rate is an RSA estimate from R-R timing. SpO₂ and skin temperature remain unvalidated sensor candidates. Temperature deviation needs seven qualifying prior nights; personal ranges are observed readings, not clinical limits.")
                .font(StrapTypography.body(11.5))
                .foregroundStyle(Color.appMuted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
