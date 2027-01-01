import Foundation
import Combine
import WidgetKit
import UserNotifications
import UIKit

/// Single source of truth for the UI. Settings and journal persist to
/// UserDefaults; band state lives in `BandLink`, which persists its own
/// captures and per-day metrics.
final class AppStore: ObservableObject {
    @Published var settings: AppSettings {
        didSet {
            persistSettings()
            band.configure(sex: settings.sex, maxHR: maxHeartRate, restingHR: measuredRestingHR, needHours: settings.sleepNeedHours)
        }
    }
    // Explicit in-memory comparison reference, never used as a metric input.
    @Published var whoopComparison: WhoopComparisonSnapshot?
    private var importedDaysPresentationRevision: UInt64 = 0
    private let dashboardHistoryMemoizer = DashboardHistoryMemoizer()
    @Published private(set) var whoopImportedDays: [String: WhoopImportedDay] = [:] {
        didSet { importedDaysPresentationRevision &+= 1 }
    }
    @Published private(set) var whoopImportReadError: String?
    @Published private(set) var journalEntries: [String: JournalEntry] = [:]
    @Published private(set) var journalPersistenceError: JournalStore.Failure?
    @Published private(set) var activityWriteError: String?
    @Published private(set) var manualActivities: [ManualActivity] = []
    @Published private(set) var liveActivities: [LiveActivityRecord] = []
    /// Band-detected sessions, kept across syncs so a walk logged yesterday
    /// still shows on yesterday's screen.
    @Published private(set) var detectedBandActivities: [ActivitySession] = []
    /// Issue #160: Persistent sleep lifecycle state published to UI.
    @Published private(set) var sleepLifecycle: SleepLifecycleSnapshot
    private let sleepLifecyclePersistence: SleepLifecyclePersistence

    let band = BandLink()
    /// Optional Apple Health export. OFF until the toggle in Settings asks.
    let health = HealthKitBridge()
    let journal: JournalStore
    let activities: ActivityStore
    private let defaults: UserDefaults
    private let settingsKey = "strap.settings.v1"
    private var bandCancellable: AnyCancellable?
    private var summaryCancellable: AnyCancellable?
    private var continuousActivityCancellable: AnyCancellable?
    private var sleepScoringCancellable: AnyCancellable?
    private var calendarZoneCancellable: AnyCancellable?
    private var healthCancellable: AnyCancellable?
    private var healthKitActivationTask: Task<Void, Never>?
    private var monitorCancellable: AnyCancellable?
    private var healthWidgetCancellable: AnyCancellable?
    private var batteryNoticeCancellable: AnyCancellable?
    private var healthNightlyExportCancellable: AnyCancellable?
    private var workoutCoordinator: WorkoutLiveActivityCoordinator?
    private var recordedRunRelayCancellable: AnyCancellable?
    private let healthWidgetCoalescer = WidgetReloadCoalescer(minimumInterval: 60)
    private var lastSavedHealthWidgetSnapshot: HealthWidgetSnapshot?
    private struct PublishedMetrics {
        let daily: DailyMetricPublication
        let monitor: HealthMonitorSnapshot
        let assessmentIdentity: BandLink.AssessmentIdentity
        let sleepGeneration: Int
        let qualityRevisionHydrationGeneration: Int
    }

    @Published private var metricsPresentation: PublishedMetrics?
    private var metricsPublicationPending = false
    private static let emptyHealthMonitor = HealthMonitor.make(days: [], session: nil)

    var healthMonitor: HealthMonitorSnapshot {
        guard let metricsPresentation,
              metricsPresentation.daily.todayKey == JournalStore.dayKey(for: Date()) else {
            return Self.emptyHealthMonitor
        }
        if band.summary?.latestHeldWakeEvaluationPending == true,
           (metricsPresentation.assessmentIdentity != band.assessmentIdentity ||
            metricsPresentation.sleepGeneration != band.sleepPresentationGeneration ||
            metricsPresentation.daily.latestNight?.pending != true) {
            return Self.emptyHealthMonitor
        }
        return metricsPresentation.monitor
    }

    /// A stricter, passive evidence view. A stale publication must not provide
    /// positive quality evidence just because today's UI still displays it.
    /// Do not calculate, hydrate, retry, or sync from this read-only accessor.
    func dataQualityMonitor(now: Date) -> DataQualityNightPublication {
        let publication = metricsPresentation
        let calendar = Calendar.current
        let identity = band.assessmentIdentity
        return DataQualityNightPublication.resolve(
            snapshot: publication?.monitor,
            sameDay: publication?.daily.todayKey == JournalStore.dayKey(for: now, calendar: calendar),
            sameSourceAndArchive: publication?.assessmentIdentity == identity,
            sameSleepGeneration: publication?.sleepGeneration == band.sleepPresentationGeneration,
            sameRevisionHydrationGeneration: publication?.qualityRevisionHydrationGeneration
                == band.dataQualityRevisionHydrationGeneration,
            boundaryPending: band.summary?.latestSleepPublicationPending == true,
            updating: band.isCanonicalMetricsPending || band.isReconcilingSleepUpgrade,
            sourceAssociationKnown: band.verifiedPendingArchivePresentationSource != nil,
            currentZoneIdentifier: calendar.timeZone.identifier)
    }

    private var fitnessCancellable: AnyCancellable?
    private var runningVO2Cancellable: AnyCancellable?
    private var runningVO2Expiry: DispatchWorkItem?
    private var evaluatingRunningVO2RunIDs: Set<UUID> = []
    @Published private(set) var fitnessEvaluation: FitnessAgeModel.Evaluation?
    var fitnessSnapshot: FitnessAgeSnapshot? { fitnessEvaluation?.snapshot }
    private var fitnessGeneration = UUID()
    @Published private(set) var runningVO2Trend: RunningVO2TrendSnapshot?
    @Published private(set) var qualifiedRunningVO2Observations: [RunningVO2Observation] = []
    private let activityQueue = DispatchQueue(label: "strap.activities.merge", qos: .utility)
    private var detectedGeneration = 0
    private let fitnessQueue = DispatchQueue(label: "strap.fitness.snapshot", qos: .utility)

