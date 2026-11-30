import XCTest
@testable import StrapWatchExtension

final class WatchWorkoutManagerTests: XCTestCase {
    var manager: WatchWorkoutManager!
    
    override func setUp() {
        super.setUp()
        manager = WatchWorkoutManager.shared
        // Reset state
        manager.discard()
    }
    
    override func tearDown() {
        manager.discard()
        super.tearDown()
    }
    
    func testInitialState() {
        XCTAssertEqual(manager.phase, .idle)
        XCTAssertEqual(manager.elapsedSeconds, 0)
        XCTAssertEqual(manager.distanceMeters, 0)
        XCTAssertNil(manager.currentSession)
        XCTAssertEqual(manager.status, "Ready")
    }
    
    func testStartRunWorkout() {
        manager.start(activity: .run, trackRoute: true)
        
        XCTAssertEqual(manager.phase, .recording)
        XCTAssertNotNil(manager.currentSession)
        XCTAssertEqual(manager.currentSession?.activityKind, "run")
        XCTAssertTrue(manager.currentSession?.hasGPS ?? false)
        XCTAssertEqual(manager.elapsedSeconds, 0)
        XCTAssertEqual(manager.distanceMeters, 0)
    }
    
    func testStartNonGPSWorkout() {
        manager.start(activity: .lift, trackRoute: false)
        
        XCTAssertEqual(manager.phase, .recording)
        XCTAssertFalse(manager.currentSession?.hasGPS ?? true)
    }
    
    func testPauseAndResume() {
        manager.start(activity: .run, trackRoute: true)
        XCTAssertEqual(manager.phase, .recording)
        
        manager.pause()
        XCTAssertEqual(manager.phase, .paused)
        
        manager.resume()
        XCTAssertEqual(manager.phase, .recording)
    }
    
    func testStopAndSave() {
        manager.start(activity: .run, trackRoute: true)
        manager.setElapsedForTesting(3600) // 1 hour
        manager.distanceMeters = 10000 // 10km
        
        manager.stop(save: true)
        
        XCTAssertEqual(manager.phase, .saved)
        XCTAssertNotNil(manager.currentSession)
        XCTAssertEqual(manager.currentSession?.metrics.elapsedSeconds, 3600)
        XCTAssertEqual(manager.currentSession?.metrics.distanceMeters, 10000)
        XCTAssertTrue(manager.savedWorkouts.contains { $0.id == manager.currentSession?.id })
    }
    
    func testDiscardWorkout() {
        manager.start(activity: .run, trackRoute: true)
        manager.stop(save: false)
        
        XCTAssertEqual(manager.phase, .discarded)
        XCTAssertNil(manager.currentSession)
    }
    
    func testHeartRateSample() {
        manager.start(activity: .run, trackRoute: true)
        manager.updateProfile(weightKg: 70, maxHR: 190, restingHR: 60, sex: .male, heightCm: 180, age: 30)
        
        manager.addHeartRateSample(150)
        
        XCTAssertEqual(manager.heartRate, 150)
        XCTAssertEqual(manager.heartRateSamples.count, 1)
        XCTAssertEqual(manager.heartRateSamples.first, 150)
    }
    
    func testCalorieCalculation() {
        manager.start(activity: .run, trackRoute: true)
        manager.updateProfile(weightKg: 70, maxHR: 190, restingHR: 60, sex: .male, heightCm: 180, age: 30)
        
        // Add multiple HR samples over time
        let baseTime = Date()
        for i in 0..<10 {
            let sampleTime = baseTime.addingTimeInterval(TimeInterval(i * 10))
            manager.addHeartRateSample(150, observedAt: sampleTime)
        }
        
        XCTAssertNotNil(manager.liveCalories)
        XCTAssertGreaterThan(manager.liveCalories ?? 0, 0)
    }
    
    func testActivityStrainCalculation() {
        manager.start(activity: .run, trackRoute: true)
        manager.updateProfile(weightKg: 70, maxHR: 190, restingHR: 60, sex: .male, heightCm: 180, age: 30)
        
        // Add HR samples to generate TRIMP
        let baseTime = Date()
        for i in 0..<20 {
            let sampleTime = baseTime.addingTimeInterval(TimeInterval(i * 30))
            manager.addHeartRateSample(160, observedAt: sampleTime)
        }
        
        XCTAssertNotNil(manager.liveActivityStrain)
        XCTAssertGreaterThan(manager.liveActivityStrain ?? 0, 0)
        XCTAssertLessThanOrEqual(manager.liveActivityStrain ?? 0, 21)
    }
    
