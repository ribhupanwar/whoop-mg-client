import XCTest
@testable import Strap

final class ManualActivityPreservationTests: XCTestCase {
    private func entry(_ name: String, id: UUID = UUID()) -> ManualActivity {
        ManualActivity(id: id, dateKey: "2026-10-02", kind: .walk, name: name, minutes: 20, notes: "Original self-report")
    }

    func testEditDeleteAndMissingOnlyRecoveryRetainEveryOriginalAndCurrentEdit() throws {
        let suite = "ManualPreserve-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ActivityStore(defaults: defaults, revisionDirectory: folder)
        let original = entry("Before")
        XCTAssertTrue(store.save(original))
        let originalBytes = try XCTUnwrap(defaults.data(forKey: "strap.activities.v1"))
        let edited = entry("After", id: original.id)
        XCTAssertTrue(store.save(edited))
        let editedBytes = try XCTUnwrap(defaults.data(forKey: "strap.activities.v1"))
        XCTAssertFalse(try store.restoreMissingManual(original), "Current edit must never be overwritten by an old revision")
        XCTAssertEqual(defaults.data(forKey: "strap.activities.v1"), editedBytes)
        XCTAssertTrue(store.deleteManual(id: original.id))
        XCTAssertTrue(store.manualActivities().isEmpty)
        let archived = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map { try Data(contentsOf: $0) }
        XCTAssertTrue(archived.contains(originalBytes)); XCTAssertTrue(archived.contains(editedBytes))
        XCTAssertTrue(try store.restoreMissingManual(original)); XCTAssertEqual(store.manualActivities(), [original])
        let restored = defaults.data(forKey: "strap.activities.v1")
        XCTAssertFalse(try store.restoreMissingManual(edited)); XCTAssertEqual(defaults.data(forKey: "strap.activities.v1"), restored)
    }

    func testUndecodableAndWrongTypePreferencesAreEvidenceNotEmptyHistory() throws {
        let suite = "ManualBad-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ActivityStore(defaults: defaults)
        let bad = Data("unreadable retained bytes".utf8)
        defaults.set(bad, forKey: "strap.activities.v1")
        let row = entry("New")
        XCTAssertFalse(store.save(row)); XCTAssertFalse(store.deleteManual(id: row.id))
        XCTAssertThrowsError(try store.restoreMissingManual(row))
        XCTAssertEqual(defaults.data(forKey: "strap.activities.v1"), bad)
        defaults.set("original wrong type", forKey: "strap.activities.v1")
        XCTAssertFalse(store.save(row)); XCTAssertFalse(store.deleteManual(id: row.id))
        XCTAssertEqual(defaults.string(forKey: "strap.activities.v1"), "original wrong type")
    }

    func testFailedRevisionArchiveBlocksEditAndDeleteWithoutChangingHistory() throws {
        let suite = "ManualArchiveFail-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let blocked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: blocked) }
        let original = entry("Keep")
        let bytes = try JSONEncoder().encode([original]); defaults.set(bytes, forKey: "strap.activities.v1")
        try Data("not a directory".utf8).write(to: blocked)
        let store = ActivityStore(defaults: defaults, revisionDirectory: blocked)
        XCTAssertFalse(store.save(entry("Edit", id: original.id)))
        XCTAssertFalse(store.deleteManual(id: original.id)); XCTAssertNotNil(store.lastManualWriteError)
        XCTAssertEqual(defaults.data(forKey: "strap.activities.v1"), bytes)
    }

    func testMergeRetainsOriginalsAndUndoRestoresThem() throws {
        let suite = "ManualMerge-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ActivityStore(defaults: defaults, revisionDirectory: folder)
        let a = entry("Morning walk"), b = entry("Evening walk")
        XCTAssertTrue(store.save(a)); XCTAssertTrue(store.save(b))
        let merged = try store.mergeManual(ids: [a.id, b.id], name: "Combined walk")
        XCTAssertEqual(merged.minutes, 40)
        XCTAssertEqual(merged.mergedFrom, [a, b])
        XCTAssertEqual(store.manualActivities(), [merged])
        try store.undoManualMerge(id: merged.id)
        XCTAssertEqual(Set(store.manualActivities().map(\.id)), [a.id, b.id])
    }
}


