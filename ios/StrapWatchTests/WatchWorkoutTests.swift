import XCTest
@testable import StrapWatchExtension
import CoreLocation
import WatchKit

final class WatchWorkoutManagerTests: XCTestCase {
    var manager: WatchWorkoutManager!
    private var suiteName: String!
    private var defaults: UserDefaults!
    
    override func setUp() {
        super.setUp()
        suiteName = "strap.watch.test." + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)!
        manager = WatchWorkoutManager(testDefaults: defaults)
    }
    
    override func tearDown() {
        manager.discard()
        manager = nil
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func fix(latitude: Double, longitude: Double = -122.4194, time: Date) -> CLLocation {
        CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                   altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: time)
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
        manager.start(activity: .other, trackRoute: false)
        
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
        manager.setDistanceForTesting(10000) // 10km
        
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
        XCTAssertEqual(manager.heartRateHistory.count, 1)
        XCTAssertEqual(manager.heartRateHistory.first?.bpm, 150)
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
        let base = Date().addingTimeInterval(-8)
        let fixes = (0...5).map { i in
            fix(latitude: 37.7749 + Double(i) * 0.000025,
                time: base.addingTimeInterval(Double(i)))
        }
        manager.ingestLocationsForTesting(fixes)
        XCTAssertNotNil(manager.currentPace)
        XCTAssertGreaterThan(manager.distanceMeters, 10)
    }
    
    func testSplitTracking() {
        manager.start(activity: .run, trackRoute: true)
        manager.setElapsedForTesting(600)
        manager.setDistanceForTesting(990)
        let base = Date().addingTimeInterval(-6)
        manager.ingestLocationsForTesting([
            fix(latitude: 37.7749, time: base),
            fix(latitude: 37.77505, time: base.addingTimeInterval(5))
        ])
        XCTAssertEqual(manager.splitSeconds.count, 1)
        XCTAssertGreaterThanOrEqual(manager.distanceMeters, 1000)
    }
    
    func testCrashStatePersistence() {
        manager.start(activity: .run, trackRoute: true)
        manager.setElapsedForTesting(1800)
        manager.setDistanceForTesting(5000)
        manager.addHeartRateSample(150)
        manager.persistCrashStateForTesting()
        let restored = WatchWorkoutManager(testDefaults: defaults)
        restored.restoreCrashStateForTesting()
        XCTAssertEqual(restored.elapsedSeconds, 1800)
        XCTAssertEqual(restored.distanceMeters, 5000)
        XCTAssertEqual(restored.currentSession?.id, manager.currentSession?.id)
    }
    
    func testBackToStartDirection() throws {
        manager.start(activity: .run, trackRoute: true)
        let base = Date().addingTimeInterval(-6)
        manager.ingestLocationsForTesting([
            fix(latitude: 37.7749, time: base),
            fix(latitude: 37.7750, time: base.addingTimeInterval(5))
        ])
        let result = try XCTUnwrap(manager.backToStartDirection())
        XCTAssertEqual(result.distance, 11.1, accuracy: 1)
        XCTAssertEqual(result.bearing, 180, accuracy: 5)
    }
    
    func testOffRouteDetection() {
        let route = [
            WatchRoutePoint(latitude: 37.7749, longitude: -122.4194, unix: 0, accuracyMeters: 5, heartRate: nil, pace: nil, elevation: nil),
            WatchRoutePoint(latitude: 37.7849, longitude: -122.4194, unix: 0, accuracyMeters: 5, heartRate: nil, pace: nil, elevation: nil)
        ]
        manager.start(activity: .run, trackRoute: true, importedRoute: route)
        manager.checkOffRoute(currentLocation: fix(latitude: 37.7749, time: Date()))
        XCTAssertFalse(manager.isOffRoute)
        let offRouteManager = WatchWorkoutManager(testDefaults: defaults)
        offRouteManager.start(activity: .run, trackRoute: true, importedRoute: route)
        offRouteManager.checkOffRoute(currentLocation: fix(latitude: 37.7799, longitude: -122.4100, time: Date()))
        XCTAssertTrue(offRouteManager.isOffRoute)
        XCTAssertGreaterThan(offRouteManager.distanceToRoute, 50)
    }
    
    func testRaceGhostProjection() throws {
        let ghost = WatchRaceGhost(targetDistanceMeters: 10000, targetDurationSeconds: 3600, route: nil)
        manager.start(activity: .run, trackRoute: true, raceGhost: ghost)
        manager.setElapsedForTesting(1800)
        manager.setDistanceForTesting(5000)
        manager.tick()
        let updated = try XCTUnwrap(manager.currentSession?.raceGhost)
        XCTAssertEqual(updated.currentProgress, 0.5, accuracy: 0.01)
        XCTAssertNotNil(updated.projectedFinishTime)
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
        
        let simplified = store.testSimplifyRoute(points, tolerance: 10.0)
        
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
        
        let turns = store.testComputeTurnGuidance(from: points)
        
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
        let flatTerrain = store.testClassifyTerrain(grade: 0.5, points: flatPoints)
        XCTAssertEqual(flatTerrain, .road)
        
        // Steep trail
        let trailPoints = (0..<10).map { i in
            WatchRoutePoint(latitude: 37.7749 + Double(i) * 0.001, longitude: -122.4194, unix: Double(i), accuracyMeters: 5, heartRate: nil, pace: nil, elevation: 10.0 + Double(i) * 20)
        }
        let trailTerrain = store.testClassifyTerrain(grade: 15.0, points: trailPoints)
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
        let suite = "strap.watch.battery.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = WatchWorkoutManager(testDefaults: defaults)
        
        // Normal battery
        manager.setBatteryForTesting(level: 0.5, state: .charging)
        XCTAssertFalse(manager.isLowPowerMode)
        XCTAssertEqual(manager.gpsUpdateInterval, 1.0)
        
        // Low battery
        manager.setBatteryForTesting(level: 0.15, state: .unplugged)
        XCTAssertTrue(manager.isLowPowerMode)
        XCTAssertEqual(manager.gpsUpdateInterval, 5.0)
        XCTAssertEqual(manager.heartRateUpdateInterval, 10.0)
        XCTAssertEqual(manager.screenUpdateInterval, 2.0)
    }
}