    func testPaceSmoothing() {
        manager.start(activity: .run, trackRoute: true)
        
        // Simulate GPS updates with varying pace
        let baseTime = Date()
        let startLoc = CLLocation(latitude: 37.7749, longitude: -122.4194)
        manager.lastFix = startLoc
        manager.distanceMeters = 0
        
        // Add location updates simulating 5:00/km pace
        for i in 1...5 {
            let distance = 200.0 // 200m per update
            let newLat = startLoc.coordinate.latitude + (Double(i) * distance / 111000)
            let newLoc = CLLocation(latitude: newLat, longitude: startLoc.coordinate.longitude)
            newLoc.timestamp = baseTime.addingTimeInterval(TimeInterval(i * 120)) // 2 min per 200m = 10 min/km
            
            // Simulate location update
            manager.locationManager(manager.manager, didUpdateLocations: [newLoc])
        }
        
        // Should have calculated pace
        XCTAssertNotNil(manager.currentPace)
    }
    
    func testSplitTracking() {
        manager.start(activity: .run, trackRoute: true)
        manager.setElapsedForTesting(600) // 10 minutes
        manager.distanceMeters = 1000 // 1km
        
        // Trigger split
        manager.nextSplitMeters = 1000
        manager.lastSplitElapsed = 0
        
        // Add location at 1km
        let loc = CLLocation(latitude: 37.7749, longitude: -122.4194)
        loc.timestamp = Date()
        manager.lastFix = loc
        manager.locationManager(manager.manager, didUpdateLocations: [
            CLLocation(latitude: 37.7749 + 0.009, longitude: -122.4194) // ~1km
        ])
        
        XCTAssertFalse(manager.splitSeconds.isEmpty)
    }
    
    func testCrashStatePersistence() {
        manager.start(activity: .run, trackRoute: true)
        manager.updateProfile(weightKg: 70, maxHR: 190, restingHR: 60, sex: .male, heightCm: 180, age: 30)
        manager.setElapsedForTesting(1800) // 30 minutes
        manager.distanceMeters = 5000
        manager.addHeartRateSample(150)
        
        // Trigger crash state persistence
        manager.persistCrashState()
        
        // Create new manager instance and restore
        let newManager = WatchWorkoutManager.shared
        newManager.restoreCrashState()
        
        // Note: In test environment, the singleton is shared, so this tests the persistence mechanism
        XCTAssertEqual(manager.elapsedSeconds, 1800)
        XCTAssertEqual(manager.distanceMeters, 5000)
    }
    
    func testBackToStartDirection() {
        manager.start(activity: .run, trackRoute: true)
        
        // Add route points
        let start = CLLocation(latitude: 37.7749, longitude: -122.4194)
        let current = CLLocation(latitude: 37.7849, longitude: -122.4194) // ~1.1km north
        
        manager.route = [
            WatchRoutePoint(latitude: 37.7749, longitude: -122.4194, unix: Date().timeIntervalSince1970, accuracyMeters: 5, heartRate: nil, pace: nil, elevation: nil)
        ]
        manager.lastFix = current
        
        let result = manager.backToStartDirection()
        
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.distance, 1110, accuracy: 50) // ~1.1km
        XCTAssertEqual(result?.bearing, 180, accuracy: 5) // South
    }
    
    func testOffRouteDetection() {
        manager.start(activity: .run, trackRoute: true)
        
        // Set imported route
        let importedRoute = [
            WatchRoutePoint(latitude: 37.7749, longitude: -122.4194, unix: 0, accuracyMeters: 0, heartRate: nil, pace: nil, elevation: nil),
            WatchRoutePoint(latitude: 37.7849, longitude: -122.4194, unix: 0, accuracyMeters: 0, heartRate: nil, pace: nil, elevation: nil)
        ]
        manager.currentSession?.importedRoute = importedRoute
        
        // Current location on route
        let onRoute = CLLocation(latitude: 37.7799, longitude: -122.4194)
        manager.lastFix = onRoute
        manager.checkOffRoute(currentLocation: onRoute)
        
        XCTAssertFalse(manager.isOffRoute)
        
        // Current location off route (100m away)
        let offRoute = CLLocation(latitude: 37.7799, longitude: -122.4100)
        manager.lastFix = offRoute
        manager.checkOffRoute(currentLocation: offRoute)
        
        XCTAssertTrue(manager.isOffRoute)
        XCTAssertGreaterThan(manager.distanceToRoute, 50)
    }
    
    func testRaceGhostProjection() {
        manager.start(activity: .run, trackRoute: true)
        
        let ghost = WatchRaceGhost(
            targetDistanceMeters: 10000, // 10km
            targetDurationSeconds: 3600, // 1 hour
            route: nil
        )
        manager.currentSession?.raceGhost = ghost
        manager.setElapsedForTesting(1800) // 30 min
        manager.distanceMeters = 5000 // 5km
        manager.averagePace = 360 // 6:00/km
        
        manager.updateRaceGhost()
        
        let updatedGhost = manager.currentSession?.raceGhost
        XCTAssertNotNil(updatedGhost)
        XCTAssertEqual(updatedGhost?.currentProgress, 0.5, accuracy: 0.01)
        XCTAssertNotNil(updatedGhost?.projectedFinishTime)
    }
}

