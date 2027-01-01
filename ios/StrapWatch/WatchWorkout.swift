import AVFoundation
import CoreLocation
import CoreMotion
import HealthKit
import SwiftUI
import WatchKit

final class WatchWorkout: NSObject, ObservableObject, HKWorkoutSessionDelegate,
                          HKLiveWorkoutBuilderDelegate, CLLocationManagerDelegate {
    static let shared = WatchWorkout()

    @Published private(set) var run: WatchRun?
    @Published private(set) var route: WatchRoute?
    @Published private(set) var fix: WatchFix?
    // Signal readiness is independent of accepting movement into a route.
    @Published private(set) var signalFix: WatchFix?
    @Published private(set) var preparingGPS = false
    @Published private(set) var gpsIssue: String?
    @Published private(set) var lastHeartRateSampleAt: Date?
    @Published private(set) var lastCadenceSampleAt: Date?
    @Published private(set) var smoothedPace: Double?
    @Published private(set) var routeProgress: WatchRoute.RouteProgress?
    @Published private(set) var upcomingTurn: (direction: WatchRoute.Turn.Direction, distanceMeters: Double)?
    @Published private(set) var isOffRoute = false
    @Published private(set) var wasCrashRestored = false
    @Published private(set) var recentElevationDeltaMeters: Double?
    @Published private(set) var recentElevationDistanceMeters: Double = 0
    @Published private(set) var batteryPolicy = WatchBatteryPolicy.evaluate(batteryLevel: nil,
                                                                           lowPowerMode: false,
                                                                           isLuminanceReduced: false)
    private(set) var isDisplayLuminanceReduced = false
    private let checkpointQueue = DispatchQueue(label: "com.ribhupanwar.strap.watch.checkpoint", qos: .utility)
    @Published private(set) var personalRecords = WatchPersonalRecords()
    @Published private(set) var lastSummary: WatchPostRunSummary?
    @Published private(set) var stravaState: WatchStravaUploadState = .idle
    @Published private(set) var airPodsConnected = false
    @Published private(set) var provenance = WatchSensorProvenance()
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published var returnToStart = false
    @AppStorage("watch.coach.splits") var speakSplits = true
    @AppStorage("watch.coach.splitFrequency") var splitFrequencyRaw = WatchVoiceCoachPolicy.SplitFrequency.every1km.rawValue
    @AppStorage("watch.coach.navigation") var speakNavigation = true
    @AppStorage("watch.coach.pace") var targetPace = 360
    @AppStorage("watch.coach.paceAlerts") var speakPace = false
    @AppStorage("watch.coach.zoneAlerts") var speakZones = false
    @AppStorage("watch.coach.finishPrediction") var speakFinishPrediction = true
    @AppStorage("watch.coach.fuelMinutes") var fuelIntervalMinutes = 0
    @AppStorage("watch.coach.intervalWork") var intervalWorkSeconds = 0
    @AppStorage("watch.coach.intervalRest") var intervalRestSeconds = 0
    @AppStorage("watch.coach.quietMode") var quietMode = false
    @AppStorage("watch.coach.readiness") var readinessRaw = WatchReadinessTier.unspecified.rawValue
    @AppStorage("watch.coach.maximumHR") var maximumHR = 0
    @AppStorage("watch.coach.restingHR") var restingHR = 0
    @AppStorage("watch.coach.language") var language = "en-US"
    @AppStorage("watch.ui.batterySaver") var forceBatterySaver = false

    private let files = WatchRunFiles()
    private let stravaQueue: WatchStravaUploadQueue
    private let health = HKHealthStore()
    private let location = CLLocationManager()
    private let pedometer = CMPedometer()
    private var pedometerGeneration: UInt64 = 0
    private let speech = AVSpeechSynthesizer()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var coach = WatchCoaching()
    private var voiceState = WatchVoiceCoachState()
    private var paceSmoother = WatchPaceSmoother()
    private var effort = WatchQualifiedEffort()
    private var audioObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var lastNavigationCheck = Date.distantPast
    private var lastCheckpointWrite: Date = .distantPast
    private var announcedBackToStartArrival = false
    private var elevationWindow: [(distance: Double, elevation: Double)] = []
    private var hrHistory: [(elapsed: TimeInterval, bpm: Double)] = []
    private var firstHalfDistance: Double = 0

    var canResume: Bool { session != nil && !busy }

    private override init() {
        self.stravaQueue = WatchStravaUploadQueue(
            files: files,
            onUploadedReceipt: { receipt in
                let legacy = receipt.canonicalID.hasPrefix("run-")
                    ? String(receipt.canonicalID.dropFirst(4)).uppercased()
                    : nil
                WatchRunLink.shared.sendStravaReceipt(receipt, legacyRunID: legacy)
            }
        )
        super.init()
        WatchRunLink.shared.onStravaReceiptReceived = { [weak self] receipt, legacy in
            guard let self else { return }
            do {
                if try !self.stravaQueue.receiveExternalReceipt(receipt, legacyRunID: legacy) {
                    self.status = "An unverified account upload receipt was retained separately."
                }
            } catch { self.status = "Could not reconcile an external upload receipt. Local workout preserved." }
        }
        location.delegate = self
        location.activityType = .fitness
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.distanceFilter = 3
        personalRecords = (try? files.read(WatchPersonalRecords.self, at: files.root.appendingPathComponent("prs.json")))
            ?? WatchPersonalRecords()
        do {
            run = try files.read(WatchRun.self, at: files.checkpoint)
            fix = run?.segments.reversed().compactMap { $0.last }.first
        } catch {
            if FileManager.default.fileExists(atPath: files.checkpoint.path) {
                status = "Workout checkpoint unavailable"
            }
        }
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        refreshBatteryPolicy(isLuminanceReduced: isDisplayLuminanceReduced)
        refreshAudioRouting()
        audioObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            if type == .ended {
                let optRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                if AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume) {
                    try? AVAudioSession.sharedInstance().setActive(true)
                }
            } else {
                self.stopSpeaking()
            }
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshAudioRouting() }
    }

    func refreshAudioRouting() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        airPodsConnected = outputs.contains {
            $0.portType == .bluetoothA2DP || $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE
        }
    }

    var voicePolicy: WatchVoiceCoachPolicy {
        WatchVoiceCoachPolicy(
            speakSplits: speakSplits,
            splitFrequency: WatchVoiceCoachPolicy.SplitFrequency(rawValue: splitFrequencyRaw) ?? .every1km,
            speakNavigation: speakNavigation,
            speakPaceAlerts: speakPace,
            targetPaceSecondsPerKm: targetPace,
            speakZoneAlerts: speakZones,
            speakFinishPrediction: speakFinishPrediction,
            fuelIntervalMinutes: fuelIntervalMinutes,
            intervalWorkSeconds: intervalWorkSeconds,
            intervalRestSeconds: intervalRestSeconds,
            quietMode: quietMode,
            language: language
        )
    }

    var readinessTier: WatchReadinessTier {
        WatchReadinessTier(rawValue: readinessRaw) ?? .unspecified
    }

    private var stravaAuthorizationGeneration = UUID()

    @MainActor private func flushStravaCurrentAuthorization() async {
        let generation = stravaAuthorizationGeneration
        let result = await stravaQueue.flush(credentials: stravaQueue.authorizedCredentials())
        guard stravaAuthorizationGeneration == generation else { return }
        stravaState = result
    }

    @MainActor func replaceStravaAuthorization(_ credentials: WatchStravaCredentials) {
        stravaAuthorizationGeneration = UUID()
        do {
            try stravaQueue.replaceAuthorization(credentials)
            retryStravaUpload()
        } catch {
            status = stravaQueue.requiresExplicitAuthorization()
                ? "Strava authorization held. Sign in with a verified athlete account."
                : "Could not save Strava authorization."
        }
    }

    func authorizedStravaCredentials() -> WatchStravaCredentials? { stravaQueue.authorizedCredentials() }

    @MainActor func revokeStravaAuthorization() {
        stravaAuthorizationGeneration = UUID()
        let outcome = stravaQueue.revokeLocalAuthorization()
        stravaState = outcome == .verifiedCleared ? .notConfigured : .failed(outcome.message)
    }

    func retryStravaUpload() {
        Task { @MainActor in
            stravaState = .uploading
            await flushStravaCurrentAuthorization()
        }
    }

    func refreshBatteryPolicy(isLuminanceReduced: Bool? = nil) {
        if let isLuminanceReduced {
            isDisplayLuminanceReduced = isLuminanceReduced
        }
        let device = WKInterfaceDevice.current()
        let policy = WatchBatteryPolicy.evaluate(
            batteryLevel: device.batteryLevel >= 0 ? device.batteryLevel : nil,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled || forceBatterySaver,
            isLuminanceReduced: isDisplayLuminanceReduced
        )
        if policy != batteryPolicy {
            batteryPolicy = policy
            location.distanceFilter = policy.gpsDistanceFilterMeters
        }
    }

    private func startPedometer(from date: Date) {
        stopPedometer()
        let generation = pedometerGeneration
        guard CMPedometer.isCadenceAvailable() else {
            provenance.cadenceSource = "Unavailable"
            return
        }
        provenance.cadenceSource = "Waiting for Apple Watch Pedometer"
        pedometer.startUpdates(from: date) { [weak self] data, error in
            DispatchQueue.main.async {
                guard let self, self.pedometerGeneration == generation,
                      self.run?.phase == .running else { return }
                if error != nil {
                    self.provenance.cadenceSource = "Unavailable — check Motion permission"
                    self.lastCadenceSampleAt = nil
                    return
                }
                guard let data, let cadencePerSec = data.currentCadence?.doubleValue,
                      cadencePerSec.isFinite, cadencePerSec >= 0 else { return }
                self.provenance.cadenceSource = "Apple Watch Pedometer"
                self.lastCadenceSampleAt = data.endDate
                self.run?.cadenceSpm = cadencePerSec * 60.0
            }
        }
    }

    private func stopPedometer() {
        pedometerGeneration &+= 1
        lastCadenceSampleAt = nil
        pedometer.stopUpdates()
    }

    func liveHeartRate(at now: Date) -> Double? {
        guard let run, run.phase == .running else { return nil }
        return WatchSensorFreshness.value(run.heartRate, measuredAt: lastHeartRateSampleAt,
                                          activeSince: run.activeSince, now: now, range: 35...230)
    }

    func liveCadence(at now: Date) -> Double? {
        guard let run, run.phase == .running else { return nil }
        return WatchSensorFreshness.value(run.cadenceSpm, measuredAt: lastCadenceSampleAt,
                                          activeSince: run.activeSince, now: now, range: 0...300)
    }

    /// User-initiated one-shot preflight; never appends idle fixes to a run.
    func prepareGPS() {
        guard run == nil, !busy, !preparingGPS else { return }
        gpsIssue = nil
        preparingGPS = true
        requestPreflightLocation()
    }

    private func requestPreflightLocation() {
        guard preparingGPS, run == nil else { return }
        switch location.authorizationStatus {
        case .notDetermined:
            location.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            location.requestLocation()
        case .restricted, .denied:
            preparingGPS = false
            gpsIssue = "Allow Location in Watch Settings"
        @unknown default:
            preparingGPS = false
            gpsIssue = "Location unavailable"
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard preparingGPS, manager.authorizationStatus != .notDetermined else { return }
        requestPreflightLocation()
    }

    func reloadRoute() {
        guard run == nil else { return }
        route = try? files.read(WatchRoute.self, at: files.root.appendingPathComponent("route.json"))
    }

    func activate() {
        WatchRunLink.shared.activate()
        WatchRunLink.shared.flush()
        refreshAudioRouting()
        if run?.phase == .finished { deliver() }
        reloadRoute()
        recover()
        Task { @MainActor in
            if !stravaQueue.pendingRuns().isEmpty {
                await flushStravaCurrentAuthorization()
            } else if stravaQueue.authorizedCredentials()?.isConfigured != true {
                stravaState = .notConfigured
            }
        }
    }

    func recover() {
        guard session == nil, !busy, let run, run.phase != .finished else { return }
        busy = true
        health.recoverActiveWorkoutSession { [weak self] recovered, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard let recovered else {
                    let last = run.checkpointedAt ?? run.segments.last?.last?.date ?? run.startedAt
                    self.run?.pause(at: last)
                    self.wasCrashRestored = true
                    self.checkpoint()
                    self.status = "Interrupted workout. Save the recorded portion."
                    return
                }
                self.attach(recovered)
                self.wasCrashRestored = true
                self.coach.announcedSplits = run.splits.count
                if recovered.state == .running {
                    if self.run?.phase == .paused { self.run?.resume(at: Date()) }
                    self.run?.segments.append([])
                    self.run?.currentPace = nil
                    self.paceSmoother.reset()
                    self.smoothedPace = nil
                    self.location.startUpdatingLocation()
                    self.startPedometer(from: Date())
                } else if recovered.state == .paused {
                    self.run?.pause(at: Date())
                }
                self.checkpoint()
            }
        }
    }

    func start() {
        guard !busy, run == nil, !FileManager.default.fileExists(atPath: files.checkpoint.path) else { return }
        busy = true
        status = ""
        preparingGPS = false
        gpsIssue = nil
        lastHeartRateSampleAt = nil
        lastCadenceSampleAt = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let heart = HKQuantityType.quantityType(forIdentifier: .heartRate)!
                let energy = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!
                try await health.requestAuthorization(toShare: [HKObjectType.workoutType(),
                                                                HKSeriesType.workoutRoute()],
                                                      read: [heart, energy])
                guard health.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else {
                    status = "Allow workout saving in Health settings."
                    return
                }
                let config = HKWorkoutConfiguration()
                config.activityType = .running
                config.locationType = .outdoor
                let newSession = try HKWorkoutSession(healthStore: health, configuration: config)
                attach(newSession)
                builder?.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: config)
                let now = Date()
                let newRun = WatchRun(at: now)
                try files.write(newRun, to: files.checkpoint)
                route = try? files.read(WatchRoute.self, at: files.root.appendingPathComponent("route.json"))
                run = newRun
                coach = WatchCoaching()
                voiceState.reset(policy: voicePolicy)
                paceSmoother.reset()
                effort.reset()
                elevationWindow.removeAll()
                hrHistory.removeAll()
                firstHalfDistance = 0
                lastSummary = nil
                smoothedPace = nil
                routeProgress = nil
                upcomingTurn = nil
                isOffRoute = false
                wasCrashRestored = false
                recentElevationDeltaMeters = nil
                recentElevationDistanceMeters = 0
                announcedBackToStartArrival = false
                fix = nil
                signalFix = nil
                returnToStart = false
                newSession.startActivity(with: now)
                try await builder?.beginCollection(at: now)
                location.requestWhenInUseAuthorization()
                location.startUpdatingLocation()
                startPedometer(from: now)
            } catch {
                session?.end()
                session = nil
                builder = nil
                location.stopUpdatingLocation()
                stopPedometer()
                if let failedRun = run {
                    run?.pause(at: failedRun.startedAt)
                    checkpoint()
                }
                status = error.localizedDescription
            }
        }
    }

    private func attach(_ session: HKWorkoutSession) {
        self.session = session
        let builder = session.associatedWorkoutBuilder()
        self.builder = builder
        session.delegate = self
        builder.delegate = self
    }

    func pause() {
        session?.pause()
        run?.pause(at: Date())
        paceSmoother.reset()
        smoothedPace = nil
        location.stopUpdatingLocation()
        stopPedometer()
        checkpoint()
        stopSpeaking()
    }

    func resume() {
        guard let session, session.state == .paused else { return }
        let now = Date()
        run?.resume(at: now)
        wasCrashRestored = false
        session.resume()
        location.startUpdatingLocation()
        startPedometer(from: now)
        checkpoint()
    }

    func finish() {
        guard !busy, let current = run, current.phase != .finished else { return }
        let end = Date()
        run?.finish(at: end)
        paceSmoother.reset()
        smoothedPace = nil
        location.stopUpdatingLocation()
        stopPedometer()
        stopSpeaking()
        checkpoint()
        guard let builder, let session else {
            deliver()
            return
        }
        busy = true
        session.end()
        Task { @MainActor in
            defer {
                self.session = nil
                self.builder = nil
                busy = false
                deliver()
            }
            do {
                try await builder.addMetadata([HKMetadataKeySyncIdentifier: current.id.uuidString,
                                               HKMetadataKeySyncVersion: 1])
                try await builder.endCollection(at: end)
                guard let workout = try await builder.finishWorkout() else {
                    status = "Run recorded locally. Apple Health save unavailable."
                    return
                }
                run?.healthSaved = true
                checkpoint()
                await saveHealthRoute(for: workout)
            } catch {
                status = "Run recorded locally. Apple Health save failed."
            }
        }
    }

    @MainActor
    private func saveHealthRoute(for workout: HKWorkout) async {
        guard health.authorizationStatus(for: HKSeriesType.workoutRoute()) == .sharingAuthorized,
              let segments = run?.segments else { return }
        let routeBuilder = HKWorkoutRouteBuilder(healthStore: health, device: .local())
        do {
            var wroteLocations = false
            for segment in segments where !segment.isEmpty {
                for start in stride(from: 0, to: segment.count, by: 500) {
                    let locations = segment[start..<min(start + 500, segment.count)].map {
                        CLLocation(coordinate: .init(latitude: $0.latitude, longitude: $0.longitude),
                                   altitude: 0, horizontalAccuracy: $0.accuracy, verticalAccuracy: -1,
                                   timestamp: $0.date)
                    }
                    try await routeBuilder.insertRouteData(locations)
                    wroteLocations = true
                }
            }
            if wroteLocations { _ = try await routeBuilder.finishRoute(with: workout, metadata: nil) }
        } catch {
            status = "Run saved. GPS route is available in STRAP."
        }
    }

    func deliver() {
        guard !busy, let run, run.phase == .finished else { return }
        do {
            try files.write(run, to: files.root.appendingPathComponent(run.id.uuidString + ".json"))
            try files.write(run, to: files.outbox.appendingPathComponent(run.id.uuidString + ".json"))
            let stravaQueued: Bool
            do {
                try stravaQueue.enqueue(run)
                stravaQueued = true
            } catch {
                // The local run and phone outbox were already saved. A Strava
                // admission failure must not turn their durable save into a retry.
                stravaState = .failed("Could not prepare Strava upload. Run saved locally.")
                stravaQueued = false
            }
            let activeSec = run.accumulated
            let broken = personalRecords.update(distanceMeters: run.distance, activeSeconds: activeSec)
            if !broken.isEmpty {
                try? files.write(personalRecords, to: files.root.appendingPathComponent("prs.json"))
            }
            let drift = WatchCardiacDrift.evaluate(
                hrSamples: hrHistory,
                firstHalfDistance: firstHalfDistance,
                secondHalfDistance: max(0, run.distance - firstHalfDistance),
                totalElapsed: activeSec
            )
            let avgHR = hrHistory.isEmpty ? run.heartRate : hrHistory.map(\.bpm).reduce(0, +) / Double(hrHistory.count)
            let avgPace = run.distance >= 100 ? activeSec * 1000 / run.distance : nil
            let note = readinessTier != .unspecified ? readinessTier.coachingCue :
                (drift.map { $0.driftPercent > 8 ? "Elevated cardiac drift (\(Int($0.driftPercent))%). Prioritize recovery." : "Strong aerobic stability (drift \(Int($0.driftPercent))%)." }
                 ?? "Run saved locally. Syncs automatically when iPhone is nearby.")
            lastSummary = WatchPostRunSummary(
                distanceMeters: run.distance,
                elapsedSeconds: activeSec,
                averagePaceSecondsPerKm: avgPace,
                averageHR: avgHR,
                qualifiedStrain: run.qualifiedStrain,
                cardiacDriftPercent: drift?.driftPercent,
                brokenPRs: broken,
                coachingNote: note
            )
            try FileManager.default.removeItem(at: files.checkpoint)
            self.run = nil
            WatchRunLink.shared.flush()
            if status.isEmpty { status = run.healthSaved ? "Run saved" : "Run saved on Watch" }
            if stravaQueued {
                Task { @MainActor in
                    stravaState = .uploading
                    await flushStravaCurrentAuthorization()
                }
            }
        } catch {
            status = "Storage unavailable. Retry saving."
        }
    }

    private func checkpoint() {
        guard var snapshot = run else { return }
        snapshot.checkpointedAt = Date()
        let runFiles = files
        let checkpointURL = runFiles.checkpoint
        // Flush synchronously on the dedicated checkpoint queue so finish/pause
        // transitions never race against an earlier background write.
        var writeFailed = false
        checkpointQueue.sync {
            do {
                try runFiles.write(snapshot, to: checkpointURL)
            } catch {
                writeFailed = true
            }
        }
        if writeFailed {
            status = "Workout checkpoint could not be saved"
        } else {
            lastCheckpointWrite = snapshot.checkpointedAt ?? Date()
        }
    }

    private func checkpointIfDue(at now: Date) {
        let interval: TimeInterval = batteryPolicy.mode == .normal ? 5 : 10
        guard now.timeIntervalSince(lastCheckpointWrite) >= interval, var snapshot = run else { return }
        snapshot.checkpointedAt = now
        lastCheckpointWrite = now
        let runFiles = files
        let checkpointURL = runFiles.checkpoint
        checkpointQueue.async { [weak self] in
            do {
                try runFiles.write(snapshot, to: checkpointURL)
            } catch {
                DispatchQueue.main.async {
                    self?.status = "Workout checkpoint could not be saved"
                }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let now = Date()
        refreshBatteryPolicy()
        for point in locations {
            let validElevation = (point.verticalAccuracy >= 0 && point.verticalAccuracy <= 25 && point.altitude.isFinite)
                ? point.altitude : nil
            let sample = WatchFix(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude,
                                  date: point.timestamp, accuracy: point.horizontalAccuracy,
                                  elevationMeters: validElevation)
            let readiness = WatchGPSReadiness.evaluate(fix: sample, now: now)
            if (readiness == .locked || readiness == .fair),
               signalFix.map({ $0.date <= sample.date }) ?? true {
                signalFix = sample
                gpsIssue = nil
            }
            // Stationary accurate fixes qualify the signal, not movement.
            guard run?.accept(sample, now: now) == true else { continue }
            fix = sample
            smoothedPace = paceSmoother.push(sample)
            if let validElevation, let totalDist = run?.distance {
                elevationWindow.append((distance: totalDist, elevation: validElevation))
                while elevationWindow.count > 2,
                      let first = elevationWindow.first, totalDist - first.distance > 120 {
                    elevationWindow.removeFirst()
                }
                if let first = elevationWindow.first, let last = elevationWindow.last,
                   last.distance - first.distance >= 50 {
                    recentElevationDistanceMeters = last.distance - first.distance
                    recentElevationDeltaMeters = last.elevation - first.elevation
                }
            }
            if returnToStart, let breadcrumbs = run?.segments,
               let bts = WatchBackToStart.evaluate(breadcrumbs: breadcrumbs, currentFix: sample),
               bts.arrived, !announcedBackToStartArrival {
                announcedBackToStartArrival = true
                WKInterfaceDevice.current().play(.success)
            }
            if let route, !returnToStart,
               sample.date.timeIntervalSince(lastNavigationCheck) >= batteryPolicy.navCheckIntervalSeconds {
                lastNavigationCheck = sample.date
                let progress = route.progress(along: sample)
                routeProgress = progress
                if let distance = progress?.offRouteMeters,
                   coach.navigation(distance: distance, accuracy: sample.accuracy) {
                    isOffRoute = coach.offRoute
                    WKInterfaceDevice.current().play(.notification)
                    if speakNavigation { announce("Off route", hindi: "आप रूट से बाहर हैं") }
                } else {
                    isOffRoute = coach.offRoute
                }
                upcomingTurn = coach.upcomingTurn(on: route, near: sample)
                if !coach.offRoute, let turn = coach.turn(on: route, near: sample) {
                    WKInterfaceDevice.current().play(.directionUp)
                    upcomingTurn = coach.upcomingTurn(on: route, near: sample)
                    if speakNavigation {
                        switch turn {
                        case .left: announce("Turn left", hindi: "बाएँ मुड़ें")
                        case .right: announce("Turn right", hindi: "दाएँ मुड़ें")
                        case .straight: announce("Continue straight", hindi: "सीधे जाएँ")
                        }
                    }
                }
            }
            if let run, run.splits.count > coach.announcedSplits, let split = run.splits.last,
               !speakSplits || !speech.isSpeaking {
                coach.announcedSplits = run.splits.count
                if speakSplits && voicePolicy.splitFrequency == .every1km {
                    let minutes = split / 60
                    let seconds = split % 60
                    deliverCue(WatchCoachCue(
                        english: "\(run.splits.count) kilometers. Split \(minutes) minutes \(seconds) seconds.",
                        hindi: "\(run.splits.count) किलोमीटर। स्प्लिट \(minutes) मिनट \(seconds) सेकंड।",
                        haptic: .split
                    ))
                }
            }
            if let run {
                let elapsed = run.elapsed(at: now)
                if firstHalfDistance == 0 && elapsed >= 600 {
                    firstHalfDistance = run.distance
                }
                let targetDist = route?.totalDistanceMeters ?? WatchFinishPrediction.raceDistances[0]
                let proj = WatchFinishPrediction.projectedActiveSeconds(
                    distanceMeters: run.distance, activeSeconds: elapsed, targetMeters: targetDist
                )
                for cue in voiceState.pollCues(elapsed: elapsed,
                                               distanceMeters: run.distance,
                                               targetRaceMeters: targetDist,
                                               projectedFinishSeconds: proj,
                                               policy: voicePolicy) {
                    deliverCue(cue)
                }
            }
            if speakPace, !speech.isSpeaking, let run, run.distance >= 200,
               let pace = smoothedPace ?? run.currentPace,
               let band = coach.paceAlert(pace: pace, target: Double(targetPace), at: sample.date) {
                if band > 0 {
                    deliverCue(WatchCoachCue(
                        english: "Below target pace. Speed up if comfortable.",
                        hindi: "रफ़्तार लक्ष्य से कम है।",
                        haptic: .warning
                    ))
                } else {
                    deliverCue(WatchCoachCue(
                        english: "Above target pace. Ease back if needed.",
                        hindi: "रफ़्तार लक्ष्य से ज़्यादा है।",
                        haptic: .warning
                    ))
                }
            }
        }
        if preparingGPS && run == nil {
            preparingGPS = false
            let readiness = WatchGPSReadiness.evaluate(fix: signalFix, now: now)
            if readiness == .searching || readiness == .stale {
                gpsIssue = "GPS not ready — try outdoors"
            }
        }
        if run?.phase == .running { checkpointIfDue(at: now) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if preparingGPS {
            preparingGPS = false
            gpsIssue = (error as? CLError)?.code == .denied
                ? "Allow Location in Watch Settings" : "GPS unavailable — try outdoors"
        }
        if (error as? CLError)?.code == .denied {
            signalFix = nil
            status = "Location permission is required for GPS."
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState, date: Date) {
        DispatchQueue.main.async {
            guard self.session === workoutSession else { return }
            if toState == .paused, self.run?.phase == .running {
                self.run?.pause(at: date)
                self.paceSmoother.reset()
                self.smoothedPace = nil
                self.location.stopUpdatingLocation()
                self.stopPedometer()
                self.stopSpeaking()
            } else if toState == .running, self.run?.phase == .paused {
                self.run?.resume(at: date)
                self.paceSmoother.reset()
                self.smoothedPace = nil
                self.location.startUpdatingLocation()
                self.startPedometer(from: date)
            }
            self.checkpoint()
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            guard self.session === workoutSession else { return }
            self.session = nil
            self.builder = nil
            self.pause()
            self.status = "Workout interrupted. Save the recorded portion."
        }
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        DispatchQueue.main.async {
            guard self.builder === workoutBuilder, self.run?.phase != .finished else { return }
            for case let type as HKQuantityType in types {
                let stats = workoutBuilder.statistics(for: type)
                switch type.identifier {
                case HKQuantityTypeIdentifier.heartRate.rawValue:
                    let bpm = stats?.mostRecentQuantity()?.doubleValue(for: .count().unitDivided(by: .minute()))
                    self.run?.heartRate = bpm
                    self.lastHeartRateSampleAt = stats?.mostRecentQuantityDateInterval()?.end
                    if let bpm, let currentRun = self.run, currentRun.phase == .running {
                        let elapsed = currentRun.elapsed(at: Date())
                        self.hrHistory.append((elapsed: elapsed, bpm: bpm))
                        let hrCount = self.hrHistory.count
                        self.run?.heartRateSampleCount = hrCount
                        self.run?.meanHeartRate = self.hrHistory.reduce(0.0) { $0 + $1.bpm } / Double(hrCount)
                        if let firstElapsed = self.hrHistory.first?.elapsed,
                           let lastElapsed = self.hrHistory.last?.elapsed {
                            self.run?.heartRateCoverageSeconds = max(0, lastElapsed - firstElapsed)
                        }
                        if self.restingHR > 0, self.maximumHR > self.restingHR + 20 {
                            self.effort.record(bpm: bpm, at: Date(),
                                               restingHR: Double(self.restingHR),
                                               maxHR: Double(self.maximumHR))
                            self.run?.qualifiedStrain = self.effort.strain
                        }
                        if self.maximumHR > 0, self.speakZones, !self.speech.isSpeaking {
                            let zone = WatchCoaching.zone(bpm: bpm, maximum: self.maximumHR)
                            if self.coach.zoneAlert(zone: zone, at: Date()) {
                                self.deliverCue(WatchCoachCue(
                                    english: "Heart rate zone \(zone)",
                                    hindi: "हार्ट रेट ज़ोन \(zone)",
                                    haptic: .warning
                                ))
                            }
                        }
                    }
                case HKQuantityTypeIdentifier.activeEnergyBurned.rawValue:
                    self.run?.calories = stats?.sumQuantity()?.doubleValue(for: .kilocalorie())
                default: break
                }
            }
            self.checkpointIfDue(at: Date())
        }
    }

    private func deliverCue(_ cue: WatchCoachCue) {
        let haptic: WKHapticType = {
            switch cue.haptic {
            case .split, .finish: return .success
            case .turn: return .directionUp
            case .warning: return .notification
            case .fuel, .interval: return .click
            }
        }()
        WKInterfaceDevice.current().play(haptic)
        guard !quietMode else { return }
        announce(cue.english, hindi: cue.hindi)
    }

    private func announce(_ english: String, hindi: String) {
        guard !quietMode, !speech.isSpeaking else { return }
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playback, mode: .default, options: [.duckOthers])
            try audio.setActive(true)
        } catch { return }
        let voice = AVSpeechSynthesisVoice(language: language)
        let utterance = AVSpeechUtterance(string: language == "hi-IN" && voice != nil ? hindi : english)
        utterance.voice = voice ?? AVSpeechSynthesisVoice(language: "en-US")
        speech.delegate = self
        speech.speak(utterance)
    }

    private func stopSpeaking() {
        speech.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

extension WatchWorkout: AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async {
            guard !self.speech.isSpeaking else { return }
            self.stopSpeaking()
        }
    }
}
