import Combine
import Foundation

@MainActor
protocol WorkoutLiveActivitySink: AnyObject {
    func start(session: WorkoutSession, isConnected: Bool)
    func update(session: WorkoutSession?, phase: WorkoutPhase, heartRate: Int?, maxHeartRate: Double?,
                distanceMeters: Double, elapsedSeconds: Int, steps: Int?,
                stepsObservedAt: Date?, isConnected: Bool, estimatedStrain: Double?,
                estimatedActiveCalories: Int?, stepsAreEstimated: Bool)
    func updateWithCadence(
        session: WorkoutSession?, phase: WorkoutPhase, heartRate: Int?, maxHeartRate: Double?,
        distanceMeters: Double, elapsedSeconds: Int, steps: Int?, cadenceSPM: Double?,
        stepsObservedAt: Date?, isConnected: Bool, estimatedStrain: Double?,
        estimatedActiveCalories: Int?, stepsAreEstimated: Bool
    )
    func finish(
        session: WorkoutSession?, finalSteps: Int?, finalCadenceSPM: Double?,
        stepsObservedAt: Date?, stepsAreEstimated: Bool, isConnected: Bool
    )
    func end()
}

@MainActor
extension WorkoutLiveActivitySink {
    func updateWithCadence(
        session: WorkoutSession?, phase: WorkoutPhase, heartRate: Int?, maxHeartRate: Double?,
        distanceMeters: Double, elapsedSeconds: Int, steps: Int?, cadenceSPM: Double?,
        stepsObservedAt: Date?, isConnected: Bool, estimatedStrain: Double?,
        estimatedActiveCalories: Int?, stepsAreEstimated: Bool
    ) {
        update(
            session: session, phase: phase, heartRate: heartRate, maxHeartRate: maxHeartRate,
            distanceMeters: distanceMeters, elapsedSeconds: elapsedSeconds, steps: steps,
            stepsObservedAt: stepsObservedAt, isConnected: isConnected, estimatedStrain: estimatedStrain,
            estimatedActiveCalories: estimatedActiveCalories, stepsAreEstimated: stepsAreEstimated
        )
    }

    func finish(
        session: WorkoutSession?, finalSteps: Int?, finalCadenceSPM: Double?,
        stepsObservedAt: Date?, stepsAreEstimated: Bool, isConnected: Bool
    ) {
        end()
    }
}

@MainActor
final class DefaultWorkoutLiveActivitySink: WorkoutLiveActivitySink {
    func start(session: WorkoutSession, isConnected: Bool) {
        WorkoutLiveActivityController.shared.start(session: session, isConnected: isConnected)
    }

    func update(session: WorkoutSession?, phase: WorkoutPhase, heartRate: Int?, maxHeartRate: Double?,
                distanceMeters: Double, elapsedSeconds: Int, steps: Int?,
                stepsObservedAt: Date?, isConnected: Bool, estimatedStrain: Double?,
                estimatedActiveCalories: Int?, stepsAreEstimated: Bool) {
        WorkoutLiveActivityController.shared.update(
            session: session, phase: phase, heartRate: heartRate, maxHeartRate: maxHeartRate,
            distanceMeters: distanceMeters, elapsedSeconds: elapsedSeconds, steps: steps,
            stepsObservedAt: stepsObservedAt, isConnected: isConnected, estimatedStrain: estimatedStrain,
            estimatedActiveCalories: estimatedActiveCalories, stepsAreEstimated: stepsAreEstimated,
            cadenceSPM: nil
        )
    }

    func updateWithCadence(
        session: WorkoutSession?, phase: WorkoutPhase, heartRate: Int?, maxHeartRate: Double?,
        distanceMeters: Double, elapsedSeconds: Int, steps: Int?, cadenceSPM: Double?,
        stepsObservedAt: Date?, isConnected: Bool, estimatedStrain: Double?,
        estimatedActiveCalories: Int?, stepsAreEstimated: Bool
    ) {
        WorkoutLiveActivityController.shared.update(
            session: session, phase: phase, heartRate: heartRate, maxHeartRate: maxHeartRate,
            distanceMeters: distanceMeters, elapsedSeconds: elapsedSeconds, steps: steps,
            stepsObservedAt: stepsObservedAt, isConnected: isConnected, estimatedStrain: estimatedStrain,
            estimatedActiveCalories: estimatedActiveCalories, stepsAreEstimated: stepsAreEstimated,
            cadenceSPM: cadenceSPM
        )
    }

    func end() {
        WorkoutLiveActivityController.shared.end()
    }

    func finish(
        session: WorkoutSession?, finalSteps: Int?, finalCadenceSPM: Double?,
        stepsObservedAt: Date?, stepsAreEstimated: Bool, isConnected: Bool
    ) {
        WorkoutLiveActivityController.shared.end(
            finalSession: session,
            finalSteps: finalSteps,
            finalCadenceSPM: finalCadenceSPM,
            stepsObservedAt: stepsObservedAt,
            stepsAreEstimated: stepsAreEstimated,
            isConnected: isConnected
        )
    }
}