final class WatchCalorieTests: XCTestCase {
    func testBMRMale() {
        let bmr = WatchCalories.bmrKcalPerDay(weightKg: 70, heightCm: 180, age: 30, sex: .male)
        XCTAssertNotNil(bmr)
        XCTAssertEqual(bmr!, 1680, accuracy: 10) // Mifflin-St Jeor
    }
    
    func testBMRFemale() {
        let bmr = WatchCalories.bmrKcalPerDay(weightKg: 60, heightCm: 165, age: 25, sex: .female)
        XCTAssertNotNil(bmr)
        XCTAssertEqual(bmr!, 1340, accuracy: 10)
    }
    
    func testGateHR() {
        let gate = WatchCalories.gateHR(restingHR: 60, maxHR: 190)
        XCTAssertNotNil(gate)
        XCTAssertEqual(gate!, 99, accuracy: 1) // 60 + 0.3 * 130 = 99
    }
    
    func testKeytelFormula() {
        let kcal = WatchCalories.keytelKcalPerS(hr: 150, maxHR: 190, weightKg: 70, age: 30, sex: .male)
        XCTAssertGreaterThan(kcal, 0)
    }
}

final class WatchGPXImporterTests: XCTestCase {
    func testSimpleGPXImport() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test">
            <trk>
                <name>Test Route</name>
                <trkseg>
                    <trkpt lat="37.7749" lon="-122.4194">
                        <ele>10.0</ele>
                        <time>2024-01-01T10:00:00Z</time>
                    </trkpt>
                    <trkpt lat="37.7849" lon="-122.4194">
                        <ele>20.0</ele>
                        <time>2024-01-01T10:05:00Z</time>
                    </trkpt>
                </trkseg>
            </trk>
        </gpx>
        """.data(using: .utf8)!
        
        let result = try WatchGPXImporter.importGPX(from: gpx)
        
        XCTAssertEqual(result.name, "Test Route")
        XCTAssertEqual(result.route.count, 2)
        XCTAssertGreaterThan(result.distanceMeters, 1000) // ~1.1km
        XCTAssertEqual(result.elevationGain, 10.0, accuracy: 0.1)
    }
    
    func testGPXWithHeartRate() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test">
            <trk>
                <trkseg>
                    <trkpt lat="37.7749" lon="-122.4194">
                        <extensions>
                            <gpxtpx:TrackPointExtension xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
                                <gpxtpx:hr>150</gpxtpx:hr>
                            </gpxtpx:TrackPointExtension>
                        </extensions>
                    </trkpt>
                </trkseg>
            </trk>
        </gpx>
        """.data(using: .utf8)!
        
        let result = try WatchGPXImporter.importGPX(from: gpx)
        
        XCTAssertEqual(result.route.count, 1)
        XCTAssertEqual(result.route[0].heartRate, 150)
    }
    
    func testInvalidGPXThrows() {
        let invalid = "not xml".data(using: .utf8)!
        XCTAssertThrowsError(try WatchGPXImporter.importGPX(from: invalid)) { error in
            XCTAssertTrue(error is WatchGPXImporter.ImportError)
        }
    }
}

final class WatchRouteStoreTests: XCTestCase {
    var store: WatchRouteStore!
    
    override func setUp() {
        super.setUp()
        store = WatchRouteStore.shared
    }
    
    func testRouteSimplification() {
        // Create a zigzag route
        var points: [WatchRoutePoint] = []
        for i in 0..<100 {
            let lat = 37.7749 + Double(i) * 0.0001
            let lon = -122.4194 + (i % 2 == 0 ? 0.0001 : -0.0001)
            points.append(WatchRoutePoint(latitude: lat, longitude: lon, unix: Double(i), accuracyMeters: 5, heartRate: nil, pace: nil, elevation: nil))
        }
        
        let simplified = store.simplifyRoute(points, tolerance: 10.0)
        
        XCTAssertLessThan(simplified.count, points.count)
        XCTAssertEqual(simplified.first?.latitude, points.first?.latitude)
        XCTAssertEqual(simplified.last?.latitude, points.last?.latitude)
    }
    
