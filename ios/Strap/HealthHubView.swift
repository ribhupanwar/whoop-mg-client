import Foundation
import SwiftUI

/// Daily vitals, stress and longer-term health trends.
struct HealthHubView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var typeSize

    private var demo: Bool { store.isPreview }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 0) {
                healthspanHero
                healthMonitorCard
                stressMonitorCard
                if !demo, MGEcgPacket.isMG(model: store.band.currentBandModel) {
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
        .background(alignment: .topTrailing) {
            RadialGradient(
                colors: [Color(hex: 0x214144).opacity(0.65), Color.clear],
                center: UnitPoint(x: 0.92, y: 0.08),
                startRadius: 10,
                endRadius: 340
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .strapTabTypography("Health")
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
                                  showsComparison: demo || fitnessSnapshot != nil)
                        .frame(height: typeSize.isAccessibilitySize ? 280 : 310)
                    if !demo && fitnessSnapshot == nil {
                        HStack(spacing: 12) {
                            Image(systemName: "hourglass")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Color(hex: 0x77ACE1))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Building your baseline")
                                    .font(StrapTypography.body(14, weight: .semibold))
                                    .foregroundStyle(Color(hex: 0x77ACE1))
                                Text("Collect qualifying resting heart rate and activity data to reveal your fitness-age estimate.")
                                    .font(StrapTypography.body(12))
                                    .foregroundStyle(Color(hex: 0x77ACE1).opacity(0.9))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(14)
                        .background(Color(hex: 0x222D38).opacity(0.92), in: RoundedRectangle(cornerRadius: AppLayout.cardRadius))
                        .overlay(RoundedRectangle(cornerRadius: AppLayout.cardRadius).strokeBorder(Color(hex: 0x77ACE1).opacity(0.22), lineWidth: 0.75))
                    } else {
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
                        HStack(spacing: 5) {
                            Circle().fill(Color.appMuted).frame(width: 5, height: 5)
                            Text("Pending validation")
                                .font(StrapTypography.body(11, weight: .semibold))
                                .foregroundStyle(Color.appFG)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.appInsetPill, in: Capsule())
                    }
                    .padding(.bottom, 12)
                    HStack {
                        Label("Slow", systemImage: "circle")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                        Spacer()
                        Text("—")
                            .font(StrapTypography.metric(28, weight: .bold))
                            .foregroundStyle(Color.appFG)
                        Spacer()
                        HStack(spacing: 4) {
                            Text("Fast")
                            Image(systemName: "flame")
                        }
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                    }
                    .padding(.bottom, 8)
                    PaceOfAgingRuler()
                        .padding(.bottom, 6)
                    HStack {
                        Text("-1.0x")
                        Spacer()
                        Text("1.0x")
                        Spacer()
                        Text("3.0x")
                    }
                    .font(StrapTypography.metric(10))
                    .foregroundStyle(Color.appMuted)
                    .padding(.bottom, 14)
                    Text("GO TO HEALTHSPAN")
                        .font(StrapTypography.body(11, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(Color.appFG)
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .background(Color.appNestedSurface, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.appCardStroke, lineWidth: 0.75))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.appFG)
            .accessibilityIdentifier("healthHub.pace")
        }
        .padding(.bottom, AppLayout.cardSpacing)
    }

    private var fitnessSnapshot: FitnessAgeSnapshot? { store.fitnessSnapshot }

    // MARK: Health Monitor card (drill-in)

    private var healthMonitorCard: some View {
        NavigationLink(value: Route.health) {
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
                HStack(spacing: 10) {
                    Image(systemName: monitorCount == HealthVital.allCases.count ? "checkmark.square.fill" : "exclamationmark.square")
                        .foregroundStyle(monitorCount == HealthVital.allCases.count ? Color.appGood : Color.appMuted)
                    Text("\(monitorCount) of \(HealthVital.allCases.count) nightly metrics within personal range")
                        .font(StrapTypography.body(12, weight: .semibold))
                    Spacer()
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.appRaised))
                Text("Captured does not mean clinically validated or within range. SpO₂ is an unvalidated candidate; respiratory rate is an RSA estimate.")
                    .font(StrapTypography.body(10))
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient.appCard, in: RoundedRectangle(cornerRadius: AppLayout.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: AppLayout.cardRadius).strokeBorder(Color.appCardStroke, lineWidth: 0.75))
        }
        .accessibilityIdentifier("healthHub.monitor")
        .buttonStyle(.plain)
        .padding(.bottom, 11)
    }

    private var monitorCount: Int {
        store.healthMonitor.readings.filter(\.verifiedWithinRange).count
    }

    private func monitorCheck(_ label: String, icon: String, reading: HealthReading, status: String? = nil) -> some View {
        let present = demo || reading.value != nil
        let verified = !demo && reading.verifiedWithinRange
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
            Image(systemName: verified ? "checkmark.circle.fill" : "minus.circle")
                .font(.system(size: 17))
                .foregroundStyle(verified ? Color.appGood : Color.appMuted)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(status ?? reading.statusText)")
    }

    // MARK: Stress Monitor card (drill-in)

    private var stressDisplay: StressMonitorPresentation {
        StressMonitorPresentation(
            v2: store.band.stressEngineV2,
            legacy: store.band.stress,
            legacySeries: store.band.summary?.stressSeries ?? [],
            now: Date(),
            provisionalLive: store.band.liveStressConnected ? store.band.liveStressEstimate : nil
        )
    }

    private var stressMonitorCard: some View {
        let display = stressDisplay
        return NavigationLink(value: Route.stress) {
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
                        Text("TODAY'S STRESS INDEX")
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
                    } else if !StressDayChart.todayPoints(display.series).isEmpty {
                        StressDayChart(points: display.series)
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
            .overlay(RoundedRectangle(cornerRadius: AppLayout.cardRadius).strokeBorder(Color.appCardStroke, lineWidth: 0.75))
        }
        .accessibilityIdentifier("healthHub.stress")
        .buttonStyle(.plain)
        .padding(.bottom, 11)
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

struct PaceOfAgingRuler: View {
    var body: some View {
        Canvas { context, size in
            let ticks = 65
            let spacing = size.width / CGFloat(max(1, ticks - 1))
            for i in 0..<ticks {
                let x = CGFloat(i) * spacing
                let major = i.isMultiple(of: 16)
                let h: CGFloat = major ? 20 : 12
                let y = (size.height - h) / 2
                let rect = CGRect(x: x - 0.5, y: y, width: major ? 1.5 : 1.0, height: h)
                context.fill(Path(rect), with: .color(Color.white.opacity(major ? 0.30 : 0.16)))
            }
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }
}