    private struct FitnessInputs: Equatable {
        let age: Int
        let sex: Sex
        let confirmed: Bool
        let birthDate: ProfileBirthDate?
        let days: [DayMetrics]
        let detected: [ActivitySession]
        let live: [LiveActivityRecord]
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.journal = JournalStore(defaults: defaults)
        self.activities = ActivityStore(defaults: defaults)
        self.sleepLifecyclePersistence = SleepLifecyclePersistence(defaults: defaults)
        self.sleepLifecycle = sleepLifecyclePersistence.load()
        if let data = defaults.data(forKey: "strap.settings.v1"),
           let saved = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = saved
        } else {
            self.settings = AppSettings()
        }
        WakeAlarm.restoreWakeTimeIfNeeded(settings.wakeTimeMinutes, defaults: defaults)
        switch journal.snapshot() {
        case .success(let entries): self.journalEntries = entries
        case .failure(let error): self.journalPersistenceError = error
        }
        self.manualActivities = activities.manualActivities()
        self.liveActivities = activities.liveActivities()
        self.detectedBandActivities = activities.detectedActivities()
        band.isDetectedActivityDeleted = activities.isDetectedDeleted
        health.isDetectedActivityDeleted = activities.isDetectedDeleted
        refreshWhoopImportedHistory()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--no-design-preview") {
            // UI fixtures share a container: omitting the positive flag must
            // not leave a previous launch's persisted sample mode enabled.
            self.settings.designPreview = false
        } else if ProcessInfo.processInfo.arguments.contains("--design-preview") {
            self.settings.designPreview = true
        }
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--stress-tab-switching") { band.startUIStressReplay() }
        #endif
        band.configure(sex: settings.sex, maxHR: maxHeartRate, restingHR: measuredRestingHR, needHours: settings.sleepNeedHours)
        // A backfill publishes several diagnostics per sensor packet. Forward
        // at most four UI updates per second, including the final trailing one,
        // rather than rebuilding every screen thousands of times during sync.
        // Delivery after willSet also guarantees views read the committed values.
        bandCancellable = band.objectWillChange
            .throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        // @Published fires in willSet, so listen to the projected value to see
        // the new summary rather than the previous one.
        summaryCancellable = band.$summary.sink { [weak self] fresh in
            self?.syncDetectedActivities(fresh)
            self?.syncSleepLifecycle(fresh)
        }
        continuousActivityCancellable = Publishers.Merge(
            band.$persistedContinuousWorkouts.map { _ in () }.eraseToAnyPublisher(),
            band.$continuousActivityReport.map { _ in () }.eraseToAnyPublisher()
        )
        .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
        .sink { [weak self] in
            self?.syncContinuousDetectedActivities()
        }
        sleepScoringCancellable = Publishers.CombineLatest(band.$lastSleepAnalysis, band.$estimatedSleepPerformance)
            .dropFirst()
            .sink { [weak self] _, _ in
                guard let self else { return }
                self.syncSleepLifecycle(self.band.summary)
            }
        calendarZoneCancellable = NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.band.refreshRecordedTodaySteps()
                self.refreshRunningVO2(runs: GPSRunRecorder.shared.savedRuns)
                self.syncSleepLifecycle(self.band.summary)
                self.scheduleDailyMetricPublication()
            }
        healthCancellable = health.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // Coalesce willSet emissions from a single BandLink update. Sleep, Recovery,
        // and the exact matched daily row are then read together on the main queue.
        let metricChanges: [AnyPublisher<Void, Never>] = [
            band.$days.map { _ in () }.eraseToAnyPublisher(),
            band.$summary.map { _ in () }.eraseToAnyPublisher(),
            band.$immediateRecoveryDay.map { _ in () }.eraseToAnyPublisher(),
            band.$lastSleepAnalysis.map { _ in () }.eraseToAnyPublisher(),
            band.$estimatedSleepPerformance.map { _ in () }.eraseToAnyPublisher(),
            band.$isAnalyzingHistory.map { _ in () }.eraseToAnyPublisher(),
            band.$isReconcilingSleepUpgrade.map { _ in () }.eraseToAnyPublisher(),
            band.$assessmentIdentity.map { _ in () }.eraseToAnyPublisher(),
            band.$oxygenPipelineAssessment.map { _ in () }.eraseToAnyPublisher(),
            band.$respiratoryEvidenceSummary.map { _ in () }.eraseToAnyPublisher(),
            band.$persistedStressMinutes.map { _ in () }.eraseToAnyPublisher(),
            band.$liveStressEstimate.map { _ in () }.eraseToAnyPublisher(),
            $settings.map { _ in () }.eraseToAnyPublisher()
        ]
        monitorCancellable = Publishers.MergeMany(metricChanges)
            .sink { [weak self] in self?.scheduleDailyMetricPublication() }
        // Ignore the publisher's initial cached value. Only newly received
        // battery updates can trigger a low-battery reminder.
        batteryNoticeCancellable = band.$batteryPercent.dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] fresh in
                guard let self else { return }
                if !self.isPreview, let observedAt = self.band.batteryObservedAt {
                    let deviceID = self.band.preferredBandID ?? self.band.serialNumber ?? "default-band"
                    BatteryIntelligenceStore.shared.record(
                        percent: fresh,
                        isCharging: self.band.isCharging,
                        observedAt: observedAt,
                        deviceID: deviceID
                    )
                }
                guard let fresh, self.band.isConnected,
                      !self.band.isCharging, LocalWellnessNotice.lowBattery(fresh), !self.isPreview else { return }
                let observed = Date()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await LocalWellnessNotice.post(.battery, id: JournalStore.dayKey(for: observed),
                        defaults: self.defaults) {
                        self.band.isConnected && !self.band.isCharging && self.band.batteryPercent.map(LocalWellnessNotice.lowBattery) == true
                            && !self.isPreview && Date().timeIntervalSince(observed) < 60
                    }
                }
            }
        healthWidgetCancellable = band.objectWillChange
            .throttle(for: .seconds(60), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.refreshHealthWidget() }
            }
        // Fitness comparisons change with saved observations/profile, never
        // with each live pulse or history packet. Work runs on a serial worker.
        fitnessCancellable = Publishers.CombineLatest4($settings, band.$days, $detectedBandActivities, $liveActivities)
            .map { settings, days, detected, live in
                FitnessInputs(age: settings.age, sex: settings.sex, confirmed: settings.ageConfirmed,
                              birthDate: settings.birthDate,
                              days: days, detected: detected, live: live)
            }
            .removeDuplicates()
            .combineLatest(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
                .merge(with: NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification))
                .map { _ in () }.prepend(()))
            .receive(on: RunLoop.main)
            .map { [weak self] input, _ in
                let generation = UUID()
                self?.fitnessGeneration = generation
                return (input, generation)
            }
            .debounce(for: .milliseconds(200), scheduler: fitnessQueue)
            .map { input, generation in
                (generation, FitnessAgeModel.evaluate(age: input.age, sex: input.sex, ageConfirmed: input.confirmed,
                    days: input.days, detected: input.detected, live: input.live, asOf: Date(), birthDate: input.birthDate))
            }
            .receive(on: RunLoop.main)
            .sink { [weak self] generation, value in
                guard let self, self.fitnessGeneration == generation else { return }
                if self.fitnessEvaluation != value { self.fitnessEvaluation = value }
            }
        runningVO2Cancellable = Publishers.CombineLatest3(GPSRunRecorder.shared.$savedRuns, band.$days, $settings)
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] _, _, _ in
                self?.refreshRunningVO2(runs: GPSRunRecorder.shared.savedRuns)
            }
        if settings.healthKitEnabled {
            healthKitActivationTask = Task { [weak self] in
                await self?.activateHealthKit(exportBacklog: true)
            }
        }
        healthNightlyExportCancellable = Publishers.CombineLatest(band.$days, band.$summary)
            .dropFirst()
            .debounce(for: .seconds(5), scheduler: RunLoop.main)
            .sink { [weak self] days, summary in
                guard let self, !self.isPreview, self.settings.healthKitEnabled, self.health.state.isOn,
                      !self.band.isAnalyzingHistory else { return }
                let sessions = summary?.sleepSessions ?? []
                Task { [weak self] in
                    await self?.health.exportNightlyMetrics(days: days, sessions: sessions,
                        excludedSleepSessionIDs: summary?.provisionalHeldWakeSessionIDs ?? [],
                        excludedPendingBounds: summary?.provisionalHeldWakeBoundSessions ?? [])
                }
            }
        HabitReminderStore.rescheduleAll()
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.workoutCoordinator = WorkoutLiveActivityCoordinator(
                band: self.band,
                recorder: .shared,
                maxHeartRate: { [weak self] in self?.maxHeartRate },
                isPreview: { [weak self] in self?.isPreview ?? false },
                onDayChange: { [weak self] in self?.refreshHealthWidget() }
            )
            // Observe only newly saved recorder sessions, not historical backlog.
            var known = Set(WorkoutRecorder.shared.savedWorkouts.map(\.id))
            self.recordedRunRelayCancellable = WorkoutRecorder.shared.$savedWorkouts.dropFirst()
                .sink { [weak self] sessions in
                    let added = sessions.filter { !known.contains($0.id) }
                    known.formUnion(sessions.map(\.id))
                    Task { @MainActor [weak self] in
                        guard let self, !self.isPreview, !self.settings.healthKitEnabled else { return }
                        for session in added {
                            await RecordedRunHealthRelay.shared.export(session)
                        }
                    }
                }
        }
        band.autoConnectIfNeeded()
    }

    /// Evaluated only after a completed recorded night, never as a live medical alarm.
    func checkRestingHRTrend() {
        guard defaults.bool(forKey: "strap.rhrTrendAlertsEnabled"), !isPreview,
              !band.isAnalyzingHistory, !band.isReconcilingSleepUpgrade,
              let night = band.recoveryNight,
              night.dateKey == JournalStore.dayKey(for: Date()),
              defaults.string(forKey: "strap.rhrTrendAlert.lastDay") != night.dateKey,
              RestingHRTrendAlert.isElevated(current: night, prior: band.days) else { return }
        defaults.set(night.dateKey, forKey: "strap.rhrTrendAlert.lastDay")
        let content = UNMutableNotificationContent()
        content.title = "STRAP · Resting heart rate"
        content.body = "Your recorded resting heart rate is above your recent personal trend. Open STRAP to review."
        let request = UNNotificationRequest(identifier: "strap.rhrTrend." + night.dateKey, content: content, trigger: nil)
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.defaults.bool(forKey: "strap.rhrTrendAlertsEnabled"),
                      [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else {
                    self.defaults.removeObject(forKey: "strap.rhrTrendAlert.lastDay")
                    return
                }
                UNUserNotificationCenter.current().add(request) { error in
                    if error != nil {
                        DispatchQueue.main.async {
                            if self.defaults.string(forKey: "strap.rhrTrendAlert.lastDay") == night.dateKey {
                                self.defaults.removeObject(forKey: "strap.rhrTrendAlert.lastDay")
                            }
                        }
                    }
                }
            }
        }
    }

    func checkRecoveryRecap() {
        let today = JournalStore.dayKey(for: Date())
        guard !isPreview, !band.isAnalyzingHistory, !band.isReconcilingSleepUpgrade,
              band.recoveryNight?.dateKey == today,
              let score = band.recovery.score, score.isFinite, (0...100).contains(score) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await LocalWellnessNotice.post(.recovery, id: today, defaults: self.defaults) {
                !self.isPreview && !self.band.isAnalyzingHistory && !self.band.isReconcilingSleepUpgrade &&
                    self.band.recoveryNight?.dateKey == today && JournalStore.dayKey(for: Date()) == today &&
                    self.band.recovery.score.map { $0.isFinite && (0...100).contains($0) } == true
            }
        }
    }

    func refreshHealthWidget() {
        guard defaults.bool(forKey: "strap.healthWidgetEnabled"), !isPreview else {
            lastSavedHealthWidgetSnapshot = nil
            if HealthWidgetSnapshot.load() != nil, HealthWidgetSnapshot.save(nil) {
                for kind in HealthWidgetMetric.kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
            }
            return
        }
        let now = Date()
        let key = JournalStore.dayKey(for: now)
        let vitals = dailyVitals(on: key)
        func valid(_ value: Double?, range: ClosedRange<Double>) -> Double? {
            guard let value, value.isFinite, range.contains(value) else { return nil }
            return value
        }
        let recovery = currentNightValue(.recovery, on: now)
        let sleep = currentNightValue(.sleepPerformance, on: now)
        let strain = currentLocalStrain(on: now)
        let battery = band.batteryPresentation(at: now)
        let stressDisplay = band.stressPresentation(now: now)
        let recentStress = stressDisplay.isRecent ? valid(stressDisplay.index, range: 0...3) : nil
        let observed = stressDisplay.isRecent ? stressDisplay.lastUnix.map { Date(timeIntervalSince1970: Double($0)) } : nil
        let snapshot = HealthWidgetSnapshot(dayKey: key, recovery: recovery, sleep: sleep,
                                            strain: strain, battery: battery.percent, savedAt: now,
                                            stress: recentStress, stressObservedAt: observed,
                                            stressProvisional: stressDisplay.isProvisionalLive,
                                            batteryObservedAt: battery.observedAt,
                                            hrv: vitals?.hrv, rhr: vitals?.rhr)
        let unchanged = lastSavedHealthWidgetSnapshot.map { prev in
            prev.dayKey == snapshot.dayKey && prev.recovery == snapshot.recovery &&
            prev.hrv == snapshot.hrv && prev.rhr == snapshot.rhr &&
            prev.sleep == snapshot.sleep && prev.strain == snapshot.strain &&
            prev.battery == snapshot.battery && prev.stress == snapshot.stress &&
            prev.stressObservedAt == snapshot.stressObservedAt &&
            prev.stressProvisional == snapshot.stressProvisional &&
            prev.batteryObservedAt == snapshot.batteryObservedAt
        } ?? false
        if !unchanged, HealthWidgetSnapshot.save(snapshot) {
            lastSavedHealthWidgetSnapshot = snapshot
            Task { @MainActor [weak self] in
                self?.healthWidgetCoalescer.requestReload {
                    for kind in HealthWidgetMetric.kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
                }
            }
        }
    }

    static let detectedLabelOverrideKey = "strap.detected.activity.labels.v1"
    static let detectedLabelCorrectionsV2Key = "strap.detected.activity.corrections.v2"

    struct DetectedActivityCorrection: Codable, Equatable {
        let sessionKey: String
        let startUnix: Int
        let endUnix: Int
        let kindRaw: String
        let updatedAtUnix: Double
    }

    private static func continuousProvenanceRank(_ provenance: FirmwareMotionTelemetry.MotionSourceProvenance) -> Int {
        switch provenance {
        case .r21Primary: return 3
        case .r22Tag6Fallback: return 2
        case .unavailable: return 1
        }
    }

    /// Maps continuous automatic workouts to user-facing `ActivitySession` entries while
    /// keeping unvalidated multi-sport & gym sub-labels in shadow mode (`"workout"`).
    static func userFacingActivitySession(from session: ContinuousActivityIntelligence.ContinuousSession) -> ActivitySession? {
        guard session.sport != .stationaryRest, session.sport != .unknown else { return nil }
        let userKind: String
        switch session.sport {
        case .walking: userKind = "walk"
        case .running: userKind = "run"
        case .cycling, .indoorCycling, .outdoorCycling, .elliptical, .rowing, .strengthTraining, .mixedHIIT, .stationaryRest, .unknown:
            userKind = "workout"
        }
        return ActivitySession(
            startUnix: session.startUnix,
            endUnix: session.endUnix,
            kind: userKind,
            steps: max(0, session.stepDelta),
            meanHR: session.meanHRBPM,
            walkTicks: session.sport == .walking ? session.durationS : 0,
            runTicks: session.sport == .running ? session.durationS : 0,
            provenanceRank: continuousProvenanceRank(session.provenance),
            confidence: session.confidence
        )
    }

    private func loadCorrectionsV2() -> [DetectedActivityCorrection] {
        guard let data = defaults.data(forKey: Self.detectedLabelCorrectionsV2Key),
              let decoded = try? JSONDecoder().decode([DetectedActivityCorrection].self, from: data) else {
            return []
        }
        return decoded
    }

    func setUserCorrectedActivity(_ session: ActivitySession, kind: ActivityKind, updatedAt: Date = Date()) {
        // Maintain legacy v1 map non-destructively while writing deterministic overlap-aware v2 records.
        var map = (defaults.dictionary(forKey: Self.detectedLabelOverrideKey) as? [String: String]) ?? [:]
        map["band-\(session.startUnix)"] = kind.rawValue
        defaults.set(map, forKey: Self.detectedLabelOverrideKey)

        let entry = DetectedActivityCorrection(
            sessionKey: session.effectiveCorrectionKey,
            startUnix: session.startUnix,
            endUnix: session.endUnix,
            kindRaw: kind.rawValue,
            updatedAtUnix: updatedAt.timeIntervalSince1970
        )
        var records = loadCorrectionsV2().filter { existing in
            if existing.sessionKey == entry.sessionKey { return false }
            let shared = min(existing.endUnix, session.endUnix) - max(existing.startUnix, session.startUnix) + 1
            let shorter = min(existing.endUnix - existing.startUnix + 1, session.durationS)
            return !(shared > 0 && shorter > 0 && Double(shared) / Double(shorter) >= 0.5)
        }
        records.append(entry)
        records.sort { $0.startUnix < $1.startUnix }
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: Self.detectedLabelCorrectionsV2Key)
        }
        if settings.healthKitEnabled, health.state.isOn {
            let exported = activitySessionForExport(session)
            Task { [weak self] in await self?.health.export(exported) }
        }
    }

    func activitySessionForExport(_ session: ActivitySession) -> ActivitySession {
        guard let corrected = userCorrectedActivityKind(for: session),
              corrected.rawValue != session.kind else {
            return session
        }
        return ActivitySession(
            startUnix: session.startUnix,
            endUnix: session.endUnix,
            kind: corrected.rawValue,
            steps: session.steps,
            meanHR: session.meanHR,
            walkTicks: session.walkTicks,
            runTicks: session.runTicks,
            maxHR: session.maxHR,
            strain: session.strain,
            provenanceRank: session.provenanceRank,
            confidence: session.confidence,
            correctionID: session.correctionID,
            strainInputs: session.strainInputs
        )
    }

    func userCorrectedActivityKind(for session: ActivitySession) -> ActivityKind? {
        let recordsV2 = loadCorrectionsV2()
        let targetKey = session.effectiveCorrectionKey
        if let exact = recordsV2.first(where: { $0.sessionKey == targetKey }),
           let kind = ActivityKind(rawValue: exact.kindRaw) {
            return kind
        }
        let overlapping = recordsV2.compactMap { rec -> (rec: DetectedActivityCorrection, kind: ActivityKind, iou: Double, startDist: Int)? in
            guard let kind = ActivityKind(rawValue: rec.kindRaw) else { return nil }
            let shared = min(rec.endUnix, session.endUnix) - max(rec.startUnix, session.startUnix) + 1
            let shorter = min(rec.endUnix - rec.startUnix + 1, session.durationS)
            guard shared > 0, shorter > 0, Double(shared) / Double(shorter) >= 0.5 else { return nil }
            let union = max(rec.endUnix, session.endUnix) - min(rec.startUnix, session.startUnix) + 1
            let iou = union > 0 ? Double(shared) / Double(union) : 0.0
            return (rec, kind, iou, abs(rec.startUnix - session.startUnix))
        }.sorted { lhs, rhs in
            if abs(lhs.iou - rhs.iou) > 1e-9 { return lhs.iou > rhs.iou }
            if lhs.startDist != rhs.startDist { return lhs.startDist < rhs.startDist }
            if abs(lhs.rec.updatedAtUnix - rhs.rec.updatedAtUnix) > 1e-9 { return lhs.rec.updatedAtUnix > rhs.rec.updatedAtUnix }
            return lhs.rec.sessionKey < rhs.rec.sessionKey
        }
        if let best = overlapping.first {
            return best.kind
        }

        // A valid v2 record already had its identity and interval evaluated above.
        // Its retained v1 mirror is not independent evidence for a different session.
        let v2BackedStarts: Set<Int> = Set(recordsV2.compactMap { record -> Int? in
            guard ActivityKind(rawValue: record.kindRaw) != nil,
                  record.endUnix >= record.startUnix else { return nil }
            return record.startUnix
        })
        // Deterministic fallback over genuinely legacy v1 overrides.
        let map = (defaults.dictionary(forKey: Self.detectedLabelOverrideKey) as? [String: String]) ?? [:]
        if !v2BackedStarts.contains(session.startUnix),
           let exact = map["band-\(session.startUnix)"].flatMap(ActivityKind.init(rawValue:)) {
            return exact
        }
        let knownOtherStarts = Set(
            activities.detectedActivities()
                .filter { !ActivityStore.overlaps($0, session) }
                .map { $0.startUnix }
        )
        var legacyCands: [(ts: Int, dist: Int, kind: ActivityKind)] = []
        for (key, value) in map where key.hasPrefix("band-") {
            guard let ts = Int(key.dropFirst("band-".count)),
                  abs(ts - session.startUnix) <= 60,
                  !knownOtherStarts.contains(ts),
                  !v2BackedStarts.contains(ts),
                  ts <= session.endUnix,
                  let kind = ActivityKind(rawValue: value) else {
                continue
            }
            legacyCands.append((ts, abs(ts - session.startUnix), kind))
        }
        guard let minDist = legacyCands.map({ $0.dist }).min() else { return nil }
        let nearest = legacyCands.filter { $0.dist == minDist }
        let distinctKinds = Set(nearest.map { $0.kind.rawValue })
        return distinctKinds.count == 1 ? nearest.first?.kind : nil
    }

    private func syncContinuousDetectedActivities() {
        let combined = Self.deduplicateContinuousCandidates(
            (band.persistedContinuousWorkouts + (band.continuousActivityReport?.continuousSessions ?? []))
                .compactMap(Self.userFacingActivitySession(from:))
        )
        guard !combined.isEmpty else { return }
        detectedGeneration += 1
        let generation = detectedGeneration
        let activityStore = activities
        let baselineSessions = band.summary?.activities ?? []
        activityQueue.async { [weak self] in
            let deletedStarts = Set(activityStore.deletedDetectedStartTimes())
            let eligible = combined.filter { cand in
                let wasDeleted = activityStore.isDetectedDeleted(cand) || deletedStarts.contains { abs($0 - cand.startUnix) <= 60 }
                guard !wasDeleted else { return false }
                let overlapsLowerOrAbsentBaseline = baselineSessions.filter { ActivityStore.overlaps($0, cand) }
                return overlapsLowerOrAbsentBaseline.allSatisfy { cand.effectiveProvenanceRank > $0.effectiveProvenanceRank }
            }
            if !eligible.isEmpty {
                activityStore.mergeDetected(eligible)
            }
            let merged = activityStore.detectedActivities()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.detectedGeneration == generation else { return }
                if self.detectedBandActivities != merged { self.detectedBandActivities = merged }
                if !eligible.isEmpty, self.settings.healthKitEnabled, self.health.state.isOn {
                    let exportable = merged.map { self.activitySessionForExport($0) }
                    Task { [weak self] in await self?.health.export(exportable) }
                }
            }
        }
    }

    static func deduplicateContinuousCandidates(_ sessions: [ActivitySession]) -> [ActivitySession] {
        var out: [ActivitySession] = []
        for cand in sessions {
            if let idx = out.firstIndex(where: { ActivityStore.overlaps($0, cand) || (abs($0.startUnix - cand.startUnix) <= 60 && $0.endUnix == cand.endUnix) }) {
                let prev = out[idx]
                let rCand = cand.effectiveProvenanceRank
                let rPrev = prev.effectiveProvenanceRank
                if rCand > rPrev || (rCand == rPrev && (cand.durationS > prev.durationS || (cand.durationS == prev.durationS && (cand.confidence ?? 0.0) > (prev.confidence ?? 0.0)))) {
                    out[idx] = cand
                }
            } else {
                out.append(cand)
            }
        }
        return out
    }

    /// A drain can report the same session twice; the store merges overlaps,
    /// and the published list only changes when something new arrived.
    private func syncDetectedActivities(_ fresh: CaptureSummary?) {
        guard let sessions = fresh?.activities, !sessions.isEmpty else { return }
        detectedGeneration += 1
        let generation = detectedGeneration
        let activityStore = activities
        activityQueue.async { [weak self] in
            activityStore.mergeDetected(sessions)
            let merged = activityStore.detectedActivities()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.detectedGeneration == generation else { return }
                if self.detectedBandActivities != merged { self.detectedBandActivities = merged }
                if self.settings.healthKitEnabled, self.health.state.isOn {
                    let exportable = merged.map { self.activitySessionForExport($0) }
                    Task { [weak self] in await self?.health.export(exportable) }
                }
                if !self.isPreview {
                    self.queueSettledBandWorkoutsForStrava(merged)
                }
            }
        }
    }

    private func isCurrentStravaDetectedSession(_ session: ActivitySession, generation: Int) -> Bool {
        detectedGeneration == generation && detectedBandActivities.contains(session)
            && !activities.isDetectedDeleted(session)
    }

    private func queueSettledBandWorkoutsForStrava(_ sessions: [ActivitySession]) {
        guard !sessions.isEmpty else { return }
        let generation = detectedGeneration
        let gymSets = band.persistedShadowGymSets
        let continuous = band.persistedContinuousWorkouts
        let now = Date()
        for session in sessions where now.timeIntervalSince1970 - Double(session.endUnix) >= 300 {
            guard isCurrentStravaDetectedSession(session, generation: generation) else { continue }
            band.readHeartRateSamples(from: session.startUnix, through: session.endUnix) { [weak self] samples in
                guard !samples.isEmpty else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrentStravaDetectedSession(session, generation: generation) else { return }
                    await StravaDirectSyncManager.shared.enqueueIfPermitted(
                        bandSession: session,
                        heartRates: samples,
                        gymSets: gymSets,
                        continuousCandidates: continuous,
                        now: now,
                        admissionStillValid: { [weak self] in
                            self?.isCurrentStravaDetectedSession(session, generation: generation) == true
                        }
                    )
                }
            }
        }
    }

    var sleepObservationStage: SleepReliabilityV5.ObservationStage {
        SleepReliabilityV5.observationStage(
            phase: sleepLifecycle.phase,
            session: band.latestSleepSession,
            wakePending: band.summary?.latestSleepWakePending == true,
            onsetPending: band.summary?.latestSleepOnsetPending == true,
            isAnalyzing: band.isAnalyzingHistory
        )
    }

    /// Issue #160: Keep the published sleep lifecycle synchronized with confirmed
    /// sensor sessions without prematurely finalizing or reopening past nights.
    private func syncSleepLifecycle(_ fresh: CaptureSummary?) {
        guard let fresh, let session = fresh.latestSleepSession else { return }
        let sessionID = session.lifecycleID
        let nowUnix = Int(Date().timeIntervalSince1970)
        // Staging pending is not evidence that the wearer is still asleep.
        let boundariesPending = fresh.latestSleepOnsetPending || fresh.latestSleepWakePending
        let isOngoing = !fresh.latestSleepOnsetPending && boundariesPending && session.canEndNow(lastObservedUnix: fresh.lastUnix, nowUnix: nowUnix)

        DispatchQueue.main.async { [weak self] in
            guard let self, self.band.latestSleepSession?.lifecycleID == sessionID,
                  self.band.summary?.latestSleepWakePending == fresh.latestSleepWakePending,
                  self.band.summary?.latestSleepOnsetPending == fresh.latestSleepOnsetPending,
                  self.band.summary?.latestHeldWakeEvaluationPending == fresh.latestHeldWakeEvaluationPending else { return }
            let previous = self.sleepLifecycle
            let reconciledActive = self.sleepLifecycle.reconcileDetectedWindow(session.sourcePeriod, id: sessionID)
            let reconciledEnded = self.sleepLifecycle.reconcileAutomaticExtension(
                session.sourcePeriod, id: sessionID, isEdited: session.isEdited, isOngoing: boundariesPending
            )
            self.sleepLifecycle.completeWhenSuperseded(by: session.startUnix)
            if fresh.latestSleepWakePending {
                self.sleepLifecycle.reopenIfWakePending(sessionID: sessionID, startUnix: session.startUnix, isOngoing: isOngoing)
            }
            if fresh.latestSleepWakePending, !fresh.latestSleepOnsetPending {
                self.sleepLifecycle.confirm(sessionID: sessionID, startUnix: session.startUnix)
                if isOngoing {
                    // Ongoing sleep stays in .detected (CONFIRMED_SLEEP); do not
                    // advance to .provisionalWake (PENDING_WAKE) while the night
                    // is still in progress. resume() is idempotent from .detected.
                    self.sleepLifecycle.resume(sessionID: sessionID)
                } else {
                    self.sleepLifecycle.observeProvisionalWake(sessionID: sessionID)
                }
            } else if !boundariesPending, self.sleepLifecycle.sessionID == sessionID {
                // Only finalize when boundaries are settled. An ongoing night must
                // remain in .detected/.provisionalWake until the user ends it or
                // the band confirms a wake boundary, preventing premature
                // finalization before all data has arrived.
                guard !isOngoing else { return }
                self.sleepLifecycle.end(sessionID: sessionID, at: session.endUnix)
                if !fresh.latestHeldWakeEvaluationPending {
                    self.sleepLifecycle.finishProcessing(sessionID: sessionID, hasJournalQuestions: !self.journalEntries.isEmpty)
                }
            } else if !boundariesPending, session.isEdited, self.sleepLifecycle.phase == .processing {
                self.sleepLifecycle.finishProcessing(sessionID: sessionID, hasJournalQuestions: !self.journalEntries.isEmpty)
            }
            if self.sleepLifecycle != previous {
                BLEDiagnosticLog.shared.log(
                    "sleepLifecycle phase=\(self.sleepLifecycle.phase.rawValue) session=\(sessionID) " +
                    "start=\(session.startUnix) end=\(session.endUnix) ongoing=\(isOngoing) " +
                    "reconciledActive=\(reconciledActive) reconciledEnded=\(reconciledEnded)"
                )
                self.sleepLifecyclePersistence.save(self.sleepLifecycle)
            }
        }
    }

    /// Complete the active sleep lifecycle while leaving sensor bounds automatic.
    @discardableResult
    func endSleepNow(expectedSessionID: String?) -> Bool {
        let session = band.summary?.latestSleepSession
        let verdict = SleepReliabilityV5.validateManualEnd(expectedSessionID: expectedSessionID, latestSession: session)
        guard case .accepted = verdict, let session else {
            let feedback = verdict.userFeedback ?? "End Sleep unavailable right now."
            band.noteSleepActionFeedback(feedback)
            BLEDiagnosticLog.shared.log("sleepEnd rejected: \(verdict)")
            return false
        }

        // The band owns manual wake validation and persistence. Do not advance
        // the local lifecycle if it rejects the displayed session.
        guard band.confirmManualSleepEnd(sessionID: session.lifecycleID) else { return false }
        if sleepLifecycle.finishAutomaticSession(session, expectedSessionID: session.lifecycleID) {
            sleepLifecyclePersistence.save(sleepLifecycle)
        } else if sleepLifecycle.phase == .detected || sleepLifecycle.phase == .provisionalWake {
            _ = sleepLifecycle.reconcileDetectedWindow(session.sourcePeriod, id: session.lifecycleID)
            sleepLifecycle.end(sessionID: session.lifecycleID, at: session.endUnix)
            sleepLifecyclePersistence.save(sleepLifecycle)
        } else if sleepLifecycle.phase == .idle || sleepLifecycle.phase == .completed {
            // Confirm + transition into processing immediately even when onset
            // evidence is still settling or a prior night completed earlier.
            sleepLifecycle.beginManualEnd(sessionID: session.lifecycleID, startUnix: session.startUnix, at: session.endUnix)
            sleepLifecyclePersistence.save(sleepLifecycle)
        }
        // An explicit confirmation belongs to the currently displayed session,
        // even if the asynchronous lifecycle has not reached .detected yet.
        // Repeated taps are safe and never change measured sleep bounds.
        BLEDiagnosticLog.shared.log("sleepEnd requested session=\(session.lifecycleID) automaticWake=true")
        return true
    }

    /// Manually trigger immediate final processing for a detected sleep window.
    func processSleepNow() {
        guard let session = band.latestSleepSession else {
            band.noteSleepActionFeedback("No active sleep session to process yet.")
            return
        }
        // Use the validated End Sleep path. An unrelated non-nil cached report
        // must not immediately finish this night's processing.
        endSleepNow(expectedSessionID: session.lifecycleID)
    }

    /// Acknowledge the morning journal prompt to complete the sleep lifecycle.
    func acknowledgeSleepJournal() {
        guard let sessionID = sleepLifecycle.sessionID else { return }
        sleepLifecycle.acknowledgeJournal(sessionID: sessionID)
        sleepLifecyclePersistence.save(sleepLifecycle)
    }

    /// Dismisses any stale or lingering pending sleep lifecycle card safely.
    func dismissSleepLifecycle() {
        guard let sessionID = sleepLifecycle.sessionID else { return }
        sleepLifecycle.acknowledgeJournal(sessionID: sessionID)
        sleepLifecyclePersistence.save(sleepLifecycle)
    }

    /// Design preview toggle. OFF (default) == live mode: measured values where
    /// a capture supports them, an em dash where it does not.
    var isPreview: Bool { settings.designPreview }

    var maxHeartRate: Double {
        settings.profileMaxHeartRate() ?? Karvonen.agePredictedMaxHR(age: settings.age)
    }

    /// Detected nights from captured history. Empty until a capture lands, so
    /// sleep debt stays unknown instead of zero.
    func refreshWhoopImportedHistory() {
        do {
            whoopImportedDays = WhoopImportedHistory.make(try WhoopCSVImport.loadSources(defaults: defaults))
            whoopImportReadError = nil
        } catch { whoopImportReadError = "WHOOP import data could not be read; original bytes preserved." }
        band.sleepPlanningImports = whoopImportedDays
        band.recalculateRetainedMetrics()
    }

    private func scheduleDailyMetricPublication() {
        guard !metricsPublicationPending else { return }
        metricsPublicationPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.metricsPublicationPending = false
            self.publishDailyMetrics()
        }
    }

    private func publishDailyMetrics() {
        let now = Date()
        let summary = band.summary
        let days = band.days
        let immediate = band.immediateRecoveryDay
        let identity = band.assessmentIdentity
        let sleepGeneration = band.sleepPresentationGeneration
        let qualityRevisionHydrationGeneration = band.dataQualityRevisionHydrationGeneration
        let reconciling = band.isReconcilingSleepUpgrade
        let pending = reconciling || summary?.latestSleepPublicationPending == true
        let sleep = SleepUpgradeReconciliation.displaySleepPerformance(
            report: band.lastSleepAnalysis?.performancePct,
            estimated: band.estimatedSleepPerformance, pending: pending)
        let daily = DailyMetricPublication.make(days: days, summary: summary, immediateDay: immediate,
            reconciling: reconciling, archiveRevision: identity.archiveRevision,
            recovery: band.recovery.score, sleepPerformance: sleep, sleepNeedHours: settings.sleepNeedHours, now: now)
        let monitor = Self.healthMonitorSnapshot(days: days,
            summary: daily.latestNight?.dateKey == daily.todayKey && !pending ? summary : nil,
            analyzing: band.isAnalyzingHistory || reconciling, immediateRecoveryDay: immediate,
            oxygenAssessment: band.oxygenPipelineAssessment, respiratoryAssessment: band.respiratoryEvidenceSummary,
            expectedDeviceID: identity.deviceID, expectedArchiveRevision: identity.archiveRevision,
            dailyVitals: daily.byDate[daily.todayKey], publishedAt: now)
        metricsPresentation = PublishedMetrics(daily: daily, monitor: monitor,
            assessmentIdentity: identity, sleepGeneration: sleepGeneration,
            qualityRevisionHydrationGeneration: qualityRevisionHydrationGeneration)
        refreshHealthWidget()
        checkRestingHRTrend()
        checkRecoveryRecap()
    }

    /// Check the live pending projection, not a potentially stale cached
    /// publication. Actual active/recorded primary aliases qualify; an old
    /// exact linked bound or session ID is also withheld, without blocking an
    /// independent nonpending primary on that same date.
    private func pendingArchivePresentationKeys() -> Set<String> {
        let summary = band.summary
        let pendingSessions = summary?.provisionalHeldWakeBoundSessions ?? []
        return (summary?.provisionalHeldWakeDayKeys ?? []).union(band.days.compactMap { day in
            day.state == "sleep_pending" || ProvisionalHeldWakeEvaluation.masksDay(day,
                primaryPendingDays: [], pendingSessions: pendingSessions) ? day.dateKey : nil
        })
    }

    private func pendingArchivePresentationAffected(_ key: String, presented: DailyMetricPresentation?,
                                                    knownPendingKeys: Set<String>? = nil) -> Bool {
        let summary = band.summary
        let pendingSessions = summary?.provisionalHeldWakeBoundSessions ?? []
        if (knownPendingKeys ?? pendingArchivePresentationKeys()).contains(key) { return true }
        if let presented, presented.dateKey == key {
            if let sessionID = presented.sleepSessionID,
               summary?.provisionalHeldWakeSessionIDs.contains(sessionID) == true { return true }
            if let day = presented.day,
               ProvisionalHeldWakeEvaluation.masksDay(day, primaryPendingDays: [], pendingSessions: pendingSessions) { return true }
        }
        return false
    }

    func dailyVitals(on key: String) -> DailyMetricPresentation? {
        let publication = metricsPresentation
        let presented = publication?.daily.byDate[key]
        if pendingArchivePresentationAffected(key, presented: presented),
           !(publication.map { qualifiedLatestMatchesPendingArchive($0, key: key) } ?? false) {
            return DailyMetricPresentation(dateKey: key, sleepSessionID: nil,
                archiveRevision: band.assessmentIdentity.archiveRevision, measuredAt: nil, day: nil, pending: true)
        }
        return presented
    }

    func dailyComparison(on date: Date) -> (Baseline, days: Int)? {
        guard let publication = metricsPresentation else { return nil }
        let key = JournalStore.dayKey(for: date)
        if pendingArchivePresentationAffected(key, presented: publication.daily.byDate[key]),
           !qualifiedLatestMatchesPendingArchive(publication, key: key) { return nil }
        return publication.daily.comparison(for: date)
    }

    private func qualifiedLatestMatchesPendingArchive(_ publication: PublishedMetrics, key: String) -> Bool {
        guard let source = band.verifiedPendingArchivePresentationSource, !source.isEmpty,
              publication.assessmentIdentity.deviceID == source,
              let session = band.latestSleepSession, session.endUnix > 0,
              let presented = publication.daily.byDate[key], let latest = publication.daily.latestNight else { return false }
        let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
        let recordedKey = JournalStore.dayKey(for: wake, calendar: SleepReliabilityV5.wakeDayCalendar(for: session))
        guard key == recordedKey || key == JournalStore.dayKey(for: wake) else { return false }
        return ProvisionalHeldWakeEvaluation.acceptsQualifiedLatestPublication(currentSessionID: session.lifecycleID,
            presentedSessionID: presented.sleepSessionID, currentDateKey: key, presentedDateKey: latest.dateKey,
            currentPending: band.summary?.latestSleepPublicationPending != false || band.isReconcilingSleepUpgrade,
            presentedPending: presented.pending || latest.pending,
            sourceAndArchiveMatch: publication.assessmentIdentity == band.assessmentIdentity
                && presented.archiveRevision == band.assessmentIdentity.archiveRevision && presented.dateKey == key && latest.dateKey == key,
            generationMatch: publication.sleepGeneration == band.sleepPresentationGeneration)
    }

    var latestNightDisplay: LatestNightDisplay? {
        if band.summary?.latestHeldWakeEvaluationPending == true {
            guard let session = band.latestSleepSession, session.endUnix > 0 else { return nil }
            let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(session.endUnix - 1)),
                calendar: SleepReliabilityV5.wakeDayCalendar(for: session))
            return LatestNightDisplay(dateKey: key, pending: true, recoveryScore: nil, sleepPerformance: nil, day: nil)
        }
        guard let publication = metricsPresentation, let latest = publication.daily.latestNight else { return nil }
        if pendingArchivePresentationAffected(latest.dateKey, presented: publication.daily.byDate[latest.dateKey]),
           !qualifiedLatestMatchesPendingArchive(publication, key: latest.dateKey) {
            return LatestNightDisplay(dateKey: latest.dateKey, pending: true,
                recoveryScore: nil, sleepPerformance: nil, day: nil)
        }
        return latest
    }

    func currentNightValue(_ metric: DetailMetric, on date: Date = Date()) -> Double? {
        guard let latest = latestNightDisplay,
              latest.dateKey == JournalStore.dayKey(for: date) else { return nil }
        return latest.value(metric)
    }

    func currentLocalStrain(on date: Date = Date()) -> Double? {
        let key = JournalStore.dayKey(for: date)
        return MetricTimeline.localStrain(
            recorded: band.days.first(where: { $0.dateKey == key })?.strain,
            live: band.liveDayStrain, liveDateKey: band.liveDayStrainDateKey, dateKey: key)
    }

    /// The daily brief is a separate local presentation, never part of
    /// measuredContext, chat messages, coach memory or any external request.
    @MainActor
    func dailyCoachRecommendation(now: Date = Date(), calendar: Calendar = .current) -> DailyCoach.Brief {
        if isPreview { return DailyCoach.preview }
        let publication = metricsPresentation
        let current = band.assessmentIdentity
        let summary = band.summary
        let archive = DailyCoach.ArchiveEvidence(
            runtimeReceiptCurrent: band.dailyCoachCanonicalReceiptCurrent,
            verifiedAssociationID: band.verifiedPendingArchivePresentationSource,
            current: .init(deviceID: current.deviceID, archiveRevision: current.archiveRevision,
                           sleepGeneration: band.sleepPresentationGeneration),
            published: publication.map {
                .init(deviceID: $0.assessmentIdentity.deviceID, archiveRevision: $0.assessmentIdentity.archiveRevision,
                      sleepGeneration: $0.sleepGeneration)
            },
            publishedDay: publication?.daily.todayKey, syncedAt: band.lastHistorySyncAt,
            publishedSyncAt: band.lastPublishedHistorySyncAt, archivedThroughUnix: summary?.lastUnix,
            pending: band.isCanonicalMetricsPending || band.isReconcilingSleepUpgrade
                || band.isSavingHistory || band.hasIncompleteHistoryForContract || band.recoveryIncomplete)
        // Avoid even selecting a canonical session or decoding a tombstone
        // when current publication identity is absent or the environment date is invalid.
        let key = DailyCoach.isValidDate(now) ? JournalStore.dayKey(for: now, calendar: calendar) : ""
        let ready = DailyCoach.qualifiesArchive(archive, now: now, calendar: calendar)
        let boundsValid = ready && (summary?.sleepSessions ?? []).allSatisfy {
            DailyCoach.validUnix($0.startUnix) && $0.endUnix > $0.startUnix
                && $0.endUnix <= Int(UInt32.max) + 1
        }
        let night = DailyCoach.NightEvidence(session: boundsValid ? summary?.latestSleepSession(calendar: calendar) : nil,
            publicationReady: boundsValid && summary?.latestSleepPublicationPending(calendar: calendar) == false,
            vitals: boundsValid ? dailyVitals(on: key) : nil,
            latest: boundsValid ? latestNightDisplay : nil)
        let detected = ready ? (summary?.activities ?? []).filter {
            DailyCoach.validActivity($0, now: now, calendar: calendar,
                archivedThrough: archive.archivedThroughUnix, dateKey: key) && !activities.isDetectedDeleted($0)
        } : []
        return DailyCoach.build(now: now, calendar: calendar, archive: archive, night: night,
            activity: detected, manual: manualActivities(on: key), journal: journalEntries[key],
            sleepGoalHours: settings.sleepNeedHours, nutrition: .notConnected)
    }

    func applyingLatestNight(to points: [MetricDay]) -> [MetricDay] {
        guard !isPreview else { return points }
        let daily = metricsPresentation?.daily ?? DailyMetricPublication.make(
            days: [], summary: nil, immediateDay: nil, reconciling: false,
            archiveRevision: 0, recovery: nil, sleepPerformance: nil)
        let pendingKeys = pendingArchivePresentationKeys()
        let projected = daily.applying(to: points).map { value -> MetricDay in
            var point = value
            if pendingArchivePresentationAffected(point.key, presented: daily.byDate[point.key], knownPendingKeys: pendingKeys) {
                let qualified = metricsPresentation.map { qualifiedLatestMatchesPendingArchive($0, key: point.key) } ?? false
                point.qualifiedLatestMatchesPendingArchive = qualified
                if !qualified {
                    point.latestNight = LatestNightDisplay(dateKey: point.key, pending: true,
                        recoveryScore: nil, sleepPerformance: nil, day: nil)
                    point.dailyVitals = DailyMetricPresentation(dateKey: point.key, sleepSessionID: nil,
                        archiveRevision: band.assessmentIdentity.archiveRevision, measuredAt: nil, day: nil, pending: true)
                    point.recovery = nil
                }
            }
            return point
        }
        let now = Date()
        return MetricTimeline.applyingCurrentStrain(projected,
            todayKey: JournalStore.dayKey(for: now), localStrain: currentLocalStrain(on: now))
    }

    /// Display-only union. It never writes WHOOP fields over band history.
    private var dashboardHistoryRevision: DashboardHistoryMemoizer.Revision {
        .init(local: band.daysPresentationRevision, imported: importedDaysPresentationRevision)
    }

    var historyDays: [DayMetrics] {
        dashboardHistoryMemoizer.days(revision: dashboardHistoryRevision, local: band.days, imported: whoopImportedDays)
    }

    /// Today's and the latest-night values remain live and are never memoized.
    func historicalDashboardRecovery(on date: Date, key: String, calendar: Calendar) -> Double? {
        dashboardHistoryMemoizer.recovery(revision: dashboardHistoryRevision,
            sleepNeedHours: settings.sleepNeedHours, calendar: calendar, date: date) {
            let local = band.days.last { $0.dateKey == key }
            guard local?.state != "sleep_pending" else { return nil }
            let result = DatedRecovery.evaluate(day: local,
                priorDays: band.days, date: date, sleepNeedHours: settings.sleepNeedHours,
                calendar: calendar).result
            return result.score ?? whoopImportedDays[key]?.recovery
        }
    }

    var recordedNights: [RecordedNight] {
        let corrections = defaults.dictionary(forKey: SleepCorrectionStore.defaultsKey)
            as? [String: [Int]] ?? [:]
        return SleepCoach.recordedNights(days: band.days, sessions: band.summary?.sleepSessions ?? [],
            imported: whoopImportedDays, baselineHours: settings.sleepNeedHours, corrections: corrections)
    }

    func sleepPlan(nextWake: Date?) -> SleepRecommendation {
        if isPreview {
            return SleepCoach.recommendation(
                baseNeedHours: settings.sleepNeedHours,
                intent: settings.sleepIntent,
                debtHours: SleepCoach.sleepDebt(nights: SampleData.nights),
                wakeMinutes: SampleData.demoWakeMinutes,
                measuredEfficiency: SleepCoach.efficiency(nights: SampleData.nights),
                scheduledWake: nil
            )
        }
        let corrections = defaults.dictionary(forKey: SleepCorrectionStore.defaultsKey)
            as? [String: [Int]] ?? [:]
        return SleepCoach.livePlan(
            baseNeedHours: settings.sleepNeedHours,
            intent: settings.sleepIntent,
            days: band.days,
            sessions: band.summary?.sleepSessions ?? [],
            imported: whoopImportedDays,
            corrections: corrections,
            liveDayStrain: band.liveDayStrain,
            liveDayStrainDateKey: band.liveDayStrainDateKey,
            wakeMinutes: settings.wakeTimeMinutes,
            scheduledWake: nextWake,
            now: Date(),
            calendar: .current
        )
    }

    /// Independent transport readiness, historical synchronization, and metric calculation contract.
    var connectionStateContract: BandConnectionUIStateContract {
        band.connectionStateContract
    }

    func connectBand() {
        band.connect(
            sex: settings.sex, maxHR: maxHeartRate, restingHR: measuredRestingHR, needHours: settings.sleepNeedHours
        )
    }

    func unpairBand() {
        band.unpair()
    }

    func setBroadcastHeartRate(enabled: Bool) {
        band.setBroadcastHeartRate(enabled: enabled)
    }

    func rebootBand() {
        band.rebootBand()
    }

    /// Safely clears local downloaded health history and UI caches on this phone.
    /// Strictly non-destructive to hardware: on-band SPI flash memory is untouched.
    func clearLocalData() {
        if band.isConnected {
            band.readHistory()
        }
    }

    // MARK: - Activities

    /// Karvonen zones for a live session: resting HR comes from the override or
    /// the last measured resting value; max HR is never invented beyond the
    /// documented age estimate.
    var liveZones: [HRZone]? {
        guard let resting = settings.restingHROverride ?? band.summary?.restingHeartRate,
              let zones = Karvonen.zones(restingHR: resting, maxHR: maxHeartRate) else {
            return nil
        }
        return zones
    }

    @discardableResult
    func addActivity(_ activity: ManualActivity) -> Bool {
        let saved = activities.save(activity)
        activityWriteError = activities.lastManualWriteError
        if saved { manualActivities = activities.manualActivities() }
        return saved
    }

    func restoreMissingManualActivity(_ activity: ManualActivity) throws -> Bool {
        let restored = try activities.restoreMissingManual(activity)
        manualActivities = activities.manualActivities()
        return restored
    }

    func mergeManualActivities(ids: Set<UUID>, name: String) throws {
        _ = try activities.mergeManual(ids: ids, name: name)
        manualActivities = activities.manualActivities()
    }

    func undoManualActivityMerge(id: UUID) throws {
        try activities.undoManualMerge(id: id)
        manualActivities = activities.manualActivities()
    }

    @discardableResult
    func deleteActivity(id: UUID) -> Bool {
        let saved = activities.deleteManual(id: id)
        activityWriteError = activities.lastManualWriteError
        if saved { manualActivities = activities.manualActivities() }
        return saved
    }

    func deleteLiveActivity(id: UUID) {
        activities.deleteLive(id: id)
        liveActivities = activities.liveActivities()
    }

    func deleteDetectedActivity(_ session: ActivitySession) {
        detectedGeneration += 1
        let generation = detectedGeneration
        detectedBandActivities.removeAll { $0.id == session.id }
        let activityStore = activities
        activityQueue.async { [weak self] in
            activityStore.deleteDetected(session)
            let remaining = activityStore.detectedActivities()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.detectedGeneration == generation { self.detectedBandActivities = remaining }
                guard activityStore.isDetectedDeleted(session) else { return }
                self.band.recalculateRetainedMetrics()
                if self.settings.healthKitEnabled, self.health.state.isOn {
                    Task { [weak self] in await self?.health.deleteDetectedWorkouts(startTimes: [session.startUnix]) }
                }
            }
        }
    }

    @discardableResult
    func addLiveSession(_ record: LiveActivityRecord) -> ActivityStore.LiveSaveReceipt {
        activities.saveLive(record) { [weak self] saved in
            guard let self else { return }
            self.liveActivities = self.activities.liveActivities()
            if self.settings.healthKitEnabled, self.health.state.isOn {
                Task { [weak self] in await self?.health.export(live: saved) }
            }
        }
    }

    // MARK: - Dashboard layout

    /// What Home and Dashboard render, in the saved order. Hiding a row never
    /// removes it from `dashboardOrder`, so unhiding restores its position.
    var visibleDashboardRows: [DashboardRow] {
        settings.dashboardOrder.filter { !settings.hiddenDashboardRows.contains($0) }
    }

    func isDashboardRowHidden(_ row: DashboardRow) -> Bool {
        settings.hiddenDashboardRows.contains(row)
    }

    func setDashboardRow(_ row: DashboardRow, hidden: Bool) {
        var hiddenRows = settings.hiddenDashboardRows.filter { $0 != row }
        if hidden { hiddenRows.append(row) }
        settings.hiddenDashboardRows = hiddenRows
    }

    /// Moves a row one slot at a time within the FULL order, so a step across a
    /// hidden neighbour lands where the wearer pointed rather than being
    /// swallowed by it.
    func moveDashboardRow(_ row: DashboardRow, by offset: Int) {
        guard let from = settings.dashboardOrder.firstIndex(of: row) else { return }
        let to = from + offset
        guard settings.dashboardOrder.indices.contains(to) else { return }
        settings.dashboardOrder.swapAt(from, to)
    }

    func resetDashboardLayout() {
        settings.dashboardOrder = DashboardRow.allCases
        settings.hiddenDashboardRows = []
    }

    // MARK: - Apple Health

    /// The toggle is the only entry point: it requests permission, then
    /// exports anything already logged so nothing measured is lost.
    @MainActor
    func setHealthKit(_ enabled: Bool) {
        healthKitActivationTask?.cancel()
        healthKitActivationTask = nil
        settings.healthKitEnabled = enabled
        if enabled {
            healthKitActivationTask = Task { [weak self] in
                await self?.activateHealthKit(exportBacklog: true)
            }
        } else {
            // Invalidate the pending authorization before another task can resume.
            health.deactivate()
        }
    }

    var healthKitStatus: String { health.state.text }

    @MainActor
    private func activateHealthKit(exportBacklog: Bool) async {
        guard settings.healthKitEnabled, !Task.isCancelled else { return }
        guard await health.activate(), settings.healthKitEnabled,
              !Task.isCancelled, health.state.isOn, exportBacklog else { return }
        func mayContinue() -> Bool {
            settings.healthKitEnabled && health.state.isOn && !Task.isCancelled
        }
        await health.deleteDetectedWorkouts(startTimes: activities.deletedDetectedStartTimes())
        guard mayContinue() else { return }
        await health.export(detectedBandActivities.map(activitySessionForExport))
        for record in liveActivities {
            guard mayContinue() else { return }
            await health.export(live: record)
        }
        guard mayContinue() else { return }
        await health.exportNightlyMetrics(
            days: band.days,
            sessions: band.summary?.sleepSessions ?? [],
            excludedSleepSessionIDs: band.summary?.provisionalHeldWakeSessionIDs ?? [],
            excludedPendingBounds: band.summary?.provisionalHeldWakeBoundSessions ?? []
        )
    }

    func manualActivities(on dateKey: String) -> [ManualActivity] {
        manualActivities.filter { $0.dateKey == dateKey }
    }

    func liveActivities(on dateKey: String) -> [LiveActivityRecord] {
        liveActivities.filter { $0.dateKey == dateKey }
    }

    /// Band-detected sessions for a local day. Merges the persisted log with
    /// the latest capture so a session appears the moment a drain lands.
    func detectedActivities(on dateKey: String) -> [ActivitySession] {
        let merged = (band.summary?.activities ?? []) + detectedBandActivities
        let filtered = merged
            .filter { !activities.isDetectedDeleted($0) }
            .filter { JournalStore.dayKey(for: Date(timeIntervalSince1970: TimeInterval($0.startUnix))) == dateKey }
        // Only genuine duplicates collapse (same identity, or same kind with
        // substantial overlap). Consecutive and differently typed activities
        // are preserved; see ActivityDeduplication.
        return ActivityDeduplication.deduplicate(filtered)
    }

    // MARK: - Measured values shared by the health screens

    var lastCapture: CaptureSummary? { band.summary }

    /// Resting HR from the user's override, else the last measured quiet window.
    var measuredRestingHR: Double? {
        // Daytime capture lows are not interchangeable with overnight RHR.
        settings.restingHROverride ?? latestOvernightRestingHR
    }

    var recordedDayCount: Int { historyDays.count }

    var recoveryBaselineDayCount: Int { band.recoveryBaselineDayCount }

    var hasRecoveryBaseline: Bool {
        recoveryBaselineDayCount >= Recovery.minBaselineDays
    }

    /// Qualified GPS+HR running VO₂max trend (ACSM + HRR, 30-day median across
    /// >= 3 distinct qualifying run days) when available; otherwise Uth 2004
    /// passive estimate (15.3 × HRmax / HRrest). Never fabricates an estimate
    /// when required physiological anchors or running evidence are absent.
    var vo2Estimate: Double? {
        if let runningTrend = runningVO2Trend {
            return runningTrend.value
        }
        // Require a confirmed age or explicit maximum and an overnight anchor.
        guard let maxHR = settings.profileMaxHeartRate(),
              let resting = settings.restingHROverride ?? latestOvernightRestingHR else { return nil }
        return Hrv.vo2Max(maxHR: maxHR, restingHR: resting)
    }

    var vo2Source: VO2MaxSource? {
        vo2Estimate != nil ? .internalEstimate : nil
    }

    /// Use a dated night-associated resting measurement for fitness trends.
    /// A transient quiet daytime window is not an overnight resting HR.
    private var latestOvernightRestingHR: Double? {
        overnightRestingHR(asOf: Date())
    }

    private func overnightRestingHR(asOf date: Date) -> Double? {
        let key = JournalStore.dayKey(for: date)
        return band.days.lazy.filter {
            $0.dateKey <= key && DailyMetricPresentation.qualifiedRHR($0) != nil &&
                ($0.sleepEndUnix.map { Double($0) <= date.timeIntervalSince1970 } ?? ($0.dateKey <= key))
        }.max { $0.dateKey < $1.dateKey }?.restingHR
    }

    /// Provenance caption for the active VO₂max estimate.
    var vo2Basis: String? {
        guard vo2Estimate != nil else { return nil }
        if let runningTrend = runningVO2Trend {
            let runWord = runningTrend.qualifiedRuns == 1 ? "run" : "runs"
            return "ACSM + HRR · \(runningTrend.qualifiedRuns) GPS \(runWord) (30d)"
        }
        return settings.maxHROverride == nil
            ? "Uth 2004 · age-predicted max HR"
            : "Uth 2004 · configured max HR"
    }

    private func refreshRunningVO2(runs: [GPSRunRecord]) {
        let nowUnix = Int(Date().timeIntervalSince1970)
        let persisted = RunningVO2Evaluator.qualifiedObservations(from: runs, nowUnix: nowUnix)
            .sorted { $0.unix == $1.unix ? $0.runID.uuidString < $1.runID.uuidString : $0.unix > $1.unix }
        if qualifiedRunningVO2Observations != persisted {
            qualifiedRunningVO2Observations = persisted
        }
        let trend = RunningVO2Evaluator.trend(from: persisted, nowUnix: nowUnix)
        if runningVO2Trend != trend {
            runningVO2Trend = trend
        }

        let cutoff = nowUnix - 30 * 86_400
        runningVO2Expiry?.cancel()
        if let oldest = persisted.last(where: { $0.unix >= cutoff }) {
            let expiry = DispatchWorkItem { [weak self] in
                self?.refreshRunningVO2(runs: GPSRunRecorder.shared.savedRuns)
            }
            runningVO2Expiry = expiry
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(oldest.unix - cutoff + 1), execute: expiry)
        }

        let published = Set(persisted.map(\.runID))
        for run in runs where !published.contains(run.id) {
            guard run.endedAt.timeIntervalSince1970 >= Double(cutoff),
                  run.endedAt.timeIntervalSince1970 <= Double(nowUnix),
                  run.startedAt.timeIntervalSince1970 > 0, run.startedAt < run.endedAt,
                  let maxHR = settings.profileMaxHeartRate(on: run.startedAt),
                  let restingHR = settings.restingHROverride ?? overnightRestingHR(asOf: run.startedAt),
                  maxHR.isFinite, restingHR.isFinite,
                  Double(run.movingSeconds) / run.endedAt.timeIntervalSince(run.startedAt) >= RunningVO2Evaluator.minMovingFraction,
                  evaluatingRunningVO2RunIDs.insert(run.id).inserted else { continue }
            let startUnix = Int(run.startedAt.timeIntervalSince1970.rounded(.down))
            let endUnix = Int(run.endedAt.timeIntervalSince1970.rounded(.up))
            band.readHeartRateSamples(from: startUnix, through: endUnix) { [weak self] bandHR in
                guard let self else { return }
                self.evaluatingRunningVO2RunIDs.remove(run.id)
                let current = GPSRunRecorder.shared.savedRuns
                guard current.first(where: { $0.id == run.id }) == run,
                      self.settings.profileMaxHeartRate(on: run.startedAt) == maxHR,
                      (self.settings.restingHROverride ?? self.overnightRestingHR(asOf: run.startedAt)) == restingHR else {
                    self.refreshRunningVO2(runs: current)
                    return
                }
                let evaluation = RunningVO2Evaluator.evaluate(
                    run: run, bandHeartRates: bandHR, restingHR: restingHR, maxHR: maxHR
                )
                guard let obs = evaluation.observation else { return }
                var updated = run
                updated.vo2Observation = obs
                GPSRunRecorder.shared.updateRun(updated)
            }
        }
    }

    /// Recorded trailing seven calendar days, including known live-session
    /// intervals outside the last raw sync. Overlaps are never counted twice.
    func weeklyZoneMinutes(high: Bool) -> Double? {
        let days = MetricTimeline.make(days: band.days, live: liveActivities, manual: [],
            caloriesByDay: [:], ending: Date(), count: 7, sleepNeedHours: settings.sleepNeedHours)
        let metric: DetailMetric = high ? .zonesHigh : .zonesLow
        let values = days.compactMap { $0.value(metric) }
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    /// Active energy over the last capture's per-minute heart rates. Nil when
    /// the body data or a resting HR is missing — `caloriesDetail` names the gap.
    var captureActiveKcal: Double? {
        guard let summary = band.summary, !summary.heartRateSeries.isEmpty,
              let weight = settings.weightKG, let height = settings.heightCM, let age = settings.profileAge(),
              settings.sex != .unspecified,
              let resting = measuredRestingHR else { return nil }
        return Calories.activeKcal(
            hrPerMinute: summary.heartRateSeries,
            restingHR: resting,
            maxHR: maxHeartRate,
            weightKg: weight,
            heightCm: height,
            age: age,
            sex: settings.sex
        )
    }

    /// Why the calorie figure is absent, or what it is measured over.
    var caloriesDetail: String {
        if settings.weightKG == nil || settings.heightCM == nil {
            return "needs weight + height (Settings)"
        }
        if settings.sex == .unspecified {
            return "needs sex selection (Settings) for Keytel estimate"
        }
        if settings.profileAge() == nil { return "needs confirmed age (Settings)" }
        guard let summary = band.summary, !summary.heartRateSeries.isEmpty else {
            return "needs a capture"
        }
        guard measuredRestingHR != nil else { return "needs a measured resting HR" }
        return "last capture only · active kcal estimate (\(summary.heartRateSeries.count) HR bins); not daily total"
    }

    /// ACTIVE kcal of a detected session. Nil without body data; zero when the
    /// session never rose above the HR gate and had no measured walking cadence.
    func activeKcal(for session: ActivitySession) -> Double? {
        guard let weight = settings.weightKG, let height = settings.heightCM,
              let age = settings.profileAge(), let resting = measuredRestingHR else { return nil }
        return Calories.sessionActiveKcal(
            meanHR: session.meanHR,
            steps: session.steps,
            minutes: session.minutes,
            restingHR: resting,
            maxHR: maxHeartRate,
            weightKg: weight,
            heightCm: height,
            age: age,
            sex: settings.sex
        )
    }

    func activeKcal(for record: LiveActivityRecord) -> Double? {
        guard let weight = settings.weightKG, let height = settings.heightCM,
              let age = settings.profileAge(), let resting = measuredRestingHR else { return nil }
        return Calories.sessionActiveKcal(
            meanHR: record.meanHR,
            steps: 0,
            minutes: record.minutes,
            restingHR: resting,
            maxHR: maxHeartRate,
            weightKg: weight,
            heightCm: height,
            age: age,
            sex: settings.sex
        )
    }

    private func persistSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: settingsKey)
        }
    }

    @discardableResult
    func refreshJournal() -> Result<[String: JournalEntry], JournalStore.Failure> {
        let result = journal.snapshot()
        switch result {
        case .success(let entries):
            journalEntries = entries
            journalPersistenceError = nil
        case .failure(let error):
            // Preserve the last successfully read projection.
            journalPersistenceError = error
        }
        return result
    }

    @discardableResult
    func saveJournal(_ entry: JournalEntry, expecting expectation: JournalStore.SaveExpectation = .currentOrNew)
        -> Result<[String: JournalEntry], JournalStore.Failure> {
        let result = journal.save(entry, expecting: expectation)
        switch result {
        case .success(let entries):
            journalEntries = entries
            journalPersistenceError = nil
        case .failure(let error):
            // Never reload a failed read as an empty published archive.
            journalPersistenceError = error
        }
        return result
    }

    func todayEntry() -> JournalEntry? {
        journalEntries[JournalStore.dayKey(for: Date())]
    }
}


