import SwiftUI

/// Transfer, durable storage and analysis have separate completion signals.
struct HistorySyncCard: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var band: BandLink { store.band }

    private var active: Bool {
        band.status == .draining || band.isDrainActiveForContract
            || band.isSavingHistory || band.isAnalyzingHistory
    }

    private var unresolvedIncident: HistoryOffloadIncident? {
        guard band.hasIncompleteHistoryForContract else { return nil }
        return band.lastHistoryOffloadIncident
    }

    private var failed: Bool {
        !active && (band.historySyncError != nil || unresolvedIncident != nil)
    }

    private var visible: Bool {
        !store.isPreview && (active || failed)
    }

    var body: some View {
        if visible {
            BandDevicePanel {
                Label(title, systemImage: failed ? "exclamationmark.circle" : "arrow.trianglehead.clockwise")
                    .font(StrapTypography.body(14, weight: .semibold))
                    .foregroundStyle(failed ? Color.appWarn : Color.appFG)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("historySync.title")

                Text(detail)
                    .font(StrapTypography.body(13))
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)

                if failed, let incident = unresolvedIncident {
                    Text(incident.diagnosis)
                        .font(StrapTypography.body(12, weight: .semibold))
                        .foregroundStyle(Color.appWarn)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(incident.evidence)
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Last observed failure. This does not establish a firmware defect. Firmware Lab retains the incident for comparison.")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !failed {
                    if band.status != .draining && !band.isSavingHistory,
                       let progress = band.historyProgress, let fraction = progress.fraction {
                        ProgressView(value: fraction) {
                            Text(progress.title)
                        } currentValueLabel: {
                            Text("\(progress.completed) of \(progress.total)")
                        }
                        .labelsHidden()
                        .tint(Color.appAccent)
                        .accessibilityLabel(progress.title)
                        .accessibilityValue("\(progress.completed) of \(progress.total)")
                    } else if !reduceMotion {
                        ProgressView().tint(Color.appAccent)
                    }
                } else if band.connectionPresentation == .ready {
                    Button("Retry sync") {
                        guard band.canRetryHistoryRecovery else { return }
                        band.retryHistorySync()
                    }
                        .disabled(!band.canRetryHistoryRecovery)
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .accessibilityIdentifier("historySync.retry")
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    private var title: String {
        if failed { return "History sync needs attention" }
        if band.status == .draining { return "Syncing band history" }
        if band.isSavingHistory { return "Saving band history" }
        return band.historyProgress?.title ?? "Analyzing band history"
    }

    private var detail: String {
        if failed {
            return band.historySyncError ?? "History is incomplete. The previous failure was retained locally."
        }
        if band.status == .draining {
            return "\(band.historyDurableRecords) records saved so far"
        }
        if band.isSavingHistory {
            return "STRAP is saving the transferred data to this iPhone."
        }
        if let progress = band.historyProgress, progress.total > 0 {
            let unit = progress.stage == .nights ? "nights" : "days"
            return "\(progress.completed) of \(progress.total) \(unit) processed"
        }
        return "Your metrics will update as processing finishes."
    }
}
