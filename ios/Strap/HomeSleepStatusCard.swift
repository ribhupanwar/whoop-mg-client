import SwiftUI

/// Presentation only. Home retains ownership of session selection, manual-edit
/// eligibility, confirmation, and the existing validated End Sleep handler.
enum HomeSleepStatusCardStyle {
    case detected
    case pending(onsetPending: Bool)
}

struct HomeSleepStatusCard<EndSleepAction: View>: View {
    let style: HomeSleepStatusCardStyle
    let durationText: String?
    let startText: String?
    let isProcessing: Bool
    let wakeAcknowledgedAwaitingEvidence: Bool
    let heldEvaluationPending: Bool
    private let endSleepAction: EndSleepAction

    init(style: HomeSleepStatusCardStyle, durationText: String?, startText: String?,
         isProcessing: Bool, wakeAcknowledgedAwaitingEvidence: Bool = false,
         heldEvaluationPending: Bool = false,
         @ViewBuilder endSleepAction: () -> EndSleepAction) {
        self.style = style
        self.durationText = durationText
        self.startText = startText
        self.isProcessing = isProcessing
        self.wakeAcknowledgedAwaitingEvidence = wakeAcknowledgedAwaitingEvidence
        self.heldEvaluationPending = heldEvaluationPending
        self.endSleepAction = endSleepAction()
    }

    var body: some View {
        Panel {
            switch style {
            case .detected:
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(heldEvaluationPending ? "Sleep Evaluation Pending" : wakeAcknowledgedAwaitingEvidence ? "Wake Acknowledged" :
                             (isProcessing ? "Sleep Processing" : "Sleep Detected"))
                            .font(StrapTypography.body(16, weight: .medium))
                            .foregroundStyle(Color.appFG)
                            .accessibilityIdentifier("home.sleep.status.title")
                        sessionSummary
                        Text(message)
                            .font(StrapTypography.body(13, weight: .medium))
                            .foregroundStyle(Color.appMuted)
                            .fixedSize(horizontal: false, vertical: true)
                        endSleepAction
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    SleepDetectedMoon()
                        .frame(width: 88, height: 88)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 4)
            case .pending(let onsetPending):
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        SleepCrescentGlyph(size: 16, color: Color.appSleep)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(heldEvaluationPending ? "SLEEP EVALUATION PENDING" : wakeAcknowledgedAwaitingEvidence ? "WAKE ACKNOWLEDGED" :
                                 (isProcessing ? "SLEEP PROCESSING" :
                                 (onsetPending ? "SLEEP CONFIRMATION PENDING" : "WAKE CONFIRMATION PENDING")))
                                .font(StrapTypography.body(12, weight: .bold))
                                .foregroundStyle(Color.appSleep)
                            Text(message)
                                .font(StrapTypography.body(12))
                                .foregroundStyle(Color.appMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("home.sleep.provisionalWake")
                    sessionSummary
                    endSleepAction
                }
            }
        }
    }

    private var sessionSummary: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(durationText ?? "—")
                .font(StrapTypography.metric(22, weight: .bold))
                .foregroundStyle(Color.appSleep)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(durationIdentifier)
            if let startText {
                Text("Started " + startText)
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(startIdentifier)
            }
        }
    }

    private var message: String {
        if heldEvaluationPending { return "Waiting for sufficient sensor evidence to validate the current sleep evaluation. Previously validated results are retained separately." }
        if wakeAcknowledgedAwaitingEvidence {
            return "Verifying additional band history. If you slept again, confirm wake in Sleep Details."
        }
        if isProcessing {
            return "Calculating your sleep stats. Your results will appear automatically."
        }
        switch style {
        case .detected:
            return "Your sleep stats will appear automatically. If you’re awake, you can end this sleep session."
        case .pending:
            return "Waiting for more band history to confirm this sleep session."
        }
    }

    private var durationIdentifier: String {
        switch style {
        case .detected: return "home.sleep.detectedDuration"
        case .pending: return "home.sleep.pendingDuration"
        }
    }

    private var startIdentifier: String {
        switch style {
        case .detected: return "home.sleep.detectedStart"
        case .pending: return "home.sleep.pendingStart"
        }
    }
}

/// A shared visual control. Disabled state never substitutes for Home's existing
/// session-identity validation, confirmation alert, or store-level deduplication.
struct HomeEndSleepButton: View {
    let isEnabled: Bool
    let isProcessing: Bool
    let identifier: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if isProcessing {
                    if reduceMotion || StrapMotion.capturingFixture {
                        Image(systemName: "hourglass")
                            .font(.system(size: 12, weight: .semibold))
                            .accessibilityHidden(true)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(Color.appMuted)
                            .accessibilityHidden(true)
                    }
                }
                Text(isProcessing ? "PROCESSING" : "END SLEEP")
                    .font(StrapTypography.body(11, weight: .bold))
                    .tracking(0.7)
                if !isProcessing {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 12, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(!isEnabled || isProcessing ? Color.appMuted : Color.appSleep)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || isProcessing)
        .accessibilityLabel(isProcessing ? "Processing sleep" : "End Sleep")
        .accessibilityIdentifier(identifier)
    }
}
