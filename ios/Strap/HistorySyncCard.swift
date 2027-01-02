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

    private func failurePresentation(for incident: HistoryOffloadIncident?) -> HistorySyncWarningPresentation.FailureCard {
        HistorySyncWarningPresentation.failureCard(
            incident: incident, incomplete: band.hasIncompleteHistoryForContract,
            currentError: band.historySyncError,
            qualifiedRetryWaiting: band.awaitingOffBodyBacklogRetry,
            competingFailureEvidence: band.isBandPickerActive || band.isClockInvalidForContract
                || band.incompleteHistoryReason != nil || band.missingPacketCount > 0
                || band.sequenceGapCount > 0 || band.corruptFrameCountForContract > 0
                || band.unknownRecordCountForContract > 0)
    }

    private var failed: Bool { stage == .failed }

    private var visible: Bool {
        !store.isPreview && (stage.isWorking || failed || stage == .awaitingSleepEvidence)
    }

    private struct FailureContentID: Hashable {
        let kind: HistorySyncWarningPresentation.FailureKind
        let observedAt: Date?
    }

    var body: some View {
        let incident = unresolvedIncident
        let warning = failurePresentation(for: incident)
        if visible {
            BandDevicePanel {
                if failed {
                    HistorySyncFailureHost(warning: warning, incident: incident)
                        .id(FailureContentID(kind: warning.kind, observedAt: incident?.observedAt))
                } else {
                    Label(title(for: warning), systemImage: stage == .awaitingSleepEvidence ? "clock" : "arrow.trianglehead.clockwise")
                        .font(StrapTypography.body(14, weight: .semibold))
                        .foregroundStyle(Color.appFG)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("historySync.title")

                    Group {
                        if stage == .analyzing, let progress = band.historyProgress {
                            TimelineView(.periodic(from: progress.lastStepAt, by: 15)) { tick in
                                Text(progress.detail(now: tick.date))
                            }
                        } else {
                            Text(detail(for: warning))
                        }
                    }
                    .font(StrapTypography.body(13))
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

    private func title(for warning: HistorySyncWarningPresentation.FailureCard) -> String {
        switch stage {
        case .failed: return warning.title
        case .preparing: return "Preparing band sync"
        case .receiving: return "Syncing band history"
        case .validating: return "Validating band history"
        case .saving: return "Saving band history"
        case .analyzing: return band.historyProgress?.title ?? "Analyzing band history"
        case .awaitingSleepEvidence: return "Latest history saved"
        case .idle, .complete: return ""
        }
    }

    private func detail(for warning: HistorySyncWarningPresentation.FailureCard) -> String {
        if failed { return warning.detail }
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


/// Normal view-local expansion state; a new incident/kind receives a new
/// identity from HistorySyncCard and opens with its diagnostic details closed.
private struct HistorySyncFailureHost: View {
    let warning: HistorySyncWarningPresentation.FailureCard
    let incident: HistoryOffloadIncident?
    @State private var detailsExpanded = false

    var body: some View {
        HistorySyncFailureContent(warning: warning, incident: incident, detailsExpanded: $detailsExpanded)
    }
}

/// Shared production failure content. It does not own AppStore, BandLink,
/// transfer state or any action. A native test can render only synthetic values.
struct HistorySyncFailureContent: View {
    let warning: HistorySyncWarningPresentation.FailureCard
    let incident: HistoryOffloadIncident?
    @Binding var detailsExpanded: Bool

    var body: some View {
        Group {
            Label(warning.title, systemImage: warning.headerSymbol)
                .font(StrapTypography.body(14, weight: .semibold))
                .foregroundStyle(warning.usesWarningTone ? Color.appWarn : Color.appFG)
                .accessibilityLabel(warning.title)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("historySync.title")

            Text(warning.primaryDetail)
                .font(StrapTypography.body(13))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("historySync.primaryDetail")

            if warning.diagnosticsInitiallyCollapsed {
                DisclosureGroup(isExpanded: $detailsExpanded) {
                    VStack(alignment: .leading, spacing: StrapDesign.Layout.itemSpacing) {
                        Text(warning.detail)
                            .font(StrapTypography.body(13))
                            .foregroundStyle(Color.appMuted)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("historySync.rawFailure")
                        if let incident { diagnosticDetails(incident) }
                    }
                    .accessibilityElement(children: .contain)
                } label: {
                    Text("History sync details")
                        .font(StrapTypography.body(12, weight: .semibold))
                        .foregroundStyle(Color.appFG)
                }
                .tint(Color.appMuted)
                .accessibilityIdentifier("historySync.details")
            } else if let incident {
                diagnosticDetails(incident)
            }

            if let guidance = warning.inlineGuidance {
                Text(guidance)
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("historySync.guidance")
            }
        }
    }

    @ViewBuilder
    private func diagnosticDetails(_ incident: HistoryOffloadIncident) -> some View {
        Text(incident.diagnosis)
            .font(StrapTypography.body(12, weight: .semibold))
            .foregroundStyle(warning.usesWarningTone ? Color.appWarn : Color.appMuted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("historySync.diagnosis")
        Text(incident.evidence)
            .font(StrapTypography.body(11))
            .foregroundStyle(Color.appMuted)
            .fixedSize(horizontal: false, vertical: true)
        Text("Last observed failure. This does not establish a firmware defect. Firmware Lab retains the incident for comparison.")
            .font(StrapTypography.body(11))
            .foregroundStyle(Color.appMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
