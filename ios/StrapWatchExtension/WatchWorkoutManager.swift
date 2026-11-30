import Foundation
import CoreLocation
import Combine
import HealthKit
import SwiftUI
import WatchKit

enum WatchWorkoutPhase: String, Codable, Equatable, CaseIterable {
    case idle
    case preparing
    case recording
    case paused
    case saving
    case saved
    case discarded
    case restoring
}

struct WatchWorkoutMetrics: Codable, Equatable {
    var elapsedSeconds: Int = 0
    var distanceMeters: Double = 0
    var averageHeartRate: Int?
    var maximumHeartRate: Int?
    var calories: Int?
    var activityStrain: Double?
    var currentPace: Double? // seconds per kilometer
    var averagePace: Double?
    var cadence: Int? // steps per minute
    var splits: [WatchWorkoutSplit] = []
}

struct WatchWorkoutSplit: Codable, Equatable {
    let index: Int
    let distanceMeters: Double
    let elapsedSeconds: Int
    let averageHeartRate: Int?
    let averagePace: Double?
}

struct WatchRoutePoint: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let unix: TimeInterval
    let accuracyMeters: Double
    let heartRate: Int?
    let pace: Double?
    let elevation: Double?
    
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct WatchWorkoutSession: Codable, Identifiable, Equatable {
    let id: UUID
    let activityKind: String
    let activityLabel: String
    let startedAt: Date
    var endedAt: Date?
    var phase: WatchWorkoutPhase = .idle
    var metrics: WatchWorkoutMetrics = WatchWorkoutMetrics()
    var route: [WatchRoutePoint] = []
    var hasGPS: Bool = false
    var importedRoute: [WatchRoutePoint]? = nil
    var raceGhost: WatchRaceGhost? = nil
    var exportHeartRate: [WatchExportHeartRate]? = nil
    var exportPauses: [WatchExportPause]? = nil
    
    var duration: TimeInterval? {
        guard let endedAt else { return nil }
        return endedAt.timeIntervalSince(startedAt)
    }
}

struct WatchExportHeartRate: Codable, Equatable {
    let unix: TimeInterval
    let bpm: Int
}

struct WatchExportPause: Codable, Equatable {
    let start: Date
    let end: Date
}

struct WatchRaceGhost: Codable, Equatable {
    let targetDistanceMeters: Double
    let targetDurationSeconds: Int
    let route: [WatchRoutePoint]?
    var currentProgress: Double = 0 // 0-1
    var projectedFinishTime: Date?
    var isAhead: Bool = false
    var timeDeltaSeconds: Int = 0
}

