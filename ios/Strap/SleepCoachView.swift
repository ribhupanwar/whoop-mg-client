import SwiftUI

struct SleepCoachView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var alarmOn = WakeAlarm.isEnabled
    @State private var nextWake = WakeAlarm.nextEffectiveWakeDate()
    @State private var oneTimeAlarm: Date = WakeAlarm.oneTimeAlarmDate ?? Calendar.current.date(byAdding: .hour, value: 8, to: Date()) ?? Date()
    @State private var oneTimeEnabled = WakeAlarm.oneTimeAlarmDate != nil
    @State private var bedtimeGuardOn = SleepQuickModeStore.bedtimeGuardEnabled
    @State private var goingToBedAt = SleepQuickModeStore.goingToBedDate()
    @State private var stayAwakeActive = SleepQuickModeStore.isStayAwakeActive()
    @State private var sleepModeMessage: String?
    @State private var showSchedule = false

    private var recommendation: SleepRecommendation {
        store.sleepPlan(nextWake: nextWake)
    }

    var body: some View {
        Screen {
            VStack(spacing: 16) {
                planCard
                alarmCard
                sleepModeQuickCard
                DisclosureGroup("How the plan is calculated") {
                    Text("Sleep need is the estimated time asleep. Time in bed divides that need by your estimated sleep efficiency.")
                    Text("Sleep debt and efficiency each require at least three qualifying nights in the last 14 days. With no usable efficiency, the bedtime allows exactly the estimated sleep need.")
                    Text("Hard, Easy, and Rest describe your goal. Each adds zero minutes in this planning model. Measured local daytime strain adds up to 45 minutes when available.")
                }
                .font(StrapTypography.body(13))
                .foregroundStyle(Color.appMuted)
                .padding(.vertical, 8)
            }
        }
        .navigationTitle("Sleep Planner")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSchedule = true } label: {
                    Image(systemName: "calendar")
                }
                .accessibilityLabel("Edit weekly alarm schedule")
            }
        }
        .sheet(isPresented: $showSchedule, onDismiss: refreshAlarm) {
            NavigationStack {
                BandAlarmsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showSchedule = false }
                        }
                    }
            }
        }
        .onAppear(perform: refreshAlarm)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshAlarm() }
        }
    }

    private var planCard: some View {
        let rec = recommendation
        return Panel {
            StrapIconView(asset: .alarmSleepGoal, size: 27, weight: .light, frameWidth: 27, color: .appSleep)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
                .accessibilityHidden(true)
            Text("Aim for bed at \(CoachFormat.localClock(rec.bedtimeMinutes)). Your estimated sleep need is \(CoachFormat.duration(rec.needHours)).")
                .font(StrapTypography.body(19, weight: .semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            Picker("Tomorrow’s goal", selection: $store.settings.sleepIntent) {
                ForEach(SleepIntent.allCases) { option in Text(option.label).tag(option) }
            }
            .pickerStyle(.segmented)
            .padding(.bottom, 14)
            Stepper(value: $store.settings.sleepNeedHours, in: 5...12, step: 0.25) {
                Text("Baseline sleep need · \(CoachFormat.duration(rec.baselineHours))")
            }
            LabeledContent("Sleep debt applied", value: rec.debtHours == nil
                ? "0:00 · insufficient history" : CoachFormat.duration(rec.appliedDebtHours))
            LabeledContent("Effort adjustment", value: CoachFormat.duration(rec.additionalHours))
            LabeledContent("Sleep efficiency", value: rec.measuredEfficiency.map {
                $0.formatted(.percent.precision(.fractionLength(0)))
            } ?? "Unavailable")
            .padding(.bottom, 12)
            HStack(alignment: .top) {
                timeLabel("Suggested bedtime", minutes: rec.bedtimeMinutes, identifier: "planner.bedtime")
                Spacer(minLength: 12)
                timeLabel(nextWake == nil && !store.isPreview ? "Target wake time" : "Scheduled wake time",
                          minutes: rec.wakeMinutes)
            }
            SectionTitle("Time in bed")
                .padding(.top, 12)
            ZStack {
                Capsule()
                    .fill(LinearGradient(colors: [.appSleep.opacity(0.65), .appSleep.opacity(0.22)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(height: 12)
                Text(CoachFormat.duration(rec.timeInBedHours))
                    .font(StrapTypography.metric(17, weight: .bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.appBG, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.appSleep, lineWidth: 1))
            }
            .accessibilityLabel("Time in bed \(CoachFormat.duration(rec.timeInBedHours))")
        }
        .foregroundStyle(Color.appFG)
    }

    private func timeLabel(_ label: String, minutes: Int, identifier: String = "") -> some View {
        VStack(spacing: 3) {
            Text(CoachFormat.localClock(minutes))
                .accessibilityIdentifier(identifier)
                .font(StrapTypography.metric(28, weight: .bold))
                .monospacedDigit()
            Text(label)
                .font(StrapTypography.body(11, weight: .medium))
                .foregroundStyle(Color.appMuted)
        }
        .frame(maxWidth: .infinity)
    }

    private var alarmCard: some View {
        Panel {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    SectionTitle("Alarm")
                    Text(nextWake.map { $0.formatted(.dateTime.weekday(.wide)) } ?? "No alarm scheduled")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                }
                Spacer()
                Toggle("Wake alarm", isOn: Binding(
                    get: { alarmOn },
                    set: { enabled in
                        WakeAlarm.isEnabled = enabled
                        store.band.syncWakeAlarm(force: true)
                        refreshAlarm()
                    }
                ))
                .labelsHidden()
                .tint(Color.appGood)
            }
            Button { showSchedule = true } label: {
                HStack {
                    Label("Weekly schedule", systemImage: "calendar")
                    Spacer()
                    Text(nextWake.map { $0.formatted(date: .omitted, time: .shortened) } ?? "—")
                        .monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption)
                }
                .frame(minHeight: 44)
                .padding(.horizontal, 12)
                .background(Color.appRaised, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("alarm.wakeTime")
            Text(store.band.bandAlarmMessage)
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
                .padding(.top, 8)
            Button { store.band.testBuzz() } label: {
                Label(store.band.testingBuzz ? "Sending…" : "Test band buzz", systemImage: "waveform")
            }
            .buttonStyle(.bordered)
            .disabled(store.isPreview || !store.band.canTestBuzz)
            .padding(.top, 4)
            if !store.band.buzzMessage.isEmpty {
                Text(store.band.buzzMessage).font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
            }
            Divider().background(Color.appLine).padding(.vertical, 6)
            Toggle("One-time alarm", isOn: $oneTimeEnabled)
                .font(StrapTypography.body(12))
                .tint(Color.appAccent)
                .onChange(of: oneTimeEnabled) { _, on in
                    WakeAlarm.setOneTimeAlarm(on ? oneTimeAlarm : nil)
                    store.band.syncWakeAlarm(force: true)
                    refreshAlarm()
                }
            if oneTimeEnabled {
                DatePicker("One-time wake", selection: $oneTimeAlarm, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                    .font(StrapTypography.body(12))
                    .onChange(of: oneTimeAlarm) { _, newDate in
                        WakeAlarm.setOneTimeAlarm(newDate)
                        store.band.syncWakeAlarm(force: true)
                        refreshAlarm()
                    }
            }
        }
        .foregroundStyle(Color.appFG)
    }

    private var sleepModeQuickCard: some View {
        Panel {
            SectionTitle("Sleep Modes")
            HStack(spacing: 10) {
                Button(goingToBedAt == nil ? "Going to Bed" : "I'm Awake") {
                    if goingToBedAt == nil {
                        SleepQuickModeStore.markGoingToBed()
                        goingToBedAt = SleepQuickModeStore.goingToBedDate()
                        stayAwakeActive = SleepQuickModeStore.isStayAwakeActive()
                        sleepModeMessage = "Bedtime marked at \(goingToBedAt?.formatted(date: .omitted, time: .shortened) ?? ""). Stay Awake cleared."
                    } else {
                        let res = SleepQuickModeStore.markAwake()
                        goingToBedAt = nil
                        switch res?.verdict {
                        case .ok:
                            if let session = store.band.summary?.latestSleepSession, !session.isEdited {
                                store.band.confirmManualSleepEnd(sessionID: session.lifecycleID)
                            } else if !store.isPreview {
                                store.band.resumeHistoryProcessing()
                            }
                            sleepModeMessage = "Wake confirmed for day \(res?.dayKey ?? ""); sleep lifecycle & morning metrics updated."
                        case .tooShort:
                            sleepModeMessage = "Under 10 minutes — treated as a mistap without saving."
                        case .tooLong:
                            if let session = store.band.summary?.latestSleepSession, !session.isEdited {
                                store.band.confirmManualSleepEnd(sessionID: session.lifecycleID)
                            }
                            sleepModeMessage = "Over 16 hours — adjust exact bedtime/wake times if needed."
                        case .none:
                            sleepModeMessage = nil
                        }
                    }
                }
                .buttonStyle(.bordered)
                Button(stayAwakeActive ? "Clear Stay Awake" : "Stay Awake 2h") {
                    if stayAwakeActive {
                        SleepQuickModeStore.clearStayAwake()
                    } else {
                        SleepQuickModeStore.setStayAwake(minutes: 120)
                    }
                    stayAwakeActive = SleepQuickModeStore.isStayAwakeActive()
                }
                .buttonStyle(.bordered)
            }
            Toggle("Bedtime Guard", isOn: $bedtimeGuardOn)
                .font(StrapTypography.body(12))
                .tint(Color.appAccent)
                .onChange(of: bedtimeGuardOn) { _, on in
                    SleepQuickModeStore.bedtimeGuardMinutes = recommendation.bedtimeMinutes
                    SleepQuickModeStore.bedtimeGuardEnabled = on
                }
            if let sleepModeMessage {
                Hint(sleepModeMessage)
            }
        }
        .foregroundStyle(Color.appFG)
    }

    private func refreshAlarm() {
        alarmOn = WakeAlarm.isEnabled
        oneTimeEnabled = WakeAlarm.oneTimeAlarmDate != nil
        if let one = WakeAlarm.oneTimeAlarmDate { oneTimeAlarm = one }
        nextWake = WakeAlarm.nextEffectiveWakeDate()
    }
}
