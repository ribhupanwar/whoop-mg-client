import SwiftUI
import UniformTypeIdentifiers

/// Home — ports the approved mockup's structure and ordering.
/// Live mode: every unmeasured metric is "—"; waiting states say what is needed.
/// Demo mode: labelled sample values behind the persistent banner.
struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var activityTitleSize = 13.5
    @ScaledMetric(relativeTo: .caption) private var activityDetailSize = 10.5
    @ScaledMetric(relativeTo: .body) private var activityValueSize = 16.5
    @ScaledMetric(relativeTo: .body) private var activityTileWidth = 84.0
    @AppStorage(ProfileView.nameKey) private var profileName = ""
    let openPlan: () -> Void
    let openInsights: () -> Void
    let openMore: () -> Void

    private let sleepRingColor = Color.appSleep
    private let strainRingColor = Color.appStrain
    private let highRecoveryRingColor = Color.appRecoveryGreen

    @State private var appStreak = AppOpenStreak.stored().current
    @State private var compactScores = false
    @State private var scoreContentWidth: CGFloat = 388
    @State private var pullProgress: CGFloat = 0
    @State private var isPullRefreshing = false
    @State private var syncSuccessAt: Date?
    @State private var syncSuccessDismissal: Task<Void, Never>?
    @State private var lastPresentedSyncAt: Date?
    @State private var dayOffset = 0
    @State private var historicalScores: HomeDatedScores?
    @State private var showLogger = false
    @State private var nextWake = WakeAlarm.nextWakeDate()
    @State private var showLiveSession = false
    @State private var editingDetectedID: String?
    @State private var correctedKind: ActivityKind = .other
    @State private var correctedLabels: [String: String] = UserDefaults.standard.dictionary(forKey: "strap.detected.activity.labels.v1") as? [String: String] ?? [:]
    @State private var showDeviceSettings = false
    @State private var showDashboardCustomize = false
    @State private var showSleepEditor = false
    @State private var confirmHomeEndSleep = false
    @State private var confirmHomeSleepCorrection = false
    @State private var endSleepSessionID: String?
    @State private var sleepEditorSnapshot: SleepCorrectionStore.EditorSnapshot?
    @State private var correctedSleepStart = Date()
    @State private var correctedSleepEnd = Date()
    private var sleepCorrections: [String: [Int]] {
        UserDefaults.standard.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]] ?? [:]
    }

    private var demo: Bool { store.isPreview }

    private var homeFontScale: CGFloat {
        max(0.90, StrapDesign.Ring.referenceScale(contentWidth: scoreContentWidth))
    }

    private var previewsActiveRefresh: Bool {
        #if DEBUG
        return demo && ProcessInfo.processInfo.arguments.contains("--preview-home-refresh")
        #else
        return false
        #endif
    }

    private var syncIsActive: Bool {
        if previewsActiveRefresh { return true }
        guard !demo else { return false }
        return isPullRefreshing || HomeHistoryRefresh.isActive(
            status: store.band.status, stage: store.band.historySyncPresentation)
    }

    private var presentableSyncCompletion: Date? {
        store.band.historySyncPresentation == .complete ? store.band.lastHistorySyncAt : nil
    }

    private var isRefreshingVisible: Bool {
        previewsActiveRefresh || syncIsActive || pullProgress > 0.10
    }

    private var refreshIndicator: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || StrapMotion.capturingFixture || !syncIsActive)) { clock in
            let turn: Double = clock.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.0) / 1.0
            let angle: Double = syncIsActive
                ? (reduceMotion || StrapMotion.capturingFixture ? HomeRefreshConstants.arcGapStartAngleDegrees : turn * 360.0 + HomeRefreshConstants.arcGapStartAngleDegrees)
                : Double(pullProgress) * 90.0 + HomeRefreshConstants.arcGapStartAngleDegrees
            HomeRefreshGlyph(reveal: HomeRefreshReveal(active: syncIsActive, pullProgress: Double(pullProgress)),
                             angle: angle)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(syncIsActive ? "Syncing band history" : "Pull to sync")
        .accessibilityIdentifier("home.history.refresh")
    }

    var body: some View {
        homeSleepEditorPresentation
        .sheet(isPresented: $showLiveSession) {
            NavigationStack {
                GPSRunView()
                    .environmentObject(store)
            }
        }
        .fullScreenCover(isPresented: $showDeviceSettings) {
            NavigationStack {
                DeviceSettingsView()
            }
        }
        .sheet(isPresented: $showDashboardCustomize) {
            DashboardCustomizeSheet()
        }
        .alert("End Sleep?", isPresented: $confirmHomeEndSleep) {
            Button("Cancel", role: .cancel) { endSleepSessionID = nil }
            Button("End Sleep", role: .destructive) {
                let requestedID = endSleepSessionID
                endSleepSessionID = nil
                store.endSleepNow(expectedSessionID: requestedID)
            }
        } message: {
            Text("Finish the current sleep session. Later band history can refine its automatic wake time.")
        }
    }

    // Split the view builder at existing modifier boundaries so Xcode checks
    // each opaque view independently without changing layout or lifecycle.
    private var homeScrollContent: some View {
        Screen(canvas: .appHomeCanvas) {
            VStack(alignment: .leading, spacing: 0) {
                if dayOffset != 0 {
                    Text("Recorded scores and activities · Health, Stress and Day in Review show latest available data")
                        .font(StrapTypography.body(9))
                        .foregroundStyle(Color.appMuted)
                        .padding(.bottom, 5)
                        .accessibilityIdentifier("home.history.scope")
                }
                if let completedAt = syncSuccessAt,
                   store.band.historySyncPresentation == .complete {
                    syncSuccessBanner(completedAt: completedAt)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                ringTrio
                    .onScrollVisibilityChange(threshold: 0.05) { isVisible in
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                            compactScores = !isVisible
                        }
                    }
                HistorySyncCard()
                switch homeSleepPresentation {
                case .detected:
                    sleepDetectedCard
                case .wakePending:
                    provisionalSleepNotice
                case .onsetPending:
                    Text("Wake confirmed · Verifying sleep onset")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                        .accessibilityIdentifier("home.sleep.onsetPending")
                case .none:
                    EmptyView()
                }
                monitorDuo
                myDayOutlook
                if dayOffset == 0 { tonightCard }
                activitiesCard
                journalCard
                planCard
                dashboardSection
                CombinedLoadChart()
                discoverSection
            }
        }
    }

    private var homeLifecycleContent: some View {
        homeScrollContent
        .onChange(of: historicalScoreInput, initial: true) { _, input in
            historicalScores = input.map(HomeDatedScores.make)
        }
        .onAppear {
            UIRefreshControl.appearance().tintColor = .clear
            // An existing persisted completion is not a new sync success.
            lastPresentedSyncAt = store.band.lastHistorySyncAt
            AppOpenDayTracker.recordOpen()
            appStreak = AppOpenStreak.stored().current
            nextWake = WakeAlarm.nextWakeDate()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            AppOpenDayTracker.recordOpen()
            appStreak = AppOpenStreak.stored().current
            nextWake = WakeAlarm.nextWakeDate()
        }
        .task(id: nextWake) {
            guard let nextWake else { return }
            let delay = max(0, nextWake.timeIntervalSinceNow)
            do {
                try await Task.sleep(for: .seconds(delay))
                self.nextWake = WakeAlarm.nextWakeDate()
            } catch {
                return
            }
        }
        .safeAreaInset(edge: .top) {
            VStack(spacing: 0) {
                // The supplied collapsed reference retains profile, date and
                // device controls; compact scores occupy a separate second row.
                topBar.frame(height: 44)
                if compactScores {
                    compactRingRow.frame(height: 44)
                    // Allocate real layout space instead of drawing outside the
                    // sticky header's bounds. The refresh arc and every letter
                    // stroke remain visible during collapsed-header refresh.
                    if isRefreshingVisible {
                        refreshIndicator
                            .padding(.top, 8)
                            .padding(.bottom, 6)
                            .allowsHitTesting(false)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.88)))
                    }
                }
            }
            .padding(.horizontal, AppLayout.screenInset)
            .background {
                // Keep the sticky header opaque and continuous with the app canvas when compact.
                // When expanded, let the unified screen canvas show through continuously without an abrupt bar.
                if compactScores {
                    LinearGradient(
                        colors: [.appHomeStickyTop, .appHomeHeaderBottom],
                        startPoint: .top, endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
        }
    }

    private var homeRefreshContent: some View {
        homeLifecycleContent
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            let overscroll = -(geometry.contentOffset.y + geometry.contentInsets.top)
            return min(1, max(0, overscroll / 64))
        } action: { _, progress in
            pullProgress = progress
        }
        .refreshable {
            guard !demo,
                  HomeHistoryRefresh.canRequest(
                    status: store.band.status, stage: store.band.historySyncPresentation
                  ) else { return }
            isPullRefreshing = true
            defer { isPullRefreshing = false }

            if store.band.isConnected {
                store.band.readHistory()
            } else {
                store.connectBand()
            }

            let startTime = Date()
            var observedActive = false
            while Date().timeIntervalSince(startTime) < 35 {
                let stage = store.band.historySyncPresentation
                if stage == .failed {
                    break
                }
                let active = HomeHistoryRefresh.isActive(status: store.band.status, stage: stage)
                if active {
                    observedActive = true
                } else if observedActive || Date().timeIntervalSince(startTime) > 1.2 {
                    break
                }
                do {
                    try await Task.sleep(for: .milliseconds(120))
                } catch {
                    break
                }
            }
        }
        .onChange(of: presentableSyncCompletion) { _, completedAt in
            guard let completedAt, completedAt != lastPresentedSyncAt else { return }
            lastPresentedSyncAt = completedAt
            syncSuccessDismissal?.cancel()
            withAnimation(.easeInOut(duration: 0.25)) { syncSuccessAt = completedAt }
            syncSuccessDismissal = Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.25)) { syncSuccessAt = nil }
            }
        }
        .onChange(of: store.band.historySyncPresentation) { _, stage in
            switch stage {
            case .preparing, .receiving, .validating, .awaitingSleepEvidence, .failed:
                syncSuccessDismissal?.cancel()
                syncSuccessAt = nil
            case .idle, .saving, .analyzing, .complete:
                break
            }
        }
        .onDisappear {
            syncSuccessDismissal?.cancel()
            syncSuccessDismissal = nil
            syncSuccessAt = nil
        }
    }

    private var homeActivityPresentation: some View {
        homeRefreshContent
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showLogger) {
            ActivityLoggerView()
        }
        .sheet(isPresented: Binding(get: { editingDetectedID != nil }, set: { if !$0 { editingDetectedID = nil } })) {
            NavigationStack {
                Form {
                    Picker("Correct activity", selection: $correctedKind) {
                        ForEach(ActivityKind.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    Text("Only the activity label changes. Recorded HR, duration and steps stay untouched.")
                        .font(StrapTypography.body(11))
                }
                .navigationTitle("Edit activity")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editingDetectedID = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            if let id = editingDetectedID {
                                if let session = store.detectedActivities(on: selectedDayKey).first(where: { "band-\($0.startUnix)" == id }) {
                                    store.setUserCorrectedActivity(session, kind: correctedKind)
                                } else {
                                    var map = UserDefaults.standard.dictionary(forKey: AppStore.detectedLabelOverrideKey) as? [String: String] ?? [:]
                                    map[id] = correctedKind.rawValue
                                    UserDefaults.standard.set(map, forKey: AppStore.detectedLabelOverrideKey)
                                }
                                correctedLabels[id] = correctedKind.rawValue
                            }
                            editingDetectedID = nil
                        }
                    }
                }
            }
        }
    }

    private var homeSleepEditorPresentation: some View {
        homeActivityPresentation
        .sheet(isPresented: $showSleepEditor) {
            NavigationStack {
                Form {
                    DatePicker("Sleep started", selection: $correctedSleepStart)
                    DatePicker("Woke up", selection: $correctedSleepEnd)
                    Button {
                        correctedSleepEnd = Date()
                    } label: {
                        Label("Mark sleep ended now", systemImage: "moon.zzz")
                            .font(StrapTypography.body(14, weight: .bold))
                    }
                    if store.band.isAnalyzingHistory {
                        Text("Sleep history is updating. Your draft is still open.")
                    } else if !sleepEditorIsCurrent {
                        Text("Sleep times changed. Close and reopen the editor to review the current window.")
                    }
                    if let change = homeSleepCorrectionDescription {
                        Text(change)
                            .font(StrapTypography.body(12))
                            .foregroundStyle(Color.appMuted)
                        Text("Saving creates a manual correction. Later band history will not extend it automatically. Use Automatic Detection in Sleep Analysis to remove it.")
                            .font(StrapTypography.body(11))
                    }
                    Text("Bed and wake times are editable. Recovery uses estimated time asleep (excluding awake periods); HRV and RHR remain sensor-derived.")
                        .font(StrapTypography.body(11))
                }
                .navigationTitle("Edit sleep")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showSleepEditor = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            if homeSleepCorrectionDescription != nil {
                                confirmHomeSleepCorrection = true
                            } else {
                                saveHomeSleepCorrection()
                            }
                        }
                        .disabled(!sleepEditorIsCurrent || correctedSleepEnd <= correctedSleepStart
                            || correctedSleepEnd > Date()
                            || correctedSleepEnd.timeIntervalSince(correctedSleepStart) > 86400)
                    }
                }
                .alert("Save manual sleep times?", isPresented: $confirmHomeSleepCorrection) {
                    Button("Cancel", role: .cancel) {}
                    Button("Save manual times", role: .destructive) { saveHomeSleepCorrection() }
                } message: {
                    Text((homeSleepCorrectionDescription ?? "Review the selected times.") + "\n\nAutomatic extension will stop for this night. If you are still sleeping, cancel and let the band continue recording.")
                }
            }
        }
    }

    // MARK: Pull-to-refresh completion

    private func syncSuccessBanner(completedAt: Date) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "cloud")
                .font(.system(size: 18))
                .foregroundStyle(.white)
            Text("DATA CAUGHT UP")
                .font(StrapTypography.body(12, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(.white)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text("SYNCED TO")
                    .font(StrapTypography.body(11, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(.white)
                Text(completedAt, format: .dateTime.hour().minute())
                    .font(StrapTypography.metric(11, weight: .bold))
                    .foregroundStyle(Color.green)
            }
            Image(systemName: "checkmark")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Color.green)
        }
        .padding(.horizontal, 16)
        .frame(height: 62)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 12))
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
    }

    // MARK: Top bar

    private var topBar: some View {
        ZStack {
            HStack {
                HStack(spacing: 0) {
                    NavigationLink(value: Route.profile) {
                        ProfileAvatarView(size: 32)
                            .frame(minHeight: AppLayout.actionMinHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Profile")

                    NavigationLink(value: Route.dayStreak) {
                        HStack(spacing: 5) {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.orange)
                            Text(appStreak.formatted())
                                .font(StrapTypography.metric(13, weight: .bold))
                                .foregroundStyle(Color.appFG)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                        .background(Color.appRaised, in: RoundedRectangle(cornerRadius: 11))
                        .frame(minHeight: AppLayout.actionMinHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Day Streak")
                    .accessibilityValue("\(appStreak) days")
                }

                Spacer(minLength: 0)

                BandBatteryReading(band: store.band) { observedReading in
                    let charging = !demo && store.band.chargingPresentation == true
                    #if DEBUG
                    let sample = demo && StrapMotion.capturingFixture &&
                        ProcessInfo.processInfo.arguments.contains("--preview-home-connected-battery")
                    let fixtureTime = StrapPreviewClock.now(isPreview: demo)
                    let reading = sample ? BandBatteryPresentation(
                        percent: 65, currentLinkObservedAt: fixtureTime, cachedObservedAt: nil,
                        connected: true, now: fixtureTime
                    ) : observedReading
                    let connection: BandConnectionPresentation = sample ? .ready : store.band.connectionPresentation
                    #else
                    let reading = observedReading
                    let connection = store.band.connectionPresentation
                    #endif
                    Button {
                        showDeviceSettings = true
                    } label: {
                        HStack(spacing: 5) {
                            Text(reading.compactText)
                                .font(StrapTypography.metric(13, weight: .bold))
                                .lineLimit(1)
                            HomeBandStatusGlyph(battery: reading, connection: connection, charging: charging)
                        }
                        .foregroundStyle(Color.appMuted)
                        .padding(.trailing, 5)
                        .frame(minWidth: AppLayout.actionMinHeight, minHeight: AppLayout.actionMinHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.deviceSettings")
                    .accessibilityLabel("\(reading.accessibilityText), \(connection.title), device settings")
                    .accessibilityValue(charging ? "Charging" : "")
                }
            }

            homeDateControl
        }
    }

    private var homeDateControl: some View {
        HStack(spacing: 0) {
            Button {
                if dayOffset > -6 { dayOffset -= 1 }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: AppLayout.actionMinHeight, height: AppLayout.actionMinHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .disabled(dayOffset <= -6)
            .accessibilityLabel("Previous day")
            .accessibilityIdentifier("home.previousDay")
            .foregroundStyle(dayOffset <= -6 ? Color.appMuted.opacity(0.45) : Color.appFG)

            Text(dayLabel)
                .font(StrapTypography.body(11, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(Color.appFG)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .frame(width: 72, height: 28)
                .background(Color.appMuted.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("home.today")

            Button {
                if dayOffset < 0 { dayOffset += 1 }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: AppLayout.actionMinHeight, height: AppLayout.actionMinHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .disabled(dayOffset >= 0)
            .accessibilityLabel("Next day")
            .accessibilityIdentifier("home.nextDay")
            .foregroundStyle(dayOffset >= 0 ? Color.appMuted.opacity(0.45) : Color.appFG)
        }
        .background {
            RoundedRectangle(cornerRadius: 11)
                .fill(Color.appRaised)
                .frame(width: 132, height: 28)
                .allowsHitTesting(false)
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Home")
                .font(StrapTypography.body(28, weight: .bold))
                .foregroundStyle(Color.appFG)
            Text(subtitle)
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
        }
        .padding(.bottom, 12)
    }

    // MARK: Trio rings

    private var ringTrio: some View {
        VStack(spacing: 0) {
            if isRefreshingVisible && !compactScores {
                refreshIndicator
                    .padding(.bottom, HomeRefreshConstants.indicatorToTitleGap)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.88)))
            }
            Text("STRAP")
                .font(StrapTypography.body(16 * homeFontScale, weight: .medium))
                .tracking(2.2 * homeFontScale)
                .foregroundStyle(Color.appFG)
                .frame(maxWidth: .infinity)
                .padding(.bottom, HomeRefreshConstants.titleToRingsGap)
                .accessibilityLabel("STRAP")
            let diameter = StrapDesign.Ring.homeDiameter(contentWidth: scoreContentWidth)
            HStack(spacing: StrapDesign.Ring.referenceHomeColumnSpacing) {
                NavigationLink(value: sleepScoreRoute) {
                    trioItem(
                        label: "SLEEP",
                        text: demo && dayOffset == 0 ? "\(SampleData.sleepRingPercent)%" : sleepScoreText,
                        progress: demo && dayOffset == 0 ? Double(SampleData.sleepRingPercent) / 100 : sleepPercent.map { Double($0) / 100 },
                        color: sleepRingColor,
                        ringSize: diameter
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.score.sleep")

                NavigationLink(value: recoveryScoreRoute) {
                    trioItem(
                        label: "RECOVERY",
                        text: demo && dayOffset == 0 ? "\(SampleData.recoveryRingPercent)%" : percentText(recoveryScore.map { Int($0.rounded()) }),
                        progress: demo && dayOffset == 0 ? Double(SampleData.recoveryRingPercent) / 100 : recoveryScore.map { $0 / 100 },
                        color: (demo && dayOffset == 0 ? Double(SampleData.recoveryRingPercent) : recoveryScore).map { score in
                            score >= 67 ? highRecoveryRingColor : DetailMetric.recovery.color(score)
                        } ?? DetailMetric.recovery.color(nil),
                        ringSize: diameter
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.score.recovery")

                NavigationLink(value: strainScoreRoute) {
                    trioItem(
                        label: "STRAIN",
                        text: demo && dayOffset == 0 ? String(format: "%.1f", SampleData.strain) : strain.map { String(format: "%.1f", $0) } ?? "—",
                        progress: demo && dayOffset == 0 ? SampleData.strain / 21 : strain.map { $0 / 21 },
                        color: strainRingColor,
                        ringSize: diameter
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.score.strain")
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(minHeight: diameter + 24)
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            if width > 0 { scoreContentWidth = width }
        }
        .padding(.bottom, 18)
    }

    private func percentText(_ value: Int?) -> String {
        guard let value else { return "—" }
        return "\(value)%"
    }

    private var trioHint: String {
        if sleepPercent == nil && recoveryScore == nil && strain == nil {
            return "Sleep needs an overnight capture; recovery needs a 7-day baseline; strain needs a measured max HR and a full day of wear."
        }
        var parts: [String] = []
        if sleepPercent == nil { parts.append("sleep needs an overnight capture") }
        if recoveryScore == nil { parts.append(store.band.recovery.reason ?? "recovery needs a baseline") }
        if strain == nil { parts.append("strain needs recorded awake HR and a resting HR") }
        return parts.joined(separator: " · ")
    }

    private var sleepScoreText: String {
        guard let sleepPercent else { return "—" }
        let prefix = dayOffset == 0 && store.band.lastSleepAnalysis == nil ? "~" : ""
        return "\(prefix)\(sleepPercent)%"
    }

    private var sleepPercent: Int? {
        if dayOffset != 0 {
            if !demo, store.latestNightDisplay?.dateKey == selectedDayKey {
                return store.currentNightValue(.sleepPerformance, on: shiftedDate).map { Int($0.rounded()) }
            }
            return selectedHistoricalSleepPending ? nil : selectedHistoricalScores?.sleepPercent
        }
        guard let score = store.currentNightValue(.sleepPerformance) else { return nil }
        return Int(score.rounded())
    }

    private var recoveryScore: Double? {
        if dayOffset == 0 || (!demo && store.latestNightDisplay?.dateKey == selectedDayKey) {
            return store.currentNightValue(.recovery, on: shiftedDate)
        }
        return selectedHistoricalSleepPending ? nil : selectedHistoricalScores?.recovery
    }

    private var strain: Double? {
        if dayOffset != 0 { return selectedHistoricalScores?.strain }
        // Same date-scoped local source as Strain detail, trends and widget.
        return store.currentLocalStrain()
    }

    private func trioItem(label: String, text: String, progress: Double?, color: Color, ringSize: CGFloat) -> some View {
        VStack(spacing: 8) {
            RingView(progress: progress, color: color,
                     lineWidth: StrapDesign.Ring.referenceHomeStroke * StrapDesign.Ring.referenceScale(contentWidth: scoreContentWidth),
                     size: ringSize, centerText: text,
                     centerFont: StrapDesign.Ring.referenceHomeValueSize * StrapDesign.Ring.referenceScale(contentWidth: scoreContentWidth))
                .accessibilityHidden(true)
            HStack(spacing: 3) {
                Text(label)
                    .font(StrapTypography.body(StrapDesign.Ring.labelSize, weight: .bold))
                    .tracking(0.6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(Color.appFG)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label + ", " + (text == "—" ? "unavailable" : text))
        .accessibilityAddTraits(.isButton)
    }

    // MARK: Insight

    private var insightCard: some View {
        Panel(fill: .appCanvasCard) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(demo ? "Elevated HRV" : insightTitle)
                        .font(StrapTypography.body(14, weight: .medium))
                        .foregroundStyle(Color.appFG)
                    Text(demo
                         ? "Sample: your HRV is 6% above your usual, which signals strong recovery. A planned threshold run or heavy lift both fit today."
                         : insightBody)
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(StrapTypography.body(13))
                        .foregroundStyle(Color.appGood)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.appRaised))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1))
                    Text(demo ? "1" : "\(store.recordedDayCount)")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
            }
        }
    }

    private var insightTitle: String {
        if let score = store.currentNightValue(.recovery) {
            return "Recovery \(Int(score.rounded())) · \(store.band.recovery.band)"
        }
        if let summary = store.lastCapture {
            return "Capture stored · \(summary.sampleCount) s"
        }
        return "Waiting for first capture"
    }

    private var insightBody: String {
        if let reason = store.band.recovery.reason {
            return "\(reason). Each history capture adds its own days; baselines need a week of them."
        }
        if store.band.summary?.latestSleepPublicationPending == true { return "Waiting for band history to confirm sleep." }
        if store.band.isAnalyzingHistory || store.band.isReconcilingSleepUpgrade { return "Updating the saved sleep window and its metrics…" }
        if let session = store.band.latestSleepSession {
            if let hours = session.asleepHours {
                let pct = Int((min(1, hours / max(0.1, store.settings.sleepNeedHours)) * 100).rounded())
                return "Last night: \(CoachFormat.duration(hours)) estimated asleep, \(pct)% of base need. \(session.movementBouts) movement bouts (not verified awakenings)."
            }
            return "\(CoachFormat.duration(session.timeInBedHours)) in bed. Full sleep duration is unknown; missing data is not counted as awake or added to sleep debt."
        }
        if let summary = store.lastCapture {
            let hrv = summary.hrv.rmssdMS.map { String(format: "%.0f ms", $0) } ?? "no steady R-R window"
            let rhr = summary.restingHeartRate.map { String(format: "%.0f bpm", $0) } ?? "RHR unavailable"
            return "Last capture: \(summary.sampleCount.formatted()) samples · \(rhr) · HRV \(hrv). Long enough for a baseline day."
        }
        return "Strap reads your band locally. Sleep, recovery and HRV insights appear once overnight and daytime captures exist — nothing is estimated until then."
    }

    // MARK: Monitor duo

    private var monitorDuo: some View {
        TimelineView(.periodic(from: Date(), by: 30)) { context in
            monitorDuoContent(now: context.date)
        }
        .task(id: scenePhase) {
            guard !demo, scenePhase == .active else { return }
            while !Task.isCancelled {
                store.band.refreshStressHistoryIfNeeded()
                do { try await Task.sleep(for: .seconds(30)) }
                catch { return }
            }
        }
    }

    private func monitorDuoContent(now: Date) -> some View {
        let health = HealthMonitorPresentationSummary(store.healthMonitor)
        let healthColor: Color
        switch health.tone {
        case .positive: healthColor = .appGood
        case .caution: healthColor = .appWarn
        case .neutral: healthColor = .appMuted
        }

        let stress = store.band.stressPresentation(now: now)
        let stressColor: Color
        switch demo ? "LOW" : stress.band {
        case "LOW": stressColor = .appSleep
        case "MEDIUM": stressColor = .appGood
        case "HIGH": stressColor = .appWarn
        default: stressColor = .appMuted
        }

        return HStack(alignment: .top, spacing: 10) {
            NavigationLink(value: Route.health) {
                if demo {
                    tapCard(title: "Health monitor", pill: "✓", pillColor: .appGood,
                            state: "WITHIN RANGE", stateColor: .appGood, detail: "5 metrics · sample")
                } else {
                    healthMonitorSummaryCard(health, color: healthColor)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(demo ? "Health monitor, sample metrics" : "Health monitor. " + health.accessibilityText)
            .accessibilityIdentifier("home.monitor.health")

            NavigationLink(value: Route.stress) {
                tapCard(
                    title: "Stress monitor",
                    pill: (demo ? SampleData.stressHome : stress.index).map { String(format: "%.1f", $0) } ?? "—",
                    pillColor: stressColor,
                    state: demo ? "LOW" : stress.band,
                    stateColor: stressColor,
                    detail: demo ? "11:49 · sample" : stress.homeDetail,
                    minimumHeight: demo ? 85 : 112
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.monitor.stress")
        }
        .padding(.bottom, 14)
    }

    private func healthMonitorSummaryCard(_ health: HealthMonitorPresentationSummary, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("HEALTH MONITOR")
                    .font(StrapTypography.body(12 * homeFontScale, weight: .bold))
                    .tracking(0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(Color.appFG)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
            }
            Text(health.comparedText)
                .font(StrapTypography.body(12, weight: .semibold))
                .foregroundStyle(Color.appMuted)
                .accessibilityIdentifier("home.monitor.health.compared")
            Text(health.headline)
                .font(StrapTypography.body(12, weight: .bold))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
            if let comparison = health.comparisonText {
                Text(comparison)
                    .font(StrapTypography.body(10))
                    .foregroundStyle(Color.appFG)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let availability = health.availabilityText {
                Text(availability)
                    .font(StrapTypography.body(10))
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(health.observation.compactText)
                .font(StrapTypography.body(10))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .background(Color.appCanvasCard, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1))
    }

    private func tapCard(title: String, pill: String, pillColor: Color, state: String, stateColor: Color,
                         detail: String, minimumHeight: CGFloat = 85) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title.uppercased())
                    .font(StrapTypography.body(12 * homeFontScale, weight: .bold))
                    .tracking(0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(Color.appFG)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
            }
            HStack(spacing: 8) {
                HStack {
                    if pill == "✓" {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(pillColor)
                    } else {
                        Text(pill)
                            .font(StrapTypography.metric(14, compactFallback: true))
                            .foregroundStyle(pillColor)
                    }
                }
                .frame(minWidth: 18, minHeight: 24)
                .padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 5).fill(pillColor.opacity(0.12)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(pillColor.opacity(0.3), lineWidth: 0.5))

                VStack(alignment: .leading, spacing: 2) {
                    Text(state)
                        .font(StrapTypography.body(12, weight: .bold))
                        .tracking(0.4)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(stateColor)
                    Text(detail)
                        .font(StrapTypography.body(11))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(Color.appMuted)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .leading)
        .background(Color.appCanvasCard, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1))
    }

    // MARK: My Day

    private var myDayOutlook: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(dayOffset == 0 ? "My Day" : "Latest Day in Review")
                    .font(StrapTypography.body(21 * homeFontScale, weight: .semibold))
                    .foregroundStyle(Color.appFG)
                Spacer()
                Button { showLogger = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.appBG)
                        .frame(width: 36 * homeFontScale, height: 36 * homeFontScale)
                        .background(Color.appFG, in: RoundedRectangle(cornerRadius: 11))
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add activity")
            }
            .padding(.horizontal, 3)
            Button(action: openInsights) {
                HStack(spacing: 10) {
                    Image(systemName: "moon")
                        .font(.system(size: 18 * homeFontScale, weight: .regular))
                        .foregroundStyle(Color.appDayReviewIcon)
                    Text(dailyOutlookTitle)
                        .font(StrapTypography.body(14 * homeFontScale, weight: .semibold))
                        .foregroundStyle(Color.appFG)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.appAccent)
                }
                .padding(.leading, 12 * homeFontScale)
                .padding(.trailing, 18 * homeFontScale)
                .frame(minHeight: max(44, 48 * homeFontScale))
                .background(
                    LinearGradient(stops: [
                        .init(color: .appDayReviewLeading, location: 0),
                        .init(color: .appDayReviewMiddle, location: 0.5),
                        .init(color: .appDayReviewTrailing, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.dailyOutlook")
        }
        .padding(.bottom, 14)
    }

    private var dailyOutlookTitle: String {
        if dayOffset != 0 { return "View latest day in review" }
        guard let first = profileName.split(whereSeparator: \.isWhitespace).first else {
            return "Day In Review"
        }
        return "\(first)'s Day In Review"
    }

    private var homeSleepPresentation: HomeSleepPresentation {
        .resolve(isCurrentDay: dayOffset == 0, isPreview: demo,
                 phase: store.sleepLifecycle.phase,
                 wakePending: store.band.summary?.latestSleepWakePending == true,
                 onsetPending: store.band.summary?.latestSleepOnsetPending == true)
    }

    private var provisionalSleepNotice: some View {
        let session = store.band.latestSleepSession
        let wakeAction = store.band.manualWakeActionState(for: session)
        return HomeSleepStatusCard(style: .pending(onsetPending: store.band.summary?.latestSleepOnsetPending == true),
            durationText: session.map {
                (store.band.summary?.latestHeldWakeEvaluationPending == true ? nil : $0.displayAsleepDuration)
                    ?? CoachFormat.duration($0.timeInBedHours) + " in bed"
            },
            startText: session.map { Date(timeIntervalSince1970: Double($0.startUnix)).formatted(date: .omitted, time: .shortened) },
            isProcessing: store.sleepLifecycle.phase == .processing,
            wakeAcknowledgedAwaitingEvidence: wakeAction == .acknowledgedAwaitingEvidence,
            heldEvaluationPending: store.band.summary?.latestHeldWakeEvaluationPending == true) {
            if let session, store.band.shouldOfferManualSleepEnd(for: session),
               wakeAction == .offerConfirmation {
                endSleepButton(sessionID: session.lifecycleID, identifier: "home.sleep.pendingEndSleep")
            }
        }
    }

    // MARK: Sleep Detected (Issue #160)

    private var sleepDetectedCard: some View {
        let session = store.band.latestSleepSession
        let wakeAction = store.band.manualWakeActionState(for: session)
        return HomeSleepStatusCard(style: .detected,
            durationText: session.map {
                (store.band.summary?.latestHeldWakeEvaluationPending == true ? nil : $0.displayAsleepDuration)
                    ?? CoachFormat.duration($0.timeInBedHours) + " in bed"
            },
            startText: session.map { Date(timeIntervalSince1970: Double($0.startUnix)).formatted(date: .omitted, time: .shortened) },
            isProcessing: store.sleepLifecycle.phase == .processing,
            wakeAcknowledgedAwaitingEvidence: wakeAction == .acknowledgedAwaitingEvidence,
            heldEvaluationPending: store.band.summary?.latestHeldWakeEvaluationPending == true) {
            if let session, store.band.shouldOfferManualSleepEnd(for: session),
               wakeAction == .offerConfirmation {
                endSleepButton(sessionID: session.lifecycleID, identifier: "home.sleep.endSleep")
            }
        }
    }

    private func endSleepButton(sessionID: String?, identifier: String) -> some View {
        HomeEndSleepButton(isEnabled: sessionID != nil,
            isProcessing: store.sleepLifecycle.phase == .processing, identifier: identifier) {
            guard let sessionID else { return }
            endSleepSessionID = sessionID
            confirmHomeEndSleep = true
        }
    }

    // MARK: Today's activities

    private var selectedDayNaps: [SleepSession] {
        (store.band.summary?.sleepSessions ?? []).filter {
            $0.classification == .nap && HomeSleepPresentation.belongsToDay(endUnix: $0.endUnix, selectedDay: shiftedDate)
        }
    }

    private var latestSleepBelongsToSelectedDay: Bool {
        guard let session = store.band.latestSleepSession else { return false }
        return HomeSleepPresentation.belongsToDay(endUnix: session.endUnix, selectedDay: shiftedDate)
    }

    private var activitiesCard: some View {
        Panel(fill: .appCanvasCard) {
            HStack {
                Text("ACTIVITIES")
                    .font(StrapTypography.body(11.5 * homeFontScale, weight: .bold))
                    .tracking(1.15)
                    .foregroundStyle(Color.appFG)
                    .accessibilityIdentifier("home.activitiesHeading")
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
                    .accessibilityHidden(true)
            }
            .padding(.bottom, 11)

            if (demo && dayOffset == 0) || (!demo && latestSleepBelongsToSelectedDay) {
            NavigationLink(value: Route.sleepAnalysis) {
                let provisional = !demo && store.band.summary?.latestSleepPublicationPending == true
                let processing = !demo && store.sleepLifecycle.phase == .processing
                let session = store.band.latestSleepSession
                let duration = store.band.summary?.latestHeldWakeEvaluationPending == true ? nil : session?.displayAsleepDuration
                let name = demo ? "Sleep" : (duration == nil ? "Time in bed" : (processing ? "Sleep processing" : (provisional ? "Sleep pending" : "Sleep")))
                activityTile(icon: ActivityIconRegistry.sleep, name: name,
                             value: demo ? SampleData.lastNightSleep : (duration ?? session.map { CoachFormat.duration($0.timeInBedHours) } ?? "—"),
                             detail: demo ? "00:26\n07:33" : sleepTimesText,
                             tint: Color.appSleep)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, -4)
            .contextMenu {
                if !demo, latestSleepPeriod != nil {
                    Button("Edit sleep time") { openHomeSleepEditor() }
                }
            }
            .padding(.bottom, 10)
            }
            VStack(spacing: 8) {
                if !demo {
                    ForEach(selectedDayNaps, id: \.sourceStartUnix) { session in
                        activityRow(icon: ActivityIconRegistry.nap, name: "Nap", detail: "\(Self.sleepClock(session.startUnix, includeDay: false))–\(Self.sleepClock(session.endUnix, includeDay: false))")
                    }
                }
                if demo {
                    activityRow(icon: ActivityKind.run.icon, name: "Run", detail: "42 min · Z2")
                    activityRow(icon: ActivityKind.walk.icon, name: "Walk", detail: "28 min · errands")
                    activityRow(icon: ActivityKind.lift.icon, name: "Gym workout", detail: "55 min · push")
                    activityRow(icon: "clock", name: "Rest session", detail: "15 min · measured")
                } else {
                    ForEach(timedRows, id: \.id) { row in
                        activityRow(icon: row.icon, name: row.name, detail: row.times ?? row.detail, strain: row.strain)
                        .accessibilityHint(row.detail)
                        .modifier(ActivityDeleteReveal(delete: { deleteActivityRow(row) }))
                        .contentShape(Rectangle())
                        .contextMenu {
                            Text(row.detail)
                            if row.id.hasPrefix("band-") {
                                Button {
                                    editingDetectedID = row.id
                                    correctedKind = ActivityKind(rawValue: correctedLabels[row.id] ?? "") ?? .other
                                } label: {
                                    Label("Edit activity", systemImage: "pencil")
                                }
                            }
                            Button(role: .destructive) {
                                deleteActivityRow(row)
                            } label: {
                                Label("Delete Activity", systemImage: "trash")
                            }
                        }
                    }
                    // Manual entries have a date but no recorded start time.
                    // Keep them separate rather than inventing a clock time.
                    ForEach(manualRows, id: \.id) { row in
                        activityRow(icon: row.icon, name: row.name, detail: row.detail)
                            .modifier(ActivityDeleteReveal(delete: { deleteActivityRow(row) }))
                            .contentShape(Rectangle())
                            .contextMenu {
                                Button(role: .destructive) {
                                    deleteActivityRow(row)
                                } label: {
                                    Label("Delete Activity", systemImage: "trash")
                                }
                            }
                    }
                    if !latestSleepBelongsToSelectedDay && selectedDayNaps.isEmpty && detectedRows.isEmpty && liveRows.isEmpty && manualRows.isEmpty {
                        Text("No activities for this day yet.")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 8)
                    }
                }
            }
            .padding(.horizontal, -4)
            .padding(.bottom, 16)
            HStack(spacing: 12 * homeFontScale) {
                activityButton("ADD ACTIVITY", symbol: "plus") { showLogger = true }
                    .accessibilityIdentifier("home.addActivity")
                activityButton("START ACTIVITY", symbol: "stopwatch") { showLiveSession = true }
                    .accessibilityIdentifier("home.startActivity")
            }
            .padding(.horizontal, -4)
        }
    }

    // MARK: Activity rows

    private var sleepEditorIsCurrent: Bool {
        guard let current = currentSleepEditorSnapshot else { return false }
        return sleepEditorSnapshot?.matches(current) == true
    }

    private var currentSleepEditorSnapshot: SleepCorrectionStore.EditorSnapshot? {
        guard let period = latestSleepPeriod else { return nil }
        let session = store.band.latestSleepSession
        let times = SleepCorrectionStore.times(for: period, overrides: sleepCorrections)
        return .init(period: period, displayed: times ?? [
            session?.startUnix ?? period.startUnix, session?.endUnix ?? (period.endUnix + 1)
        ])
    }

    private var homeSleepCorrectionDescription: String? {
        guard let snapshot = sleepEditorSnapshot, snapshot.displayed.count == 2 else { return nil }
        let times = [Int(correctedSleepStart.timeIntervalSince1970), Int(correctedSleepEnd.timeIntervalSince1970)]
        guard times != snapshot.displayed, times[1] > times[0] else { return nil }
        let previous = snapshot.displayed[1] - snapshot.displayed[0]
        let proposed = times[1] - times[0]
        return "Time in bed: \(CoachFormat.duration(Double(previous) / 3600)) → \(CoachFormat.duration(Double(proposed) / 3600))."
    }

    private func saveHomeSleepCorrection() {
        let times = [Int(correctedSleepStart.timeIntervalSince1970),
                     Int(correctedSleepEnd.timeIntervalSince1970)]
        guard let current = currentSleepEditorSnapshot,
              sleepEditorSnapshot?.matches(current) == true else { return }
        let old = sleepCorrections
        let corrections = SleepCorrectionStore.saving(times, for: current.period, overrides: old,
            competingPeriods: store.band.sleepCorrectionSourcePeriods)
        if times != current.displayed && corrections != old {
            UserDefaults.standard.set(corrections, forKey: SleepCorrectionStore.defaultsKey)
            store.band.notifySleepCorrectionChanged()
        }
        showSleepEditor = false
    }

    private func openHomeSleepEditor(wakeNow: Bool = false) {
        guard let snapshot = currentSleepEditorSnapshot else { return }
        sleepEditorSnapshot = snapshot
        correctedSleepStart = Date(timeIntervalSince1970: Double(snapshot.displayed[0]))
        correctedSleepEnd = wakeNow ? Date() : Date(timeIntervalSince1970: Double(snapshot.displayed[1]))
        showSleepEditor = true
    }

    private struct ActivityRowModel: Identifiable {
        let id: String
        let icon: String
        let name: String
        let detail: String
        let startUnix: Int?
        var strain: Double? = nil
        var times: String? = nil
    }

    private var timedRows: [ActivityRowModel] {
        (detectedRows + liveRows).sorted {
            ($0.startUnix ?? Int.max) < ($1.startUnix ?? Int.max)
        }
    }

    private static func clockRange(_ start: Int, _ end: Int) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return "\(formatter.string(from: Date(timeIntervalSince1970: TimeInterval(start))))\n\(formatter.string(from: Date(timeIntervalSince1970: TimeInterval(end))))"
    }

    private var selectedDayKey: String {
        JournalStore.dayKey(for: shiftedDate)
    }

    private var detectedRows: [ActivityRowModel] {
        store.detectedActivities(on: selectedDayKey).map { session in
            let minutes = Int(session.minutes.rounded())
            let heart = session.meanHR.map { " · \(Int($0.rounded())) bpm" } ?? ""
            let steps = session.steps > 0 ? " · \(session.steps.formatted()) steps" : ""
            let kcal = store.activeKcal(for: session).map { " · \(Int($0.rounded())) kcal" } ?? ""
            let strainText = session.strain.map { " · Strain \(String(format: "%.1f", $0))" } ?? ""
            let key = "band-\(session.startUnix)"
            let corrected = store.userCorrectedActivityKind(for: session)
                ?? correctedLabels[key].flatMap(ActivityKind.init(rawValue:))
            return ActivityRowModel(
                id: key,
                icon: corrected?.icon ?? ActivityIconRegistry.detectedIcon(session.kind),
                name: "\(corrected?.label ?? session.kind.capitalized) · band",
                detail: "\(minutes) min\(strainText)\(steps)\(heart)\(kcal)",
                startUnix: session.startUnix,
                strain: session.strain,
                times: Self.clockRange(session.startUnix, session.endUnix)
            )
        }
    }

    private var liveRows: [ActivityRowModel] {
        store.liveActivities(on: selectedDayKey).map { record in
            let minutes = Int(record.minutes.rounded())
            let heart = record.meanHR.map { " · \(Int($0.rounded())) bpm" } ?? ""
            let kcal = store.activeKcal(for: record).map { " · \(Int($0.rounded())) kcal" } ?? ""
            return ActivityRowModel(
                id: "live-\(record.id)",
                icon: "waveform.path.ecg",
                name: "Live session · measured",
                detail: "\(minutes) min\(heart)\(kcal)",
                startUnix: record.startedUnix,
                times: Self.clockRange(record.startedUnix, record.endedUnix)
            )
        }
    }

    private var manualRows: [ActivityRowModel] {
        store.manualActivities(on: selectedDayKey).map { activity in
            ActivityRowModel(
                id: "manual-\(activity.id)",
                icon: activity.kind.icon,
                name: "\(activity.name) · logged",
                detail: activity.summary,
                startUnix: nil
            )
        }
    }

    private func deleteActivityRow(_ row: ActivityRowModel) {
        if row.id.hasPrefix("band-"), let start = Int(row.id.dropFirst("band-".count)),
           let session = store.detectedActivities(on: selectedDayKey).first(where: { $0.startUnix == start }) {
            store.deleteDetectedActivity(session)
        } else if row.id.hasPrefix("live-"),
                  let id = UUID(uuidString: String(row.id.dropFirst("live-".count))) {
            store.deleteLiveActivity(id: id)
        } else if row.id.hasPrefix("manual-"),
                  let id = UUID(uuidString: String(row.id.dropFirst("manual-".count))) {
            store.deleteActivity(id: id)
        }
    }

    private func activityRow(icon: String, name: String, detail: String, strain: Double? = nil) -> some View {
        activityTile(icon: icon, name: name,
                     value: strain.map { String(format: "%.1f", $0) } ?? "—",
                     detail: detail, tint: Color.appAccent)
    }

    private func activityTile(icon: String, name: String, value: String, detail: String, tint: Color) -> some View {
        let title = Text(cleanActivityName(name))
            .font(StrapTypography.body(activityTitleSize * homeFontScale, weight: .bold))
            .tracking(1.05)
            .foregroundStyle(Color.appFG)
        let subtitle = Text(detail)
            .font(StrapTypography.metric(activityDetailSize * homeFontScale, weight: .bold))
            .foregroundStyle(Color.appActivityTime)
            .monospacedDigit()
        let isSleep = icon == ActivityIconRegistry.sleep || icon == "health_sleep"
        let tile = HStack(spacing: isSleep ? 10 : 6) {
            if isSleep {
                SleepCrescentGlyph(size: 18, color: .white)
            } else {
                Image(systemName: icon).font(.system(size: 14, weight: .medium))
            }
            Text(value)
                .font(StrapTypography.metric(activityValueSize * homeFontScale, weight: .bold))
                .monospacedDigit()
                .minimumScaleFactor(0.8)
                .lineLimit(1)
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 8)
        .frame(width: isSleep ? activityTileWidth * 96 / 84 : activityTileWidth,
               height: isSleep ? 40 : 36)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(isSleep ? tint : tint.opacity(0.90))
        }

        return HStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    tile
                    title.fixedSize()
                    Spacer(minLength: 4)
                    subtitle.multilineTextAlignment(.trailing).fixedSize()
                }
                HStack(alignment: .top, spacing: 10) {
                    tile
                    VStack(alignment: .leading, spacing: 4) {
                        title
                        subtitle
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Capsule().fill(tint).frame(width: 2, height: 26)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(minHeight: 52)
        .background(Color.appCanvasControl, in: RoundedRectangle(cornerRadius: 11))
    }

    private func cleanActivityName(_ name: String) -> String {
        name.replacingOccurrences(of: " · band", with: "")
            .replacingOccurrences(of: " · logged", with: "")
            .replacingOccurrences(of: " · measured", with: "")
            .uppercased()
    }

    private func activityButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(title)
                    .font(StrapTypography.body(11 * homeFontScale, weight: .bold))
                    .tracking(1.0)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } icon: {
                Image(systemName: symbol)
                    .font(.system(size: 15 * homeFontScale, weight: .medium))
            }
            .foregroundStyle(Color.appFG)
            .frame(maxWidth: .infinity, minHeight: 40 * homeFontScale)
            .background(Color.appCanvasControl, in: RoundedRectangle(cornerRadius: 9))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Tonight's sleep

    private var tonightCard: some View {
        let plan = store.sleepPlan(nextWake: nextWake)
        let hasAlarm = demo || nextWake != nil
        let bedtime = CoachFormat.localClock(plan.bedtimeMinutes)
        let wakeTime = hasAlarm ? CoachFormat.localClock(plan.wakeMinutes) : "—"

        return Panel(fill: .appCanvasCard) {
            HStack {
                Text("TONIGHT'S SLEEP")
                    .font(StrapTypography.body(12 * homeFontScale, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Color.appFG)
                    .accessibilityIdentifier("home.tonightHeading")
                Spacer()
                NavigationLink(value: Route.sleepCoach) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.appMuted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Sleep Planner")
            }
            .padding(.top, -8)
            .padding(.bottom, 4)

            HStack(alignment: .top, spacing: 6) {
                VStack(spacing: 6) {
                    sleepClockReadout(bedtime, symbol: StrapIcon.Sleep.bedtime, identifier: "home.bedtime")
                    sleepCardCaption("RECOMMENDED\nBEDTIME")
                }
                .frame(maxWidth: .infinity)

                Path { path in
                    path.move(to: .zero)
                    path.addLine(to: CGPoint(x: 54, y: 0))
                }
                .stroke(Color.appMuted.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                .frame(width: 54, height: 1)
                .padding(.top, 13)
                .accessibilityHidden(true)

                VStack(spacing: 6) {
                    sleepClockReadout(wakeTime, symbol: StrapIcon.Sleep.bandAlarm, identifier: "home.wakeTime")
                    if hasAlarm {
                        HStack(spacing: 4) {
                            Circle().fill(Color.appGood).frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            sleepCardCaption("ALARM ON", color: .appGood)
                        }
                        sleepCardCaption("EXACT TIME")
                    } else {
                        sleepCardCaption("NO ALARM SCHEDULED")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.bottom, 16)

            NavigationLink(value: Route.sleepCoach) {
                Label {
                    Text("EDIT ALARM")
                        .font(StrapTypography.body(11 * homeFontScale, weight: .bold))
                        .tracking(0.8)
                } icon: {
                    Image(systemName: "pencil")
                        .font(.system(size: 15, weight: .medium))
                }
                .foregroundStyle(Color.appFG)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(Color.appCanvasControl, in: RoundedRectangle(cornerRadius: 9))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.sleepPlanner")
        }
        .padding(.bottom, 2)
    }

    private func sleepCardCaption(_ label: String, color: Color = .appMuted) -> some View {
        Text(label)
            .font(StrapTypography.body(11, weight: .bold))
            .tracking(0.8)
            .lineSpacing(2)
            .multilineTextAlignment(.center)
            .foregroundStyle(color)
    }

    private func sleepClockReadout(_ clock: String, symbol: String, identifier: String) -> some View {
        HStack(spacing: 6) {
            ReferencePictogram(symbol: symbol, size: 24)
                .foregroundStyle(Color.appMuted)
            Text(sleepClockDigits(clock))
                .font(StrapTypography.metric(21.5 * homeFontScale, compactFallback: true))
                .foregroundStyle(Color.appFG)
                .fixedSize()
                .accessibilityLabel(clock)
                .accessibilityIdentifier(identifier)
        }
    }

    private func sleepClockDigits(_ clock: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        let symbols = [formatter.amSymbol, formatter.pmSymbol].compactMap { $0 }.filter { !$0.isEmpty }
        guard let period = symbols.lazy.compactMap({ clock.range(of: $0, options: .caseInsensitive) }).first else {
            return clock
        }
        return clock.replacingCharacters(in: period, with: "").trimmingCharacters(in: .whitespaces)
    }

    private var lastNightText: String {
        store.band.isReconcilingSleepUpgrade || store.band.summary?.latestHeldWakeEvaluationPending == true
            ? "—" : (store.band.latestSleepSession?.displayAsleepDuration ?? "—")
    }

    private var latestSleepPeriod: SleepPeriod? {
        let periods = store.lastCapture?.sleepPeriods ?? []
        if let session = store.band.latestSleepSession {
            if store.band.summary?.latestHeldWakeEvaluationPending == true { return session.sourcePeriod }
            return periods.first { $0.startUnix == session.sourceStartUnix } ?? session.sourcePeriod
        }
        return periods.max(by: { $0.endUnix < $1.endUnix })
    }

    private var sleepTimesText: String {
        if store.band.isReconcilingSleepUpgrade { return "Updating…" }
        if let session = store.band.latestSleepSession {
            return "\(Self.sleepClock(session.startUnix, includeDay: true))\n\(Self.sleepClock(session.endUnix, includeDay: false))"
        }
        if store.band.isAnalyzingHistory { return "Updating…" }
        guard let period = latestSleepPeriod else { return "wear it\ntonight" }
        let times = SleepCorrectionStore.times(for: period, overrides: sleepCorrections)
        let session = store.band.latestSleepSession
        // Display saved user edits even while a cached session is being refreshed.
        let start = times?.first ?? session?.startUnix ?? period.startUnix
        let end = times?.last ?? session?.endUnix ?? (period.endUnix + 1)
        return "\(Self.sleepClock(start, includeDay: true))\n\(Self.sleepClock(end, includeDay: false))"
    }

    private static func sleepClock(_ unix: Int, includeDay: Bool) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = includeDay ? "[EEE] h:mm a" : "h:mm a"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }

    // MARK: Journal

    private var journalCard: some View {
        Panel(fill: .appCanvasCard) {
            HStack {
                Text("MY JOURNAL")
                    .font(StrapTypography.body(11.5 * homeFontScale, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Color.appFG)
                Spacer()
                NavigationLink(value: Route.journal) {
                    Text("✎ FILL OUT")
                        .font(StrapTypography.body(10, weight: .medium))
                        .tracking(0.7)
                        .foregroundStyle(Color.appFG)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.appRaised))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1))
                }
            }
            .padding(.bottom, 9)

            HStack(spacing: 0) {
                ForEach(JournalDatePresentation.recentDays(through: Date())) { day in
                    let key = day.key
                    let hasEntry = store.journalEntries[key] != nil
                    NavigationLink(value: Route.journalDay(key)) {
                        VStack(spacing: 9) {
                            Text(day.date.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                                .font(StrapTypography.body(9, weight: .bold))
                            Image(systemName: hasEntry ? "checkmark.circle.fill" : "circle")
                                .font(StrapTypography.body(20, weight: .light))
                        }.foregroundStyle(hasEntry ? Color.appGood : Color.appMuted)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(JournalDatePresentation.title(for: key) ?? "Date unavailable")
                    .accessibilityValue(store.journalPersistenceError != nil
                                        ? "Journal needs attention" : (hasEntry ? "Filled" : "Not filled"))
                    .accessibilityIdentifier("journal.day." + key)
                }
            }.padding(.vertical, 14)
            NavigationLink(value: Route.journal) {
                Label("BEHAVIOR INSIGHTS", systemImage: "lightbulb")
                    .font(StrapTypography.body(11, weight: .bold)).foregroundStyle(Color.appFG)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Color.appCanvasControl, in: RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain)
            Text(journalStateText)
                .font(StrapTypography.body(11))
                .foregroundStyle(Color.appMuted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var journalStateText: String {
        if let entry = store.todayEntry() {
            return "Filled today · \(entry.yesCount) yes · mood \(entry.mood?.label ?? "—"). Edit any time."
        }
        if demo {
            return "Filled · 2 yes · mood Good · sample"
        }
        return "Not filled today"
    }

    // MARK: Inline dashboard

    private var dashboardSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("My Dashboard")
                    .font(StrapTypography.body(21 * homeFontScale, weight: .semibold))
                    .foregroundStyle(Color.appFG)
                    .accessibilityIdentifier("home.dashboard.heading")
                Spacer()
                Button {
                    showDashboardCustomize = true
                } label: {
                    HStack(spacing: 5) {
                        Text("CUSTOMIZE")
                            .font(StrapTypography.body(10.5 * homeFontScale, weight: .bold))
                            .tracking(1.0 * homeFontScale)
                        Image(systemName: "pencil")
                            .font(.system(size: 13 * homeFontScale, weight: .medium))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 9 * homeFontScale)
                    .padding(.vertical, 5 * homeFontScale)
                    .background(
                        RoundedRectangle(cornerRadius: 5).fill(
                            LinearGradient(colors: [Color.appCustomizeStart, Color.appCustomizeEnd],
                                           startPoint: .leading, endPoint: .trailing)
                        )
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 16)
            .padding(.bottom, 10)

            DashboardRows(layoutScale: homeFontScale, selectedDate: shiftedDate, dayOffset: dayOffset)
        }
    }

    private var compactRingRow: some View {
        // Use exactly the same progress and palette as the full-size rings.
        // Otherwise the sticky header changes colors/scores while scrolling.
        let displayedRecovery = demo && dayOffset == 0 ? Double(SampleData.recoveryRingPercent) : recoveryScore
        let recoveryColor = displayedRecovery.map { score in
            score >= 67 ? highRecoveryRingColor : DetailMetric.recovery.color(score)
        } ?? DetailMetric.recovery.color(nil)
        return HStack(spacing: 4) {
            compactRing("SLEEP", route: sleepScoreRoute,
                        progress: demo && dayOffset == 0 ? Double(SampleData.sleepRingPercent) / 100 : sleepPercent.map { Double($0) / 100 },
                        color: sleepRingColor)
            compactRing("RECOVERY", route: recoveryScoreRoute,
                        progress: displayedRecovery.map { $0 / 100 }, color: recoveryColor)
            compactRing("STRAIN", route: strainScoreRoute,
                        progress: demo && dayOffset == 0 ? SampleData.strain / 21 : strain.map { $0 / 21 },
                        color: strainRingColor)
        }.frame(maxWidth: .infinity)
    }

    private func compactRing(_ title: String, route: Route, progress: Double?, color: Color) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 6) {
                RingView(progress: progress, color: color, lineWidth: 2.5, size: 24, centerText: "")
                Text(title)
                    .font(StrapTypography.body(11 * homeFontScale, weight: .bold))
                    .tracking(0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .foregroundStyle(Color.appFG)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home.compact." + title.lowercased())
        .accessibilityValue(progress == nil ? "Unavailable" : "")
    }

    private var planCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("My Plan").font(StrapTypography.body(21 * homeFontScale, weight: .semibold))
            Button(action: openPlan) {
                Panel(fill: .appCanvasCard) {
                    HStack(spacing: 18) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Build Your Best Self").font(StrapTypography.body(14 * homeFontScale, weight: .semibold))
                            Text("Set goals, track progress, and turn small actions into long-term wins.")
                                .font(StrapTypography.body(12 * homeFontScale, weight: .medium))
                                .foregroundStyle(Color.appMuted)
                            HStack(spacing: 8) {
                                Text("EXPLORE PLANS").tracking(0.8)
                                Image(systemName: "arrow.right").font(.system(size: 13 * homeFontScale, weight: .medium))
                            }
                            .font(StrapTypography.body(11 * homeFontScale, weight: .bold))
                            .foregroundStyle(Color.appAccent)
                        }
                        PlanOrbitView().frame(width: 90, height: 96)
                    }.foregroundStyle(Color.appFG)
                }
            }.buttonStyle(.plain)
        }.padding(.top, 10)
    }

    private var discoverSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Discover More").font(StrapTypography.body(23, weight: .bold))
            NavigationLink(value: Route.health) {
                Panel(fill: .appCanvasCard) { discoveryRow("Understand your health", detail: "Explore recorded measurements and their quality.", icon: "heart.text.square") }
            }.buttonStyle(.plain)
            NavigationLink(value: Route.settings) {
                Panel(fill: .appCanvasCard) { discoveryRow("Your band & data", detail: "Manage history sync, your profile and recorded sources.", icon: StrapIcon.Device.bandSensor) }
            }.buttonStyle(.plain)
            NavigationLink(value: Route.sleepAnalysis) {
                Panel(fill: .appCanvasCard) { discoveryRow("Explore your sleep data", detail: "Review a night and export its recorded sensor channels.", icon: "moon.stars") }
            }.buttonStyle(.plain)

            HStack {
                Spacer()
                Button(action: openMore) {
                    Text("DISCOVER MORE")
                        .font(StrapTypography.body(12, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(Color.appFG)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(Color.appRaised, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color(hex: 0x3A4650), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.discoverMore")
                Spacer()
            }
            .padding(.top, 10)
            .padding(.bottom, 20)
        }.padding(.top, 12)
    }

    private func discoveryRow(_ title: String, detail: String, icon: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon).font(StrapTypography.body(36, weight: .light)).foregroundStyle(Color.appAccent).frame(width: 54)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(StrapTypography.body(16, weight: .bold)).foregroundStyle(Color.appFG)
                Text(detail).font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
                Label("EXPLORE", systemImage: "arrow.right").font(StrapTypography.body(10, weight: .bold)).foregroundStyle(Color.appAccent)
            }
        }
    }

    // MARK: Day navigation helpers

    private var historicalScoreInput: HomeDatedScoreInput? {
        guard dayOffset != 0 else { return nil }
        let calendar = Calendar.current
        return HomeDatedScoreInput(date: calendar.startOfDay(for: shiftedDate),
            days: demo ? [] : store.band.days, sleepNeedHours: store.settings.sleepNeedHours,
            calendar: calendar,
            previewToday: demo ? calendar.startOfDay(for: StrapPreviewClock.now(isPreview: true)) : nil)
    }

    private var selectedHistoricalScores: HomeDatedScores? {
        historicalScores.flatMap { $0.dateKey == selectedDayKey ? $0 : nil }
    }

    private var selectedHistoricalSleepPending: Bool {
        guard !demo else { return false }
        if store.band.isHistoricalUpgradeReconciling { return true }
        return latestSleepBelongsToSelectedDay && store.band.summary?.latestSleepPublicationPending == true
    }

    private var sleepScoreRoute: Route {
        dayOffset == 0 ? .sleepAnalysis : .metricHistoryDay(.sleepPerformance, dayOffset)
    }

    private var recoveryScoreRoute: Route {
        dayOffset == 0 ? .recovery : .recoveryDay(dayOffset)
    }

    private var strainScoreRoute: Route {
        dayOffset == 0 ? .strain : .strainDay(dayOffset)
    }

    private var shiftedDate: Date {
        let now = StrapPreviewClock.now(isPreview: demo)
        return Calendar.current.date(byAdding: .day, value: dayOffset, to: now) ?? now
    }

    private var dayLabel: String {
        dayOffset == 0 ? "TODAY" : Self.shortDayFormatter.string(from: shiftedDate).uppercased()
    }

    private var subtitle: String {
        if dayOffset != 0 {
            return "Past day · recorded scores and activities"
        }
        let date = Self.longDateFormatter.string(from: shiftedDate)
        if demo { return "\(date) · design preview" }
        return store.lastCapture == nil
            ? "\(date) · waiting for first capture"
            : "\(date) · latest capture loaded"
    }

    private static let shortDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d"
        return formatter
    }()

    private static let longDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE d MMMM"
        return formatter
    }()
}

private struct PlanOrbitView: View {
    private let symbols = ["moon.stars", "heart", "figure.strengthtraining.traditional", "book.closed"]
    private let positions: [CGPoint] = [CGPoint(x: 62, y: 24), CGPoint(x: 23, y: 39), CGPoint(x: 34, y: 77), CGPoint(x: 75, y: 67)]
    var body: some View {
        ZStack {
            ForEach(0..<4) { index in
                ZStack {
                    Circle().stroke(Color.appMuted.opacity(0.2), lineWidth: 2)
                    Circle().trim(from: 0.05, to: index == 0 ? 0.8 : 0.5)
                        .stroke(Color.appGood, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                    Image(systemName: symbols[index]).font(.system(size: index == 0 ? 18 : 12)).foregroundStyle(Color.appMuted)
                }.frame(width: index == 0 ? 46 : 30, height: index == 0 ? 46 : 30).position(positions[index])
            }
        }.accessibilityHidden(true)
    }
}

// Count distinct calendar days on which STRAP was opened. This is intentionally
// not the number of historical WHOOP days, and not a consecutive-day streak.
// Persist locally; do not fabricate visits before this counter was introduced.
enum AppOpenDayTracker {
    static let key = "strap.app.open.days.v1"

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func count(defaults: UserDefaults = .standard) -> Int {
        Set(defaults.stringArray(forKey: key) ?? []).count
    }

    @discardableResult
    static func recordOpen(at date: Date = Date(), defaults: UserDefaults = .standard,
                           calendar: Calendar = .current) -> Int {
        var days = Set(defaults.stringArray(forKey: key) ?? [])
        days.insert(dayKey(date, calendar: calendar))
        defaults.set(days.sorted(), forKey: key)
        return days.count
    }
}

enum HomeRefreshConstants {
    static let diameter: CGFloat = 30.0
    static let arcStrokeWidth: CGFloat = 1.6
    static let arcTrimFraction: CGFloat = 0.84
    static let arcGapStartAngleDegrees: Double = -150.0
    static let glyphSize: CGFloat = 14.0
    static let glyphHeight: CGFloat = 10.0
    static let glyphStrokeWidth: CGFloat = 1.6
    static let indicatorToTitleGap: CGFloat = 14.0
    static let titleToRingsGap: CGFloat = 9.0
}

enum HomeHistoryRefresh {
    static func isActive(status: BandStatus, stage: HistorySyncPresentation) -> Bool {
        guard stage != .failed else { return false }
        return status == .authenticating || stage.isWorking
    }

    static func canRequest(status: BandStatus, stage: HistorySyncPresentation) -> Bool {
        // Evidence waiting is a distinct non-animated presentation, not new
        // permission for repeated pulls before canonical settlement.
        guard !stage.isWorking, stage != .awaitingSleepEvidence else { return false }
        switch status {
        case .authenticating, .draining, .scanning, .connecting, .reconnecting:
            return false
        default:
            return true
        }
    }
}

/// Independently drawn crescent, scaled to the actual layout rect.
/// A fixed-coordinate Path inside a smaller frame previously overflowed
/// its nominal size and shifted the visible moon relative to the time.
struct SleepCrescentGlyph: View {
    var size: CGFloat = 18
    var color: Color = .white

    var body: some View {
        SleepCrescentShape()
            .fill(color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Scalable original vector artwork; no borrowed raster assets.
struct SleepDetectedMoon: View {
    var body: some View {
        ZStack {
            SleepCrescentShape()
                .fill(LinearGradient(colors: [Color(hex: 0x71777B), Color(hex: 0x343C42)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    SleepCrescentShape()
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                }
            SleepCrescentShape()
                .fill(Color.appSleep.opacity(0.9))
                .scaleEffect(0.74, anchor: .bottomLeading)
                .mask(alignment: .bottomLeading) {
                    SleepCrescentShape()
                }
            Image(systemName: "sparkle")
                .font(.system(size: 12, weight: .light))
                .foregroundStyle(Color.appMuted.opacity(0.7))
                .offset(x: -9, y: -12)
            Image(systemName: "sparkle")
                .font(.system(size: 8, weight: .light))
                .foregroundStyle(Color.appMuted.opacity(0.5))
                .offset(x: -20, y: -2)
        }
    }
}

private struct SleepCrescentShape: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + side * x, y: origin.y + side * y)
        }
        var path = Path()
        path.move(to: point(0.70, 0.02))
        path.addCurve(to: point(0.98, 0.50),
                      control1: point(0.89, 0.12), control2: point(0.98, 0.31))
        path.addCurve(to: point(0.48, 0.98),
                      control1: point(0.98, 0.77), control2: point(0.75, 0.98))
        path.addCurve(to: point(0.02, 0.77),
                      control1: point(0.30, 0.98), control2: point(0.12, 0.91))
        path.addCurve(to: point(0.70, 0.02),
                      control1: point(0.54, 0.94), control2: point(0.91, 0.49))
        path.closeSubpath()
        return path
    }
}