final class WatchWorkoutManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = WatchWorkoutManager()
    
    @Published private(set) var phase: WatchWorkoutPhase = .idle
    @Published private(set) var elapsedSeconds: Int = 0
    @Published private(set) var liveCalories: Int?
    @Published private(set) var liveActivityStrain: Double?
    @Published private(set) var distanceMeters: Double = 0
    @Published private(set) var currentPace: Double? // seconds per km
    @Published private(set) var averagePace: Double?
    @Published private(set) var cadence: Int? // steps per minute
    @Published private(set) var splitSeconds: [Int] = []
    @Published private(set) var status: String = "Ready"
    @Published private(set) var currentSession: WatchWorkoutSession?
    @Published private(set) var route: [WatchRoutePoint] = []
    @Published private(set) var savedWorkouts: [WatchWorkoutSession] = []
    @Published private(set) var gpsAccuracy: CLLocationAccuracy = -1
    @Published private(set) var gpsFixQuality: GPSFixQuality = .none
    @Published private(set) var isOffRoute: Bool = false
    @Published private(set) var distanceToRoute: Double = 0
    @Published private(set) var nextTurn: WatchTurnGuidance?
    @Published private(set) var distanceToNextTurn: Double = 0
    @Published private(set) var batteryLevel: Float = 1.0
    @Published private(set) var batteryState: WKInterfaceDeviceBatteryState = .unknown
    @Published private(set) var heartRate: Int?
    @Published private(set) var heartRateHistory: [WatchHeartRateSample] = []
    
    private let history: WatchWorkoutHistory
    private let stateDefaults: UserDefaults
    private let hardwareEnabled: Bool
    private let manager = CLLocationManager()
    private let healthStore = HKHealthStore()
    private var heartRateQuery: HKAnchoredObjectQuery?
    private var startTime: Date?
    private var activeSince: Date?
    private var accumulated: TimeInterval = 0
    private var lastFix: CLLocation?
    private var nextSplitMeters: Double = 1000
    private var lastSplitElapsed: Int = 0
    private var currentActivityKind: ActivityKind = .run
    private var trackRoute: Bool = true
    private(set) var gpsEnabled: Bool = false
    private var paceSamples: [Double] = []
    private var cadenceSamples: [Int] = []
    private var lastCadenceUpdate: Date?
    
    // Profile data for accurate calorie/HR/strain calculations
    private var profileWeightKg: Double?
    private(set) var profileMaxHR: Double?
    private(set) var profileRestingHR: Double?
    private var profileSex: Sex?
    private var profileHeightCm: Double?
    private var profileAge: Int?
    
    private var heartRateSamples: [Int] = []
    private var exportHeartRate: [WatchExportHeartRate] = []
    private var exportPauses: [WatchExportPause] = []
    private var exportPauseStarted: Date?
    private var calorieShadow = WatchCalorieShadowCapture()
    private var hrSampleCount: Int = 0
    private var energyTotal = 0.0
    private var activityTRIMP = 0.0
    private var lastEnergySample: (at: Date, bpm: Int)?
    
    // Pace smoothing
    private let paceSmoothingWindow = 5
    private var rawPaceSamples: [Double] = []
    
    // Off-route detection
    private var offRouteThreshold: Double = 25 // meters
    private var lastOffRouteCheck: Date?
    
    // Crash-state restoration
    private let crashStateKey = "strap.watch.crashState"
    private var crashStateTimer: Timer?
    
    // Battery monitoring
    private var batteryMonitorTimer: Timer?
    
    // Haptics
    private let hapticEngine = WKHapticType.self
    
    init(testDefaults: UserDefaults? = nil) {
        stateDefaults = testDefaults ?? .standard
        history = WatchWorkoutHistory(defaults: testDefaults ?? .standard)
        hardwareEnabled = testDefaults == nil
        super.init()
        guard hardwareEnabled else { return }
        savedWorkouts = history.all()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 3
        manager.allowsBackgroundLocationUpdates = true
        
        // Restore crash state if any
        restoreCrashState()
        
        // Start battery monitoring
        startBatteryMonitoring()
        
        // Enable HealthKit for heart rate
        requestHealthKitAuthorization()
    }
    
    private func requestHealthKitAuthorization() {
        let typesToRead: Set<HKObjectType> = [
            HKQuantityType.quantityType(forIdentifier: .heartRate)!,
            HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!,
            HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning)!,
            HKQuantityType.quantityType(forIdentifier: .stepCount)!
        ]
        let typesToShare: Set<HKSampleType> = [
            HKQuantityType.workoutType(),
            HKQuantityType.quantityType(forIdentifier: .heartRate)!,
            HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!,
            HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning)!,
            HKQuantityType.quantityType(forIdentifier: .stepCount)!
        ]
        
        healthStore.requestAuthorization(toShare: typesToShare, read: typesToRead) { success, error in
            if let error = error {
                print("HealthKit authorization failed: \(error)")
            }
        }
    }
    
    private func startBatteryMonitoring() {
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        batteryLevel = WKInterfaceDevice.current().batteryLevel
        batteryState = WKInterfaceDevice.current().batteryState
        
        batteryMonitorTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.batteryLevel = WKInterfaceDevice.current().batteryLevel
            self.batteryState = WKInterfaceDevice.current().batteryState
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
    
    func start(activity: ActivityKind, trackRoute: Bool, importedRoute: [WatchRoutePoint]? = nil, raceGhost: WatchRaceGhost? = nil, routeRecord: WatchRouteStore.RouteRecord? = nil) {
        guard phase == .idle || phase == .discarded || phase == .saved else { return }
        
        currentActivityKind = activity
        self.trackRoute = trackRoute
        gpsEnabled = trackRoute && activitySupportsGPS(activity)
        
        // Reset state
        phase = .preparing
        elapsedSeconds = 0
        distanceMeters = 0
        currentPace = nil
        averagePace = nil
        cadence = nil
        splitSeconds = []
        route = []
        lastFix = nil
        accumulated = 0
        nextSplitMeters = 1000
        lastSplitElapsed = 0
        heartRateSamples = []
        exportHeartRate = []
        exportPauses = []
        exportPauseStarted = nil
        calorieShadow = WatchCalorieShadowCapture()
        hrSampleCount = 0
        energyTotal = 0
        activityTRIMP = 0
        liveCalories = nil
        liveActivityStrain = nil
        lastEnergySample = nil
        paceSamples = []
        cadenceSamples = []
        rawPaceSamples = []
        isOffRoute = false
        distanceToRoute = 0
        nextTurn = nil
        distanceToNextTurn = 0
        heartRateHistory = []
        
        startTime = Date()
        activeSince = Date()
        
        let session = WatchWorkoutSession(
            id: UUID(),
            activityKind: activity.rawValue,
            activityLabel: activity.label,
            startedAt: startTime!,
            hasGPS: gpsEnabled,
            importedRoute: importedRoute,
            raceGhost: raceGhost
        )
        currentSession = session
        phase = .recording
        status = gpsEnabled ? "Recording · GPS" : "Recording · No GPS"
        
        // Start crash state persistence
        startCrashStatePersistence()
        
        if gpsEnabled && hardwareEnabled {
            guard CLLocationManager.locationServicesEnabled() else {
                status = "Enable Location Services in Watch Settings"
                phase = .recording
                return
            }
            manager.requestWhenInUseAuthorization()
            if manager.authorizationStatus == .authorizedWhenInUse ||
               manager.authorizationStatus == .authorizedAlways {
                manager.startUpdatingLocation()
            } else {
                status = "Location permission needed for GPS"
            }
        }
        
        // Start heart rate monitoring via HealthKit
        startHeartRateMonitoring()
        
        // Compute turn guidance if imported route available
        if let importedRoute = importedRoute {
            computeTurnGuidance(from: importedRoute)
        }
        
        // Mark route as used if provided
        if let routeRecord = routeRecord {
            WatchRouteStore.shared.markRouteUsed(id: routeRecord.id)
        }
    }
    
    private func activitySupportsGPS(_ activity: ActivityKind) -> Bool {
        activity.supportsGPS
    }
    
    private func startHeartRateMonitoring() {
        guard hardwareEnabled else { return }
        guard HKHealthStore.isHealthDataAvailable(), heartRateQuery == nil else { return }
        
        let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        let query = HKAnchoredObjectQuery(type: heartRateType, predicate: nil, anchor: nil, limit: HKObjectQueryNoLimit) { [weak self] _, samples, _, _, _ in
            self?.processHeartRateSamples(samples)
        }
        query.updateHandler = { [weak self] _, samples, _, _, _ in
            self?.processHeartRateSamples(samples)
        }
        heartRateQuery = query
        healthStore.execute(query)
    }
    
    private func processHeartRateSamples(_ samples: [HKSample]?) {
        guard let samples = samples as? [HKQuantitySample] else { return }
        
        for sample in samples {
            let hr = Int(sample.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())))
            let observedAt = sample.endDate
            
            DispatchQueue.main.async {
                self.addHeartRateSample(hr, observedAt: observedAt)
            }
        }
    }
    
    func pause() {
        guard phase == .recording else { return }
        refreshElapsed()
        accumulated += Date().timeIntervalSince(activeSince ?? Date())
        activeSince = nil
        phase = .paused
        exportPauseStarted = Date()
        breakEnergyInterval()
        lastFix = nil
        if gpsEnabled && hardwareEnabled {
            manager.stopUpdatingLocation()
        }
        stopHeartRateMonitoring()
        status = "Paused"
        playHaptic(.click)
    }
    
    func resume() {
        guard phase == .paused else { return }
        phase = .recording
        breakEnergyInterval()
        activeSince = Date()
        if let pause = exportPauseStarted, let resumed = activeSince, resumed > pause {
            exportPauses.append(.init(start: pause, end: resumed))
        }
        exportPauseStarted = nil
        lastFix = nil
        if gpsEnabled && hardwareEnabled {
            manager.startUpdatingLocation()
        }
        startHeartRateMonitoring()
        status = gpsEnabled ? "Recording · GPS" : "Recording · No GPS"
        playHaptic(.success)
    }
    
    func stop(save: Bool = true) {
        guard phase == .recording || phase == .paused else { return }
        refreshElapsed()
        if phase == .recording {
            accumulated += Date().timeIntervalSince(activeSince ?? Date())
        }
        phase = save ? .saving : .discarded
        activeSince = nil
        lastFix = nil
        if gpsEnabled && hardwareEnabled {
            manager.stopUpdatingLocation()
        }
        stopHeartRateMonitoring()
        stopCrashStatePersistence()
        
        if save, var session = currentSession {
            session.endedAt = Date()
            session.phase = .saved
            session.metrics = WatchWorkoutMetrics(
                elapsedSeconds: elapsedSeconds,
                distanceMeters: distanceMeters,
                averageHeartRate: averageHeartRate(),
                maximumHeartRate: maxHeartRate(),
                calories: liveCalories,
                activityStrain: liveActivityStrain,
                currentPace: currentPace,
                averagePace: averagePace,
                cadence: cadence,
                splits: buildSplits()
            )
            session.route = route
            session.exportHeartRate = exportHeartRate
            if let pause = exportPauseStarted, let end = session.endedAt, end > pause {
                exportPauses.append(.init(start: pause, end: end))
            }
            session.exportPauses = exportPauses
            guard history.save(session) else {
                status = "Workout finished, but saving failed."
                phase = .recording
                return
            }
            savedWorkouts = history.all()
            currentSession = session
            phase = .saved
            status = String(format: "Saved · %.2f km · %d:%02d", distanceMeters / 1000, elapsedSeconds / 60, elapsedSeconds % 60)
            playHaptic(.success)
        } else {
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
        let active = activeSince.map { Date().timeIntervalSince($0) } ?? 0
        elapsedSeconds = Int((accumulated + active).rounded(.down))
    }
    
    func tick() {
        refreshElapsed()
        updateRaceGhost()
        if let lastFix { checkOffRoute(currentLocation: lastFix) }
    }
    
    func addHeartRateSample(_ hr: Int, observedAt: Date = Date()) {
        guard phase == .recording else { return }
        guard (35...220).contains(hr), observedAt.timeIntervalSinceReferenceDate.isFinite else {
            breakEnergyInterval()
            return
        }
        heartRateSamples.append(hr)
        heartRate = hr
        heartRateHistory.append(WatchHeartRateSample(time: observedAt, bpm: hr))
        // Keep last 30 minutes
        let cutoff = Date().addingTimeInterval(-30 * 60)
        heartRateHistory.removeAll { $0.time < cutoff }
        
        exportHeartRate.append(.init(unix: observedAt.timeIntervalSince1970, bpm: hr))
        calorieShadow.append(hr: hr, at: observedAt, anchors: shadowAnchors)
        hrSampleCount += 1
        
        if let previous = lastEnergySample {
            let delta = observedAt.timeIntervalSince(previous.at)
            guard delta > 0 else { return }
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
               let bmr = WatchCalories.bmrKcalPerDay(weightKg: weight, heightCm: height, age: Double(age), sex: sex),
               let gate = WatchCalories.gateHR(restingHR: resting, maxHR: maximum) {
                let rate = Double(previous.bpm) >= gate
                    ? max(0, WatchCalories.keytelKcalPerS(hr: Double(previous.bpm), maxHR: maximum,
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
    }
    
    private var shadowAnchors: WatchCalorieShadowCapture.Anchors? {
        guard let weight = profileWeightKg, let height = profileHeightCm, let age = profileAge,
              let sex = profileSex, let resting = profileRestingHR, let maximum = profileMaxHR,
              WatchCalories.bmrKcalPerDay(weightKg: weight, heightCm: height, age: Double(age), sex: sex) != nil,
              WatchCalories.gateHR(restingHR: resting, maxHR: maximum) != nil else { return nil }
        let baseline = sex == .male ? 0 : (sex == .female ? 1 : 2)
        return .init(profile: .init(weightKg: weight, heightCm: height, age: Double(age), sex: sex,
                                     recoveredBaseline: baseline), restingHR: resting, maxHR: maximum)
    }
    
    private func breakEnergyInterval() {
        lastEnergySample = nil
        if phase == .recording || phase == .paused { calorieShadow.interrupt() }
    }
    
    private func averageHeartRate() -> Int? {
        guard !heartRateSamples.isEmpty else { return nil }
        return heartRateSamples.reduce(0, +) / heartRateSamples.count
    }
    
    private func maxHeartRate() -> Int? {
        guard !heartRateSamples.isEmpty else { return nil }
        return heartRateSamples.max()
    }
    
    private func buildSplits() -> [WatchWorkoutSplit] {
        var splits: [WatchWorkoutSplit] = []
        var currentSplitHR: [Int] = []
        var currentSplitPaces: [Double] = []
        var splitIndex = 1
        
        for (index, hr) in heartRateSamples.enumerated() {
            currentSplitHR.append(hr)
            if index < rawPaceSamples.count {
                currentSplitPaces.append(rawPaceSamples[index])
            }
            if currentSplitHR.count >= 100 && distanceMeters >= Double(splitIndex) * 1000 {
                let avgSplitHR = currentSplitHR.reduce(0, +) / currentSplitHR.count
                let avgSplitPace = currentSplitPaces.isEmpty ? nil : currentSplitPaces.reduce(0, +) / Double(currentSplitPaces.count)
                splits.append(WatchWorkoutSplit(
                    index: splitIndex,
                    distanceMeters: Double(splitIndex) * 1000,
                    elapsedSeconds: min(elapsedSeconds, index + 1),
                    averageHeartRate: avgSplitHR,
                    averagePace: avgSplitPace
                ))
                splitIndex += 1
                currentSplitHR = []
                currentSplitPaces = []
            }
        }
        return splits
    }
    
    func deleteWorkout(id: UUID) {
        guard history.delete(id: id) else {
            status = "Could not delete workout."
            return
        }
        savedWorkouts = history.all()
    }
    
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            status = "Location permission denied"
            if phase == .recording && gpsEnabled && hardwareEnabled {
                gpsEnabled = false
                manager.stopUpdatingLocation()
            }
        } else if manager.authorizationStatus == .authorizedWhenInUse ||
                  manager.authorizationStatus == .authorizedAlways {
            if phase == .recording && trackRoute && activitySupportsGPS(currentActivityKind) && !gpsEnabled {
                gpsEnabled = true
                manager.startUpdatingLocation()
            }
        }
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard phase == .recording && gpsEnabled else { return }
        
        for fix in locations {
            guard fix.horizontalAccuracy > 0, fix.horizontalAccuracy <= 30,
                  abs(fix.timestamp.timeIntervalSinceNow) <= 10,
                  fix.coordinate.latitude.isFinite, fix.coordinate.longitude.isFinite else { continue }
            
            gpsAccuracy = fix.horizontalAccuracy
            updateGPSFixQuality(fix.horizontalAccuracy)
            
            if let previous = lastFix {
                let delta = fix.distance(from: previous)
                let seconds = fix.timestamp.timeIntervalSince(previous.timestamp)
                guard seconds > 0 else { continue }
                guard delta / seconds <= 8.5 else {
                    lastFix = fix
                    continue
                }
                if delta >= 1 {
                    distanceMeters += delta
                    refreshElapsed()
                    
                    // Calculate pace (seconds per km)
                    let speed = delta / seconds // m/s
                    if speed > 0 {
                        let pace = 1000 / speed // seconds per km
                        rawPaceSamples.append(pace)
                        if rawPaceSamples.count > paceSmoothingWindow {
                            rawPaceSamples.removeFirst()
                        }
                        currentPace = smoothPace(rawPaceSamples)
                        updateAveragePace()
                        // Approximate GPS-derived cadence is diagnostic-only, never native cadence.
                        updateCadenceFromGPS(speed: speed)
                    }
                    
                    while distanceMeters >= nextSplitMeters {
                        splitSeconds.append(max(0, elapsedSeconds - lastSplitElapsed))
                        lastSplitElapsed = elapsedSeconds
                        nextSplitMeters += 1000
                    }
                }
            }
            refreshElapsed()
            lastFix = fix
            
            let routePoint = WatchRoutePoint(
                latitude: fix.coordinate.latitude,
                longitude: fix.coordinate.longitude,
                unix: fix.timestamp.timeIntervalSince1970,
                accuracyMeters: fix.horizontalAccuracy,
                heartRate: heartRate,
                pace: currentPace,
                elevation: fix.altitude.isFinite ? fix.altitude : nil
            )
            route.append(routePoint)
            
            // Update turn guidance
            updateTurnGuidance(currentLocation: fix)
            
            // Check off-route
            checkOffRoute(currentLocation: fix)
        }
    }
    
    private func updateGPSFixQuality(_ accuracy: CLLocationAccuracy) {
        switch accuracy {
        case ..<5: gpsFixQuality = .excellent
        case 5..<10: gpsFixQuality = .good
        case 10..<20: gpsFixQuality = .fair
        default: gpsFixQuality = .poor
        }
    }
    
    private func smoothPace(_ samples: [Double]) -> Double? {
        guard !samples.isEmpty else { return nil }
        // Remove outliers (top/bottom 20%)
        let sorted = samples.sorted()
        let trimCount = Int(Double(sorted.count) * 0.2)
        let trimmed = Array(sorted[trimCount..<(sorted.count - trimCount)])
        return trimmed.reduce(0, +) / Double(trimmed.count)
    }
    
    private func updateAveragePace() {
        guard elapsedSeconds > 0, distanceMeters > 0 else { return }
        averagePace = Double(elapsedSeconds) / (distanceMeters / 1000)
    }
    
    private func updateCadenceFromGPS(speed: Double) {
        // Rough estimate: running cadence ~ 160-180 spm at typical speeds
        // This is a placeholder; real cadence would come from accelerometer
        let estimatedCadence = Int(160 + (speed - 2.5) * 10) // 2.5 m/s ≈ 9 min/km
        cadenceSamples.append(max(140, min(200, estimatedCadence)))
        if cadenceSamples.count > 10 {
            cadenceSamples.removeFirst()
        }
        cadence = cadenceSamples.reduce(0, +) / cadenceSamples.count
        lastCadenceUpdate = Date()
    }
    
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if phase == .recording {
            status = "GPS: \(error.localizedDescription)"
        }
    }
    
    // MARK: - Off-route Detection
    
    func checkOffRoute(currentLocation: CLLocation) {
        guard let importedRoute = currentSession?.importedRoute,
              !importedRoute.isEmpty,
              phase == .recording else { return }
        
        let now = Date()
        if let lastCheck = lastOffRouteCheck, now.timeIntervalSince(lastCheck) < 5 { return }
        lastOffRouteCheck = now
        
        // Find closest point on imported route
        var minDistance = Double.greatestFiniteMagnitude
        for point in importedRoute {
            let routeLoc = CLLocation(latitude: point.latitude, longitude: point.longitude)
            let distance = currentLocation.distance(from: routeLoc)
            if distance < minDistance {
                minDistance = distance
            }
        }
        
        distanceToRoute = minDistance
        let wasOffRoute = isOffRoute
        isOffRoute = minDistance > offRouteThreshold
        
        if isOffRoute != wasOffRoute {
            if isOffRoute {
                playHaptic(.failure)
                status = "OFF ROUTE · \(Int(minDistance))m"
            } else {
                playHaptic(.success)
                status = gpsEnabled ? "Recording · GPS" : "Recording · No GPS"
            }
        }
    }
    
    // MARK: - Turn Guidance
    
    private func computeTurnGuidance(from route: [WatchRoutePoint]) {
        guard route.count >= 3 else { return }
        
        var turns: [WatchTurnGuidance] = []
        var distanceFromStart = 0.0
        
        for i in 1..<route.count-1 {
            let prev = CLLocation(latitude: route[i-1].latitude, longitude: route[i-1].longitude)
            let curr = CLLocation(latitude: route[i].latitude, longitude: route[i].longitude)
            let next = CLLocation(latitude: route[i+1].latitude, longitude: route[i+1].longitude)
            
            distanceFromStart += prev.distance(from: curr)
            
            let bearing1 = bearing(from: prev, to: curr)
            let bearing2 = bearing(from: curr, to: next)
            let angleDiff = abs(bearing2 - bearing1).truncatingRemainder(dividingBy: 360)
            let turnAngle = min(angleDiff, 360 - angleDiff)
            
            if turnAngle > 25 { // Significant turn threshold
                let direction: TurnDirection
                let diff = (bearing2 - bearing1).truncatingRemainder(dividingBy: 360)
                if diff > 180 {
                    direction = .left
                } else if diff < -180 {
                    direction = .right
                } else if diff > 0 {
                    direction = .right
                } else {
                    direction = .left
                }
                
                turns.append(WatchTurnGuidance(
                    location: route[i],
                    direction: direction,
                    angle: turnAngle,
                    distanceFromStart: distanceFromStart
                ))
            }
        }
        
        // Store turns for guidance - find next upcoming turn
        if !turns.isEmpty {
            updateNextTurn(currentLocation: lastFix, turns: turns)
        }
    }
    
    private func updateTurnGuidance(currentLocation: CLLocation) {
        guard let importedRoute = currentSession?.importedRoute,
              !importedRoute.isEmpty else { return }
        
        // Find closest point on route
        var closestIndex = 0
        var minDistance = Double.greatestFiniteMagnitude
        for (index, point) in importedRoute.enumerated() {
            let routeLoc = CLLocation(latitude: point.latitude, longitude: point.longitude)
            let distance = currentLocation.distance(from: routeLoc)
            if distance < minDistance {
                minDistance = distance
                closestIndex = index
            }
        }
        
        // Recompute turns if needed
        computeTurnGuidance(from: importedRoute)
    }
    
    private func updateNextTurn(currentLocation: CLLocation?, turns: [WatchTurnGuidance]) {
        guard let currentLocation = currentLocation,
              !turns.isEmpty else { return }
        
        // Find closest point on imported route
        guard let importedRoute = currentSession?.importedRoute,
              !importedRoute.isEmpty else { return }
        
        var closestIndex = 0
        var minDistance = Double.greatestFiniteMagnitude
        for (index, point) in importedRoute.enumerated() {
            let routeLoc = CLLocation(latitude: point.latitude, longitude: point.longitude)
            let distance = currentLocation.distance(from: routeLoc)
            if distance < minDistance {
                minDistance = distance
                closestIndex = index
            }
        }
        
        // Find next turn after current position
        for turn in turns {
            if let turnIndex = importedRoute.firstIndex(where: { 
                $0.latitude == turn.location.latitude && $0.longitude == turn.location.longitude 
            }), turnIndex > closestIndex {
                // Calculate distance along route to turn
                var distanceToTurn = 0.0
                for i in closestIndex..<turnIndex {
                    let p1 = CLLocation(latitude: importedRoute[i].latitude, longitude: importedRoute[i].longitude)
                    let p2 = CLLocation(latitude: importedRoute[i+1].latitude, longitude: importedRoute[i+1].longitude)
                    distanceToTurn += p1.distance(from: p2)
                }
                
                nextTurn = turn
                distanceToNextTurn = distanceToTurn
                
                // Trigger haptic for upcoming turn
                if distanceToTurn < 50 && distanceToTurn > 30 {
                    playHaptic(.directionUp)
                } else if distanceToTurn < 10 {
                    playHaptic(.directionDown)
                }
                return
            }
        }
        
        // No upcoming turns
        nextTurn = nil
        distanceToNextTurn = 0
    }
    
    private func bearing(from: CLLocation, to: CLLocation) -> Double {
        let lat1 = from.coordinate.latitude * .pi / 180
        let lon1 = from.coordinate.longitude * .pi / 180
        let lat2 = to.coordinate.latitude * .pi / 180
        let lon2 = to.coordinate.longitude * .pi / 180
        
        let dLon = lon2 - lon1
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let bearing = atan2(y, x) * 180 / .pi
        return (bearing + 360).truncatingRemainder(dividingBy: 360)
    }
    
    // MARK: - Race Ghost
    
    private func updateRaceGhost() {
        guard var ghost = currentSession?.raceGhost,
              ghost.targetDistanceMeters > 0,
              ghost.targetDurationSeconds > 0,
              phase == .recording else { return }
        
        ghost.currentProgress = min(1.0, distanceMeters / ghost.targetDistanceMeters)
        
        // Projected finish time based on current average pace
        if let avgPace = averagePace, distanceMeters > 0 {
            let remainingDistance = ghost.targetDistanceMeters - distanceMeters
            let projectedRemainingTime = remainingDistance / 1000 * avgPace
            ghost.projectedFinishTime = Date().addingTimeInterval(projectedRemainingTime)
            
            let targetFinishTime = currentSession?.startedAt.addingTimeInterval(TimeInterval(ghost.targetDurationSeconds)) ?? Date()
            ghost.timeDeltaSeconds = Int(ghost.projectedFinishTime!.timeIntervalSince(targetFinishTime))
            ghost.isAhead = ghost.timeDeltaSeconds < 0
        }
        
        currentSession?.raceGhost = ghost
    }
    
    // MARK: - Back to Start
    
    func backToStartDirection() -> (bearing: Double, distance: Double)? {
        guard let startPoint = route.first,
              let currentLocation = lastFix else { return nil }
        
        let startLoc = CLLocation(latitude: startPoint.latitude, longitude: startPoint.longitude)
        let distance = currentLocation.distance(from: startLoc)
        let bearing = currentLocation.bearingTo(startLoc)
        
        return (bearing, distance)
    }
    
    // MARK: - Crash State Persistence
    
    private func startCrashStatePersistence() {
        guard hardwareEnabled else { return }
        crashStateTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.persistCrashState()
        }
    }
    
    private func stopCrashStatePersistence() {
        crashStateTimer?.invalidate()
        crashStateTimer = nil
        clearCrashState()
    }
    
    private func persistCrashState() {
        guard phase == .recording || phase == .paused,
              let session = currentSession else { return }
        
        let crashState = WatchCrashState(
            session: session,
            phase: phase,
            elapsedSeconds: elapsedSeconds,
            distanceMeters: distanceMeters,
            accumulated: accumulated,
            activeSince: activeSince,
            heartRateSamples: heartRateSamples,
            exportHeartRate: exportHeartRate,
            exportPauses: exportPauses,
            exportPauseStarted: exportPauseStarted,
            energyTotal: energyTotal,
            activityTRIMP: activityTRIMP,
            lastEnergySample: lastEnergySample.map { WatchCalorieSample(hr: $0.bpm, at: $0.at) },
            route: route,
            splitSeconds: splitSeconds,
            nextSplitMeters: nextSplitMeters,
            lastSplitElapsed: lastSplitElapsed,
            lastFix: lastFix.map {
                WatchCrashCoordinate(
                    latitude: $0.coordinate.latitude,
                    longitude: $0.coordinate.longitude,
                    timestamp: $0.timestamp
                )
            },
            rawPaceSamples: rawPaceSamples,
            cadenceSamples: cadenceSamples
        )
        
        do {
            let data = try JSONEncoder().encode(crashState)
            stateDefaults.set(data, forKey: crashStateKey)
        } catch {
            print("Failed to persist crash state: \(error)")
        }
    }
    
    private func restoreCrashState() {
        guard let data = stateDefaults.data(forKey: crashStateKey),
              let crashState = try? JSONDecoder().decode(WatchCrashState.self, from: data) else { return }
        
        // Only restore if the session was recent (within 24 hours)
        guard Date().timeIntervalSince(crashState.session.startedAt) < 24 * 3600 else {
            clearCrashState()
            return
        }
        
        phase = .restoring
        currentSession = crashState.session
        elapsedSeconds = crashState.elapsedSeconds
        distanceMeters = crashState.distanceMeters
        accumulated = crashState.accumulated
        activeSince = crashState.activeSince
        heartRateSamples = crashState.heartRateSamples
        exportHeartRate = crashState.exportHeartRate
        exportPauses = crashState.exportPauses
        exportPauseStarted = crashState.exportPauseStarted
        energyTotal = crashState.energyTotal
        activityTRIMP = crashState.activityTRIMP
        lastEnergySample = crashState.lastEnergySample.map { ($0.at, $0.hr) }
        route = crashState.route
        splitSeconds = crashState.splitSeconds
        nextSplitMeters = crashState.nextSplitMeters
        lastSplitElapsed = crashState.lastSplitElapsed
        lastFix = crashState.lastFix.map {
            CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude),
                altitude: 0,
                horizontalAccuracy: 0,
                verticalAccuracy: -1,
                timestamp: $0.timestamp
            )
        }
        rawPaceSamples = crashState.rawPaceSamples
        cadenceSamples = crashState.cadenceSamples
        
        // Recalculate live metrics
        liveCalories = Int(energyTotal.rounded())
        liveActivityStrain = min(21, activityTRIMP / 10)
        
        if let avgHR = averageHeartRate() { /* already calculated */ }
        
        // Resume based on phase
        if crashState.phase == .recording {
            phase = .recording
            activeSince = Date() // Restart active timer
            if gpsEnabled && hardwareEnabled { manager.startUpdatingLocation() }
            startHeartRateMonitoring()
            startCrashStatePersistence()
        } else if crashState.phase == .paused {
            phase = .paused
        }
        
        status = "Restored from \(crashState.phase.rawValue)"
    }
    
    private func clearCrashState() {
        stateDefaults.removeObject(forKey: crashStateKey)
    }
    
    #if DEBUG
    // Test-only inputs, with an isolated defaults/history instance and no
    // HealthKit, GPS, haptics or battery monitoring side effects.
    func setElapsedForTesting(_ seconds: Int) {
        precondition(!hardwareEnabled)
        accumulated = Double(seconds)
        activeSince = nil
        elapsedSeconds = seconds
    }

    func setDistanceForTesting(_ meters: Double) {
        precondition(!hardwareEnabled)
        distanceMeters = meters
        updateAveragePace()
    }

    func ingestLocationsForTesting(_ locations: [CLLocation]) {
        precondition(!hardwareEnabled)
        locationManager(manager, didUpdateLocations: locations)
    }

    func persistCrashStateForTesting() {
        precondition(!hardwareEnabled)
        persistCrashState()
    }

    func restoreCrashStateForTesting() {
        precondition(!hardwareEnabled)
        restoreCrashState()
    }

    func setBatteryForTesting(level: Float, state: WKInterfaceDeviceBatteryState) {
        precondition(!hardwareEnabled)
        batteryLevel = level
        batteryState = state
    }
    #endif

    // MARK: - Battery-Aware Behavior
    
    var isLowPowerMode: Bool {
        batteryLevel >= 0 && batteryLevel < 0.2
    }
    
    var gpsUpdateInterval: TimeInterval {
        isLowPowerMode ? 5.0 : 1.0
    }
    
    var heartRateUpdateInterval: TimeInterval {
        isLowPowerMode ? 10.0 : 2.0
    }
    
    var screenUpdateInterval: TimeInterval {
        isLowPowerMode ? 2.0 : 1.0
    }
    
    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            if phase == .recording && gpsEnabled {
                manager.startUpdatingLocation()
            }
        case .background, .inactive:
            // Keep GPS running in background for workout
            break
        @unknown default:
            break
        }
    }
    
    private func playHaptic(_ type: WKHapticType) {
        guard hardwareEnabled else { return }
        WKInterfaceDevice.current().play(type)
    }
    
    func stopHeartRateMonitoring() {
        if let heartRateQuery {
            healthStore.stop(heartRateQuery)
            self.heartRateQuery = nil
        }
    }
}

