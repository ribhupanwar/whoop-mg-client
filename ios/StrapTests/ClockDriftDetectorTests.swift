import XCTest
@testable import Strap

final class ClockDriftDetectorTests: XCTestCase {
    func testNormalCrystalDriftWithinBounds() {
        var detector = ClockDriftDetector(maxCrystalDriftSeconds: 300)
        let phoneTime = 1786000050
        let strapTime = 1786000000 // 50s drift
        let obs = detector.observe(phoneUnix: phoneTime, strapUnix: strapTime, isOffloadActive: false)

        XCTAssertEqual(obs.driftSeconds, 50)
        XCTAssertTrue(obs.isCrystalDriftPlausible)
        XCTAssertTrue(obs.shouldQuarantineTimestampDrops)
        XCTAssertFalse(obs.shouldPostponeSetClock)
    }

    func testAnomalousClockDriftExceeding300s() {
        var detector = ClockDriftDetector(maxCrystalDriftSeconds: 300)
        // Discrepancy that no crystal drift explains (e.g. 1800s / 30 mins)
        let phoneTime = 1786001800
        let strapTime = 1786000000
        let obs = detector.observe(phoneUnix: phoneTime, strapUnix: strapTime, isOffloadActive: false)

        XCTAssertEqual(obs.driftSeconds, 1800)
        XCTAssertFalse(obs.isCrystalDriftPlausible)
        // Anomalous drift must NOT route timestamps into ingest quarantine
        XCTAssertFalse(obs.shouldQuarantineTimestampDrops)
        // SET_CLOCK must be postponed
        XCTAssertTrue(obs.shouldPostponeSetClock)
    }

    func testNegativeDriftExceedingBounds() {
        var detector = ClockDriftDetector(maxCrystalDriftSeconds: 300)
        let phoneTime = 1786000000
        let strapTime = 1786001000 // strap is 1000s ahead
        let obs = detector.observe(phoneUnix: phoneTime, strapUnix: strapTime, isOffloadActive: false)

        XCTAssertEqual(obs.driftSeconds, -1000)
        XCTAssertFalse(obs.isCrystalDriftPlausible)
        XCTAssertFalse(obs.shouldQuarantineTimestampDrops)
        XCTAssertTrue(obs.shouldPostponeSetClock)
    }

    func testActiveOffloadPostponesSetClockEvenWithLowDrift() {
        var detector = ClockDriftDetector(maxCrystalDriftSeconds: 300)
        let phoneTime = 1786000010
        let strapTime = 1786000000 // 10s drift
        let obs = detector.observe(phoneUnix: phoneTime, strapUnix: strapTime, isOffloadActive: true)

        XCTAssertTrue(obs.isCrystalDriftPlausible)
        XCTAssertTrue(obs.shouldQuarantineTimestampDrops)
        XCTAssertTrue(obs.shouldPostponeSetClock)
    }

    func testResetClearsObservation() {
        var detector = ClockDriftDetector()
        _ = detector.observe(phoneUnix: 1786000050, strapUnix: 1786000000)
        XCTAssertNotNil(detector.lastDriftSeconds)
        detector.reset()
        XCTAssertNil(detector.lastDriftSeconds)
        XCTAssertNil(detector.lastObservation)
    }
}
