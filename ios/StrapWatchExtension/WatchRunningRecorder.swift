import WatchKit
import Combine
import HealthKit
import CoreLocation

// MARK: - Watch Running Types

enum WatchRunningPage: Int, CaseIterable, Hashable {
    case pace = 0
    case heartRate = 1
    case map = 2
    case strain = 3
    case splits = 4
}

typealias WatchRunningMetrics = WorkoutMetrics

// MARK: - Watch Running Recorder

final class WatchRunningRecorder: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = WatchRunningRecorder()
    
    @Published private(set) var phase: WorkoutPhase = .idle
    @Published private(set) var metrics = WorkoutMetrics()
    @Published private(set) var route: [CLLocation] = []
    @Published private(set) var splits: [WorkoutSplit] = []
    @Published private(set) var status: String = "Ready"
    @Published private(set) var activityTRIMP: Double = 0.0
    @Published private(set) var profileMaxHR: Double?
    @Published private(set) var profileRestingHR: Double?
    
    let locationManager = CLLocationManager()
    private let healthStore = HKHealthStore()
    private var workoutSession: HKWorkoutSession?
    private var workoutBuilder: HKLiveWorkoutBuilder?
    private(set) var startTime: Date?
    private var activeSince: Date?
    private var accumulated: TimeInterval = 0
    private var lastFix: CLLocation?
    private var routeBuilder: HKWorkoutRouteBuilder?
    private var nextSplitMeters: Double = 1000
    private var lastSplitElapsed: Int = 0
    private var heartRateSamples: [Int] = []
    private var hrSampleCount: Int = 0
    private var energyTotal = 0.0
    private var lastEnergySample: (at: Date, bpm: Int)?
    private var profileWeightKg: Double?
    private var profileSex: HKBiologicalSex?
    private var profileAge: Int?
    private var cadenceSamples: [Int] = []
    
    // For crash-state restoration
    private var crashStateTimer: Timer?
    private let defaults: UserDefaults
    private let hardwareEnabled: Bool
    private var startupTask: Task<Void, Never>?
    private var startupGeneration = 0
    // Invalidates asynchronous route-save callbacks from previous workouts.
    private var routeSaveGeneration: UInt64 = 0
    // Test hook exercises delayed HealthKit startup without using a real HealthKit session.
    var startupGateForTesting: (() async throws -> Void)?
    
    init(testDefaults: UserDefaults? = nil) {
        let defaults = testDefaults ?? .standard
        self.defaults = defaults
        self.hardwareEnabled = testDefaults == nil
        super.init()
        
        guard hardwareEnabled else { return }
        
        locationManager.delegate = self
        locationManager.activityType = .fitness
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 2
        locationManager.pausesLocationUpdatesAutomatically = false
        #if !targetEnvironment(simulator)
        locationManager.allowsBackgroundLocationUpdates = true
        #endif
        
        // Restore crash state if any
        restoreCrashState()
    }
    
    func updateProfile(
        weightKg: Double?,
        maxHR: Double?,
        restingHR: Double?,
        sex: HKBiologicalSex?,
        age: Int?
    ) {
        self.profileWeightKg = weightKg
        self.profileMaxHR = maxHR
        self.profileRestingHR = restingHR
        self.profileSex = sex
        self.profileAge = age
    }
    
    func start(activity: String = "Running") {
        guard phase == .idle || phase == .discarded || phase == .saved else { return }
        
        routeSaveGeneration &+= 1
        phase = .preparing
        metrics = WatchRunningMetrics()
        route = []
        splits = []
        lastFix = nil
        accumulated = 0
        nextSplitMeters = 1000
        lastSplitElapsed = 0
        heartRateSamples = []
        hrSampleCount = 0
        energyTotal = 0
        activityTRIMP = 0
        lastEnergySample = nil
        cadenceSamples = []
        
        startTime = Date()
        activeSince = nil
        status = "Starting HealthKit…"

        if !hardwareEnabled && startupGateForTesting == nil {
            // Test mode: bypass HealthKit and go directly to recording
            activeSince = Date()
            phase = .recording
            status = "Recording · Test mode"
            crashStateTimer?.invalidate()
            crashStateTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
                self?.persistCrashState()
            }
            return
        }

        // GPS may start acquiring, but recording must await successful
        // HealthKit collection startup.
        startupGeneration &+= 1
        let generation = startupGeneration
        startupTask = Task { [weak self] in
            await self?.startWorkoutSession(activityType: .running, generation: generation)
        }

        guard hardwareEnabled else { return }
        // Start location updates
        if CLLocationManager.locationServicesEnabled() {
            locationManager.requestWhenInUseAuthorization()
            if locationManager.authorizationStatus == .authorizedWhenInUse ||
               locationManager.authorizationStatus == .authorizedAlways {
                locationManager.startUpdatingLocation()
                status = "Starting HealthKit · GPS acquiring"
            } else {
                status = "Starting HealthKit · GPS permission pending"
            }
        } else {
            status = "Starting HealthKit · Location services off"
        }
        
        // Recording and crash persistence start only after HealthKit confirms
        // collection startup in startWorkoutSession.
    }
    
    private func startWorkoutSession(activityType: HKWorkoutActivityType, generation: Int) async {
        // A delayed completion from an abandoned session must never mutate a restarted run.
        guard phase == .preparing, startupGeneration == generation, !Task.isCancelled else { return }
        if let gate = startupGateForTesting {
            do {
                try await gate()
                guard phase == .preparing, startupGeneration == generation, !Task.isCancelled else { return }
                activeSince = Date()
                phase = .recording
                status = "Recording · Simulated HealthKit active"
            } catch {
                guard startupGeneration == generation else { return }
                phase = .idle
                status = "HealthKit error: \(error.localizedDescription)"
            }
            return
        }

        let configuration = HKWorkoutConfiguration()
        configuration.activityType = activityType
        configuration.locationType = .outdoor

        var session: HKWorkoutSession?
        var builder: HKLiveWorkoutBuilder?
        do {
            let newSession = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
            session = newSession
            let newBuilder = newSession.associatedWorkoutBuilder()
            builder = newBuilder
            newBuilder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: configuration)
            newSession.delegate = self
            newBuilder.delegate = self
            guard startupGeneration == generation, phase == .preparing, !Task.isCancelled else {
                newSession.end()
                return
            }
            workoutSession = newSession
            workoutBuilder = newBuilder
            routeBuilder = HKWorkoutRouteBuilder(healthStore: healthStore, device: nil)
            newSession.startActivity(with: startTime ?? Date())
            try await newBuilder.beginCollection(at: startTime ?? Date())
            guard startupGeneration == generation, phase == .preparing, !Task.isCancelled else {
                newSession.end()
                try? await newBuilder.endCollection(at: Date())
                if workoutSession === newSession {
                    workoutSession = nil
                    workoutBuilder = nil
                    routeBuilder = nil
                }
                return
            }
            activeSince = Date()
            phase = .recording
            status = "Recording · HealthKit active"
            startupTask = nil
            crashStateTimer?.invalidate()
            crashStateTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
                self?.persistCrashState()
            }
        } catch {
            session?.end()
            if let builder { try? await builder.endCollection(at: Date()) }
            guard startupGeneration == generation else { return }
            workoutSession = nil
            workoutBuilder = nil
            routeBuilder = nil
            startupTask = nil
            locationManager.stopUpdatingLocation()
            activeSince = nil
            phase = .idle
            status = "HealthKit error: \(error.localizedDescription)"
        }
    }

    func pause() {
        guard phase == .recording else { return }
        refreshElapsed()
        accumulated += Date().timeIntervalSince(activeSince ?? Date())
        activeSince = nil
        phase = .paused
        if hardwareEnabled {
            locationManager.stopUpdatingLocation()
            workoutSession?.pause()
        }
        status = "Paused"
        breakEnergyInterval()
        persistCrashState()
    }
    
    func resume() {
        guard phase == .paused else { return }
        // Crash-state metadata alone does not restore an active HealthKit session.
        // Never report a live workout or accumulate GPS data without its session.
        guard !hardwareEnabled || workoutSession != nil else {
            status = "Recovery only · HealthKit session unavailable"
            return
        }
        phase = .recording
        breakEnergyInterval()
        activeSince = Date()
        if hardwareEnabled {
            locationManager.startUpdatingLocation()
            workoutSession?.resume()
        }
        status = "Recording"
    }
    
    func stop(save: Bool = true) {
        guard phase == .preparing || phase == .recording || phase == .paused else { return }
        if phase == .preparing {
            startupGeneration &+= 1
            startupTask?.cancel()
            startupTask = nil
            workoutSession?.end()
            workoutSession = nil
            workoutBuilder = nil
            routeBuilder = nil
            locationManager.stopUpdatingLocation()
            crashStateTimer?.invalidate()
            crashStateTimer = nil
            activeSince = nil
            clearCrashState()
            phase = .discarded
            status = "Startup cancelled"
            return
        }
        refreshElapsed()
        if phase == .recording {
            accumulated += Date().timeIntervalSince(activeSince ?? Date())
        }
        phase = save ? .saving : .discarded
        activeSince = nil
        lastFix = nil
        if hardwareEnabled {
            locationManager.stopUpdatingLocation()
        }
        crashStateTimer?.invalidate()
        crashStateTimer = nil
        
        if save {
            if hardwareEnabled {
                Task {
                    await finishWorkoutSession()
                }
            } else {
                // Test mode: transition directly to saved
                clearCrashState()
                phase = .saved
                status = "Saved · Test mode"
            }
        } else {
            // Discard must stop the live HealthKit session as well as the UI.
            // Otherwise sensors can continue running after the user exits.
            workoutSession?.end()
            workoutSession = nil
            workoutBuilder = nil
            routeBuilder = nil
            clearCrashState()
            phase = .discarded
            status = "Discarded"
        }
    }
    
    private func finishWorkoutSession() async {
        do {
            workoutSession?.end()
            try await workoutBuilder?.endCollection(at: Date())
            guard let builder = workoutBuilder else {
                throw NSError(domain: "STRAP.WatchRunningRecorder", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "HealthKit workout builder unavailable"])
            }
            let workout = try await builder.finishWorkout()
            guard let workout else {
                throw NSError(domain: "STRAP.WatchRunningRecorder", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "HealthKit did not return a saved workout"])
            }
            // Route persistence is a separate asynchronous HealthKit operation.
            // Publish its actual completion, never infer success from workout save.
            let pendingRouteBuilder = routeBuilder
            workoutSession = nil
            workoutBuilder = nil
            routeBuilder = nil
            clearCrashState()
            phase = .saved
            let distance = workout.totalDistance?.doubleValue(for: .meter()) ?? metrics.distanceMeters
            let duration = workout.duration
            let routeLabel = pendingRouteBuilder == nil ? "no GPS route" : "route pending"
            status = String(format: "Workout saved · %@ · %.2f km · %d:%02d",
                            routeLabel, distance / 1000, Int(duration) / 60, Int(duration) % 60)
            if let pendingRouteBuilder {
                let saveGeneration = routeSaveGeneration
                pendingRouteBuilder.finishRoute(with: workout, metadata: nil) { [weak self] savedRoute, error in
                    if let error {
                        NSLog("STRAP watch: route save failed: %@", error.localizedDescription)
                    }
                    DispatchQueue.main.async {
                        guard let self, self.routeSaveGeneration == saveGeneration,
                              self.phase == .saved,
                              self.status.contains("route pending") else { return }
                        let outcome = error != nil ? "route save failed" :
                            (savedRoute == nil ? "route not returned" : "route saved")
                        self.status = self.status.replacingOccurrences(of: "route pending", with: outcome)
                    }
                }
            }
        } catch {
            // The HealthKit session has already been ended. A failed save must
            // never transition back to live recording or resume GPS/HR sampling.
            // Keep the crash snapshot so the interrupted workout is not silently lost.
            workoutSession = nil
            activeSince = nil
            phase = .paused
            status = "Save failed · Recovery only: \(error.localizedDescription)"
        }
    }
    
    private func refreshElapsed() {
        guard phase == .recording || phase == .paused else { return }
        let active = activeSince.map { Date().timeIntervalSince($0) } ?? 0
        metrics.elapsedSeconds = Int((accumulated + active).rounded(.down))
    }
    
    func tick() {
        refreshElapsed()
    }
    
    func addHeartRateSample(_ hr: Int, observedAt: Date = Date()) {
        guard phase == .recording else { return }
        guard (35...220).contains(hr), observedAt.timeIntervalSinceReferenceDate.isFinite else {
            breakEnergyInterval()
            return
        }
        heartRateSamples.append(hr)
        hrSampleCount += 1
        
        metrics.currentHR = hr
        metrics.averageHeartRate = heartRateSamples.isEmpty ? nil : heartRateSamples.reduce(0, +) / heartRateSamples.count
        metrics.maximumHeartRate = max(metrics.maximumHeartRate ?? 0, hr)
        
        // HKLiveWorkoutDataSource already records actual sensor heart rate
        // into HealthKit. Adding the same sample manually would double-count it.
        
        // Calorie and strain calculation (same as iOS)
        if let previous = lastEnergySample {
            let delta = observedAt.timeIntervalSince(previous.at)
            guard delta > 0 else { return }
            if delta <= 30,
               let maximum = profileMaxHR, let resting = profileRestingHR,
               maximum.isFinite, resting.isFinite, resting > 0, maximum > resting {
                let reserve = min(1, max(0, (Double(previous.bpm) - resting) / (maximum - resting)))
                self.activityTRIMP += (delta / 60) * reserve * 0.64 * exp(1.92 * reserve)
                let strain = min(21, self.activityTRIMP / 10)
                if strain.isFinite, metrics.activityStrain != strain { metrics.activityStrain = strain }
            }
            if delta <= 30,
               let weight = profileWeightKg, let age = profileAge, let sex = profileSex,
               let resting = profileRestingHR, let maximum = profileMaxHR,
               let bmr = bmrKcalPerDay(weightKg: weight, age: Double(age), sex: sex),
               let gate = gateHR(restingHR: resting, maxHR: maximum) {
                let rate = Double(previous.bpm) >= gate
                    ? max(0, keytelKcalPerS(hr: Double(previous.bpm), maxHR: maximum, weightKg: weight, age: Double(age), sex: sex) - bmr / 86400)
                    : 0
                energyTotal += rate * delta
                if energyTotal.isFinite, energyTotal < Double(Int32.max) {
                    let rounded = Int(energyTotal.rounded())
                    if metrics.calories != rounded { metrics.calories = rounded }
                }
            }
        }
        lastEnergySample = (observedAt, hr)
    }
    
    func addCadenceSample(_ spm: Int) {
        guard phase == .recording, (0...250).contains(spm) else { return }
        cadenceSamples.append(spm)
        // Use rolling median of last 10 samples for display
        let recent = Array(cadenceSamples.suffix(10))
        if !recent.isEmpty {
            metrics.cadence = recent.sorted()[recent.count / 2]
        }
    }
    
    private func breakEnergyInterval() {
        lastEnergySample = nil
    }
    
    // MARK: - Calorie/Strain Helpers (matching iOS implementation)
    
    private func bmrKcalPerDay(weightKg: Double, age: Double, sex: HKBiologicalSex) -> Double? {
        guard weightKg.isFinite, (30...300).contains(weightKg),
              age.isFinite, (5...110).contains(age) else { return nil }
        let base = 10 * weightKg - 5 * age
        let sexConstant: Double
        switch sex {
        case .male: sexConstant = 5 + 6.25 * 175 // approximate height
        case .female: sexConstant = -161 + 6.25 * 162
        default: sexConstant = -78 + 6.25 * 168
        }
        return max(0, base + sexConstant)
    }
    
    private func gateHR(restingHR: Double, maxHR: Double) -> Double? {
        guard restingHR.isFinite, maxHR.isFinite,
              restingHR > 0, maxHR > restingHR else { return nil }
        return restingHR + 0.40 * (maxHR - restingHR)
    }
    
    private func keytelKcalPerS(hr: Double, maxHR: Double, weightKg: Double, age: Double, sex: HKBiologicalSex) -> Double {
        let c: (activeHR: Double, activeWeight: Double, activeAge: Double, activeAlpha: Double)
        switch sex {
        case .male:
            c = (0.6309, 0.1988, 0.2017, -55.0969)
        case .female:
            c = (0.4472, -0.1263, 0.0740, -20.4022)
        default:
            c = (0.53905, 0.03625, 0.13785, -37.74955)
        }
        let capped = min(hr, maxHR)
        let kJPerMin = c.activeHR * capped + c.activeWeight * weightKg + c.activeAge * age + c.activeAlpha
        return max(0, kJPerMin) / 251.04
    }
    
    // MARK: - CLLocationManagerDelegate
    
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            status = "Location permission denied"
            metrics.hasGPS = false
        } else if manager.authorizationStatus == .authorizedWhenInUse ||
                  manager.authorizationStatus == .authorizedAlways {
            if phase == .recording {
                locationManager.startUpdatingLocation()
                metrics.hasGPS = true
            }
        }
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard phase == .recording else { return }
        for fix in locations {
            guard fix.horizontalAccuracy > 0, fix.horizontalAccuracy <= 30,
                  (hardwareEnabled == false || abs(fix.timestamp.timeIntervalSinceNow) <= 10),
                  fix.coordinate.latitude.isFinite, fix.coordinate.longitude.isFinite else { continue }
            
            metrics.gpsAccuracy = fix.horizontalAccuracy
            metrics.hasGPS = true
            
            if let previous = lastFix {
                let delta = fix.distance(from: previous)
                let seconds = fix.timestamp.timeIntervalSince(previous.timestamp)
                guard seconds > 0 else { continue }
                // Ignore GPS teleportation (8.5 m/s ≈ 30.6 km/h)
                if delta / seconds > 8.5 {
                    lastFix = fix
                    continue
                }
                if delta >= 1 {
                metrics.distanceMeters += delta
                refreshElapsed()
                while metrics.distanceMeters >= nextSplitMeters {
                    let splitTime = max(0, metrics.elapsedSeconds - lastSplitElapsed)
                    splits.append(WorkoutSplit(
                        index: splits.count + 1,
                        distanceMeters: nextSplitMeters,
                        elapsedSeconds: splitTime,
                        averageHeartRate: heartRateSamples.isEmpty ? nil : heartRateSamples.reduce(0, +) / heartRateSamples.count
                    ))
                    lastSplitElapsed = metrics.elapsedSeconds
                    nextSplitMeters += 1000
                }
            }
            }
            lastFix = fix
            route.append(fix)
            
            // Update pace
            if metrics.distanceMeters >= 100, metrics.elapsedSeconds > 0 {
                let pace = Double(metrics.elapsedSeconds) / (metrics.distanceMeters / 1000)
                metrics.currentPace = String(format: "%d:%02d /km", Int(pace) / 60, Int(pace) % 60)
            }
            
            routeBuilder?.insertRouteData([fix]) { _, error in
                if let error {
                    NSLog("STRAP watch: route point failed: %@", error.localizedDescription)
                }
            }
        }
    }
    
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if phase == .recording {
            status = "GPS: \(error.localizedDescription)"
        }
    }
    
    // MARK: - Crash State Persistence
    
    private func persistCrashState() {
        // Persist minimal state for crash recovery
        let state = WatchCrashState(
            phase: phase,
            elapsedSeconds: metrics.elapsedSeconds,
            distanceMeters: metrics.distanceMeters,
            route: route.map { RecorderCrashRoutePoint(location: $0) },
            splits: splits,
            heartRateSamples: heartRateSamples,
            cadenceSamples: cadenceSamples,
            activityTRIMP: activityTRIMP,
            startTime: startTime,
            activeSince: activeSince,
            accumulated: accumulated,
            timestamp: Date()
        )
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: "watch.crash.state")
        }
    }
    
    private func restoreCrashState() {
        guard let data = defaults.data(forKey: "watch.crash.state"),
              let state = try? JSONDecoder().decode(WatchCrashState.self, from: data) else { return }
        
        // Only restore if the crash was recent (within 1 hour)
        guard Date().timeIntervalSince(state.timestamp) < 3600 else {
            clearCrashState()
            return
        }
        
        phase = state.phase
        metrics.elapsedSeconds = state.elapsedSeconds
        metrics.distanceMeters = state.distanceMeters
        route = state.route.map { $0.clLocation }
        splits = state.splits
        heartRateSamples = state.heartRateSamples
        cadenceSamples = state.cadenceSamples
        activityTRIMP = state.activityTRIMP
        startTime = state.startTime
        activeSince = state.activeSince
        accumulated = state.accumulated
        
        if phase == .recording || phase == .paused {
            // A process restart restores stored metrics, not HKWorkoutSession.
            // Keep the run non-recording until a real HealthKit recovery exists.
            phase = .paused
            activeSince = nil
            status = "Recovered data · HealthKit session unavailable"
        }
    }
    
    private func clearCrashState() {
        defaults.removeObject(forKey: "watch.crash.state")
    }
}