// MARK: - Supporting Types

enum GPSFixQuality: String, CaseIterable {
    case none = "None"
    case poor = "Poor"
    case fair = "Fair"
    case good = "Good"
    case excellent = "Excellent"
    
    var color: Color {
        switch self {
        case .none: return .gray
        case .poor: return .red
        case .fair: return .orange
        case .good: return .yellow
        case .excellent: return .green
        }
    }
    
    var icon: String {
        switch self {
        case .none: return "location.slash"
        case .poor: return "location.fill"
        case .fair: return "location.fill"
        case .good: return "location.fill"
        case .excellent: return "location.fill"
        }
    }
}

struct WatchHeartRateSample: Identifiable, Codable, Equatable {
    let id = UUID()
    let time: Date
    let bpm: Int
}

struct WatchTurnGuidance: Codable, Equatable {
    let location: WatchRoutePoint
    let direction: TurnDirection
    let angle: Double
    let distanceFromStart: Double
}

enum TurnDirection: String, Codable, Equatable {
    case left
    case right
    case straight
    case uturn
    
    var icon: String {
        switch self {
        case .left: return "arrow.turn.up.left"
        case .right: return "arrow.turn.up.right"
        case .straight: return "arrow.up"
        case .uturn: return "arrow.uturn.up"
        }
    }
}

