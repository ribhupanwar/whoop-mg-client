import SwiftUI

/// Sleep Analysis — every live value below comes from the last stored capture:
/// the detector's sleep periods, the capture HR series and the recorded nights.
/// The hypnogram is a labelled four-class estimate, never a PSG reading.
struct SleepAnalysisView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showMetricInfo = false
    @State private var scoreContentWidth: CGFloat = 388
    @State private var showNeedInfo = false
    @State private var coachExpanded = false
    @State private var historyRange: SleepHistoryRange = .week
    @State private var historyOffset = 0
    @State private var recoveryExportURL: URL?
    @State private var sleepExport: SleepDiagnostics.LocalExport?
    @State private var sleepExportSession: SleepSession?
    @State private var sleepExportRequest: SleepDiagnostics.PresentationRequest?
    @State private var sleepExportError: String?
    @State private var preparingSleepExport = false
    @State private var showSleepEditor = false
    @State private var confirmEndSleep = false
    @State private var endSleepNowSessionID: String?
    @State private var confirmEndSleepNow = false
    @State private var confirmShortenedSleep = false
    @State private var sleepEditorSnapshot: SleepCorrectionStore.EditorSnapshot?
    @State private var sleepEditorSessionID: String?
    @State private var correctedSleepStart = Date()
    @State private var correctedSleepEnd = Date()

    private var demo: Bool { store.isPreview }

    private var analysis: SleepAnalysis? {
        demo || sleepPending ? nil : store.band.lastSleepAnalysis
    }

    private var sleepPending: Bool {
        !demo && (store.band.isReconcilingSleepUpgrade || store.band.summary?.latestSleepPublicationPending == true)
    }

    private var session: SleepSession? { demo ? nil : store.band.latestSleepSession }
    private var heldEvaluationPending: Bool {
        !demo && store.band.summary?.latestHeldWakeEvaluationPending == true
    }

    private var periods: [SleepPeriod] {
        demo ? [] : (store.band.summary?.sleepPeriods ?? [])
    }

    private func typicalHoursVsNeededPct(_ recorded: [RecordedNight]) -> Double? {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let ratios = recorded.suffix(30).compactMap { night -> Double? in
            guard let wake = formatter.date(from: night.dateKey),
                  night.actualHours.isFinite, night.actualHours >= 0 else { return nil }
            let target = SleepCoach.scoredNightNeed(baseNeedHours: night.neededHours,
                priorNights: recorded, wakeDate: wake, calendar: calendar)
            return min(100, 100 * night.actualHours / target.totalHours)
        }
        guard ratios.count >= 3 else { return nil }
        return (ratios.reduce(0, +) / Double(ratios.count)).rounded()
    }

    private func coachSummaryText(debt: Double?) -> String {
        if let pct = reconciledHoursVsNeededPct, pct >= 80 {
            return "Your recorded sleep covered at least 80% of your estimated sleep need."
        }
        if let debt = debt, debt > 1.0 {
            return "Your recorded sleep history suggests accumulated sleep debt."
        }
        return "This summary uses recorded sleep duration and available sensor estimates. Personal stage comparisons need historical staging data."
    }

    var body: some View {
        let recorded = demo ? [] : store.recordedNights
        let debt = SleepCoach.sleepDebt(nights: SleepCoach.recentNights(recorded, ending: Date()))
        Screen {
            performancePanel
            componentsPanel
            lastNightPanel
            Panel { needPanel(typical: typicalHoursVsNeededPct(recorded)) }
            sleepTimelinePanel
            consistencyPanel
            efficiencyPanel
            stressDetailPanel
            historyPanel(recorded: recorded)
            coachInsightCard(debt: debt)
            coachButton
            if !demo {
                Panel {
                    DisclosureGroup("Sleep research and exports") {
                        researchDetails
                    }
                    .font(StrapTypography.body(14, weight: .medium))
                    .foregroundStyle(Color.appFG)
                }
            }
        }
        .sheet(isPresented: $showSleepEditor) {
            NavigationStack {
                Form {
                    DatePicker("Bed Time", selection: $correctedSleepStart)
                    DatePicker("Wake Time", selection: $correctedSleepEnd)
                    if let change = shortenedSleepDescription {
                        Text(change)
                            .font(StrapTypography.body(12))
                            .foregroundStyle(Color.appMuted)
                        Text("Saving a shorter window creates a manual correction. Later band history will not extend it automatically. Use Automatic Detection to remove the correction.")
                            .font(StrapTypography.body(11))
                    }
                    Button("Save Wake Time") {
                        confirmEndSleep = true
                    }
                    .disabled(correctedSleepEnd <= correctedSleepStart || !sleepEditorIsCurrent ||
                        sleepEditorSnapshot?.displayed == [Int(correctedSleepStart.timeIntervalSince1970),
                                                          Int(correctedSleepEnd.timeIntervalSince1970)])
                    .accessibilityHint("Confirm the selected wake-up time as the end of this sleep session")
                    if session?.isEdited == true {
                        Button("Use Automatic Detection", role: .destructive) {
                            guard sleepEditorIsCurrent, let id = sleepEditorSessionID else { return }
                            store.band.resetLatestSleepCorrection(expectedSessionID: id)
                            showSleepEditor = false
                        }
                        .disabled(!sleepEditorIsCurrent || sleepEditorSessionID == nil)
                        Text("Remove this night's saved bed/wake correction and re-detect using retained sensor history. Raw records and other nights are preserved.")
                            .font(StrapTypography.body(11))
                    }
                    if store.band.isAnalyzingHistory {
                        Text("Sleep history is updating. Your draft is still open.")
                    } else if !sleepEditorIsCurrent {
                        Text("Sleep times changed. Close and reopen the editor to review the current window.")
                    }
                    Text("Sleep duration and its Recovery input update; HRV/RHR require overnight sensor data.")
                        .font(StrapTypography.body(11))
                }
                .navigationTitle("Edit time in bed")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showSleepEditor = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            if shortenedSleepDescription != nil {
                                confirmShortenedSleep = true
                            } else {
                                saveSleepCorrection()
                            }
                        }
                        .disabled(!sleepEditorIsCurrent || correctedSleepEnd <= correctedSleepStart
                            || correctedSleepEnd.timeIntervalSince(correctedSleepStart) > 86400)
                    }
                }
                .alert("Shorten recorded sleep?", isPresented: $confirmShortenedSleep) {
                    Button("Cancel", role: .cancel) {}
                    Button("Save shorter sleep", role: .destructive) {
                        // Save still rechecks the original editor snapshot against the current session.
                        saveSleepCorrection()
                    }
                } message: {
                    Text((shortenedSleepDescription ?? "Review the selected times.") + "\n\nThis saves a manual correction. If you are still sleeping, cancel and let automatic detection continue.")
                }
            }
        }
        .alert("Save Manual Wake Time?", isPresented: $confirmEndSleep) {
            Button("Cancel", role: .cancel) {}
            Button("Save Wake Time") { saveSleepCorrection() }
        } message: {
            Text("Set the sleep end to the selected time? Only confirm if you have finished sleeping. This creates a manual correction; later band history will not extend it automatically. You can remove it using Automatic Detection.")
        }
        .alert("End Sleep?", isPresented: $confirmEndSleepNow) {
            Button("Cancel", role: .cancel) { endSleepNowSessionID = nil }
            Button("End Sleep") {
                let requestedID = endSleepNowSessionID
                endSleepNowSessionID = nil
                store.endSleepNow(expectedSessionID: requestedID)
            }
        } message: {
            Text("Finish processing the current sleep session. Later band history can refine its automatic wake time.")
        }
        .navigationTitle("TODAY")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showMetricInfo = true } label: {
                    Image(systemName: "info.circle").foregroundStyle(Color.appMuted)
                }.accessibilityLabel("About sleep metrics")
            }
        }
        .sheet(isPresented: $showMetricInfo) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Sleep estimates").font(StrapTypography.body(24, weight: .bold))
                        Text("Sleep performance compares classified sleep to baseline sleep need. An estimated score is labeled when gaps prevent a confirmed score.")
                        Text("Sleep stages use recorded heart rate, R-R intervals and movement. They are local estimates, not PSG-validated measurements. Missing intervals remain unclassified. Personal typical ranges require enough recorded nights.")
                        Text("Consistency compares recorded bed and wake times. Sleep stress needs seven nights of baseline. Empty chart days have no recorded reading.")
                    }.font(StrapTypography.body(16)).padding(24)
                }.navigationTitle("About sleep")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showMetricInfo = false } } }
            }
        }
        .sheet(isPresented: $showNeedInfo) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Hours vs. Needed").font(StrapTypography.body(24, weight: .bold))
                        Text("Your sleep need is calculated from your baseline physiological requirement, plus any sleep debt from previous nights and adjustments for your sleep goal.")
                        Text("The percentage compares total hours asleep to your overall sleep needed.")
                    }.font(StrapTypography.body(16)).padding(24)
                }.navigationTitle("Sleep Need")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showNeedInfo = false } } }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: session?.lifecycleID) { _, _ in clearExportLinks() }
        .onChange(of: session?.startUnix) { _, _ in clearExportLinks() }
    }

    private var shortenedSleepDescription: String? {
        guard let snapshot = sleepEditorSnapshot, snapshot.displayed.count == 2 else { return nil }
        let previous = snapshot.displayed[1] - snapshot.displayed[0]
        let proposed = Int(correctedSleepEnd.timeIntervalSince1970) - Int(correctedSleepStart.timeIntervalSince1970)
        guard proposed > 0, proposed < previous else { return nil }
        return "Time in bed: \(CoachFormat.duration(Double(previous) / 3600)) → \(CoachFormat.duration(Double(proposed) / 3600))."
    }

    private func saveSleepCorrection() {
        let times = [Int(correctedSleepStart.timeIntervalSince1970),
                     Int(correctedSleepEnd.timeIntervalSince1970)]
        guard sleepEditorIsCurrent, let current = currentSleepEditorSnapshot else { return }
        guard sleepEditorSnapshot?.canSave(times, current: current) == true
        else { showSleepEditor = false; return }
        let oldCorrections = UserDefaults.standard.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]] ?? [:]
        let corrections = SleepCorrectionStore.saving(
            times, for: current.period, overrides: oldCorrections,
            competingPeriods: store.band.sleepCorrectionSourcePeriods
        )
        guard corrections != oldCorrections else { showSleepEditor = false; return }
        UserDefaults.standard.set(corrections, forKey: SleepCorrectionStore.defaultsKey)
        store.band.notifySleepCorrectionChanged()
        showSleepEditor = false
    }

    // MARK: Performance ring

    private var performancePct: Double? {
        demo ? Double(SampleData.sleepPerformance) : analysis?.performancePct ?? estimatedPerformancePct
    }

    private var estimatedPerformancePct: Double? {
        demo || sleepPending ? nil : store.band.estimatedSleepPerformance
    }

    private var performanceScoreText: String {
        guard let performancePct, performancePct.isFinite else { return "—" }
        return "\(Int(performancePct.rounded()))%"
    }

    private var performancePanel: some View {
        VStack(spacing: 12) {
            sleepSummaryRing
            Text(performanceCaption)
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !demo, canEndSleepNow {
                Button(action: requestEndSleepNow) {
                    Label(wakeAwaitingAdditionalEvidence ? "Confirm Wake Again" : "End Sleep Now",
                          systemImage: "stop.circle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(Color.appSleep)
                .accessibilityHint(wakeAwaitingAdditionalEvidence
                    ? "Confirm again only if you went back to sleep"
                    : "Complete sleep processing while keeping automatic wake detection")
                .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.bottom, AppLayout.cardSpacing)
        .foregroundStyle(Color.appFG)
    }

    private var sleepSummaryRing: some View {
        let estimated = analysis == nil && estimatedPerformancePct != nil
        let factor = StrapDesign.Ring.referenceScale(contentWidth: scoreContentWidth)
        let diameter = StrapDesign.Ring.scoreDetailDiameter(contentWidth: scoreContentWidth)
        let stroke = StrapDesign.Ring.referenceDetailStroke * factor
        return ZStack {
            Circle().strokeBorder(Color.appRingTrack, lineWidth: stroke)
            if let performancePct, performancePct.isFinite {
                Circle()
                    .trim(from: 0, to: CGFloat(min(1, max(0, performancePct / 100))))
                    .stroke(Color.appSleep, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .padding(stroke / 2)
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 4) {
                Text("STRAP")
                    .font(StrapTypography.body(12, weight: .light))
                    .tracking(3)
                    .foregroundStyle(Color.appMuted)
                ScoreValueText(value: performanceScoreText, size: StrapDesign.Ring.referenceDetailValueSize * factor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(estimated ? "ESTIMATED\nSLEEP PERFORMANCE" : "SLEEP\nPERFORMANCE")
                    .font(StrapTypography.body(10, weight: .bold))
                    .tracking(0.8)
                    .multilineTextAlignment(.center)
            }
            .padding(18)
        }
        .frame(width: diameter, height: diameter)
        .foregroundStyle(Color.appFG)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep performance")
        .accessibilityValue(estimated ? "Estimated \(performanceScoreText)" : performanceScoreText)
        .accessibilityIdentifier("sleep.summary")
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            if width > 0 { scoreContentWidth = width }
        }
    }

    private var performanceCaption: String {
        if demo { return "Sample night" }
        if heldEvaluationPending { return "Current sleep evaluation pending. Waiting for sufficient sensor evidence." }
        if wakeAwaitingAdditionalEvidence {
            return "Wake acknowledged. Verifying additional band history. Confirm again only if you slept again."
        }
        if store.band.isReconcilingSleepUpgrade { return "Updating the saved night…" }
        if sleepPending {
            return store.band.summary?.latestSleepWakePending == false
                ? "Wake confirmed. Verifying sleep onset."
                : "Waiting for band history to confirm sleep."
        }
        if store.band.isAnalyzingHistory { return "Updating the saved night…" }
        if let analysis {
            return "\(CoachFormat.duration(analysis.needHours)) baseline sleep need"
        }
        if estimatedPerformancePct != nil { return "Estimate from classified intervals" }
        if session?.displayAsleepDuration != nil { return "Duration estimate from classified intervals" }
        if session != nil { return "Sleep duration unavailable for this window" }
        return "An overnight capture is needed"
    }

    private var researchDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            experimentalScorePanel
            if !sleepPending, let session {
                RecordedSensorWindowPanel(band: store.band, startUnix: session.startUnix, endUnix: session.endUnix)
            }
            if !sleepPending, let reference = store.whoopComparison, reference.validate(),
               let session, reference.nightIsAligned(endUnixExclusive: session.endUnix) {
                SectionTitle("WHOOP reference · sleep")
                WhoopComparisonCell(label: "Sleep performance", reference: reference.sleepPerformance, local: analysis?.performancePct, unit: "pts")
                if let start = reference.sleepStart, let end = reference.sleepEnd {
                    Text("Start difference " + String(format: "%+.1f min", (Double(session.startUnix) - start.timeIntervalSince1970) / 60))
                    Text("End difference " + String(format: "%+.1f min", (Double(session.endUnix) - end.timeIntervalSince1970) / 60))
                }
            }
            diagnosticDisclosures
        }
        .padding(.top, 8)
    }

    private var experimentalScorePanel: some View {
        Panel {
            SectionTitle("EXPERIMENTAL SLEEP SCORE")
            if let score = analysis?.experimentalPerformancePct {
                Text("\(Int(score.rounded()))%")
                    .font(StrapTypography.metric(28, weight: .bold))
                    .foregroundStyle(Color.appSleep)
                Hint("Four-factor local research estimate. High stress uses observed seconds in quality-checked local RR windows, not WHOOP's measured time. This score does not change Sleep Performance or Recovery.")
            } else {
                Hint("Requires a confirmed sleep session, at least four consistency nights and 80% observed, qualifying sleep RR coverage. Missing stress is never treated as zero.")
            }
        }
    }

    // MARK: Components

    private var componentsPanel: some View {
        Panel {
            componentRow(title: "Hours vs. needed", symbol: "moon.zzz", asset: .alarmSleepGoal, percent: demo ? Double(SampleData.hoursVsNeeded) : reconciledHoursVsNeededPct)
            Divider().overlay(Color.appLine)
            componentRow(title: "Sleep consistency", symbol: "moon", percent: demo ? Double(SampleData.sleepConsistency) : analysis?.consistencyPct)
            Divider().overlay(Color.appLine)
            componentRow(title: "Sleep efficiency", symbol: "chart.bar", percent: demo ? Double(SampleData.sleepEfficiency) : reconciledEfficiencyPct)
            Divider().overlay(Color.appLine)
            componentRow(title: "High sleep stress", symbol: "gauge.with.needle", percent: demo ? Double(SampleData.highSleepStress) : analysis?.stress.highPct, lowerIsBetter: true)
            HStack(spacing: 12) {
                legendKey("Poor", .appWarn)
                legendKey("Sufficient", .appMuted)
                legendKey("Optimal", .appGood)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func legendKey(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 11, height: 3)
            Text(title).font(StrapTypography.body(10)).foregroundStyle(Color.appMuted)
        }
    }

    private func componentRow(title: String, symbol: String, asset: IconAsset? = nil, percent: Double?, lowerIsBetter: Bool = false) -> some View {
        let level = percent.map { lowerIsBetter ? ($0 <= 5 ? 2 : $0 <= 15 ? 1 : 0) : ($0 >= 80 ? 2 : $0 >= 70 ? 1 : 0) }
        return HStack(spacing: 9) {
            StrapIconView(symbol, asset: asset, size: 16, weight: .light, frameWidth: 21, color: .appMuted)
            Text(title.uppercased()).font(StrapTypography.body(10, weight: .bold)).tracking(0.7)
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { index in
                    Rectangle().fill(level == index ? (index == 0 ? Color.appWarn : index == 1 ? Color.appMuted : Color.appGood) : Color.appRaised)
                        .frame(width: 18, height: 4)
                }
            }
            Text(percentText(percent)).font(StrapTypography.metric(20))
                .frame(width: 46, alignment: .trailing)
        }
        .foregroundStyle(Color.appFG)
        .frame(minHeight: 58)
    }

    // MARK: Last night

    private var lastNightDurationText: String { heldEvaluationPending ? "—" : (session?.displayAsleepDuration ?? "—") }
    private var asleepHours: Double? { heldEvaluationPending ? nil : session?.asleepHours }
    private var awakeHours: Double? { heldEvaluationPending ? nil : session?.awakeHours }
    private var reconciledHoursVsNeededPct: Double? { analysis?.hoursVsNeededPct }
    private var reconciledEfficiencyPct: Double? { heldEvaluationPending ? nil : session?.efficiencyPct }

    private var editablePeriod: SleepPeriod? {
        // A corrected session may replace several detector fragments; edit its source, not the last fragment.
        if let session {
            if heldEvaluationPending { return session.sourcePeriod }
            return periods.first { $0.startUnix == session.sourceStartUnix } ?? session.sourcePeriod
        }
        return periods.max(by: { $0.endUnix < $1.endUnix })
    }

    private var sleepEditorIsCurrent: Bool {
        guard sleepEditorSessionID == session?.lifecycleID, let current = currentSleepEditorSnapshot else {
            return false
        }
        return sleepEditorSnapshot?.matches(current) == true
    }

    private var currentSleepEditorSnapshot: SleepCorrectionStore.EditorSnapshot? {
        guard let period = editablePeriod else { return nil }
        let corrections = UserDefaults.standard.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]] ?? [:]
        let times = SleepCorrectionStore.times(for: period, overrides: corrections)
        return .init(period: period, displayed: times ?? [
            session?.startUnix ?? period.startUnix, session?.endUnix ?? (period.endUnix + 1)
        ])
    }

    private func openSleepEditor() {
        guard let snapshot = currentSleepEditorSnapshot else { return }
        sleepEditorSnapshot = snapshot
        sleepEditorSessionID = session?.lifecycleID
        correctedSleepStart = Date(timeIntervalSince1970: Double(snapshot.displayed[0]))
        correctedSleepEnd = Date(timeIntervalSince1970: Double(snapshot.displayed[1]))
        showSleepEditor = true
    }

    private var wakeAwaitingAdditionalEvidence: Bool {
        store.band.manualWakeActionState(for: session) == .acknowledgedAwaitingEvidence
    }

    private var canEndSleepNow: Bool {
        store.band.shouldOfferManualSleepEnd(for: session)
    }

    private func requestEndSleepNow() {
        guard canEndSleepNow, let session else { return }
        endSleepNowSessionID = session.lifecycleID
        confirmEndSleepNow = true
    }

    private var lastNightPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Last Night's Sleep")
                    .font(StrapTypography.body(20, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !demo, editablePeriod != nil {
                    Button(action: openSleepEditor) {
                        Label("Edit", systemImage: "pencil")
                            .font(StrapTypography.body(14, weight: .semibold))
                            .padding(.horizontal, 8)
                            .frame(minHeight: 44)
                    }
                    .accessibilityLabel("Edit time in bed")
                    .accessibilityIdentifier("sleep.edit")
                }
            }
            Text("Your latest recorded night")
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
                .padding(.top, 4)
                .padding(.bottom, 16)
            Panel {
                HStack {
                    Text("HOURS OF SLEEP")
                        .font(StrapTypography.body(11.5, weight: .bold))
                        .tracking(0.6)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { showMetricInfo = true } label: {
                        Image(systemName: "info.circle")
                            .foregroundStyle(Color.appMuted)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("About hours of sleep")
                }
                Text(demo ? SampleData.sleepHours : lastNightDurationText)
                    .font(StrapTypography.metric(34, weight: .bold))
                    .accessibilityIdentifier("sleep.duration")
                    .padding(.bottom, 12)
                if let domain = nightDomain {
                    SleepHeartRateChart(domain: domain,
                                        heartRate: demo ? Self.sampleHeartRate : session?.heartRate ?? [],
                                        compact: true)
                    Divider().overlay(Color.appLine).padding(.vertical, 20)
                    stagingPanel
                } else {
                    EmptyState(title: "No overnight record", detail: "Bedtime, wake time and recorded sensor data appear after sleep is detected.")
                }
                if !demo, sleepPending || session?.isComplete == false {
                    Button {
                        if store.band.isConnected { store.band.readHistory() }
                        else { store.connectBand() }
                    } label: {
                        Label(store.band.status == .draining ? "Syncing sleep history…" : "Sync sleep history",
                              systemImage: "arrow.clockwise")
                            .frame(minHeight: 44)
                    }
                    .disabled(store.band.status == .draining || store.band.status == .authenticating)
                    .padding(.top, 8)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("sleep.hoursOfSleep")
        }
        .foregroundStyle(Color.appFG)
    }

    @ViewBuilder
    private var sleepTimelinePanel: some View {
        if let domain = nightDomain {
            Panel {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { nightTimes(domain) }
                    VStack(alignment: .leading, spacing: 8) { nightTimes(domain) }
                }
                .padding(.bottom, 16)
                if !stageSegments.isEmpty {
                    StageHypnogram(domain: domain, segments: stageSegments)
                } else {
                    EmptyState(title: "Sleep timeline unavailable", detail: "Estimated stages appear when this sleep window has usable sensor coverage.")
                }
            }
        }
    }

    private var nightDomain: SleepTimeDomain? {
        if demo { return Self.sampleNight }
        guard let session, session.endUnix > session.startUnix else { return nil }
        return SleepTimeDomain(startUnix: session.startUnix, endUnix: session.endUnix)
    }

    @ViewBuilder
    private func nightTimes(_ domain: SleepTimeDomain) -> some View {
        splitValue(domain.clock(domain.startUnix), label: "Bedtime")
        splitValue(domain.clock(domain.endUnix), label: "Wake time")
        splitValue(CoachFormat.duration(Double(domain.endUnix - domain.startUnix) / 3600), label: "In bed")
    }

    private var stageSegments: [SleepStageSegment] {
        demo ? Self.sampleSegments : staging?.segments ?? []
    }

    // The design preview is deterministic and explicitly marked synthetic.
    // These intervals sum to the published sample duration on the dashboard.
    private static let sampleNight = SleepTimeDomain(startUnix: 1_798_416_000, endUnix: 1_798_440_960)

    private static let sampleSegments: [SleepStageSegment] = {
        let stages: [(SleepStage, Int)] = [
            (.wake, 15), (.light, 35), (.deep, 37), (.light, 27), (.rem, 26),
            (.wake, 12), (.light, 24), (.deep, 38), (.light, 33), (.rem, 32),
            (.wake, 15), (.light, 39), (.rem, 26), (.light, 32), (.wake, 25)
        ]
        var start = sampleNight.startUnix
        return stages.map { stage, minutes in
            let end = start + minutes * 60
            defer { start = end }
            return SleepStageSegment(startUnix: start, endUnix: end, stage: stage)
        }
    }()

    private static let sampleHeartRate: [SleepHRPoint] = {
        let span = (sampleNight.endUnix - sampleNight.startUnix) / 60
        let shape = SampleData.sleepHRSeries
        return (0..<span).compactMap { minute in
            guard !(173..<196).contains(minute) else { return nil }
            let point = min(shape.count - 1, minute * shape.count / span)
            return SleepHRPoint(unix: sampleNight.startUnix + minute * 60, bpm: shape[point])
        }
    }()

    private var wakeEventText: String {
        session.map { "\($0.movementBouts)" } ?? "—"
    }

    private var lastNightSegments: [SplitBar.Segment] {
        if demo {
            let total = SampleData.asleepMinutes + SampleData.awakeMinutes
            return [
                SplitBar.Segment(fraction: SampleData.asleepMinutes / total, color: .appSleep),
                SplitBar.Segment(fraction: SampleData.awakeMinutes / total, color: .appWarn)
            ]
        }
        if heldEvaluationPending { return [SplitBar.Segment(fraction: 1.0, color: .appRaised)] }
        if let session, session.timeInBedHours > 0 {
            return [
                SplitBar.Segment(fraction: session.classifiedAsleepHours / session.timeInBedHours, color: .appSleep),
                SplitBar.Segment(fraction: session.classifiedAwakeHours / session.timeInBedHours, color: .appWarn),
                SplitBar.Segment(fraction: session.unclassifiedHours / session.timeInBedHours, color: .appRaised)
            ]
        }
        return [SplitBar.Segment(fraction: 1.0, color: .appRaised)]
    }

    private func clock(_ unix: Int) -> String {
        // UNIX timestamps are UTC instants; display them in the user's local
        // timezone rather than interpreting UTC minutes as wall-clock time.
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }

    private func splitValue(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(StrapTypography.body(15, weight: .medium))
                .foregroundStyle(Color.appFG)
            Text(label)
                .font(StrapTypography.body(10))
                .foregroundStyle(Color.appMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Sleep stages

    private var staging: SleepStaging? {
        heldEvaluationPending ? nil : session?.staging
    }

    private var demoStageMinutes: [SleepStage: Double] {
        [.deep: 75, .light: 190, .rem: 84, .wake: 67]
    }

    private var stagingPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            if demo {
                stageValues(demoStageMinutes)
            } else if heldEvaluationPending {
                EmptyState(title: "Current stages pending", detail: "A fresh evaluation of this saved sleep window needs more qualifying evidence. Previous validated stages are retained separately, not shown as new results.")
                if let prior = store.band.lastValidatedHeldWakeEvaluation {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Last validated before re-evaluation: \(prior.validated.displayAsleepDuration ?? "—") asleep, \(clock(prior.validated.startUnix))–\(clock(prior.validated.endUnix)). Historical result only.")
                        let old = prior.validated.staging
                        Text("Previous stage estimates: Light \(CoachFormat.duration(old.lightMinutes / 60)), Deep \(CoachFormat.duration(old.deepMinutes / 60)), REM \(CoachFormat.duration(old.remMinutes / 60)), Awake \(CoachFormat.duration(old.wakeMinutes / 60)).")
                    }
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appMuted)
                    .padding(.top, 8)
                }
            } else if let staging, !staging.segments.isEmpty {
                if session?.isEdited == true {
                    Hint("Recalculated from retained sensor data for your edited bed/wake times.")
                }
                stageValues(stagingMinutes(staging))
                if let reason = staging.reason {
                    Hint("Partial stages only. \(reason). Missing intervals remain unclassified; the full-night sleep score is withheld.")
                }
            } else if let staging, let reason = staging.reason {
                EmptyState(title: "Stages unavailable", detail: reason + ". Missing data is not assigned a sleep stage.")
            } else if let summary = store.band.summary, !summary.sleepPeriods.isEmpty {
                EmptyState(
                    title: "not staged yet",
                    detail: store.band.isAnalyzingHistory ? "Recalculating retained sensor data…" : "No retained sensor data is available for this window."
                )
            } else {
                EmptyState(
                    title: "needs an overnight capture",
                    detail: "Stages appear once a capture covers a detected sleep window long enough to score."
                )
            }
        }
    }

    private func clearExportLinks() {
        sleepExportRequest?.invalidate()
        sleepExport = nil
        sleepExportSession = nil
        recoveryExportURL = nil
        sleepExportError = nil
    }

    private func exportCoverageLine(_ title: String, _ interval: SleepDiagnostics.IntervalCoverage,
                                    formatter: DateFormatter) -> String {
        func time(_ unix: Int) -> String {
            guard UInt32(exactly: unix) != nil else { return "Unix \(unix)" }
            let formatted = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
            return formatted.isEmpty ? "Unix \(unix)" : formatted
        }
        let range = "\(time(interval.startUnix)) to before \(time(interval.endExclusiveUnix))"
        let count: String
        if let slots = interval.intervalSeconds, let missing = interval.secondsWithoutRetainedRows {
            count = "\(interval.observedTimestampSeconds)/\(slots) timestamp seconds have retained rows; \(missing) without."
        } else {
            count = "\(interval.observedTimestampSeconds) timestamp seconds have retained rows; interval count unavailable."
        }
        let observed: String
        if let first = interval.firstObservedUnix, let last = interval.lastObservedUnix {
            observed = "First/last observed: \(time(first)) / \(time(last))."
        } else {
            observed = "No retained rows in this interval."
        }
        return "\(title): \(range). \(count) \(observed)"
    }

    private func sleepExportCoverageReport(_ coverage: SleepDiagnostics.Coverage) -> some View {
        let zone = coverage.recordedTimezoneIdentifier.flatMap { TimeZone(identifier: $0) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        let displayZone = zone ?? TimeZone(secondsFromGMT: 0) ?? .current
        formatter.timeZone = displayZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let pre = coverage.pre.intervalSeconds.map { String($0) } ?? "unavailable"
        let post = coverage.post.intervalSeconds.map { String($0) } ?? "unavailable"
        return VStack(alignment: .leading, spacing: 4) {
            Hint("CSV row coverage at export; times in \(displayZone.identifier). Recorded session timezone: \(coverage.recordedTimezoneIdentifier ?? "unavailable").")
            Hint("Requested pre/post: \(coverage.requestedPreSeconds) / \(coverage.requestedPostSeconds) s. Admitted pre/post: \(pre) / \(post) s. Earlier or later records outside these bounds are not included.")
            Hint(exportCoverageLine("Before saved sleep", coverage.pre, formatter: formatter))
            Hint(exportCoverageLine("Saved sleep", coverage.saved, formatter: formatter))
            Hint(exportCoverageLine("After saved wake", coverage.post, formatter: formatter))
            Hint("Counts are distinct integer timestamp seconds with a retained row, not valid sensor coverage or proof of missing band data. Hardware source is unverified in this retained projection. Context outside the saved window has no stage labels. Share only when you choose.")
        }
        .accessibilityIdentifier("sleep.diagnostics.csvCoverage")
    }

    private var diagnosticDisclosures: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let staging, !staging.segments.isEmpty, let session {
                DisclosureGroup("About estimated stages") {
                    Hint("Window \(clock(session.startUnix))–\(clock(session.endUnix)). \(staging.epochs) estimated epochs; \(Int((staging.hrCoverage * 100).rounded()))% valid HR seconds. Blank intervals are unclassified. An approximation, not PSG-validated or WHOOP's staging.")
                }
                .font(StrapTypography.body(11))
                .tint(Color.appMuted)
            }

            if !demo, session != nil {
                Button {
                    guard !preparingSleepExport, let requestedSession = store.band.latestSleepSession else { return }
                    let request = SleepDiagnostics.PresentationRequest(id: UUID())
                    sleepExportRequest = request
                    preparingSleepExport = true
                    sleepExport = nil
                    sleepExportSession = nil
                    sleepExportError = nil
                    Task { @MainActor in
                        defer {
                            if sleepExportRequest?.id == request.id {
                                sleepExportRequest = nil
                                preparingSleepExport = false
                            }
                        }
                        do {
                            let exported = try await store.band.exportSleepDiagnosticsWithCoverage(expectedSession: requestedSession)
                            guard request.permitsPublication(current: sleepExportRequest,
                                requestedSession: requestedSession, selectedSession: store.band.latestSleepSession,
                                cancelled: Task.isCancelled) else { return }
                            sleepExportSession = requestedSession
                            sleepExport = exported
                        } catch {
                            guard request.permitsPublication(current: sleepExportRequest,
                                requestedSession: requestedSession, selectedSession: store.band.latestSleepSession,
                                cancelled: Task.isCancelled) else { return }
                            sleepExportError = error.localizedDescription
                        }
                    }
                } label: {
                    Label(preparingSleepExport ? "Preparing sleep export…" : "Export sleep + wake context",
                          systemImage: "square.and.arrow.up")
                }
                .disabled(preparingSleepExport || store.band.isAnalyzingHistory)
                .padding(.top, 4)
                if let sleepExport, let sleepExportSession, let session, sleepExportSession == session {
                    ShareLink("Share sleep CSV", item: sleepExport.url)
                        .padding(.top, 6)
                    sleepExportCoverageReport(sleepExport.coverage)
                }
                Button {
                    guard !preparingSleepExport else { return }
                    preparingSleepExport = true
                    sleepExportError = nil
                    recoveryExportURL = nil
                    let requestedSession = store.band.latestSleepSession
                    Task {
                        defer { preparingSleepExport = false }
                        do {
                            let url = try await store.band.exportRecoveryDiagnostics(
                                upcomingSleepPlan: store.sleepPlan(nextWake: WakeAlarm.nextWakeDate()))
                            guard store.band.latestSleepSession == requestedSession else { return }
                            recoveryExportURL = url
                        } catch {
                            guard store.band.latestSleepSession == requestedSession else { return }
                            sleepExportError = error.localizedDescription
                        }
                    }
                } label: {
                    Label("Export Recovery diagnostics", systemImage: "square.and.arrow.up")
                }
                .disabled(preparingSleepExport || store.band.isAnalyzingHistory)
                if let recoveryExportURL {
                    ShareLink("Share Recovery JSON", item: recoveryExportURL)
                    Hint("Contains personal sleep and Recovery data. It stays on this device until you choose to share it.")
                }
                if let sleepExportError { Hint(sleepExportError) }
            }

            DisclosureGroup("Sleep details") {
                SplitBar(segments: lastNightSegments)
                    .padding(.bottom, 8)

                HStack(spacing: 8) {
                    splitValue(demo ? "5:49" : asleepHours.map(CoachFormat.duration) ?? "—", label: "asleep")
                    splitValue(demo ? "1:07" : awakeHours.map(CoachFormat.duration) ?? "—", label: "awake")
                }
                .padding(.bottom, 10)
                if !demo, let session {
                    HStack {
                        Text("Time in bed \(CoachFormat.duration(session.timeInBedHours))")
                        Spacer()
                        if heldEvaluationPending {
                            Text("Current stages unclassified")
                        } else if session.unclassifiedHours >= 30.0 / 3600 {
                            Text("Unknown \(CoachFormat.duration(session.unclassifiedHours))")
                        }
                    }
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
                    .padding(.bottom, 8)
                    if let reason = session.durationReason { Hint(reason + " Missing time is not awake time.") }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Movement bouts")
                            .font(StrapTypography.body(12, weight: .medium))
                            .foregroundStyle(Color.appFG)
                        Text("not verified awakenings")
                            .font(StrapTypography.body(10.5))
                            .foregroundStyle(Color.appMuted)
                    }
                    Spacer()
                    Text(demo ? "\(SampleData.wakeEvents)" : wakeEventText)
                        .font(StrapTypography.metric(22, weight: .bold))
                        .foregroundStyle(Color.appFG)
                }
            }
            .font(StrapTypography.body(12, weight: .medium))
            .tint(Color.appMuted)
        }
    }

    private func stagingMinutes(_ staging: SleepStaging) -> [SleepStage: Double] {
        [
            .deep: staging.deepMinutes,
            .light: staging.lightMinutes,
            .rem: staging.remMinutes,
            .wake: staging.wakeMinutes
        ]
    }

    private func stageValues(_ minutes: [SleepStage: Double]) -> some View {
        let total = max(1.0, session.map { $0.timeInBedHours * 60 } ?? minutes.values.reduce(0, +))
        let displayed = SleepStageDisplay.rounded(stageMinutes: minutes, windowMinutes: total)
        return VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("STAGE DISTRIBUTION")
                    .font(StrapTypography.body(10, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("TIME IN BED")
                        .font(StrapTypography.body(10, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(Color.appMuted)
                    Text(displayed.duration(displayed.window))
                        .font(StrapTypography.metric(16, weight: .bold))
                }
                .accessibilityElement(children: .combine)
            }
            ForEach([SleepStage.wake, .light, .deep, .rem]) { stage in
                stageRow(stage == .deep ? "SWS (DEEP)" : stage.title.uppercased(), color: stage.color,
                         minutes: displayed.duration(displayed.stages[stage] ?? 0), fraction: (minutes[stage] ?? 0) / total,
                         icon: stage.icon)
                    .accessibilityIdentifier("sleep.stage." + stage.rawValue)
            }
            if let session, !session.isComplete, displayed.unclassified > 0 {
                stageRow("Unclassified", color: .appSleepUnclassified,
                         minutes: displayed.duration(displayed.unclassified), fraction: session.unclassifiedHours * 60 / total,
                         unclassified: true)
            }
            Divider().overlay(Color.appLine)
            HStack(alignment: .center, spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(LinearGradient(colors: [.appSleepDeep, .appSleepREM],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                Text("RESTORATIVE SLEEP")
                    .font(StrapTypography.body(12, weight: .bold))
                    .tracking(0.5)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(displayed.duration(displayed.restorative))
                    .font(StrapTypography.metric(19, weight: .bold))
                    .fixedSize()
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Classified deep and REM sleep combined")
            .accessibilityIdentifier("sleep.restorative")
        }
    }

    private func stageRow(_ title: String, color: Color, minutes: String, fraction: Double,
                          icon: String? = nil, unclassified: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(color)
                        .frame(width: AppLayout.sleepStageBadgeDiameter, height: AppLayout.sleepStageBadgeDiameter)
                        .background(color.opacity(0.10), in: Circle())
                        .overlay(Circle().strokeBorder(color, lineWidth: 1.5))
                        .accessibilityHidden(true)
                }
                Text(title.uppercased())
                    .font(StrapTypography.body(12, weight: .bold))
                    .tracking(0.5)
                    .fixedSize(horizontal: false, vertical: true)
                Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                    .font(StrapTypography.metric(11, weight: .medium))
                    .foregroundStyle(color)
                    .fixedSize()
                Spacer(minLength: 4)
                Text(minutes)
                    .font(StrapTypography.metric(19, weight: .bold))
                    .fixedSize()
            }
            SleepStageDistributionBar(fraction: fraction, color: color, hatched: unclassified,
                                      stripedTrack: !unclassified)
                .frame(height: AppLayout.sleepDistributionTrackHeight)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Percentage of recorded time in bed")
    }

    // MARK: Hours vs. needed

    private func needPanel(typical: Double?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("HOURS VS. NEEDED")
                    .font(StrapTypography.body(11, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Color.appFG)
                Spacer()
                Button {
                    showNeedInfo = true
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.appMuted)
                }
                .accessibilityLabel("About hours vs needed")
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(percentText(demo ? Double(SampleData.hoursVsNeeded) : reconciledHoursVsNeededPct))
                        .font(StrapTypography.metric(34, weight: .bold))
                        .foregroundStyle(Color.appFG)
                    if let pct = (demo ? Double(SampleData.hoursVsNeeded) : reconciledHoursVsNeededPct),
                       let typical {
                        Image(systemName: "triangle.fill")
                            .font(.system(size: 9))
                            .rotationEffect(pct >= typical ? .zero : .degrees(180))
                            .foregroundStyle(pct >= typical ? Color.appGood : Color.appWarn)
                    }
                }
                if let typical {
                    Text(String(format: "%.0f%% typical (recorded nights)", typical))
                        .font(StrapTypography.metric(13, weight: .medium))
                        .foregroundStyle(Color.appMuted)
                } else {
                    Text("Personal typical unavailable")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
            }

            VStack(spacing: 6) {
                HStack {
                    Text("HOURS OF SLEEP")
                        .font(StrapTypography.body(10, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(Color.appFG)
                    Spacer()
                    Text(demo ? SampleData.sleepHours : asleepHours.map(CoachFormat.duration) ?? "—")
                        .font(StrapTypography.metric(15, weight: .bold))
                        .foregroundStyle(Color.appFG)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(hex: 0x22262E))
                        Capsule()
                            .fill(LinearGradient(
                                colors: [Color(hex: 0x4B7395), Color(hex: 0x8EBEE0)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ))
                            .frame(width: geo.size.width * CGFloat(hoursVsNeededFraction))
                    }
                }
                .frame(height: 14)
            }

            VStack(spacing: 6) {
                HStack {
                    Text("SLEEP NEEDED")
                        .font(StrapTypography.body(10, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(Color.appFG)
                    Spacer()
                    Text(demo ? SampleData.needTotal : analysis.map { CoachFormat.duration($0.needHours) } ?? "—")
                        .font(StrapTypography.metric(15, weight: .bold))
                        .foregroundStyle(Color.appFG)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(hex: 0x2A2E35))
                        let targetFraction = CGFloat(hoursVsNeededFraction)
                        let markerWidth: CGFloat = 8
                        let markerX = max(0, min(geo.size.width - markerWidth, geo.size.width * targetFraction - markerWidth / 2))
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(hex: 0x369BF6))
                            .frame(width: markerWidth, height: 14)
                            .offset(x: markerX)
                    }
                }
                .frame(height: 14)
            }

            DisclosureGroup("Sleep need breakdown") {
                VStack(spacing: 8) {
                    if let target = analysis?.sleepNeedBreakdown {
                        needKey("Baseline sleep target", color: .appRaised, value: CoachFormat.duration(target.baselineHours))
                        needKey("Debt applied to this night", color: Color(hex: 0xCCCCCC), value: CoachFormat.duration(target.appliedDebtHours))
                        needKey("Other adjustments", color: .appAccent, value: CoachFormat.duration(target.additionalHours))
                    } else if demo {
                        needKey("Baseline sleep target", color: .appRaised, value: SampleData.needBase)
                        needKey("Debt applied to this night", color: Color(hex: 0xCCCCCC), value: SampleData.needDebt)
                    } else {
                        Text("This stored report predates the sleep-need breakdown.")
                            .foregroundStyle(Color.appMuted)
                    }
                }
                .padding(12)
                .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                .padding(.top, 6)
            }
            .font(StrapTypography.body(11, weight: .medium))
            .tint(Color.appMuted)
        }
        .foregroundStyle(Color.appFG)
    }

    private func coachInsightCard(debt: Double?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "moon.stars.fill")
                    .foregroundStyle(Color.appSleep)
                    .frame(width: 28, height: 28)
                    .background(Color.appRaised, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(coachSummaryText(debt: debt))
                        .font(StrapTypography.body(12, weight: .medium))
                        .foregroundStyle(Color.appFG)
                        .lineLimit(coachExpanded ? nil : 2)
                }
                Spacer()
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { coachExpanded.toggle() }
                } label: {
                    Image(systemName: coachExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.appMuted)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(coachExpanded ? "Collapse sleep insight" : "Expand sleep insight")
            }
            if let debt, debt > 0.05 {
                Divider().overlay(Color.white.opacity(0.08))
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.appRaised)
                        .frame(width: 10, height: 10)
                    Text("Sleep Debt")
                        .font(StrapTypography.body(11, weight: .medium))
                        .foregroundStyle(Color.appMuted)
                    Spacer()
                    Text("+" + CoachFormat.duration(min(debt, SleepCoach.debtCapHours)))
                        .font(StrapTypography.metric(13, weight: .bold))
                        .foregroundStyle(Color.appFG)
                }
            }
        }
        .padding(14)
        .background(Color.adaptive(dark: 0x161A24, light: 0xFFFFFF), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1)
        )
        .padding(.top, 8)
    }

    private func needKey(_ title: String, color: Color, value: String) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 11, height: 11)
            Text(title).font(StrapTypography.body(12))
            Spacer()
            Text(value).font(StrapTypography.metric(13))
        }
    }

    private var hoursVsNeededFraction: Double {
        let pct = demo ? Double(SampleData.hoursVsNeeded) : reconciledHoursVsNeededPct
        return min(max((pct ?? 0) / 100.0, 0), 1)
    }

    private func needRow(_ title: String, demo: String, live: String) -> some View {
        HStack {
            Text(title).font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
            Spacer()
            Text(self.demo ? demo : live)
                .font(StrapTypography.body(13, weight: .medium)).foregroundStyle(Color.appFG)
        }
        .padding(.vertical, 7)
        .overlay(alignment: .top) { Rectangle().fill(Color.appLine).frame(height: 1) }
    }

    // MARK: Consistency detail

    private var liveNights: [NightSpan] {
        Array(store.band.recentNights.suffix(5))
    }

    private var liveBedWake: [(Double, Double)] {
        liveNights.map { span in
            let bed = SleepReport.minutesOfDay(span.startUnix)
            let bedOffset = Double((bed - 1080 + 1440) % 1440)
            let duration = Double(span.endUnix - span.startUnix) / 60.0
            return (bedOffset, bedOffset + duration)
        }
    }

    private var consistencyPanel: some View {
        Panel {
            detailHead("Sleep consistency", value: percentText(demo ? Double(SampleData.sleepConsistency) : analysis?.consistencyPct))
            if demo {
                BedWakeChart(
                    spans: Array(SampleData.weeklyBedWake.suffix(5)),
                    labels: Array(SampleData.weekDays.suffix(5)),
                    height: 185
                )
                Hint("Dashed lines mark the grid; a night counts when both bed and wake sit within ±60 min of your medians.")
            } else if liveBedWake.count >= 2 {
                ConsistencyBedWakeChart(
                    nights: liveNights,
                    calendar: .current
                )
                Hint("Each bar shows a recorded bedtime and wake time. Missing nights remain blank. STRAP's local ±60-minute median score is not WHOOP's proprietary consistency score.")
            } else {
                EmptyState(title: "Needs 2+ recorded nights",
                           detail: "Your median bedtime and wake time appear once two nights are stored.")
            }
        }
    }

    private func detailHead(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title.uppercased()).font(StrapTypography.body(11, weight: .bold)).tracking(0.8)
                Spacer()
                Button { showMetricInfo = true } label: {
                    Image(systemName: "info.circle").foregroundStyle(Color.appMuted)
                }.accessibilityLabel("About \(title)")
            }
            Text(value).font(StrapTypography.metric(24))
        }.foregroundStyle(Color.appFG).padding(.bottom, 12)
    }

    private var efficiencyPanel: some View {
        Panel {
            detailHead("Sleep efficiency", value: percentText(demo ? Double(SampleData.sleepEfficiency) : reconciledEfficiencyPct))
            HStack {
                Text("ASLEEP").font(StrapTypography.body(10, weight: .bold)).tracking(0.7)
                Spacer()
                Text(demo ? SampleData.sleepHours : asleepHours.map(CoachFormat.duration) ?? "—").font(StrapTypography.metric(16))
            }.padding(.bottom, 8)
            if let domain = nightDomain {
                SleepEfficiencyTimeline(domain: domain, segments: stageSegments)
                if let session, session.unclassifiedHours > 0 {
                    Hint("\(CoachFormat.duration(session.unclassifiedHours)) of time in bed is unclassified.")
                        .padding(.top, 8)
                }
            } else {
                EmptyState(title: "Needs an overnight capture", detail: "Recorded asleep and awake intervals appear here.")
            }
            HStack {
                Text("AWAKE").font(StrapTypography.body(10, weight: .bold)).tracking(0.7)
                Spacer()
                Text(demo ? "1:07" : awakeHours.map(CoachFormat.duration) ?? "—").font(StrapTypography.metric(16))
            }.padding(.top, 8)
            Divider().overlay(Color.appLine).padding(.vertical, 20)
            HStack {
                Text("MOVEMENT BOUTS").font(StrapTypography.body(11, weight: .bold)).tracking(0.7)
                Spacer()
                Text(demo ? String(SampleData.wakeEvents) : wakeEventText).font(StrapTypography.metric(16))
            }
        }.foregroundStyle(Color.appFG)
    }

    // MARK: Sleep stress detail

    private var stressDetailPanel: some View {
        Panel {
            detailHead("Sleep stress", value: percentText(demo ? Double(SampleData.highSleepStress) : analysis?.stress.highPct))
            if demo {
                LineChart(
                    values: SampleData.sleepStressSeries,
                    color: .appGood,
                    minY: 0, maxY: 3,
                    height: 200,
                    yLabels: ["3.0", "2.0", "1.0", "0.0"],
                    xLabels: ["1:28 AM", "8:22 AM"]
                )
                .padding(.bottom, 8)
                stressDistribution(high: 0, medium: 5, low: 95)
            } else if let stress = analysis?.stress, let low = stress.lowPct {
                stressDistribution(high: stress.highPct ?? 0, medium: stress.mediumPct ?? 0, low: low)
                Hint("\(stress.windows) five-minute sleep windows scored against your own sleep baseline. A timestamped overnight stress curve is not retained.")
            } else {
                EmptyState(
                    title: "Needs 7 sleep nights of baseline",
                    detail: analysis?.stress.reason
                        ?? "Each 5-minute window's lnRMSSD is scored against your own sleep norm — never the awake one."
                )
            }
        }
    }

    private func stressDistribution(high: Double, medium: Double, low: Double) -> some View {
        VStack(spacing: 22) {
            stressDistributionRow("HIGH", percent: high, color: .appWarn)
            stressDistributionRow("MEDIUM", percent: medium, color: .appGood)
            stressDistributionRow("LOW", percent: low, color: Color(hex: 0x65ADE0))
        }.padding(.top, 20)
    }

    private func stressDistributionRow(_ title: String, percent: Double, color: Color) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(StrapTypography.body(11, weight: .bold)).tracking(0.7)
                Text(percentText(percent)).font(StrapTypography.metric(11)).foregroundStyle(color)
                Spacer()
            }
            SleepStageDistributionBar(fraction: percent / 100, color: color).frame(height: 15)
        }.foregroundStyle(Color.appFG)
    }

    private var highSleepStressText: String {
        guard let high = analysis?.stress.highPct else { return "—" }
        return String(format: "%.0f%% high", high)
    }

    private func percentText(_ value: Double?) -> String {
        value.map { String(format: "%.0f%%", $0) } ?? "—"
    }

    private func stressSegments(_ stress: StressSplit) -> [SplitBar.Segment] {
        [
            SplitBar.Segment(fraction: (stress.highPct ?? 0) / 100.0, color: .appHigh),
            SplitBar.Segment(fraction: (stress.mediumPct ?? 0) / 100.0, color: .appWarn),
            SplitBar.Segment(fraction: (stress.lowPct ?? 0) / 100.0, color: .appGood)
        ]
    }

    private func stressSplit(_ value: String, _ label: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(StrapTypography.body(15, weight: .medium)).foregroundStyle(color)
            Text(label).font(StrapTypography.body(10)).foregroundStyle(Color.appMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Sleep history

    private enum SleepHistoryRange: Int, CaseIterable, Identifiable {
        case week = 7, month = 30, quarter = 90
        var id: Int { rawValue }
    }

    private struct HistoryReading {
        var sleep: Double? = nil
        var need: Double? = nil
        var performance: Double? = nil
        var efficiency: Double? = nil
        var consistency: Double? = nil
        var deep: Double? = nil
        var rem: Double? = nil
        var bedWake: (Double, Double)? = nil
        var debtMinutes: Double? = nil
    }

    private func historyPanel(recorded: [RecordedNight]) -> some View {
        let calendar = Calendar.current
        let imported = demo ? [:] : store.whoopImportedDays
        let sessions = demo ? [] : store.band.summary?.sleepSessions ?? []
        let heldPendingIDs = store.band.summary?.provisionalHeldWakeSessionIDs ?? []
        let dayMetrics = demo ? [] : store.historyDays
        let pendingLocalDays = Set(dayMetrics.filter { $0.state == "sleep_pending" }.map(\.dateKey))
        let recordedByDay = Dictionary(recorded.map { ($0.dateKey, $0) }, uniquingKeysWith: { first, _ in first })
        let performance = Dictionary(dayMetrics.map { ($0.dateKey, $0.sleepPerformancePct) }, uniquingKeysWith: { first, _ in first })
        var sessionByDay = Dictionary(sessions.map { session in
            (JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(session.endUnix)), calendar: calendar), session)
        }, uniquingKeysWith: { first, second in first.timeInBedHours < second.timeInBedHours ? second : first })
        if let summary = store.band.summary, !heldPendingIDs.isEmpty {
            // The same actual primary and exclusive-wake aliases as the pending
            // projection, rather than a longest-window fallback that could hide
            // an unrelated qualified same-day record or a midnight boundary.
            sessionByDay = sessionByDay.filter { !heldPendingIDs.contains($0.value.lifecycleID) }
            sessionByDay.merge(summary.heldEvaluationAffectedDayPrimaries(calendar: calendar)) { _, primary in primary }
        }
        let keys = Set(recordedByDay.keys).union(sessionByDay.keys).union(imported.keys)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let oldest = keys.min().flatMap { formatter.date(from: $0) }
        let latest = demo ? Date(timeIntervalSince1970: Double(Self.sampleNight.endUnix)) :
            keys.max().flatMap { formatter.date(from: $0) } ?? Date()
        let count = historyRange.rawValue
        let end = calendar.startOfDay(for: latest)
        let dates = ((1 - count)...0).compactMap {
            calendar.date(byAdding: .day, value: $0 + historyOffset * count, to: end)
        }
        let canGoBack = dates.first.map { first in oldest.map { $0 < first } ?? false } ?? false
        let readings = demo ? sampleHistory(dates: dates) : historyReadings(
            dates: dates, calendar: calendar, recordedByDay: recordedByDay, performance: performance,
            sessionByDay: sessionByDay, complete: sessions.filter { $0.isComplete && !heldPendingIDs.contains($0.lifecycleID) },
            imported: imported, heldPendingIDs: heldPendingIDs, pendingLocalDays: pendingLocalDays)
        let debt = readings.map(\.debtMinutes)
        let needMax = max(12, readings.compactMap(\.need).max() ?? 0, readings.compactMap(\.sleep).max() ?? 0)
        let restorativeMax = max(6, readings.compactMap { value -> Double? in
            guard let deep = value.deep, let rem = value.rem else { return nil }
            return deep + rem
        }.max() ?? 0)
        let bedtimeMax = max(960, readings.compactMap { $0.bedWake?.1 }.max() ?? 0)

        return LazyVStack(alignment: .leading, spacing: 0) {
            Text("Sleep history")
                .font(StrapTypography.body(20, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.vertical, 12)
            if demo || !keys.isEmpty {
                Picker("History range", selection: $historyRange) {
                    ForEach(SleepHistoryRange.allCases) { range in
                        Text("\(range.rawValue) days").tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("sleep.history.range")
                .onChange(of: historyRange) { _, _ in historyOffset = 0 }
                HStack {
                    Button("Previous period", systemImage: "chevron.left") { historyOffset -= 1 }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(!canGoBack)
                    Spacer()
                    if let first = dates.first, let last = dates.last {
                        Text("\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day()))")
                            .font(StrapTypography.body(13, weight: .semibold))
                    }
                    Spacer()
                    Button("Next period", systemImage: "chevron.right") { historyOffset += 1 }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(historyOffset == 0)
                }
                if !imported.isEmpty {
                    Hint("Imported values fill dates without a local sleep record.")
                }
                historyCard("Sleep performance") {
                    SleepTrendChart(dates: dates, values: readings.map(\.performance))
                }
                historyCard("Hours of sleep and sleep need") {
                    ChartLegend(items: [("ASLEEP", .appSleep), ("SLEEP NEED", .appGood)])
                    SleepTrendChart(dates: dates, values: readings.map(\.sleep), secondary: readings.map(\.need),
                                    style: .line, maximum: needMax, format: CoachFormat.duration)
                }
                historyCard("Hours vs. needed") {
                    SleepTrendChart(dates: dates, values: readings.map { reading in
                        guard let sleep = reading.sleep, let need = reading.need, need > 0 else { return nil }
                        return min(100, sleep / need * 100)
                    })
                }
                historyCard("Restorative sleep") {
                    ChartLegend(items: [("REM", SleepStage.rem.color), ("DEEP", SleepStage.deep.color)])
                    SleepTrendChart(dates: dates, values: readings.map(\.rem), secondary: readings.map(\.deep),
                                    style: .stacked, maximum: restorativeMax, color: SleepStage.rem.color,
                                    secondaryColor: SleepStage.deep.color, format: CoachFormat.duration)
                }
                historyCard("Sleep consistency") {
                    SleepTrendChart(dates: dates, values: readings.map(\.consistency))
                }
                historyCard("Time in bed") {
                    SleepTrendChart(dates: dates, values: readings.map { $0.bedWake?.0 },
                                    secondary: readings.map { $0.bedWake?.1 }, style: .range,
                                    maximum: bedtimeMax, format: bedClock)
                }
                historyCard("Sleep efficiency") {
                    SleepTrendChart(dates: dates, values: readings.map(\.efficiency), style: .line)
                }
                historyCard("Sleep debt") {
                    SleepTrendChart(dates: dates, values: debt, maximum: max(180, (debt.compactMap { $0 }.max() ?? 0) * 1.2),
                                    format: { CoachFormat.duration($0 / 60) })
                }
                historyCard("Sleep stress") {
                    EmptyState(title: "Nightly stress history unavailable", detail: "The latest night's stress split appears in Sleep stress.")
                }
            } else {
                Panel {
                    EmptyState(title: "No sleep history", detail: "Trends appear when sleep records are available.")
                }
            }
        }
        .foregroundStyle(Color.appFG)
    }

    private func historyCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        Panel(gradient: .dashboardCard) {
            CardHead(title: title)
            content()
        }
    }

    private func historyReadings(dates: [Date], calendar: Calendar, recordedByDay: [String: RecordedNight],
                                 performance: [String: Double?], sessionByDay: [String: SleepSession],
                                 complete: [SleepSession], imported: [String: WhoopImportedDay],
                                 heldPendingIDs: Set<String>, pendingLocalDays: Set<String>) -> [HistoryReading] {
        var consistencyEnd = 0
        return dates.map { date in
            let key = JournalStore.dayKey(for: date, calendar: calendar)
            let night = recordedByDay[key]
            let preceding = (1...SleepCoach.debtWindowNights).compactMap { offset -> RecordedNight? in
                guard let day = calendar.date(byAdding: .day, value: -offset, to: date) else { return nil }
                return recordedByDay[JournalStore.dayKey(for: day, calendar: calendar)]
            }
            let need = night.map {
                SleepCoach.scoredNightNeed(baseNeedHours: $0.neededHours, priorNights: preceding,
                                           wakeDate: date, calendar: calendar).totalHours
            }
            let debt = night.flatMap {
                SleepCoach.sleepDebt(nights: Array(preceding.prefix(SleepCoach.debtWindowNights - 1)) + [$0])
            }
            var reading = HistoryReading(sleep: night?.actualHours, need: need,
                                         performance: performance[key] ?? nil, debtMinutes: debt.map { $0 * 60 })
            if let session = sessionByDay[key] {
                if heldPendingIDs.contains(session.lifecycleID) {
                    return HistoryReading(sleep: nil, need: nil, performance: nil, debtMinutes: nil)
                }
                // The store orders sessions by their exclusive wake timestamp.
                let cutoff = Int(date.addingTimeInterval(86400).timeIntervalSince1970)
                while consistencyEnd < complete.count && complete[consistencyEnd].endUnix < cutoff {
                    consistencyEnd += 1
                }
                let spans = complete[max(0, consistencyEnd - 7)..<consistencyEnd].map {
                    NightSpan(startUnix: $0.startUnix, endUnix: $0.endUnix)
                }
                reading.consistency = SleepReport.consistency(nights: spans).pct
                reading.efficiency = session.efficiencyPct
                if session.isComplete {
                    reading.deep = session.staging.deepMinutes / 60
                    reading.rem = session.staging.remMinutes / 60
                }
                let bed = Double((SleepReport.minutesOfDay(session.startUnix) - 1080 + 1440) % 1440)
                reading.bedWake = (bed, bed + session.timeInBedHours * 60)
            } else if !pendingLocalDays.contains(key), let record = imported[key] {
                reading.consistency = record.consistency
                reading.efficiency = record.efficiency
                reading.deep = record.deepMinutes.map { $0 / 60 }
                reading.rem = record.remMinutes.map { $0 / 60 }
                if let onset = record.onsetClockMinutes, let duration = record.timeInBedMinutes {
                    let bed = (onset - 1080 + 1440).truncatingRemainder(dividingBy: 1440)
                    reading.bedWake = (bed, bed + duration)
                }
            }
            return reading
        }
    }

    private func sampleHistory(dates: [Date]) -> [HistoryReading] {
        let deep = [1.55, 1.77, 1.75, 1.52, 1.67, 1.63, 1.25]
        let rem = [1.25, 1.30, 1.38, 1.15, 1.33, 1.40, 1.40]
        return dates.indices.map { offset in
            let index = offset - (dates.count - SampleData.weeklyHoursSleep.count)
            guard SampleData.weeklyHoursSleep.indices.contains(index) else { return HistoryReading() }
            let span = SampleData.weeklyBedWake[index]
            return HistoryReading(sleep: SampleData.weeklyHoursSleep[index], need: SampleData.weeklyHoursNeeded[index],
                                  performance: SampleData.weeklySleepPerformance[index], efficiency: SampleData.weeklyEfficiency[index],
                                  consistency: SampleData.weeklyConsistency[index], deep: deep[index], rem: rem[index],
                                  bedWake: (span.0 + 180, span.1 + 180), debtMinutes: SampleData.weeklyDebtMinutes[index])
        }
    }

    private func bedClock(_ minutes: Double) -> String {
        let shifted = (Int(minutes) + 1080) % 1440
        return CoachFormat.localClock(shifted)
    }

    private var coachButton: some View {
        NavigationLink(value: Route.sleepCoach) {
            Text("OPEN SLEEP COACH ›")
                .font(StrapTypography.body(11, weight: .medium))
                .tracking(0.6)
                .foregroundStyle(Color.appFG)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.appRaised))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct SleepStageDistributionBar: View {
    let fraction: Double
    let color: Color
    var hatched = false
    var stripedTrack = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                if stripedTrack {
                    SleepHatchedTrack()
                } else {
                    RoundedRectangle(cornerRadius: 4).fill(Color.appRaised)
                }
                let width = geometry.size.width * min(1, max(0, fraction))
                if hatched {
                    SleepHatchedTrack().frame(width: width)
                } else {
                    RoundedRectangle(cornerRadius: 4).fill(color).frame(width: width)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .accessibilityHidden(true)
    }
}


/// Sleep consistency chart: fixed calendar positions preserve gaps between nights.
/// This is an independent visualization of recorded bounds, not WHOOP artwork.
private struct ConsistencyBedWakeChart: View {
    let nights: [NightSpan]
    let calendar: Calendar

    private var days: [Date] {
        guard let latest = nights.map({ Date(timeIntervalSince1970: Double($0.endUnix)) }).max() else { return [] }
        let last = calendar.startOfDay(for: latest)
        return (-4...0).compactMap { calendar.date(byAdding: .day, value: $0, to: last) }
    }

    private func matching(_ day: Date) -> NightSpan? {
        nights.filter { calendar.isDate(Date(timeIntervalSince1970: Double($0.endUnix)), inSameDayAs: day) }
            .max { ($0.endUnix - $0.startUnix) < ($1.endUnix - $1.startUnix) }
    }

    private func minutesFromEightPM(_ unix: Int) -> Double {
        let components = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: Double(unix)))
        let minute = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        return Double((minute - 1200 + 1440) % 1440)
    }

    private func timeLabel(_ unix: Int) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: Date(timeIntervalSince1970: Double(unix)))
    }

    var body: some View {
        GeometryReader { geo in
            let labelWidth: CGFloat = 43
            let plotWidth = max(1, geo.size.width - labelWidth)
            let plotHeight = max(1, geo.size.height - 30)
            let slot = plotWidth / 5
            let axisMinutes = 960.0 // 8 PM through noon
            ZStack(alignment: .topLeading) {
                ForEach(0..<5, id: \.self) { tick in
                    let y = plotHeight * CGFloat(tick) / 4
                    Path { path in
                        path.move(to: CGPoint(x: labelWidth, y: y))
                        path.addLine(to: CGPoint(x: geo.size.width, y: y))
                    }
                    .stroke(Color.appLine.opacity(0.8), lineWidth: 0.7)
                    Text(["8PM", "12AM", "4AM", "8AM", "12PM"][tick])
                        .font(StrapTypography.body(9))
                        .foregroundStyle(Color.appMuted)
                        .position(x: 20, y: y)
                }
                ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                    let x = labelWidth + slot * (CGFloat(index) + 0.5)
                    if let night = matching(day) {
                        let start = minutesFromEightPM(night.startUnix)
                        let duration = Double(night.endUnix - night.startUnix) / 60
                        let top = plotHeight * CGFloat(min(max(start / axisMinutes, 0), 1))
                        let bottom = plotHeight * CGFloat(min(max((start + duration) / axisMinutes, 0), 1))
                        let selected = index == 4
                        RoundedRectangle(cornerRadius: 3)
                            .fill(selected ? Color.appSleep : Color(hex: 0x777D81).opacity(0.8))
                            .frame(width: min(slot * 0.38, 26), height: max(2, bottom - top))
                            .position(x: x, y: (top + bottom) / 2)
                        if selected {
                            Text(timeLabel(night.startUnix))
                                .position(x: min(geo.size.width - 42, max(labelWidth + 42, x)), y: max(9, top - 12))
                            Text(timeLabel(night.endUnix))
                                .position(x: min(geo.size.width - 42, max(labelWidth + 42, x)), y: min(plotHeight - 8, bottom + 12))
                        }
                    }
                    Text(day.formatted(.dateTime.weekday(.abbreviated)))
                        .font(StrapTypography.body(10, weight: index == 4 ? .bold : .regular))
                        .foregroundStyle(index == 4 ? Color.appFG : Color.appMuted)
                        .position(x: x, y: geo.size.height - 10)
                }
            }
            .font(StrapTypography.body(10, weight: .bold))
            .foregroundStyle(Color.appSleep)
        }
        .frame(height: 260)
        .accessibilityLabel("Bedtime and wake time for five calendar days; blank days have no recorded sleep")
    }
}

