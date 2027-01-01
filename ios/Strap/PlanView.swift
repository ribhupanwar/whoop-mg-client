import SwiftUI

/// Plan — week skeleton (not a generated programme) plus the sleep target.
struct PlanView: View {
    @EnvironmentObject private var store: AppStore

    private var demo: Bool { store.isPreview }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 0) {
                outlookBox
                weekPanel
                sleepTargetPanel
            }
        }
        .strapTabTypography("Plan")
    }

    private var outlookBox: some View {
        CTABox {
            Text(outlookTitle)
                .font(StrapTypography.body(13, weight: .medium))
                .foregroundStyle(Color.appFG)
            if !demo, let dayKey = store.band.recoveryNight?.dateKey {
                Text("Recorded recovery · \(dayKey)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                    .accessibilityIdentifier("plan.recoveryDate")
            }
            Text(outlookBody)
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var outlookTitle: String {
        if demo { return "Green — go hard if you planned it" }
        guard let score = store.band.recovery.score else {
            return "Latest recovery unavailable"
        }
        return "Latest recorded recovery · \(store.band.recovery.band.capitalized) · \(Int(score.rounded()))"
    }

    private var outlookBody: String {
        if demo {
            return "Sample outlook: recovery above normal and sleep on target, so a threshold run or a heavy lift both fit today."
        }
        guard store.band.recovery.score != nil else {
            return "A recovery estimate is unavailable for the latest recorded night. Sync band history and review baseline coverage before using a score to plan training."
        }
        switch store.band.recovery.band {
        case "green":
            return "Local estimate for the recorded night: HRV, resting heart rate and measured sleep were compared with your own baseline."
        case "yellow":
            return "Local recovery estimate for the recorded night sits mid-range against your own baseline."
        default:
            return "Local recovery estimate for the recorded night is below your normal baseline."
        }
    }

    private var weekPanel: some View {
        Panel {
            SectionTitle(demo ? "This week" : "Week template")
            VStack(spacing: 8) {
                planRow(name: "Easy run · Z2", status: demo ? "42 min · done" : "example")
                planRow(name: "Push day", status: demo ? "55 min · done" : "example")
                planRow(name: "Threshold run · Z4", status: demo ? "tomorrow" : "example")
                planRow(name: "Pull day", status: demo ? "Wednesday" : "example")
                planRow(name: "Long run · Z2", status: demo ? "Saturday" : "example")
            }
            Hint("Example week layout. These sessions are not saved or scheduled; a generated programme is not available.")
        }
    }

    private func planRow(name: String, status: String) -> some View {
        HStack(spacing: 10) {
            Text(name)
                .font(StrapTypography.body(12, weight: .semibold))
                .foregroundStyle(Color.appFG)
            Spacer()
            Text(status)
                .font(StrapTypography.body(11))
                .foregroundStyle(Color.appMuted)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.appRaised))
    }

    private var sleepTargetPanel: some View {
        Panel {
            SectionTitle("Sleep target")
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(CoachFormat.duration(store.settings.sleepNeedHours))
                        .font(StrapTypography.metric(21, weight: .bold))
                        .foregroundStyle(Color.appFG)
                    Text("HOURS\nNEEDED")
                        .font(StrapTypography.body(9.5))
                        .tracking(0.7)
                        .foregroundStyle(Color.appMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Rectangle().fill(Color.appLine).frame(width: 26, height: 1)

                VStack(alignment: .trailing, spacing: 3) {
                    Text(demo ? SampleData.planActualSleep : store.band.lastNightHours.map(CoachFormat.duration) ?? "—")
                        .font(StrapTypography.metric(21, weight: .bold))
                        .foregroundStyle(Color.appFG)
                    Text(demo ? "LAST NIGHT\nACTUAL" : "LATEST SLEEP\nACTUAL")
                        .font(StrapTypography.body(9.5))
                        .tracking(0.7)
                        .foregroundStyle(Color.appMuted)
                        .multilineTextAlignment(.trailing)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if !demo, let recordedSleepDateText {
                Text("Sleep ending \(recordedSleepDateText)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                    .accessibilityIdentifier("plan.sleepDate")
            }
            Hint("The need comes from Settings. Actual sleep is the detector's duration for the latest recorded session; debt and tomorrow's intent live in Sleep coach.")
        }
    }

    private var recordedSleepDateText: String? {
        guard let session = store.band.latestSleepSession else { return nil }
        let calendar = SleepReliabilityV5.wakeDayCalendar(for: session)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .medium
        return formatter.string(from: Date(timeIntervalSince1970: Double(session.endUnix - 1)))
    }
}
