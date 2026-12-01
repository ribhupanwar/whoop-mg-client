import XCTest
@testable import Strap

final class GPSRunHistoryTests: XCTestCase {
    func testPersistsDistanceSplitsRouteAndDeletion() {
        let suite = "gps-run-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = GPSRunHistory(defaults: defaults)
        let run = GPSRunRecord(
            id: UUID(), startedAt: Date(timeIntervalSince1970: 1000),
            endedAt: Date(timeIntervalSince1970: 2800),
            movingSeconds: 1800, distanceMeters: 5000,
            splitSeconds: [360, 355, 365, 360, 360],
            route: [GPSRunPoint(latitude: 28.5, longitude: 77.2,
                                unix: 1000, accuracyMeters: 8)]
        )
        history.save(run)
        XCTAssertEqual(GPSRunHistory(defaults: defaults).all(), [run])
        XCTAssertEqual(history.all().first?.paceSecondsPerKM, 360)
        history.save(run)
        XCTAssertEqual(history.all().count, 1)
        history.delete(id: run.id)
        XCTAssertTrue(history.all().isEmpty)
    }

    func testUnreadableCurrentArchiveIsNeverOverwrittenByLegacyOrNewWrites() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let suite = "gps-corrupt-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = GPSRunHistory(defaults: defaults, directory: root)
        let run = GPSRunRecord(id: UUID(), startedAt: Date(timeIntervalSince1970: 1000),
            endedAt: Date(timeIntervalSince1970: 1100), movingSeconds: 100,
            distanceMeters: 200, splitSeconds: [], route: [])
        defaults.set(try JSONEncoder().encode([run]), forKey: "strap.gps.runs.v1")
        let archive = root.appendingPathComponent("Strap/gps-runs-v2.json")
        try fm.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("invalid-current-archive".utf8)
        try damaged.write(to: archive)
        XCTAssertTrue(history.all().isEmpty)
        XCTAssertFalse(history.save(run))
        XCTAssertFalse(history.delete(id: run.id))
        XCTAssertEqual(try Data(contentsOf: archive), damaged)
        XCTAssertNotNil(defaults.data(forKey: "strap.gps.runs.v1"))
    }

    func testShortOrZeroDistanceHasNoPace() {
        let run = GPSRunRecord(id: UUID(), startedAt: Date(), endedAt: Date(),
                               movingSeconds: 100, distanceMeters: 0,
                               splitSeconds: [], route: [])
        XCTAssertNil(run.paceSecondsPerKM)
    }

    func testWatchMetricsCadenceAndQualifiedStrainSerialization() throws {
        let metrics = GPSRunRecord.WatchMetrics(
            lastHeartRate: 162.0,
            activeEnergyKcal: 420.0,
            savedToAppleHealth: true,
            cadenceSpm: 176.5,
            qualifiedStrain: 14.8
        )

        let encoded = try JSONEncoder().encode(metrics)
        let decoded = try JSONDecoder().decode(GPSRunRecord.WatchMetrics.self, from: encoded)
        XCTAssertEqual(decoded.cadenceSpm, 176.5)
        XCTAssertEqual(decoded.qualifiedStrain, 14.8)
        XCTAssertEqual(decoded.lastHeartRate, 162.0)
        XCTAssertEqual(decoded.activeEnergyKcal, 420.0)
        XCTAssertTrue(decoded.savedToAppleHealth)

        // Backward compatibility: JSON without cadence/strain decodes cleanly with nil
        let legacyJSON = """
        {"lastHeartRate": 150.0, "activeEnergyKcal": 300.0, "savedToAppleHealth": false}
        """.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(GPSRunRecord.WatchMetrics.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.lastHeartRate, 150.0)
        XCTAssertNil(legacyDecoded.cadenceSpm)
        XCTAssertNil(legacyDecoded.qualifiedStrain)
    }
}