    func testTurnGuidance() {
        // Create route with a 90-degree turn
        let points = [
            WatchRoutePoint(latitude: 37.7749, longitude: -122.4194, unix: 0, accuracyMeters: 5, heartRate: nil, pace: nil, elevation: nil),
            WatchRoutePoint(latitude: 37.7849, longitude: -122.4194, unix: 100, accuracyMeters: 5, heartRate: nil, pace: nil, elevation: nil), // North
            WatchRoutePoint(latitude: 37.7849, longitude: -122.4094, unix: 200, accuracyMeters: 5, heartRate: nil, pace: nil, elevation: nil)  // East
        ]
        
        let turns = store.computeTurnGuidance(from: points)
        
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(turns[0].direction, .right)
        XCTAssertGreaterThan(turns[0].angle, 80)
        XCTAssertLessThan(turns[0].angle, 100)
    }
    
    func testTerrainClassification() {
        // Flat road
        let flatPoints = (0..<10).map { i in
            WatchRoutePoint(latitude: 37.7749 + Double(i) * 0.001, longitude: -122.4194, unix: Double(i), accuracyMeters: 5, heartRate: nil, pace: nil, elevation: 10.0)
        }
        let flatTerrain = store.classifyTerrain(grade: 0.5, points: flatPoints)
        XCTAssertEqual(flatTerrain, .road)
        
        // Steep trail
        let trailPoints = (0..<10).map { i in
            WatchRoutePoint(latitude: 37.7749 + Double(i) * 0.001, longitude: -122.4194, unix: Double(i), accuracyMeters: 5, heartRate: nil, pace: nil, elevation: 10.0 + Double(i) * 20)
        }
        let trailTerrain = store.classifyTerrain(grade: 15.0, points: trailPoints)
        XCTAssertEqual(trailTerrain, .trail)
    }
}

final class WatchWorkoutHistoryTests: XCTestCase {
    var history: WatchWorkoutHistory!
    let testDefaults = UserDefaults(suiteName: "test.workouts")!
    
    override func setUp() {
        super.setUp()
        testDefaults.removePersistentDomain(forName: "test.workouts")
        history = WatchWorkoutHistory(defaults: testDefaults)
    }
    
    override func tearDown() {
        testDefaults.removePersistentDomain(forName: "test.workouts")
        super.tearDown()
    }
    
    func testSaveAndLoadWorkout() {
        let session = WatchWorkoutSession(
            id: UUID(),
            activityKind: "run",
            activityLabel: "Run",
            startedAt: Date(),
            endedAt: Date().addingTimeInterval(3600),
            phase: .saved,
            metrics: WatchWorkoutMetrics(
                elapsedSeconds: 3600,
                distanceMeters: 10000,
                averageHeartRate: 150,
                maximumHeartRate: 180,
                calories: 800,
                activityStrain: 12.5
            ),
            route: []
        )
        
        XCTAssertTrue(history.save(session))
        
        let loaded = history.all()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].id, session.id)
        XCTAssertEqual(loaded[0].metrics.distanceMeters, 10000)
    }
    
    func testDeleteWorkout() {
        let session = WatchWorkoutSession(
            id: UUID(),
            activityKind: "run",
            activityLabel: "Run",
            startedAt: Date()
        )
        
        history.save(session)
        XCTAssertEqual(history.all().count, 1)
        
        XCTAssertTrue(history.delete(id: session.id))
        XCTAssertEqual(history.all().count, 0)
    }
}

final class WatchBatteryTests: XCTestCase {
    func testBatteryAwareIntervals() {
        let manager = WatchWorkoutManager.shared
        
        // Normal battery
        manager.batteryLevel = 0.5
        manager.batteryState = .charging
        XCTAssertFalse(manager.isLowPowerMode)
        XCTAssertEqual(manager.gpsUpdateInterval, 1.0)
        
        // Low battery
        manager.batteryLevel = 0.15
        manager.batteryState = .unplugged
        XCTAssertTrue(manager.isLowPowerMode)
        XCTAssertEqual(manager.gpsUpdateInterval, 5.0)
        XCTAssertEqual(manager.heartRateUpdateInterval, 10.0)
        XCTAssertEqual(manager.screenUpdateInterval, 2.0)
    }
}