final class ManualSetNumericSafetyTests: XCTestCase {
    private func activity(_ sets: [WorkSet], id: UUID = UUID()) -> ManualActivity {
        ManualActivity(id: id, dateKey: "2026-10-02", kind: .lift, name: "Manual",
                       minutes: 20, sets: sets)
    }

    func testInvalidSetValuesAndAggregateOverflowAreUnavailable() {
        let invalid: [[WorkSet]] = [
            [WorkSet(reps: 0, loadKG: 5)],
            [WorkSet(reps: -2, loadKG: 5)],
            [WorkSet(reps: 2, loadKG: -5)],
            [WorkSet(reps: 2, loadKG: .nan)],
            [WorkSet(reps: 2, loadKG: .infinity)],
            [WorkSet(reps: 2, loadKG: -.infinity)],
            [WorkSet(reps: 8, loadKG: 1e20)],
            [WorkSet(reps: 2, loadKG: .greatestFiniteMagnitude)],
            [WorkSet(reps: Int.max, loadKG: 0), WorkSet(reps: 1, loadKG: 0)],
            [WorkSet(reps: 1, loadKG: (Double(Int.max) + 1) / 2),
             WorkSet(reps: 1, loadKG: (Double(Int.max) + 1) / 2)]
        ]
        for sets in invalid {
            let row = activity(sets)
            XCTAssertNil(row.setTotals)
            XCTAssertNil(row.totalReps)
            XCTAssertNil(row.volumeKG)
            XCTAssertEqual(row.summary, "\(sets.count) sets · totals unavailable")
        }
    }

    func testValidSetsAndNumericBoundaryArePreserved() {
        let sets = [WorkSet(reps: 8, loadKG: 60.5), WorkSet(reps: 6, loadKG: 0)]
        let row = activity(sets)
        XCTAssertEqual(row.totalReps, 14)
        XCTAssertEqual(row.volumeKG, 484)
        XCTAssertEqual(row.summary, "2 sets · 14 reps · 484 kg")
        XCTAssertEqual(activity([]).summary, "20 min")
        let nearest = Double(Int.max).nextDown
        XCTAssertNotNil(WorkSet(reps: 1, loadKG: nearest).volumeKG)
        XCTAssertNil(WorkSet(reps: 1, loadKG: Double(Int.max) + 1).volumeKG)
        XCTAssertEqual(activity([WorkSet(reps: Int.max, loadKG: 0)]).totalReps, Int.max)
    }

    func testRawFormTextRejectsMalformedNegativeAndUnrepresentableLoads() {
        let set = WorkSet(reps: 8, loadKG: 60)
        for text in ["", "12kg", "1.2.3", "nan", "inf", "-5", "1e999", "1e-999", "1e20", "1,000"] {
            XCTAssertNil(ManualSetTotals.resolvingEdits([set], editedLoads: [set.id: text],
                                                        decimalSeparator: "."), text)
        }
        XCTAssertNil(ManualSetTotals.resolvingEdits([set], editedLoads: [set.id: "1.234"],
                                                    decimalSeparator: ","))
        let edited = ManualSetTotals.resolvingEdits([set], editedLoads: [set.id: "62,5"],
                                                     decimalSeparator: ",")
        XCTAssertEqual(edited?.first?.loadKG, 62.5)
        XCTAssertEqual(edited?.first?.id, set.id)
        XCTAssertEqual(set.loadKG, 60, "a rejected edit must not change the retained input")
        XCTAssertEqual(ManualSetTotals.resolvingEdits([set], editedLoads: [:]), [set])
        XCTAssertEqual(ManualSetTotals.parseLoad("0", decimalSeparator: "."), 0)
        XCTAssertEqual(ManualSetTotals.parseLoad("६२.५", decimalSeparator: "."), 62.5)
        XCTAssertEqual(ManualSetTotals.parseLoad("٦٢٫٥", decimalSeparator: "٫"), 62.5)
        XCTAssertNil(ManualSetTotals.parseLoad("²", decimalSeparator: "."))
        XCTAssertEqual(ManualSetTotals.formatLoad(60, decimalSeparator: ","), "60")
        XCTAssertEqual(ManualSetTotals.formatLoad(62.5, decimalSeparator: ","), "62,5")
    }