/// Issue #160: persistent sleep presentation lifecycle. This is deliberately
/// independent of the detector: a quiet period alone must never activate UI.
enum SleepLifecyclePhase: String, Codable, Equatable {
    case idle
    case detected
    case provisionalWake
    case processing
    case journalPending
    case completed
}

struct SleepLifecycleSnapshot: Codable, Equatable {
    var phase: SleepLifecyclePhase = .idle
    var sessionID: String?
    var confirmedStartUnix: Int?
    var endedAtUnix: Int?
    var journalPresented: Bool = false

    /// Only a detector-confirmed session can start a pending sleep card.
    mutating func confirm(sessionID: String, startUnix: Int) {
        guard !sessionID.isEmpty, startUnix > 0 else { return }
        guard phase == .idle || phase == .completed || phase == .provisionalWake else { return }
        // A replayed or re-analyzed finalized session must not bring back the
        // Sleep Detected card or overwrite the last acknowledged journal.
        if phase == .completed || phase == .provisionalWake {
            // A provisional wake has not set endedAtUnix yet.
            let observedEnd = self.sessionID?.split(separator: "-").last.flatMap { Int($0) }
            let previousEnd = endedAtUnix ?? (phase == .provisionalWake ? observedEnd : nil)
            guard self.sessionID != sessionID, let previousEnd,
                  let previousStart = confirmedStartUnix, previousEnd > previousStart,
                  startUnix >= previousEnd else { return }
        }
        self.sessionID = sessionID
        confirmedStartUnix = startUnix
        endedAtUnix = nil
        journalPresented = false
        phase = .detected
    }

