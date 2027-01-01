import CoreLocation
import Foundation

/// Workout recorder supporting both GPS and non-GPS activities.
/// Uses iPhone GPS for outdoor activities; records HR and time for all activities.
final class WorkoutRecorder: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = WorkoutRecorder()

    @Published private(set) var phase: WorkoutPhase = .idle
    @Published private(set) var elapsedSeconds: Int = 0
    @Published private(set) var liveHeartRateSummary = LiveHeartRateSummary()
    @Published private(set) var gpsAvailability: WorkoutGPSAvailability = .off
    @Published private(set) var locationAccess: WorkoutGPSAvailability = .waitingForPermission
    @Published private(set) var saveFailed = false

    struct LiveHeartRateSummary: Equatable {
        private var total = 0
        private var count = 0
        private(set) var maximum: Int?
        var average: Int? { count == 0 ? nil : total / count }

        mutating func add(_ bpm: Int) {
            total += bpm
            count += 1
            maximum = max(maximum ?? bpm, bpm)
        }
    }

    /// The graph uses the same timestamped samples that are written to exports.
    var recentHeartRate: ArraySlice<WorkoutExportHeartRate> { exportHeartRate.suffix(1800) }
    @Published private(set) var liveCalories: Int?
    @Published private(set) var liveActivityStrain: Double?
    @Published private(set) var distanceMeters: Double = 0
    @Published private(set) var splitSeconds: [Int] = []
    @Published private(set) var status: String = "Ready"
    struct LiveStepSummary: Equatable {
        let steps: Int
        let cadenceSPM: Double?
        let observedAt: Date
        let isEstimated: Bool
    }

    @Published private(set) var currentSession: WorkoutSession?
    @Published private(set) var route: [CLLocation] = []
    @Published private(set) var savedWorkouts: [WorkoutSession] = []
    @Published private(set) var liveStepSummary: LiveStepSummary?
    @Published var autoPauseEnabled: Bool = false
    @Published var voiceCuesEnabled: Bool = false
    @Published var autoDetectionMode: GymExerciseIntelligence.AutoDetectionMode = .on
    @Published var allowedTemplateExercises: Set<GymExerciseIntelligence.ExerciseKind>? = nil
    @Published var restCountdownTargetSeconds: Int = 90
    @Published private(set) var restCountdown: WorkoutRestCountdown?
    @Published private(set) var lastRestCountdownEvents: [WorkoutRestCountdown.Event] = []
    @Published private(set) var lastDetectedSet: GymExerciseIntelligence.ExerciseSetSegment?
    @Published var intervalPlan: WorkoutIntervalPlan?
    @Published var ghostTargetPaceSecondsPerKm: Double?
    @Published private(set) var isAutoPaused: Bool = false
    @Published private(set) var manualLapSeconds: [Int] = []
    @Published private(set) var intervalProgress: WorkoutIntervalPlan.Progress?
    @Published private(set) var ghostEvaluation: GhostRunEvaluation?

    var liveStepSessionSnapshot: ((UUID, Date) -> LiveStepSummary?)?
    var liveStepSessionFinalizer: ((UUID, Bool, Date) -> LiveStepSummary?)?

    private var pendingFinish: WorkoutSession?
    private var recoveredFinishOnly = false
    private let history: WorkoutHistory
    private let now: () -> Date
    private let notifyStrava: (WorkoutSession, Bool) -> Void
    private let exportRunToHealth: Bool
    private let manager = CLLocationManager()
    private var activeSince: Date?
    private var accumulated: TimeInterval = 0
    private var lastFix: CLLocation?
    private var nextSplitMeters: Double = 1000
    private var lastSplitElapsed: Int = 0
    private var trackRoute: Bool = true
    private var gpsEnabled: Bool = false
    private var locationServicesEnabled = true

    // Profile data for accurate calorie/HR/strain calculations
    private var profileWeightKg: Double?
    private var profileMaxHR: Double?
    private var profileRestingHR: Double?
    private var profileSex: Sex?
    private var profileHeightCm: Double?
    private var profileAge: Int?

    private var heartRateSamples: [Int] = []
    private var exportHeartRate: [WorkoutExportHeartRate] = []
    private var exportPauses: [WorkoutExportPause] = []
    private var exportPauseStarted: Date?
    private var calorieShadow = WorkoutCalorieShadowCapture()
    private var energyTotal = 0.0
    private var activityTRIMP = 0.0
    private var lastEnergySample: (at: Date, bpm: Int)?
    private var autoPauseMonitor = WorkoutAutoPauseMonitor()
    private var voiceCueEngine: WorkoutVoiceCueEngine
    private var lastAnnouncedIntervalID: String?
    private var lastAnnouncedZone: Int?
    private var lastLapElapsed = 0

    override convenience init() {
        self.init(history: WorkoutHistory())
    }

    init(
        history: WorkoutHistory,
        now: @escaping () -> Date = { Date() },
        exportRunToHealth: Bool = true,
        voiceSpeakOverride: ((String) -> Void)? = nil,
        notifyStrava: @escaping (WorkoutSession, Bool) -> Void = { session, exportsHealth in
            Task { @MainActor in
                await StravaDirectSyncManager.shared.enqueueIfPermitted(
                    workoutSession: session,
                    savedToHealthKit: exportsHealth && RecordedRunHealthRelay.shared.hasCompletedOrPartialExport(sessionID: session.id)
                )
            }
        }
    ) {
        self.notifyStrava = notifyStrava
        self.history = history
        self.now = now
        self.exportRunToHealth = exportRunToHealth
        self.voiceCueEngine = WorkoutVoiceCueEngine(speakOverride: voiceSpeakOverride)
        super.init()
        savedWorkouts = history.all()
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 3
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.delegate = self
        // Recovery never auto-exports, and does not synthesize missing active-recorder state.
        do {
            if let intent = try history.pendingFinish() {
                if savedWorkouts.contains(intent) {
                    _ = history.clearPendingFinish(id: intent.id)
                } else {
                    pendingFinish = intent
                    currentSession = intent
                    elapsedSeconds = intent.metrics.elapsedSeconds
                    distanceMeters = intent.metrics.distanceMeters
                    recoveredFinishOnly = true
                    saveFailed = true
                    phase = .paused
                    status = "Workout finish recovered. Retry saving or discard."
                }
            }
        } catch {
            status = "Workout finish archive unavailable; existing data preserved."
        }
    }

    func updateProfile(weightKg: Double?, maxHR: Double?, restingHR: Double?, sex: Sex?, heightCm: Double?, age: Int?) {
        self.profileWeightKg = weightKg
        self.profileMaxHR = maxHR
        self.profileRestingHR = restingHR
        self.profileSex = sex
        self.profileHeightCm = heightCm
        self.profileAge = age
    }

    func start(activity: ActivityKind, trackRoute: Bool) {
        guard phase == .idle || phase == .discarded || phase == .saved else { return }

        self.trackRoute = trackRoute && Self.activitySupportsGPS(activity)

        // Reset state
        phase = .preparing
        elapsedSeconds = 0
        distanceMeters = 0
        splitSeconds = []
        route = []
        lastFix = nil
        accumulated = 0
        nextSplitMeters = 1000
        lastSplitElapsed = 0
        heartRateSamples = []
        exportHeartRate = []
        liveHeartRateSummary = LiveHeartRateSummary()
        saveFailed = false
        exportPauses = []
        exportPauseStarted = nil
        calorieShadow = WorkoutCalorieShadowCapture()
        energyTotal = 0
        activityTRIMP = 0
        liveCalories = nil
        liveActivityStrain = nil
        liveStepSummary = nil
        lastEnergySample = nil
        restCountdown = nil
        lastRestCountdownEvents = []
        lastDetectedSet = nil
        autoPauseMonitor.reset()
        isAutoPaused = false
        manualLapSeconds = []
        lastLapElapsed = 0
        lastAnnouncedIntervalID = nil
        lastAnnouncedZone = nil
        intervalProgress = intervalPlan?.evaluate(elapsedSeconds: 0)
        ghostEvaluation = nil

        let startedAt = now()
        activeSince = startedAt
        currentSession = WorkoutSession(
            id: UUID(),
            activityKind: activity.rawValue,
            activityLabel: activity.label,
            startedAt: startedAt,
            hasGPS: self.trackRoute,
            autoDetectionMode: autoDetectionMode.rawValue,
            allowedTemplateExercises: allowedTemplateExercises.map { $0.map(\.rawValue).sorted() }
        )
        phase = .recording
        reconcileGPS(requestPermission: true)
    }

    static func activitySupportsGPS(_ activity: ActivityKind) -> Bool {
        switch activity {
        case .run, .outdoorRun, .trailRun, .intervalRun,
             .walk, .hiking, .cycling, .mountainBiking,
             .crossCountrySkiing, .skiing, .snowboarding,
             .rowing, .sailing, .kayaking, .canoeing,
             .golf, .horsebackRiding, .mountaineering,
             .obstacleCourseRacing, .parkour:
            return true
        default:
            return false
        }
    }

    func pause() {
        pause(automatic: false)
    }

    func pause(automatic: Bool) {
        guard phase == .recording else { return }
        if !automatic {
            autoPauseMonitor.markManualPause()
            isAutoPaused = false
        } else {
            isAutoPaused = true
        }
        let pausedAt = now()
        freezeTime(at: pausedAt)
        exportPauseStarted = pausedAt
        breakEnergyInterval()
        lastFix = nil
        phase = .paused
        reconcileGPS()
        status = automatic ? "Auto-paused" : "Paused"
        if automatic { voiceCueEngine.announce("Auto paused.", enabled: voiceCuesEnabled) }
    }

    func resume() {
        resume(automatic: false)
    }

    func resume(automatic: Bool) {
        guard phase == .paused, !recoveredFinishOnly else { return }
        if let intent = pendingFinish {
            guard !automatic, history.clearPendingFinish(id: intent.id) else { return }
            pendingFinish = nil
        }
        if !automatic {
            autoPauseMonitor.markManualResume()
        }
        isAutoPaused = false
        let resumedAt = now()
        breakEnergyInterval()
        activeSince = resumedAt
        if let pause = exportPauseStarted, resumedAt > pause {
            exportPauses.append(.init(start: pause, end: resumedAt))
        }
        exportPauseStarted = nil
        lastFix = nil
        saveFailed = false
        phase = .recording
        reconcileGPS()
        if automatic { voiceCueEngine.announce("Resumed.", enabled: voiceCuesEnabled) }
    }

    func recordManualLap() {
        guard phase == .recording || phase == .paused else { return }
        refreshElapsed()
        let lapDur = max(0, elapsedSeconds - lastLapElapsed)
        manualLapSeconds.append(lapDur)
        lastLapElapsed = elapsedSeconds
        voiceCueEngine.announce("Lap \(manualLapSeconds.count) recorded.", enabled: voiceCuesEnabled)
    }

    func recordLiveStepSummary(_ summary: LiveStepSummary?) {
        guard phase == .recording || phase == .paused else { return }
        liveStepSummary = summary
    }

    func startRestCountdown(seconds: Int? = nil) {
        let target = seconds ?? restCountdownTargetSeconds
        guard target > 0 else { return }
        restCountdownTargetSeconds = target
        restCountdown = WorkoutRestCountdown(targetSeconds: target)
        lastRestCountdownEvents = []
    }

    @discardableResult
    func tickRestCountdown(elapsedSeconds: Int = 1) -> [WorkoutRestCountdown.Event] {
        guard var timer = restCountdown else { return [] }
        let events = timer.tick(elapsedSeconds: elapsedSeconds)
        restCountdown = timer.isCompleted ? nil : timer
        lastRestCountdownEvents = events
        return events
    }

    func cancelRestCountdown() {
        restCountdown = nil
        lastRestCountdownEvents = []
    }

    func recordDetectedSet(_ segment: GymExerciseIntelligence.ExerciseSetSegment) {
        guard phase == .recording || phase == .paused else { return }
        lastDetectedSet = segment
        startRestCountdown()
    }

    func stop(save: Bool = true) {
        guard phase == .recording || phase == .paused else { return }
        let endDate = pendingFinish?.endedAt ?? now()
        if !save, let intent = pendingFinish, !history.clearPendingFinish(id: intent.id) {
            status = "Could not discard the saved finish request."
            return
        }
        if phase == .recording {
            freezeTime(at: endDate)
            exportPauseStarted = endDate
        }
        phase = save ? .saving : .discarded
        lastFix = nil
        breakEnergyInterval()
        reconcileGPS()

        if save, let original = currentSession {
            var session = pendingFinish ?? original
            let kind = WorkoutActivityAttributes.displayKind(session.activityKind)
            let eligibleForStepEstimate = (kind == .walking || kind == .running)
            if pendingFinish == nil {
                session.endedAt = endDate
                session.phase = .saved
                let finalizedSteps = eligibleForStepEstimate
                    ? liveStepSessionSnapshot?(session.id, endDate) ?? liveStepSummary
                    : nil
                session.metrics = WorkoutMetrics(
                    elapsedSeconds: elapsedSeconds,
                    distanceMeters: distanceMeters,
                    averageHeartRate: liveHeartRateSummary.average,
                    maximumHeartRate: liveHeartRateSummary.maximum,
                    calories: liveCalories,
                    activityStrain: liveActivityStrain,
                    splits: buildSplits(),
                    steps: finalizedSteps?.steps,
                    cadenceSPM: finalizedSteps?.cadenceSPM,
                    stepsAreEstimated: finalizedSteps?.isEstimated
                )
                session.route = route.map { loc in
                    WorkoutRoutePoint(
                        latitude: loc.coordinate.latitude,
                        longitude: loc.coordinate.longitude,
                        unix: loc.timestamp.timeIntervalSince1970,
                        accuracyMeters: loc.horizontalAccuracy,
                        heartRate: nil // HR is sampled separately
                    )
                }
                session.exportHeartRate = exportHeartRate
                var pauses = exportPauses
                if let pause = exportPauseStarted, endDate > pause {
                    pauses.append(.init(start: pause, end: endDate))
                }
                session.exportPauses = pauses
                pendingFinish = session
                if let finalizedSteps { liveStepSummary = finalizedSteps }
            }
            let commit = history.commitFinish(session)
            guard commit != .rejected else {
                saveFailed = true
                status = "Workout couldn’t be saved."
                phase = .paused
                return
            }
            saveFailed = false
            exportPauseStarted = nil
            _ = history.clearPendingFinish(id: session.id)
            pendingFinish = nil
            recoveredFinishOnly = false
            if commit == .inserted {
                _ = liveStepSessionFinalizer?(session.id, eligibleForStepEstimate, endDate)
            }
            // Separate diagnostic evidence, after the ordinary workout save succeeds.
            if commit == .inserted, exportRunToHealth, let evidence = calorieShadow.evidence(for: session),
               let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                do { try WorkoutCalorieShadowCapture.write(evidence, support: support) }
                catch { BLEDiagnosticLog.shared.log("Calorie shadow diagnostic write failed; workout preserved") }
            }
            savedWorkouts = history.all()
            // Deliver saved runs to the opt-in Health relay without opening Integrations.
            // WorkoutPort can then auto-sync the Health workout to Strava when configured.
            // The relay owns deduplication, authorization and failure status; local save is final.
            if commit == .inserted, exportRunToHealth {
                Task { @MainActor in
                    if RecordedRunHealthRelay.activityType(session.activityKind) == .running {
                        await RecordedRunHealthRelay.shared.export(session)
                    }
                }
            }
            currentSession = session
            phase = .saved
            status = String(format: "Saved · %.2f km · %d:%02d", distanceMeters / 1000, elapsedSeconds / 60, elapsedSeconds % 60)
            if commit == .inserted { notifyStrava(session, exportRunToHealth) }
        } else {
            pendingFinish = nil
            recoveredFinishOnly = false
            if let discardedID = currentSession?.id {
                _ = liveStepSessionFinalizer?(discardedID, false, endDate)
            }
            saveFailed = false
            liveStepSummary = nil
            liveHeartRateSummary = LiveHeartRateSummary()
            heartRateSamples.removeAll()
            exportHeartRate.removeAll()
            route.removeAll()
            currentSession = nil
            phase = .discarded
            status = "Discarded"
        }
    }

    func discard() {
        stop(save: false)
    }

    private func refreshElapsed() {
        guard phase == .recording else { return }
        let date = now()
        let active = activeSince.map { max(0, date.timeIntervalSince($0)) } ?? 0
        elapsedSeconds = Int((accumulated + active).rounded(.down))
    }

    private func freezeTime(at date: Date) {
        if let activeSince { accumulated += max(0, date.timeIntervalSince(activeSince)) }
        activeSince = nil
        elapsedSeconds = Int(accumulated.rounded(.down))
    }

    /// Refresh elapsed time, interval progression & ghost pace for the workout screen and Live Activity bridge.
    func tick() {
        refreshElapsed()
        if let intervalPlan {
            let next = intervalPlan.evaluate(elapsedSeconds: elapsedSeconds)
            if next.identifier != lastAnnouncedIntervalID {
                lastAnnouncedIntervalID = next.identifier
                if phase == .recording {
                    let msg = next.phase == .complete
                        ? "Intervals complete."
                        : "\(next.phase.rawValue) \(next.round > 0 ? "round \(next.round) of \(next.totalRounds)" : "")"
                    voiceCueEngine.announce(msg, enabled: voiceCuesEnabled)
                }
            }
            intervalProgress = next
        } else {
            intervalProgress = nil
        }
        if let targetPace = ghostTargetPaceSecondsPerKm {
            ghostEvaluation = GhostRunEvaluation.evaluate(
                targetPaceSecondsPerKm: targetPace,
                elapsedSeconds: elapsedSeconds,
                actualDistanceMeters: distanceMeters
            )
        } else {
            ghostEvaluation = nil
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    func setVisualCaptureRoute(_ points: [CLLocation]) {
        route = points
        distanceMeters = zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(from: $1.1) }
    }
    #endif

    /// Test-only helper to simulate elapsed time without waiting.
    func setElapsedForTesting(_ seconds: Int) {
        elapsedSeconds = seconds
        accumulated = TimeInterval(seconds)
        activeSince = now()
    }

    func addHeartRateSample(_ hr: Int, observedAt: Date = Date()) {
        guard phase == .recording else { return }
        guard (35...220).contains(hr), observedAt.timeIntervalSinceReferenceDate.isFinite else {
            breakEnergyInterval()
            return
        }
        let unix = observedAt.timeIntervalSince1970
        guard let activeSince, observedAt >= activeSince,
              exportHeartRate.last.map({ unix > $0.unix }) ?? true else { return }
        heartRateSamples.append(hr)
        exportHeartRate.append(.init(unix: unix, bpm: hr))
        liveHeartRateSummary.add(hr)
        calorieShadow.append(hr: hr, at: observedAt, anchors: shadowAnchors)
        // Never charge an interval through a pause, invalid reading or
        // long BLE gap. Use the same established Keytel/BMR/gate as the
        // analysis engine; accumulate only bounded observed intervals.
        if let previous = lastEnergySample {
            let delta = observedAt.timeIntervalSince(previous.at)
            // Same independent TRIMP scaling as the former saved-workout
            // estimator, but accumulated only across observed active intervals.
            if delta <= 30,
               let maximum = profileMaxHR, let resting = profileRestingHR,
               maximum.isFinite, resting.isFinite, resting > 0, maximum > resting {
                let reserve = min(1, max(0, (Double(previous.bpm) - resting) / (maximum - resting)))
                activityTRIMP += (delta / 60) * reserve * 0.64 * exp(1.92 * reserve)
                let strain = min(21, activityTRIMP / 10)
                if strain.isFinite, liveActivityStrain != strain { liveActivityStrain = strain }
            }
            if delta <= 30,
               let weight = profileWeightKg, let height = profileHeightCm,
               let age = profileAge, let sex = profileSex,
               let resting = profileRestingHR, let maximum = profileMaxHR,
               let bmr = Calories.bmrKcalPerDay(weightKg: weight, heightCm: height, age: Double(age), sex: sex),
               let gate = Calories.gateHR(restingHR: resting, maxHR: maximum) {
                let rate = Double(previous.bpm) >= gate
                    ? max(0, Calories.keytelKcalPerS(hr: Double(previous.bpm), maxHR: maximum,
                                                    weightKg: weight, age: Double(age), sex: sex) - bmr / 86400)
                    : 0
                energyTotal += rate * delta
                if energyTotal.isFinite, energyTotal < Double(Int32.max) {
                    let rounded = Int(energyTotal.rounded())
                    if liveCalories != rounded { liveCalories = rounded }
                }
            }
        }
        lastEnergySample = (observedAt, hr)
        if let resting = profileRestingHR, let maximum = profileMaxHR,
           let zones = Karvonen.zones(restingHR: resting, maxHR: maximum),
           let zone = Karvonen.zoneIndex(heartRate: Double(hr), zones: zones) {
            if let prevZone = lastAnnouncedZone, prevZone != zone {
                voiceCueEngine.announce("Heart rate zone \(zone + 1).", enabled: voiceCuesEnabled)
            }
            lastAnnouncedZone = zone
        }
    }

    private var shadowAnchors: WorkoutCalorieShadowCapture.Anchors? {
        guard let weight = profileWeightKg, let height = profileHeightCm, let age = profileAge,
              let sex = profileSex, let resting = profileRestingHR, let maximum = profileMaxHR,
              Calories.bmrKcalPerDay(weightKg: weight, heightCm: height, age: Double(age), sex: sex) != nil,
              Calories.gateHR(restingHR: resting, maxHR: maximum) != nil else { return nil }
        let baseline = sex == .male ? 0 : (sex == .female ? 1 : 2)
        return .init(profile: .init(weightKg: weight, heightCm: height, age: Double(age), sex: sex,
                                   recoveredBaseline: baseline), restingHR: resting, maxHR: maximum)
    }

    func breakEnergyInterval() {
        lastEnergySample = nil
        if phase == .recording || phase == .paused || phase == .saving { calorieShadow.interrupt() }
    }

    private func buildSplits() -> [WorkoutSplit] {
        var splits: [WorkoutSplit] = []
        var currentSplitHR: [Int] = []
        var splitIndex = 1

        // This is simplified - real implementation would track per-km splits during GPS recording
        for (index, hr) in heartRateSamples.enumerated() {
            currentSplitHR.append(hr)
            // Rough estimate: every ~100 samples at 1Hz = ~1km for running
            if currentSplitHR.count >= 100 && distanceMeters >= Double(splitIndex) * 1000 {
                let avgSplitHR = currentSplitHR.reduce(0, +) / currentSplitHR.count
                splits.append(WorkoutSplit(
                    index: splitIndex,
                    distanceMeters: Double(splitIndex) * 1000,
                    elapsedSeconds: min(elapsedSeconds, index + 1),
                    averageHeartRate: avgSplitHR
                ))
                splitIndex += 1
                currentSplitHR = []
            }
        }
        return splits
    }

    func deleteWorkout(id: UUID) {
        guard history.delete(id: id) else {
            status = "Could not delete workout."
            return
        }
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            WorkoutCalorieShadowCapture.remove(id: id, support: support)
        }
        savedWorkouts = history.all()
    }

    func requestLocationAccess() {
        if locationAccess == .waitingForPermission { manager.requestWhenInUseAuthorization() }
    }

    private func reconcileGPS(requestPermission: Bool = false) {
        let access = WorkoutGPSAvailability.resolve(
            tracking: true, servicesEnabled: locationServicesEnabled,
            authorization: manager.authorizationStatus
        )
        if locationAccess != access { locationAccess = access }
        let availability = trackRoute ? access : .off
        if gpsAvailability != availability { gpsAvailability = availability }

        let shouldRecord = (phase == .recording || (phase == .paused && isAutoPaused)) && availability == .available
        if shouldRecord != gpsEnabled {
            gpsEnabled = shouldRecord
            if shouldRecord { manager.startUpdatingLocation() }
            else { manager.stopUpdatingLocation(); lastFix = nil }
        }
        guard phase == .recording else { return }
        status = availability.message ?? "Recording · GPS accuracy filtered"
        if requestPermission && availability == .waitingForPermission { requestLocationAccess() }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        reconcileGPS()
        refreshLocationServices()
    }

    func refreshLocationServices() {
        // This system-wide query may block while Core Location wakes up.
        DispatchQueue.global(qos: .userInitiated).async {
            let enabled = CLLocationManager.locationServicesEnabled()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.locationServicesEnabled != enabled else { return }
                self.locationServicesEnabled = enabled
                self.reconcileGPS()
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard (phase == .recording || (phase == .paused && isAutoPaused)), gpsEnabled else { return }
        for fix in locations {
            guard fix.horizontalAccuracy > 0, fix.horizontalAccuracy <= 30,
                  abs(fix.timestamp.timeIntervalSinceNow) <= 10,
                  fix.coordinate.latitude.isFinite, fix.coordinate.longitude.isFinite else { continue }
            // Reject buffered fixes from before the current active/pause
            // segment before they reach the automation state machine.
            guard let segmentStart = (phase == .recording ? activeSince : exportPauseStarted),
                  fix.timestamp >= segmentStart else { continue }
            let deltaFromPrev = lastFix.map { fix.distance(from: $0) } ?? 0
            let action = autoPauseMonitor.observe(
                speedMPS: fix.speed,
                distanceDeltaMeters: deltaFromPrev,
                at: fix.timestamp,
                enabled: autoPauseEnabled,
                isRecording: phase == .recording,
                isPaused: phase == .paused
            )
            if action == .autoPause {
                pause(automatic: true)
                continue
            } else if action == .autoResume {
                resume(automatic: true)
            }
            guard phase == .recording, let activeSince, fix.timestamp >= activeSince else {
                if phase == .paused && isAutoPaused { lastFix = fix }
                continue
            }
            if let previous = lastFix {
                let delta = fix.distance(from: previous)
                let seconds = fix.timestamp.timeIntervalSince(previous.timestamp)
                guard seconds > 0 else { continue }
                // Ignore GPS teleportation (8.5 m/s ≈ 30.6 km/h, above human sprint speed)
                guard delta / seconds <= 8.5 else {
                    lastFix = fix
                    continue
                }
                if delta >= 1 {
                    distanceMeters += delta
                    refreshElapsed()
                    while distanceMeters >= nextSplitMeters {
                        let splitSec = max(0, elapsedSeconds - lastSplitElapsed)
                        splitSeconds.append(splitSec)
                        lastSplitElapsed = elapsedSeconds
                        let km = splitSeconds.count
                        let msg = WorkoutVoiceCueEngine.formatSplitAnnouncement(
                            kilometer: km,
                            splitSeconds: splitSec,
                            avgHR: liveHeartRateSummary.average
                        )
                        voiceCueEngine.announce(msg, enabled: voiceCuesEnabled)
                        nextSplitMeters += 1000
                    }
                }
            }
            refreshElapsed()
            lastFix = fix
            route.append(fix)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if phase == .recording {
            status = "GPS: \(error.localizedDescription)"
        }
    }
}