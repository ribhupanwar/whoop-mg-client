import XCTest
@testable import Strap

final class BandMetricsStorageTests: XCTestCase {
    func testLegacySnapshotMigrationRoundTripsAndExportsCompatibleBytes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "BandMetricsStorageTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: root)
        }
        XCTAssertNil(try BandMetricsStorage.load(support: root))
        let day = DayMetrics(dateKey: "2026-12-15", state: "fixture", restingHR: 57,
            lnRMSSD: log(53.0), hrvWindowSeconds: 300, sleepHours: 7.5,
            sleepStartUnix: nil, sleepEndUnix: nil, strain: 9.5, steps: 1200, sleepDurationReliable: true)
        let snapshot = SavedBandMetrics(days: [day], summary: nil, sleepAnalysis: nil, estimatedSleepPerformance: 83)
        let legacy = try JSONEncoder().encode(snapshot)
        defaults.set(legacy, forKey: BandMetricsStorage.legacySnapshotKey)
        let oldDays = try JSONEncoder().encode([day])
        defaults.set(oldDays, forKey: BandMetricsStorage.daysKey)
        try BandMetricsStorage.save(snapshot, support: root, defaults: defaults)
        XCTAssertNil(defaults.data(forKey: BandMetricsStorage.legacySnapshotKey))
        XCTAssertNil(defaults.data(forKey: BandMetricsStorage.daysKey))
        let loaded = try XCTUnwrap(BandMetricsStorage.load(support: root))
        XCTAssertEqual(loaded.days, [day])
        XCTAssertEqual(loaded.estimatedSleepPerformance, 83)
        XCTAssertNil(loaded.summary)
        let vault = root.appendingPathComponent("sleep-recovery", isDirectory: true)
        XCTAssertEqual(try Data(contentsOf: vault.appendingPathComponent(BandMetricsStorage.legacySnapshotKey + "-" + PersistenceDiagnostics.digest(legacy) + ".json")), legacy)
        let raw = try XCTUnwrap(BandMetricsStorage.rawPreferences(support: root))
        XCTAssertEqual(try JSONDecoder().decode([DayMetrics].self, from: XCTUnwrap(raw[BandMetricsStorage.daysKey])), [day])
        let vaultBefore = Set(try fm.contentsOfDirectory(atPath: vault.path))
        try BandMetricsStorage.save(snapshot, support: root, defaults: defaults)
        XCTAssertEqual(try BandMetricsStorage.rawPreferences(support: root), raw)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: vault.path)), vaultBefore,
                       "Identical metrics must not create duplicate vault snapshots")
        let backup = try PersistenceDiagnostics.write(support: root, documents: root,
            preferences: [BandMetricsStorage.daysKey: Data("[]".utf8)], destinationDirectory: root, fullBackup: true, defaults: defaults)
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }
        let data = try Data(contentsOf: preview.folder.appendingPathComponent("persisted-records.plist"))
        let prefs = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(prefs[BandMetricsStorage.daysKey] as? Data, raw[BandMetricsStorage.daysKey])
        XCTAssertEqual(prefs[BandMetricsStorage.estimateKey] as? Data, raw[BandMetricsStorage.estimateKey])
        let next = SavedBandMetrics(days: [], summary: nil, sleepAnalysis: nil, estimatedSleepPerformance: nil)
        try BandMetricsStorage.save(next, support: root, defaults: defaults)
        let changed = try XCTUnwrap(BandMetricsStorage.load(support: root))
        XCTAssertTrue(changed.days.isEmpty)
        XCTAssertNil(changed.estimatedSleepPerformance)
    }

    func testInterruptedFirstStoreCreationFallsBackToLegacyEvidence() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "BandMetricsStorageEmpty-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: root)
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let empty = root.appendingPathComponent(BandMetricsStorage.filename)
        XCTAssertTrue(fm.createFile(atPath: empty.path, contents: nil))
        let bytes = try JSONEncoder().encode([DayMetrics]())
        defaults.set(bytes, forKey: BandMetricsStorage.daysKey)
        XCTAssertNil(try BandMetricsStorage.rawPreferences(support: root))
        XCTAssertNil(try BandMetricsStorage.load(support: root))
        XCTAssertNil(try BandMetricsStorage.savedSummary(support: root))
        let backup = try PersistenceDiagnostics.write(support: root, documents: root,
            preferences: [BandMetricsStorage.daysKey: bytes], destinationDirectory: root,
            fullBackup: true, defaults: defaults)
        let preview = try StrapBackup.inspect(backup)
        defer { try? fm.removeItem(at: preview.folder) }
        let plist = try Data(contentsOf: preview.folder.appendingPathComponent("persisted-records.plist"))
        let prefs = try XCTUnwrap(PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
        XCTAssertEqual(prefs[BandMetricsStorage.daysKey] as? Data, bytes)
        XCTAssertEqual(defaults.data(forKey: BandMetricsStorage.daysKey), bytes)
    }

    func testFailedMetricsWriteRetainsLegacyPreferences() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "BandMetricsStorageFailure-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: root)
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let invalid = root.appendingPathComponent(BandMetricsStorage.filename)
        try Data("not a database".utf8).write(to: invalid)
        let snapshot = SavedBandMetrics(days: [], summary: nil, sleepAnalysis: nil, estimatedSleepPerformance: nil)
        let bytes = try JSONEncoder().encode(snapshot)
        defaults.set(bytes, forKey: BandMetricsStorage.legacySnapshotKey)
        XCTAssertThrowsError(try BandMetricsStorage.save(snapshot, support: root, defaults: defaults))
        XCTAssertEqual(defaults.data(forKey: BandMetricsStorage.legacySnapshotKey), bytes)
        XCTAssertEqual(try Data(contentsOf: invalid), Data("not a database".utf8))
    }
}