    /// A history refresh can move either boundary of the same active night.
    mutating func reconcileDetectedWindow(_ period: SleepPeriod, id: String) -> Bool {
        guard phase == .detected || phase == .provisionalWake,
              sessionID != id, let start = confirmedStartUnix,
              let endText = sessionID?.split(separator: "-").last, let end = Int(endText),
              start <= period.endUnix, period.startUnix < end else { return false }
        sessionID = id
        confirmedStartUnix = period.startUnix
        return true
    }

    /// Delayed historical data can extend or shift an un-edited night even after
    /// an earlier partial drain crossed the provisional wake observation window.
    mutating func reconcileAutomaticExtension(
        _ period: SleepPeriod, id: String, isEdited: Bool, isOngoing: Bool
    ) -> Bool {
        guard !isEdited,
              phase == .processing || phase == .journalPending || phase == .completed,
              sessionID != id, let start = confirmedStartUnix, let previousEnd = endedAtUnix else { return false }
        let updatedEnd = period.endUnix + 1
        // A qualified replay can remove an awake prefix from a finalized
        // night. Update its identity without reopening an acknowledged journal.
        if !isOngoing, period.startUnix >= start, updatedEnd <= previousEnd,
           period.startUnix < updatedEnd, period.startUnix > start || updatedEnd < previousEnd {
            sessionID = id
            confirmedStartUnix = period.startUnix
            endedAtUnix = updatedEnd
            return true
        }
        let extendsSameNight = period.startUnix < previousEnd && updatedEnd > previousEnd
        let shiftsOnsetEarlier = period.startUnix < start && updatedEnd >= previousEnd
        guard extendsSameNight || shiftsOnsetEarlier else { return false }
        sessionID = id
        confirmedStartUnix = period.startUnix
        journalPresented = false
        if isOngoing {
            endedAtUnix = nil
            phase = .detected
        } else {
            endedAtUnix = updatedEnd
            phase = .processing
        }
        return true
    }