/// Application-level, event-driven coordinator for workout HR sampling,
/// ActivityKit Live Activity lifecycle, and midnight/disconnect refreshes.
/// Operates independently of SwiftUI view visibility (`GPSRunView`).
@MainActor
final class WorkoutLiveActivityCoordinator {
    private let band: BandLink
    private let recorder: WorkoutRecorder
    private let sink: WorkoutLiveActivitySink
    private let maxHeartRateProvider: () -> Double?
    private let isPreviewProvider: () -> Bool
    private let onDayChange: () -> Void

    private var cancellables: Set<AnyCancellable> = []
    private var lastRecordedHRAt: Date?
    private var startedSessionID: UUID?
    private var activeLeaseSessionID: UUID?

    init(
        band: BandLink,
        recorder: WorkoutRecorder = .shared,
        sink: WorkoutLiveActivitySink? = nil,
        maxHeartRate: @escaping () -> Double? = { nil },
        isPreview: @escaping () -> Bool = { false },
        onDayChange: @escaping () -> Void = {}
    ) {
        self.band = band
        self.recorder = recorder
        self.sink = sink ?? DefaultWorkoutLiveActivitySink()
        self.maxHeartRateProvider = maxHeartRate
        self.isPreviewProvider = isPreview
        self.onDayChange = onDayChange
        recorder.liveStepSessionSnapshot = { [weak band] sessionID, date in
            guard let reading = band?.workoutStepSaveSnapshot(for: sessionID, at: date) else { return nil }
            return WorkoutRecorder.LiveStepSummary(steps: reading.count,
                                                   cadenceSPM: reading.exactSessionCadenceSPM,
                                                   observedAt: reading.observedAt, isEstimated: true)
        }
        recorder.liveStepSessionFinalizer = { [weak band] sessionID, save, date in
            guard let reading = band?.finalizeWorkoutSteps(for: sessionID, save: save, at: date) else {
                return nil
            }
            return WorkoutRecorder.LiveStepSummary(
                steps: reading.count,
                cadenceSPM: reading.exactSessionCadenceSPM,
                observedAt: reading.observedAt,
                isEstimated: true
            )
        }
        bind()
    }

    private func bind() {
        recorder.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                self?.handlePhaseChange(phase)
            }
            .store(in: &cancellables)

