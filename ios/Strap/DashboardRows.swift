import Foundation
import SwiftUI
import UIKit

/// The My Dashboard metric rows, shared verbatim by Home and the Dashboard tab
/// so the ordering can never drift: HRV, RHR, Steps, HR zones 1–3 weekly,
/// HR zones 4–5 weekly, VO₂ max, Calories, Stress Monitor.
/// No respiratory rate or SpO₂ here: both are Health-detail estimates, and
/// SpO₂ is only an unvalidated band candidate.
///
/// The order and visibility come from `AppSettings.dashboardOrder` /
/// `hiddenDashboardRows`, so the Customize sheet is the only place that decides
/// what this stack shows.
struct DashboardRows: View {
    @EnvironmentObject private var store: AppStore
    var layoutScale: CGFloat = 1
    var selectedDate = Date()
    var dayOffset = 0

    private var demo: Bool { store.isPreview }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(store.visibleDashboardRows) { row in
                block(for: row)
            }
            if store.visibleDashboardRows.isEmpty {
                Panel(fill: .appCanvasCard) {
                    SectionTitle("No rows shown")
                    Hint("Every dashboard row is hidden. Open Customize to bring rows back.")
                }
                .padding(.bottom, 8)
            }
        }
        .onAppear {
            store.band.refreshRecordedTodaySteps()
            store.band.hydratePersistedStressMinutesIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            store.band.refreshRecordedTodaySteps()
            store.band.hydratePersistedStressMinutesIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            store.band.refreshRecordedTodaySteps()
            store.band.handleStressDayOrTimezoneChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            store.band.refreshRecordedTodaySteps()
            store.band.handleStressDayOrTimezoneChange()
        }
    }

    @ViewBuilder
    private func block(for row: DashboardRow) -> some View {
        switch row {
        case .hrv:
            historyRow(.hrv) {
                MetricRow(icon: "waveform.path.ecg", title: "Heart rate variability",
                          value: demo ? String(format: "%.0f", SampleData.hrvMS) : hrvText,
                          unit: nil,
                          detail: demo ? "\(SampleData.hrvCompare)" : hrvComparison,
                          detailColor: .appMuted,
                          trendUp: demo ? true : hrvTrendUp,
                          trendFavourable: demo ? true : hrvTrendUp,
                          layoutScale: layoutScale)
            }
        case .restingHR:
            historyRow(.rhr) {
                MetricRow(icon: "heart.pulse", title: "Resting heart rate",
                          value: demo ? String(format: "%.0f", SampleData.rhr) : rhrText,
                          detail: demo ? "\(SampleData.rhrCompare)" : rhrComparison,
                          detailColor: .appMuted,
                          trendUp: demo ? true : rhrTrendUp,
                          trendFavourable: demo ? false : rhrTrendUp.map { !$0 },
                          layoutScale: layoutScale)
            }
        case .steps:
            historyRow(.steps) {
                MetricRow(icon: "figure.walk", title: "Steps",
                          value: demo ? SampleData.steps.formatted() : stepsText,
                          detail: demo ? SampleData.stepsCompare.formatted() : stepsDetail,
                          detailColor: demo ? .appWarn : .appMuted, layoutScale: layoutScale)
            }
        case .zonesLow:
            historyRow(.zonesLow) {
                MetricRow(icon: "zones.low", title: "HR zones 1–3 (weekly)",
                          value: demo ? SampleData.zones13 : zoneText(high: false),
                          detail: demo ? SampleData.zones13Compare : nil,
                          detailColor: demo ? .appGood : .appMuted, layoutScale: layoutScale)
            }
        case .zonesHigh:
            historyRow(.zonesHigh) {
                MetricRow(icon: "zones.high", title: "HR zones 4–5 (weekly)",
                          value: demo ? SampleData.zones45 : zoneText(high: true),
                          detail: demo ? SampleData.zones45Compare : nil,
                          detailColor: demo ? .appWarn : .appMuted, layoutScale: layoutScale)
            }
        case .strength:
            historyRow(.strength) {
                MetricRow(icon: "dumbbell", title: "Strength activity time",
                          value: strengthText, detail: nil, detailColor: .appMuted,
                          layoutScale: layoutScale)
            }
        case .vo2Max:
            vo2Block
        case .calories:
            historyRow(.calories) {
                MetricRow(icon: "flame", title: "Calories",
                          value: demo ? SampleData.calories.formatted() : caloriesValue,
                          unit: nil,
                          detail: demo ? SampleData.caloriesCompare.formatted() : nil,
                          detailColor: demo ? .appWarn : .appMuted, layoutScale: layoutScale)
            }
        case .stress:
            stressRow
        }
    }

    private func historyRow<Content: View>(_ metric: DetailMetric,
                                           @ViewBuilder content: () -> Content) -> some View {
        let route: Route = dayOffset != 0 && (metric == .hrv || metric == .rhr)
            ? .metricHistoryDay(metric, dayOffset) : .metricHistory(metric)
        return NavigationLink(value: route, label: content)
            .buttonStyle(.plain)
            .accessibilityIdentifier("dashboard.metric." + metric.rawValue)
    }

    // MARK: Live values

    private var summary: CaptureSummary? { store.lastCapture }

    private var vitals: DailyMetricPresentation? {
        store.dailyVitals(on: JournalStore.dayKey(for: selectedDate))
    }

    private var comparison: (Baseline, days: Int)? { store.dailyComparison(on: selectedDate) }
    private var hrvText: String { ActivityFormat.whole(vitals?.hrv) ?? "—" }
    private var rhrText: String { ActivityFormat.whole(vitals?.rhr) ?? "—" }

    private var hrvComparison: String? {
        guard vitals?.hrv != nil, let baseline = comparison?.0 else { return nil }
        let normal = exp(baseline.lnRMSSDMean)
        return normal.isFinite && normal > 0 ? ActivityFormat.whole(normal) : nil
    }

    private var rhrComparison: String? {
        guard vitals?.rhr != nil, let baseline = comparison?.0, baseline.rhrMean.isFinite else { return nil }
        return ActivityFormat.whole(baseline.rhrMean)
    }

    private var hrvTrendUp: Bool? {
        guard let value = vitals?.hrv, let comparison, comparison.days >= Recovery.minBaselineDays else { return nil }
        let difference = log(value) - comparison.0.lnRMSSDMean
        return difference.isFinite && abs(difference) >= 0.01 ? difference > 0 : nil
    }

    private var rhrTrendUp: Bool? {
        guard let value = vitals?.rhr, let comparison, comparison.days >= Recovery.minBaselineDays else { return nil }
        let difference = value - comparison.0.rhrMean
        return difference.isFinite && abs(difference) >= 0.5 ? difference > 0 : nil
    }

    private var todayRecordedSteps: Int? {
        let today = JournalStore.dayKey(for: Date())
        let archived = store.band.days.first(where: { $0.dateKey == today })?.steps
        // Never add overlapping capture windows or imply whole-day coverage.
        return DailyStepLedger.bestRecordedMinimum(
            archive: archived, ledger: store.band.recordedTodayFromLedger
        )
    }

    private var stepsText: String {
        todayRecordedSteps.map { $0.formatted() } ?? "—"
    }

    private var stepsDetail: String {
        guard todayRecordedSteps != nil else { return "Needs history sync" }
        if !store.band.isConnected { return "Recorded minimum" }
        guard let observed = store.band.capturedTodayStepAt else {
            return "Last synced steps"
        }
        return Date().timeIntervalSince(observed) > 10 * 60
            ? "Last synced steps"
            : "Recorded minimum"
    }

    private func zoneText(high: Bool) -> String {
        guard let minutes = store.weeklyZoneMinutes(high: high) else { return "—" }
        return ActivityFormat.clock(minutes: minutes)
    }

    private var zoneDetail: String {
        store.weeklyZoneMinutes(high: false) != nil
            ? "last 7 days · recorded HR"
            : "needs band history or a live session"
    }

    private var strengthText: String {
        if demo { return "0:40" }
        let key = JournalStore.dayKey(for: Date())
        let logs = store.manualActivities(on: key).filter { $0.kind.usesSets }
        guard !logs.isEmpty, logs.allSatisfy({ $0.minutes > 0 }) else { return "—" }
        return ActivityFormat.clock(minutes: logs.reduce(0.0) { $0 + Double($1.minutes) })
    }

    private var vo2Text: String {
        store.vo2Estimate.map { String(format: "%.1f", $0) } ?? "—"
    }

    private var caloriesValue: String {
        store.captureActiveKcal.map { String(format: "%.0f", $0) } ?? "—"
    }

    private var vo2Detail: String {
        if store.settings.maxHROverride == nil {
            return "Max HR comes from 208 − 0.7 × age, so this carries the formula's wide error. Set a max HR you actually reached in a hard session (Settings) for a sharper estimate. A population formula, not a lab test and never a strap reading."
        }
        return "Max HR comes from the override you entered; resting HR is your measured quiet value. A population formula with wide error — not a lab test, and never a strap reading."
    }

    private func stressValue(_ display: StressMonitorPresentation) -> String {
        guard let index = display.index else { return "—" }
        return "\(display.band) \(String(format: "%.1f", index))"
    }

    private func stressCaption(_ display: StressMonitorPresentation) -> String {
        guard let stamp = display.lastUnix else {
            return display.metricsPending ? "Metrics pending after sync" : (display.reason ?? display.homeDetail)
        }
        let date = Date(timeIntervalSince1970: Double(stamp))
        let prefix = display.isRecent ? "Last updated " : "Last estimate "
        let suffix = display.metricsPending ? " · updating" : ""
        return prefix + date.formatted(date: .abbreviated, time: .shortened) + suffix
    }

    // MARK: VO₂ max — published estimate, never a strap reading

    private var vo2Block: some View {
        historyRow(.vo2) {
            MetricRow(icon: "lungs", title: "VO₂ max",
                      value: demo ? String(format: "%.1f", SampleData.vo2) : vo2Text,
                      showsDisclosure: true, layoutScale: layoutScale)
        }
    }

    // MARK: Stress monitor row

    private var stressRow: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let display = store.band.stressPresentation(now: context.date)
            NavigationLink(value: Route.stress) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("STRESS MONITOR")
                            .font(StrapTypography.body(12, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(Color.appFG)
                        Spacer()
                        Text("›").font(StrapTypography.body(15)).foregroundStyle(Color.appMuted)
                    }
                    HStack {
                        Text(demo ? "Last updated 11:49 · sample" : stressCaption(display))
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                        Spacer()
                        Text(demo ? "LOW \(String(format: "%.1f", SampleData.stressHome))" : stressValue(display))
                            .font(StrapTypography.metric(13, compactFallback: true))
                            .foregroundStyle(demo ? Color.appAccent : Color.appFG)
                    }
                    if demo {
                        LineChart(values: SampleData.stressMiniSeries, color: .appAccent, minY: 0, maxY: 3,
                                  height: 150, yLabels: ["3.0", "2.0", "1.0", "0.0"])
                    } else {
                        if display.rollingSeries.isEmpty {
                            Hint("No qualifying stress windows in the past 24 hours.")
                        } else {
                            display.chart(now: context.date, height: 150)
                            Hint("Past 24 hours · gaps indicate missing estimates")
                        }
                    }
                }
                .padding(14)
                .background(Color.appCanvasCard, in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 8)
        }
    }
}