    mutating func completeWhenSuperseded(by start: Int) {
        guard phase == .detected || phase == .provisionalWake,
              let id = sessionID, let endText = id.split(separator: "-").last,
              let end = Int(endText), start >= end else { return }
        self.end(sessionID: id, at: end)
        finishProcessing(sessionID: id, hasJournalQuestions: false)
    }

    mutating func observeProvisionalWake(sessionID: String) {
        guard phase == .detected, self.sessionID == sessionID else { return }
        phase = .provisionalWake
    }

    mutating func resume(sessionID: String) {
        guard (phase == .provisionalWake || phase == .detected), self.sessionID == sessionID else { return }
        phase = .detected
    }

    /// A wake-time tap completes processing for the displayed automatic session.
    /// The stored end remains the measured boundary and can reconcile after sync.
    mutating func finishAutomaticSession(_ session: SleepSession, expectedSessionID: String?) -> Bool {
        let id = session.lifecycleID
        guard !session.isEdited, expectedSessionID == id, sessionID == id,
              phase == .detected || phase == .provisionalWake else { return false }
        end(sessionID: id, at: session.endUnix)
        return phase == .processing
    }

    /// Recovers from a stranded `.processing` phase when wake is still pending
    /// (for example after relaunch or a resumed bathroom awakening past an
    /// earlier premature manual End Sleep).
    mutating func reopenIfWakePending(sessionID: String, startUnix: Int, isOngoing: Bool) {
        guard phase == .processing, !sessionID.isEmpty, startUnix > 0 else { return }
        if self.sessionID != sessionID {
            guard let ended = endedAtUnix,
                  let newEnd = sessionID.split(separator: "-").last.flatMap({ Int($0) }),
                  newEnd > ended else { return }
        }
        self.sessionID = sessionID
        confirmedStartUnix = startUnix
        endedAtUnix = nil
        phase = isOngoing ? .detected : .provisionalWake
    }

