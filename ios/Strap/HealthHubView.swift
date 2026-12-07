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
                healthMonitorCard
                stressMonitorCard
                healthspanHero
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
        NavigationLink(value: Route.healthspan) {
            Panel {
                HStack(spacing: StrapDesign.Layout.itemSpacing) {
                    Image(systemName: StrapIcon.Metric.healthspan)
                        .foregroundStyle(Color.appAccent)
                        .accessibilityHidden(true)
                    Text("Healthspan").font(.headline)
                    Spacer()
                    Image(systemName: StrapIcon.Navigation.chevronRight)
                        .foregroundStyle(Color.appMuted)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: StrapDesign.Layout.compactSpacing) {
                    Text("Fitness age").font(.subheadline)
                    if let years = demo ? 25 : fitnessSnapshot?.years {
                        Text(years, format: .number.precision(.fractionLength(1)))
                            .font(StrapTypography.metric(30))
                            .accessibilityLabel("Fitness age " + years.formatted(.number.precision(.fractionLength(1))) + " years")
                    } else {
                        Text("Building your baseline")
                            .font(.footnote)
                            .foregroundStyle(Color.appMuted)
                    }
                    Text("Pace of aging requires a validated trend.")
                        .font(.footnote)
                        .foregroundStyle(Color.appMuted)
                }
                .padding(.top, StrapDesign.Layout.itemSpacing)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.appFG)
        .accessibilityIdentifier("healthspan.open")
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
            .overlay(RoundedRectangle(cornerRadius: AppLayout.cardRadius).strokeBorder(Color.appLine, lineWidth: AppLayout.cardStroke))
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

    private var stressMonitorCard: some View {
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
                        Text("TODAY'S STRESS INDEX")
                            .font(StrapTypography.body(9.5)).tracking(0.6)
                            .foregroundStyle(Color.appMuted)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(demo ? String(format: "%.1f", SampleData.stressGauge) : stressText)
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
                    } else if let series = store.band.summary?.stressSeries,
                              !StressDayChart.todayPoints(series).isEmpty {
                        StressDayChart(points: series)
                            .frame(width: 120)
                    }
                }
                if !demo {
                    Text(stressDetail)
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

    private var stressText: String {
        guard let index = store.band.stress.index else { return "—" }
        return String(format: "%.1f", index)
    }

    private var stressDetail: String {
        if let reason = store.band.stress.reason { return reason }
        return "\(store.band.stress.band) — SD of lnRMSSD below your awake norm."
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