        recorder.$distanceMeters
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.recorder.phase == .recording else { return }
                self.recorder.tick()
                self.pushUpdate()
            }
            .store(in: &cancellables)

        band.$lastLiveHRAt
            .dropFirst()
            // Pair the BPM with the timestamp before asynchronous delivery.
            .map { [weak band] observed in
                (band?.liveHeartRate, observed, band?.isConnected ?? false, band?.connectionGeneration)
            }
            .receive(on: RunLoop.main)
            .sink { [weak self] observation in
                guard let self, observation.3 == self.band.connectionGeneration else { return }
                self.handleLiveHR(
                    bpm: observation.0,
                    observedAt: observation.1,
                    connected: observation.2 && self.band.isConnected,
                    now: Date()
                )
            }
            .store(in: &cancellables)

        band.$liveHeartRate
            .removeDuplicates()
            .dropFirst()
            .filter { $0 == nil }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.recorder.phase == .recording || self.recorder.phase == .paused else { return }
                self.recorder.breakEnergyInterval()
                self.pushUpdate()
            }
            .store(in: &cancellables)

        band.$status
            .dropFirst()
            .map { [weak band] _ in band?.isConnected ?? false }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] connected in
                guard let self else { return }
                if self.recorder.phase == .recording || self.recorder.phase == .paused {
                    self.recorder.tick()
                    self.pushUpdate(now: Date(), connectedOverride: connected)
                }
                if !connected {
                    self.recorder.breakEnergyInterval()
                    self.band.refreshRecordedTodaySteps()
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(band.$capturedTodayFromLedger, band.$capturedTodayStepAt)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                guard let self, self.recorder.phase == .recording || self.recorder.phase == .paused else { return }
                self.recorder.tick()
                self.pushUpdate()
            }
            .store(in: &cancellables)

        band.$liveWorkoutSteps
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] reading in
                guard let self else { return }
                if let reading, self.recorder.phase == .recording || self.recorder.phase == .paused {
                    self.recorder.recordLiveStepSummary(WorkoutRecorder.LiveStepSummary(
                        steps: reading.count,
                        cadenceSPM: reading.exactSessionCadenceSPM,
                        observedAt: reading.observedAt,
                        isEstimated: true
                    ))
                }
                guard self.recorder.phase == .recording else { return }
                self.recorder.tick()
                self.pushUpdate()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.band.refreshRecordedTodaySteps()
                self.onDayChange()
            }
            .store(in: &cancellables)
    }

    func handlePhaseChange(_ phase: WorkoutPhase) {
        reconcileBandSteps()
        switch phase {
        case .recording:
            if let session = recorder.currentSession {
                if startedSessionID != session.id {
                    startedSessionID = session.id
                    lastRecordedHRAt = nil
                    sink.start(session: session, isConnected: band.isConnected)
                }
                recorder.tick()
                requestWorkoutStepsIfNeeded(now: Date())
                pushUpdate()
            }
        case .paused:
            recorder.tick()
            pushUpdate()
        case .saved:
            let completed = recorder.currentSession
            startedSessionID = nil
            lastRecordedHRAt = nil
            sink.finish(
                session: completed,
                finalSteps: completed?.metrics.steps,
                finalCadenceSPM: completed?.metrics.cadenceSPM,
                stepsObservedAt: band.liveWorkoutSteps?.observedAt ?? band.capturedTodayStepAt,
                stepsAreEstimated: completed?.metrics.stepsAreEstimated ?? false,
                isConnected: band.isConnected
            )
            if let completed, !isPreviewProvider() {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await LocalWellnessNotice.post(.workout, id: completed.id.uuidString) {
                        !self.isPreviewProvider()
                    }
                }
            }
        case .discarded, .idle:
            startedSessionID = nil
            lastRecordedHRAt = nil
            sink.end()
        case .preparing, .saving:
            break
        }
    }

    func handleLiveHR(bpm: Int?, observedAt: Date?, connected: Bool, now: Date = Date()) {
        let fresh = LiveHeartRateState.fresh(bpm, receivedAt: observedAt, connected: connected, now: now)
        if fresh.map({ (35...220).contains($0) }) != true {
            recorder.breakEnergyInterval()
        } else if recorder.phase == .recording, let observedAt, let fresh,
                  lastRecordedHRAt.map({ observedAt > $0 }) ?? true {
            recorder.addHeartRateSample(fresh, observedAt: observedAt)
            lastRecordedHRAt = observedAt
            requestWorkoutStepsIfNeeded(now: now)
        }
        if recorder.phase == .recording || recorder.phase == .paused {
            recorder.tick()
            pushUpdate(now: now, connectedOverride: connected)
        }
    }

    private func requestWorkoutStepsIfNeeded(now: Date) {
        guard !isPreviewProvider(), recorder.phase == .recording,
              let session = recorder.currentSession else { return }
        let kind = WorkoutActivityAttributes.displayKind(session.activityKind)
        guard kind == .walking || kind == .running else { return }
        // Avoid workout-triggered history reads while fresh IMU is supplying steps.
        // Normal scheduled history sync remains unchanged.
        if let live = band.liveWorkoutSteps, (0...5).contains(now.timeIntervalSince(live.observedAt)) { return }
        band.refreshWorkoutStepHistoryIfNeeded(now: now)
    }

    private func reconcileBandSteps() {
        let session = recorder.currentSession
        let kind = session.map { WorkoutActivityAttributes.displayKind($0.activityKind) }
        let eligibleSteps = !isPreviewProvider() && (kind == .walking || kind == .running)
        let active = recorder.phase == .recording || recorder.phase == .paused
        if !isPreviewProvider(), active, let id = session?.id {
            if activeLeaseSessionID != id {
                if let prev = activeLeaseSessionID {
                    band.setWorkoutLiveSessionActive(false, sessionID: prev)
                }
                activeLeaseSessionID = id
            }
            band.setWorkoutLiveSessionActive(true, sessionID: id)
        } else if let prev = activeLeaseSessionID {
            activeLeaseSessionID = nil
            band.setWorkoutLiveSessionActive(false, sessionID: prev)
        }
        band.reconcileWorkoutStepStream(sessionID: eligibleSteps && active ? session?.id : nil,
                                        recording: recorder.phase == .recording)
    }

    private func pushUpdate(now: Date = Date(), connectedOverride: Bool? = nil) {
        reconcileBandSteps()
        let connected = connectedOverride ?? band.isConnected
        let liveSteps = connected ? band.liveWorkoutSteps.flatMap { reading in
            if recorder.phase == .paused { return reading }
            return (0...5).contains(now.timeIntervalSince(reading.observedAt)) ? reading : nil
        } : nil
        let freshBPM = LiveHeartRateState.fresh(
            band.liveHeartRate, receivedAt: band.lastLiveHRAt, connected: connected, now: now
        )
        let estimatedStrain = recorder.liveActivityStrain
        sink.updateWithCadence(
            session: recorder.currentSession,
            phase: recorder.phase,
            heartRate: freshBPM,
            maxHeartRate: maxHeartRateProvider(),
            distanceMeters: recorder.distanceMeters,
            elapsedSeconds: recorder.elapsedSeconds,
            steps: liveSteps?.count ?? band.recordedTodayFromLedger,
            cadenceSPM: liveSteps?.exactSessionCadenceSPM,
            stepsObservedAt: liveSteps?.observedAt ?? band.capturedTodayStepAt,
            isConnected: connected,
            estimatedStrain: estimatedStrain,
            estimatedActiveCalories: recorder.liveCalories,
            stepsAreEstimated: liveSteps != nil
        )
    }
}