    /// Explicit manual-end entry when the UI card is still in `.idle` or `.completed`
    /// while a new morning session is awaiting wake confirmation.
    mutating func beginManualEnd(sessionID: String, startUnix: Int, at unix: Int) {
        guard !sessionID.isEmpty, startUnix > 0, unix > startUnix else { return }
        self.sessionID = sessionID
        confirmedStartUnix = startUnix
        endedAtUnix = unix
        journalPresented = false
        phase = .processing
    }

    /// Both automatic and manual End Sleep use this idempotent transition.
    mutating func end(sessionID: String, at unix: Int, resultingSessionID: String? = nil) {
        guard phase == .detected || phase == .provisionalWake, self.sessionID == sessionID,
              let start = confirmedStartUnix, unix > start else { return }
        self.sessionID = resultingSessionID ?? sessionID
        endedAtUnix = unix
        phase = .processing
    }

    /// Called only after the production sleep report has been persisted.
    mutating func finishProcessing(sessionID: String, hasJournalQuestions: Bool) {
        guard phase == .processing, self.sessionID == sessionID else { return }
        phase = hasJournalQuestions ? .journalPending : .completed
    }

    /// Prevent repeated journal prompts after app restart or refresh.
    mutating func acknowledgeJournal(sessionID: String) {
        guard phase == .journalPending, self.sessionID == sessionID else { return }
        journalPresented = true
        phase = .completed
    }
}

