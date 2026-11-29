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
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published var returnToStart = false
    @AppStorage("watch.coach.splits") var speakSplits = true
    @AppStorage("watch.coach.navigation") var speakNavigation = true
    @AppStorage("watch.coach.pace") var targetPace = 360
    @AppStorage("watch.coach.paceAlerts") var speakPace = false
    @AppStorage("watch.coach.zoneAlerts") var speakZones = false
    @AppStorage("watch.coach.maximumHR") var maximumHR = 0
    @AppStorage("watch.coach.restingHR") var restingHR = 0
    @AppStorage("watch.coach.language") var language = "en-US"
    @AppStorage("watch.ui.batterySaver") var forceBatterySaver = false

    private let files = WatchRunFiles()
    private let health = HKHealthStore()
    private let location = CLLocationManager()
    private let pedometer = CMPedometer()
    private let speech = AVSpeechSynthesizer()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var coach = WatchCoaching()
    private var paceSmoother = WatchPaceSmoother()
    private var effort = WatchQualifiedEffort()
    private var audioObserver: NSObjectProtocol?
    private var lastNavigationCheck = Date.distantPast
    private var lastCheckpointWrite: Date = .distantPast
    private var announcedBackToStartArrival = false
    private var elevationWindow: [(distance: Double, elevation: Double)] = []

    var canResume: Bool { session != nil && !busy }

    private override init() {
        super.init()
        location.delegate = self
        location.activityType = .fitness
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.distanceFilter = 3
        do {
            run = try files.read(WatchRun.self, at: files.checkpoint)
            fix = run?.segments.reversed().compactMap { $0.last }.first
        } catch {
            if FileManager.default.fileExists(atPath: files.checkpoint.path) {
                status = "Workout checkpoint unavailable"
            }
        }
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        refreshBatteryPolicy(isLuminanceReduced: false)
        audioObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.stopSpeaking() }
    }

    func refreshBatteryPolicy(isLuminanceReduced: Bool) {
        let device = WKInterfaceDevice.current()
        let policy = WatchBatteryPolicy.evaluate(
            batteryLevel: device.batteryLevel >= 0 ? device.batteryLevel : nil,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled || forceBatterySaver,
            isLuminanceReduced: isLuminanceReduced
        )
        if policy != batteryPolicy {
            batteryPolicy = policy
            location.distanceFilter = policy.gpsDistanceFilterMeters
        }
    }

    private func startPedometer(from date: Date) {
        guard CMPedometer.isCadenceAvailable() else { return }
        pedometer.startUpdates(from: date) { [weak self] data, _ in
            guard let cadencePerSec = data?.currentCadence?.doubleValue, cadencePerSec.isFinite else { return }
            DispatchQueue.main.async {
                guard let self, self.run?.phase == .running else { return }
                self.run?.cadenceSpm = cadencePerSec * 60.0
            }
        }
    }

    private func stopPedometer() {
        pedometer.stopUpdates()
    }

    func reloadRoute() {
        guard run == nil else { return }
        route = try? files.read(WatchRoute.self, at: files.root.appendingPathComponent("route.json"))
    }

    func activate() {
        WatchRunLink.shared.activate()
        WatchRunLink.shared.flush()
        if run?.phase == .finished { deliver() }
        reloadRoute()
        recover()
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
                paceSmoother.reset()
                effort.reset()
                elevationWindow.removeAll()
                smoothedPace = nil
                routeProgress = nil
                upcomingTurn = nil
                isOffRoute = false
                wasCrashRestored = false
                recentElevationDeltaMeters = nil
                recentElevationDistanceMeters = 0
                announcedBackToStartArrival = false
                fix = nil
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
            try FileManager.default.removeItem(at: files.checkpoint)
            self.run = nil
            WatchRunLink.shared.flush()
            if status.isEmpty { status = run.healthSaved ? "Run saved" : "Run saved on Watch" }
        } catch {
            status = "Storage unavailable. Retry saving."
        }
    }

    private func checkpoint() {
        guard var snapshot = run else { return }
        snapshot.checkpointedAt = Date()
        do {
            try files.write(snapshot, to: files.checkpoint)
            lastCheckpointWrite = Date()
        } catch {
            status = "Workout checkpoint could not be saved"
        }
    }

    private func checkpointIfDue(at now: Date) {
        if now.timeIntervalSince(lastCheckpointWrite) >= 5 { checkpoint() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let now = Date()
        refreshBatteryPolicy(isLuminanceReduced: false)
        for point in locations {
            let validElevation = (point.verticalAccuracy >= 0 && point.verticalAccuracy <= 25 && point.altitude.isFinite)
                ? point.altitude : nil
            let sample = WatchFix(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude,
                                  date: point.timestamp, accuracy: point.horizontalAccuracy,
                                  elevationMeters: validElevation)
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
                if speakSplits {
                    let minutes = split / 60
                    let seconds = split % 60
                    announce("\(run.splits.count) kilometers. Split \(minutes) minutes \(seconds) seconds.",
                             hindi: "\(run.splits.count) किलोमीटर। स्प्लिट \(minutes) मिनट \(seconds) सेकंड।")
                }
            }
            if speakPace, !speech.isSpeaking, let run, run.distance >= 200,
               let pace = smoothedPace ?? run.currentPace,
               let band = coach.paceAlert(pace: pace, target: Double(targetPace), at: sample.date) {
                if band > 0 {
                    announce("Below target pace. Speed up if comfortable.", hindi: "रफ़्तार लक्ष्य से कम है।")
                } else {
                    announce("Above target pace. Ease back if needed.", hindi: "रफ़्तार लक्ष्य से ज़्यादा है।")
                }
            }
        }
        checkpointIfDue(at: now)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .denied { status = "Location permission is required for GPS." }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState, date: Date) {
        DispatchQueue.main.async {
            guard self.session === workoutSession else { return }
            if toState == .paused {
                self.run?.pause(at: date)
                self.location.stopUpdatingLocation()
                self.stopSpeaking()
            } else if toState == .running, self.run?.phase == .paused {
                self.run?.resume(at: date)
                self.location.startUpdatingLocation()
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
                    if let bpm, self.run?.phase == .running {
                        if self.restingHR > 0, self.maximumHR > self.restingHR + 20 {
                            self.effort.record(bpm: bpm, at: Date(),
                                               restingHR: Double(self.restingHR),
                                               maxHR: Double(self.maximumHR))
                            self.run?.qualifiedStrain = self.effort.strain
                        }
                        if self.maximumHR > 0, self.speakZones, !self.speech.isSpeaking {
                            let zone = WatchCoaching.zone(bpm: bpm, maximum: self.maximumHR)
                            if self.coach.zoneAlert(zone: zone, at: Date()) {
                                self.announce("Heart rate zone \(zone)", hindi: "हार्ट रेट ज़ोन \(zone)")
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

    private func announce(_ english: String, hindi: String) {
        guard !speech.isSpeaking else { return }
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