// MARK: - Crash State Models

struct WatchCrashState: Codable {
    let phase: WorkoutPhase
    let elapsedSeconds: Int
    let distanceMeters: Double
    let route: [RecorderCrashRoutePoint]
    let splits: [WorkoutSplit]
    let heartRateSamples: [Int]
    let cadenceSamples: [Int]
    let activityTRIMP: Double
    let startTime: Date?
    let activeSince: Date?
    let accumulated: TimeInterval
    let timestamp: Date
}

struct RecorderCrashRoutePoint: Codable {
    let latitude: Double
    let longitude: Double
    let altitude: Double
    let horizontalAccuracy: Double
    let verticalAccuracy: Double
    let timestamp: Date
    
    init(location: CLLocation) {
        self.latitude = location.coordinate.latitude
        self.longitude = location.coordinate.longitude
        self.altitude = location.altitude
        self.horizontalAccuracy = location.horizontalAccuracy
        self.verticalAccuracy = location.verticalAccuracy
        self.timestamp = location.timestamp
    }
    
    var clLocation: CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            altitude: altitude,
            horizontalAccuracy: horizontalAccuracy,
            verticalAccuracy: verticalAccuracy,
            timestamp: timestamp
        )
    }
}

// MARK: - HKWorkoutSessionDelegate & HKLiveWorkoutBuilderDelegate

extension WatchRunningRecorder: HKWorkoutSessionDelegate {
    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
        // Handle session state changes
    }
    
    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        status = "Workout error: \(error.localizedDescription)"
    }
}

extension WatchRunningRecorder: HKLiveWorkoutBuilderDelegate {
    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let type = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        guard collectedTypes.contains(type),
              let statistics = workoutBuilder.statistics(for: type),
              let quantity = statistics.mostRecentQuantity() else { return }
        let bpm = Int(quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())).rounded())
        DispatchQueue.main.async { [weak self] in
            self?.addHeartRateSample(bpm)
        }
    }
    
    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
        // Handle events
    }
}