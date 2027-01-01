import SwiftUI

/// User-facing quality center, reusing the existing diagnostics route. All
/// rows are passive snapshots; opening this view never starts a sync or an
/// analysis pass. Heavy capture diagnostics remain explicitly opt-in.
struct DataQualityView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showsCaptureDiagnostics = false

    var body: some View {
        Screen {
            if store.isPreview {
                Panel {
                    SectionTitle("Data quality")
                    Text("Design preview only. Sample metrics are not your measurements.")
                        .font(StrapTypography.body(13)).foregroundStyle(Color.appMuted)
                        .accessibilityIdentifier("dataQuality.preview")
                }
            } else {
                nightPanel
                livePanel
                stressPanel
                capturePanel
                Panel {
                    SectionTitle("Connection")
                    Text(store.band.status.title).foregroundStyle(Color.appFG)
                    if let date = store.band.lastHistorySyncAt {
                        Text("Last history sync: \(date.formatted(date: .abbreviated, time: .shortened))")
                            .font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                    }
                    Text("Sync time is not measurement time. A missing metric is not zero.")
                        .font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                }
            }
        }
        .navigationTitle("Data Quality Center")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var nightPanel: some View {
        // Midnight / zone changes must invalidate a saved current-day display
        // even without another notification. This is a small, read-only model.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let snapshot = DataQualityNightPresentation(store.dataQualityMonitor(now: context.date),
                                                        now: context.date)
            Panel {
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle("Overnight vitals")
                    Text(snapshot.context).font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                        .accessibilityIdentifier("dataQuality.night.context")
                    if let publication = snapshot.publication {
                        Text(publication).font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                            .accessibilityIdentifier("dataQuality.night.publication")
                    }
                    Text("Green marks a saved vital analysis that passed STRAP’s existing checks for the selected night. The current app association is checked, but individual historical records are not attributed to a physical band here. Sample timestamps, clinical accuracy and normality are not established by this snapshot.")
                        .font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                    ForEach(snapshot.rows) { row in qualityRow(row) }
                }
            }
        }
    }

    private var livePanel: some View {
        TimelineView(.periodic(from: .now, by: 3)) { context in
            let row = DataQualityLivePresentation.heartRate(store.band.dataQualityLiveHeartRateEvidence,
                                                            now: context.date)
            Panel { qualityRow(row) }
        }
    }

    private var stressPanel: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let display = store.band.stressPresentation(now: context.date)
            let row = DataQualityLivePresentation.stress(display, now: context.date)
            Panel { qualityRow(row) }
        }
    }

    private func qualityRow(_ row: DataQualityMetricRow) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(row.name).font(StrapTypography.body(15, weight: .semibold))
                .foregroundStyle(Color.appFG)
            Label(row.evidence.rawValue, systemImage: row.hasCurrentQualifiedEvidence
                  ? "checkmark.circle" : "info.circle")
                .font(StrapTypography.body(12, weight: .semibold))
                .foregroundStyle(row.hasCurrentQualifiedEvidence ? Color.appGood : Color.appMuted)
            Text(row.freshness).font(StrapTypography.body(12)).foregroundStyle(Color.appFG)
            Text(row.source).font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
            ForEach(Array(row.coverage.enumerated()), id: \.offset) { item in
                Text(item.element).font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
            }
            if let comparison = row.comparison {
                Text(comparison).font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
            }
            if let reason = row.explanation {
                Text(reason).font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityText)
        .accessibilityIdentifier("dataQuality.metric.\(row.id)")
    }

    private var capturePanel: some View {
        Panel {
            VStack(alignment: .leading, spacing: 8) {
                DisclosureGroup("Capture diagnostics", isExpanded: $showsCaptureDiagnostics) {
                    if showsCaptureDiagnostics {
                        Text("These indicators describe the most recent analyzed capture, not the entire day. Capture availability and shadow diagnostics are not proof of a qualified score.")
                            .font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                        ForEach(DataQuality.inspect(store.lastCapture, snapshot: store.band.featureProviderSnapshot)) { item in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(item.name).font(StrapTypography.body(14, weight: .medium))
                                    Spacer()
                                    Text(item.total == 0 ? "No data" : "\(item.available)/\(item.total)")
                                        .font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                                }
                                Text(item.reason).font(StrapTypography.body(11)).foregroundStyle(Color.appMuted)
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
                .tint(.appFG)
                .accessibilityIdentifier("dataQuality.capture")
                if !showsCaptureDiagnostics {
                    Text("Open for signal counters, capture coverage and research diagnostics.")
                        .font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                }
            }
        }
    }
}