struct WatchCrashCoordinate: Codable, Equatable {
    let latitude: Double
    let longitude: Double
    let timestamp: Date
}

struct WatchCrashState: Codable, Equatable {
    let session: WatchWorkoutSession
    let phase: WatchWorkoutPhase
    let elapsedSeconds: Int
    let distanceMeters: Double
    let accumulated: TimeInterval
    let activeSince: Date?
    let heartRateSamples: [Int]
    let exportHeartRate: [WatchExportHeartRate]
    let exportPauses: [WatchExportPause]
    let exportPauseStarted: Date?
    let energyTotal: Double
    let activityTRIMP: Double
    let lastEnergySample: WatchCalorieSample?
    let route: [WatchRoutePoint]
    let splitSeconds: [Int]
    let nextSplitMeters: Double
    let lastSplitElapsed: Int
    let lastFix: WatchCrashCoordinate?
    let rawPaceSamples: [Double]
    let cadenceSamples: [Int]
}

// CLLocation extensions
extension CLLocation {
    func bearingTo(_ location: CLLocation) -> Double {
        let lat1 = coordinate.latitude * .pi / 180
        let lon1 = coordinate.longitude * .pi / 180
        let lat2 = location.coordinate.latitude * .pi / 180
        let lon2 = location.coordinate.longitude * .pi / 180
        
        let dLon = lon2 - lon1
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let bearing = atan2(y, x) * 180 / .pi
        return (bearing + 360).truncatingRemainder(dividingBy: 360)
    }
}