/// Small persistence boundary; no health data or sleep estimates are fabricated.
struct SleepLifecyclePersistence {
    static let key = "strap.sleep.lifecycle.v1"
    let defaults: UserDefaults

    func load() -> SleepLifecycleSnapshot {
        guard let data = defaults.data(forKey: Self.key),
              let snapshot = try? JSONDecoder().decode(SleepLifecycleSnapshot.self, from: data)
        else { return SleepLifecycleSnapshot() }
        return snapshot
    }

    func save(_ snapshot: SleepLifecycleSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: Self.key)
    }
}


/// Conservative personal trend notification, not a clinical threshold or diagnosis.
enum RestingHRTrendAlert {
    static let minimumPriorNights = 7
    static let elevationBPM = 10.0
    static func isElevated(current: DayMetrics, prior: [DayMetrics]) -> Bool {
        func qualified(_ day: DayMetrics) -> Double? {
            guard day.state == "sleep", day.sleepDurationReliable == true,
                  (day.restingHRWindowSeconds ?? 0) >= 300,
                  let hr = day.restingHR, hr.isFinite, (35...220).contains(hr) else { return nil }
            return hr
        }
        guard let currentHR = qualified(current) else { return false }
        let groups = Dictionary(grouping: prior.filter { $0.dateKey < current.dateKey }, by: \.dateKey)
        let values = groups.keys.sorted().suffix(30).compactMap { key -> Double? in
            guard let rows = groups[key], rows.count == 1, let row = rows.first else { return nil }
            return qualified(row)
        }
        guard values.count >= minimumPriorNights else { return false }
        return currentHR - Stats.median(values) >= elevationBPM
    }
}
