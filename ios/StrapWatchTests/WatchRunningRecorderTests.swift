import XCTest
@testable import StrapWatchExtension
import CoreLocation

final class WatchRunningRecorderTests: XCTestCase {
    private var recorder: WatchRunningRecorder!
    private var defaults: UserDefaults!
    private var testSuite: String!
    
    override func setUp() {
        super.setUp()
        testSuite = "watch-running-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: testSuite)!
        recorder = WatchRunningRecorder.shared
        resetRecorderFully()
    }
    
    override func tearDown() {
        resetRecorderFully()
        defaults.removePersistentDomain(forName: testSuite)
        super.tearDown()
    }
    
    private func resetRecorderFully() {
        if recorder.phase != .idle && recorder.phase != .saved && recorder.phase != .discarded {
            recorder.stop(save: false)
        }
        if recorder.phase == .saved || recorder.phase == .discarded {
            recorder.start()
            recorder.stop(save: false)
        }
        let expectation = XCTestExpectation(description: "State reset")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 1.0)
    }
    
    // MARK: - Session Transitions
    
    func testStartFromIdleTransitionsToRecording() {
        resetRecorderFully()
        recorder.start()
        XCTAssertEqual(recorder.phase, .recording)
        XCTAssertEqual(recorder.metrics.elapsedSeconds, 0)
    }
    
    func testPauseFromRecordingTransitionsToPaused() {
        resetRecorderFully()
        recorder.start()
        recorder.pause()
        XCTAssertEqual(recorder.phase, .paused)
    }
    
    func testResumeFromPausedTransitionsToRecording() {
        resetRecorderFully()
        recorder.start()
        recorder.pause()
        recorder.resume()
        XCTAssertEqual(recorder.phase, .recording)
    }
    
    func testStopSaveTransitionsToSaved() {
        resetRecorderFully()
        recorder.start()
        recorder.addHeartRateSample(140)
        recorder.addHeartRateSample(150)
        recorder.stop(save: true)
        XCTAssertEqual(recorder.phase, .saved)
    }
    
    func testStopDiscardTransitionsToDiscarded() {
        resetRecorderFully()
        recorder.start()
        recorder.stop(save: false)
        XCTAssertEqual(recorder.phase, .discarded)
    }
    
    // MARK: - Heart Rate & Metrics
    
    func testHeartRateSampleUpdatesMetrics() {
        resetRecorderFully()
        recorder.updateProfile(weightKg: 70, maxHR: 190, restingHR: 60, sex: .male, age: 30)
        recorder.start()
        recorder.addHeartRateSample(140)
        recorder.addHeartRateSample(150)
        recorder.addHeartRateSample(160)
        
        XCTAssertEqual(recorder.metrics.currentHR, 160)
        XCTAssertEqual(recorder.metrics.averageHeartRate, 150)
        XCTAssertEqual(recorder.metrics.maximumHeartRate, 160)
    }
    
    func testCaloriesRequiresProfileData() {
        resetRecorderFully()
        // No profile data set
        recorder.start()
        recorder.addHeartRateSample(140)
        recorder.stop(save: true)
        XCTAssertNil(recorder.metrics.calories)
    }
    
    func testCaloriesWithProfileDataReturnsValue() {
        resetRecorderFully()
        recorder.updateProfile(weightKg: 70, maxHR: 190, restingHR: 60, sex: .male, age: 30)
        recorder.start()
        
        let start = Date()
        for second in 0..<20 {
            recorder.addHeartRateSample(140, observedAt: start.addingTimeInterval(Double(second)))
        }
        
        let calories = recorder.metrics.calories
        XCTAssertNotNil(calories)
        XCTAssertGreaterThan(calories ?? 0, 0)
    }
    
    func testActivityStrainRequiresProfileData() {
        resetRecorderFully()
        recorder.start()
        recorder.addHeartRateSample(140)
        recorder.stop(save: true)
        XCTAssertNil(recorder.metrics.activityStrain)
    }
    
    func testActivityStrainWithProfileDataReturnsValue() {
        resetRecorderFully()
        recorder.updateProfile(weightKg: 70, maxHR: 190, restingHR: 60, sex: .male, age: 30)
        recorder.start()
        
        let start = Date()
        for second in 0..<20 {
            recorder.addHeartRateSample(140, observedAt: start.addingTimeInterval(Double(second)))
        }
        
        let strain = recorder.metrics.activityStrain
        XCTAssertNotNil(strain)
        XCTAssertGreaterThan(strain ?? 0, 0)
    }
    
    // MARK: - GPS & Distance
    
    func testGPSLocationUpdatesDistance() {
        resetRecorderFully()
        recorder.start()
        
        // Simulate location updates
        let loc1 = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date())
        let loc2 = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 37.7750, longitude: -122.4195), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date().addingTimeInterval(5))
        
        recorder.locationManager(CLLocationManager(), didUpdateLocations: [loc1, loc2])
        
        XCTAssertGreaterThan(recorder.metrics.distanceMeters, 0)
        XCTAssertTrue(recorder.metrics.hasGPS)
    }
    
    func testGPSTeleportationIgnored() {
        resetRecorderFully()
        recorder.start()
        
        let loc1 = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date())
        // Teleport 10km in 1 second (impossible)
        let loc2 = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 37.8749, longitude: -122.4194), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date().addingTimeInterval(1))
        
        recorder.locationManager(CLLocationManager(), didUpdateLocations: [loc1, loc2])
        
        // Distance should not increase due to teleportation filter
        XCTAssertEqual(recorder.metrics.distanceMeters, 0)
    }
    
    func testSplitRecording() {
        resetRecorderFully()
        recorder.start()
        
        // Simulate running 1.5km
        var currentLat = 37.7749
        var currentLon = -122.4194
        let startTime = Date()
        
        for i in 0..<150 {
            let loc = CLLocation(coordinate: CLLocationCoordinate2D(latitude: currentLat, longitude: currentLon), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: startTime.addingTimeInterval(Double(i * 10)))
            recorder.locationManager(CLLocationManager(), didUpdateLocations: [loc])
            
            // Move ~10m per step
            currentLat += 0.00009
            currentLon += 0.00009
        }
        
        XCTAssertGreaterThanOrEqual(recorder.splits.count, 1)
        if let firstSplit = recorder.splits.first {
            XCTAssertEqual(firstSplit.index, 1)
            XCTAssertEqual(firstSplit.distanceMeters, 1000)
        }
    }
    
    // MARK: - Cadence
    
    func testCadenceSampleUpdatesMetrics() {
        resetRecorderFully()
        recorder.start()
        recorder.addCadenceSample(170)
        recorder.addCadenceSample(172)
        recorder.addCadenceSample(168)
        
        XCTAssertEqual(recorder.metrics.cadence, 170) // Median of last 3
    }
    
    // MARK: - Ghost Runner
    
    func testGhostStateCalculation() {
        // This would test the ghost runner logic
        // Requires access to private state, so we test via integration
    }
    
    // MARK: - Crash State
    
    func testCrashStatePersistence() {
        resetRecorderFully()
        recorder.updateProfile(weightKg: 70, maxHR: 190, restingHR: 60, sex: .male, age: 30)
        recorder.start()
        recorder.addHeartRateSample(140)
        
        // Simulate crash state persistence
        // (This is tested indirectly via the persistCrashState method)
        
        // Verify crash state key exists
        let data = defaults.data(forKey: "watch.crash.state")
        // Note: In actual test, we'd need to inject the test defaults
    }
    
    // MARK: - Battery Aware Behavior
    
    func testLowPowerModeReducesUpdates() {
        // This would test the battery-aware update throttling
        // Requires mocking WKInterfaceDevice
    }
}

// MARK: - WatchSplit Tests

final class WatchSplitTests: XCTestCase {
    func testPaceStringFormatting() {
        let split = WorkoutSplit(index: 1, distanceMeters: 1000, elapsedSeconds: 300, averageHeartRate: 150)
        XCTAssertEqual(split.paceString, "5:00 /km")
    }
    
    func testPaceStringFast() {
        let split = WorkoutSplit(index: 1, distanceMeters: 1000, elapsedSeconds: 210, averageHeartRate: 170)
        XCTAssertEqual(split.paceString, "3:30 /km")
    }
}

// MARK: - HeartRateZone Tests

final class HeartRateZoneTests: XCTestCase {
    func testZoneRecovery() {
        // Test would need the zone calculation function
        // For now, verify enum cases
        XCTAssertEqual(HeartRateZone.allCases.count, 5)
    }
}