/// Reusable in a recorded sleep or activity detail. This read-only evidence
/// never replaces measured biometrics, stages, or scores. The request key
/// prevents a completed read for a prior window from rendering on a new one.
struct RecordedSensorWindowPanel: View {
    @ObservedObject var band: BandLink
    let startUnix: Int
    let endUnix: Int

    private struct Request: Equatable {
        let start: Int
        let end: Int
        let generation: UInt64
    }
    private struct Loaded {
        let request: Request
        let report: ArchivedSensorResearch.WindowReport
    }
    @State private var generation: UInt64 = 0
    @State private var loaded: Loaded?
    @State private var failed: Request?

    init(band: BandLink, startUnix: Int, endUnix: Int) {
        self.band = band
        self.startUnix = startUnix
        self.endUnix = endUnix
    }

    private var request: Request {
        Request(start: startUnix, end: endUnix, generation: generation)
    }

    var body: some View {
        let key = request
        Panel {
            SectionTitle("RECORDED SENSOR EVIDENCE")
            if let loaded, loaded.request == key {
                evidence(loaded.report)
            } else if failed == key {
                Hint("Recorded sensor evidence is unavailable for this window. Your saved metrics are unchanged.")
            } else {
                ProgressView()
                Hint("Reading committed sensor records for this window.")
            }
            Button("Refresh sensor evidence") { generation &+= 1 }
                .font(StrapTypography.body(12, weight: .medium))
        }
        .task(id: key) {
            do {
                let report = try await band.recordedSensorEvidence(startUnix: key.start, endUnix: key.end)
                guard !Task.isCancelled else { return }
                loaded = Loaded(request: key, report: report)
                failed = nil
            } catch {
                guard !Task.isCancelled else { return }
                failed = key
            }
        }
    }

