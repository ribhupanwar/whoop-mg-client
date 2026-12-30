import SwiftUI

/// Transfer, durable storage and analysis have separate completion signals.
struct HistorySyncCard: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var band: BandLink { store.band }

    private var stage: HistorySyncPresentation { band.historySyncPresentation }

    private var unresolvedIncident: HistoryOffloadIncident? {
        HistorySyncWarningPresentation.incidentForCard(band.lastHistoryOffloadIncident,
            incomplete: band.hasIncompleteHistoryForContract, currentError: band.historySyncError)
    }

    private var failed: Bool { stage == .failed }

    private var visible: Bool {
        !store.isPreview && (stage.isWorking || failed || stage == .awaitingSleepEvidence)
    }

    var body: some View {
        if visible {
            BandDevicePanel {
                Label(title, systemImage: failed ? "exclamationmark.circle"
                    : (stage == .awaitingSleepEvidence ? "clock" : "arrow.trianglehead.clockwise"))
                    .font(StrapTypography.body(14, weight: .semibold))
                    .foregroundStyle(failed ? Color.appWarn : Color.appFG)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("historySync.title")

                Group {
                    if stage == .analyzing, let progress = band.historyProgress {
                        TimelineView(.periodic(from: progress.lastStepAt, by: 15)) { tick in
                            Text(progress.detail(now: tick.date))
                        }
                    } else {
                        Text(detail)
                    }
                }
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

                if stage.isWorking {
                    if stage == .analyzing,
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
                } else if failed && band.connectionPresentation == .ready {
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
        switch stage {
        case .failed: return band.awaitingOffBodyBacklogRetry
            ? "Waiting to retry band history" : "History sync needs attention"
        case .preparing: return "Preparing band sync"
        case .receiving: return "Syncing band history"
        case .validating: return "Validating band history"
        case .saving: return "Saving band history"
        case .analyzing: return band.historyProgress?.title ?? "Analyzing band history"
        case .awaitingSleepEvidence: return "Latest history saved"
        case .idle, .complete: return ""
        }
    }

    private var detail: String {
        if failed {
            if band.awaitingOffBodyBacklogRetry {
                return "The band reported stored pages but sent no sensor history during an off-wrist transfer. Saved records are retained. STRAP will retry after a short pause or confirmed wear, when the normal sync checks allow it."
            }
            return band.historySyncError ?? "History is incomplete. The previous failure was retained locally."
        }
        if stage == .receiving || stage == .validating {
            return "\(band.historyDurableRecords) records saved so far"
        }
        if stage == .preparing {
            return "Checking the band clock before requesting history."
        }
        if stage == .saving {
            return "STRAP is saving the transferred data to this iPhone."
        }
        if stage == .awaitingSleepEvidence {
            return band.summary?.latestHeldWakeEvaluationPending == true
                ? "Waiting for qualifying evidence for the current sleep evaluation. Sleep and Recovery remain pending."
                : "Waiting for qualifying sleep boundary evidence. Sleep and Recovery remain pending."
        }
        return "Your metrics will update as processing finishes."
    }
}