    func testInvalidNewOrEditedRowsDoNotMutatePersistedHistory() throws {
        let suite = "ManualNumericWrite-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ActivityStore(defaults: defaults, revisionDirectory: folder)
        let original = activity([WorkSet(reps: 8, loadKG: 60)])
        XCTAssertTrue(store.save(original))
        let originalBytes = try XCTUnwrap(defaults.data(forKey: "strap.activities.v1"))
        for invalid in [
            [WorkSet(reps: 8, loadKG: -5)],
            [WorkSet(reps: 8, loadKG: .nan)],
            [WorkSet(reps: 8, loadKG: .infinity)],
            [WorkSet(reps: 8, loadKG: 1e20)],
            [WorkSet(reps: Int.max, loadKG: 0), WorkSet(reps: 1, loadKG: 0)]
        ] {
            XCTAssertFalse(store.save(activity(invalid)))
            XCTAssertFalse(store.save(activity(invalid, id: original.id)))
            XCTAssertNotNil(store.lastManualWriteError)
            XCTAssertEqual(defaults.data(forKey: "strap.activities.v1"), originalBytes)
            XCTAssertEqual(store.manualActivities(), [original])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path),
                       "validation must happen before mutation or revision archival")
    }

    func testArchivedInvalidSetsRemainReadableAndRecoverableWithoutInventingTotals() throws {
        let suite = "ManualNumericLegacy-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bad = activity([WorkSet(reps: 8, loadKG: 1e20)])
        let data = try JSONEncoder().encode([bad])
        defaults.set(data, forKey: "strap.activities.v1")
        let store = ActivityStore(defaults: defaults, revisionDirectory: folder)
        XCTAssertEqual(store.manualActivities(), [bad])
        XCTAssertEqual(store.manualActivities().first?.summary, "1 sets · totals unavailable")
        XCTAssertEqual(defaults.data(forKey: "strap.activities.v1"), data)
        let good = activity([WorkSet(reps: 6, loadKG: 55)])
        XCTAssertTrue(store.save(good), "a malformed old value must not block an independent valid entry")
        XCTAssertEqual(Set(store.manualActivities().map(\.id)), [bad.id, good.id])
        let archive = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .map { try Data(contentsOf: $0) }
        XCTAssertTrue(archive.contains(data), "exact source bytes remain archived")
        XCTAssertTrue(store.deleteManual(id: bad.id))
        XCTAssertTrue(try store.restoreMissingManual(bad))
        let restored = try XCTUnwrap(ActivityStore(defaults: defaults).manualActivities().first { $0.id == bad.id })
        XCTAssertEqual(restored, bad)
        XCTAssertNil(restored.setTotals)
    }

    func testMergeRejectsOverflowBeforeWritingOrArchiving() throws {
        let suite = "ManualNumericMerge-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rows = [activity([WorkSet(reps: Int.max, loadKG: 0)]),
                    activity([WorkSet(reps: 1, loadKG: 0)])]
        let bytes = try JSONEncoder().encode(rows)
        defaults.set(bytes, forKey: "strap.activities.v1")
        let store = ActivityStore(defaults: defaults, revisionDirectory: folder)
        XCTAssertThrowsError(try store.mergeManual(ids: Set(rows.map(\.id)), name: "Overflow"))
        XCTAssertEqual(defaults.data(forKey: "strap.activities.v1"), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(Set(store.manualActivities().map(\.id)), Set(rows.map(\.id)))
    }
}