    @ViewBuilder
    private func evidence(_ result: ArchivedSensorResearch.WindowReport) -> some View {
        let archive = result.archive
        if !archive.complete {
            Hint("Partial archive scan. Coverage and candidate summaries are withheld until a complete read.")
        } else if archive.scannedRecords == 0 {
            Hint("No supplemental historical packets indexed for this window yet. V18 remains in ordinary history.")
        } else {
            let revisions = Set(archive.captures.map(\.revision)).sorted()
            ForEach(revisions, id: \.self) { revision in
                let groups = archive.captures.filter { $0.revision == revision }
                let records = groups.reduce(0) { $0 + $1.records }
                let decoded = groups.reduce(0) { $0 + $1.decoded }
                let opaque = groups.reduce(0) { $0 + $1.opaqueRecords }
                let conflicts = groups.reduce(0) { $0 + $1.conflictingSeconds }
                VStack(alignment: .leading, spacing: 3) {
                    Text("V\(revision) · \(decoded) decoded / \(records) archived")
                        .font(StrapTypography.body(13, weight: .medium))
                        .foregroundStyle(Color.appFG)
                    if opaque > 0 || conflicts > 0 {
                        Hint("\(opaque) opaque records · \(conflicts) conflicting seconds")
                    }
                }
            }
            if let motion = result.motion {
                Hint("V21: \(motion.observedSeconds) complete paired-motion seconds out of \(result.endUnix - result.startUnix), from one capture source.")
                Hint("Acceleration variation: " + String(format: "%.4f g", motion.meanAccelerationVariationG)
                    + " · Mean angular speed: " + String(format: "%.2f°/s", motion.meanAngularSpeedDPS))
            }
            if archive.pulseCandidates > 0 || archive.respirationCandidates > 0 {
                Hint("Optical research windows accepted: \(archive.pulseCandidates) pulse · \(archive.respirationCandidates) respiration. These are not calibrated vital signs.")
            }
            Hint("Header-time packet counts may include repeated observations across captures. ECG and opaque revisions are retained separately. No score or sleep stage is changed.")
        }
    }
}
