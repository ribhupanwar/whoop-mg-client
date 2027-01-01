import XCTest
@testable import Strap

final class ManualStrengthRepeatTests: XCTestCase {
    private func log(
        id: UUID = UUID(), date: String = "2026-12-29", kind: ActivityKind = .lift,
        name: String = "Custom bench press", minutes: Int = 40,
        sets: [WorkSet] = [WorkSet(reps: 8, loadKG: 52.5)],
        notes: String = "Historical private notes",
        mergedFrom: [ManualActivity]? = nil
    ) -> ManualActivity {
        ManualActivity(id: id, dateKey: date, kind: kind, name: name, minutes: minutes,
                       sets: sets, notes: notes, mergedFrom: mergedFrom)
    }

    func testFreeFormNamesRemainExplicitIndividualSourcesWithoutExerciseInference() {
        let first = log(date: "2026-12-28", name: "  Incline / my custom label ")
        let second = log(date: "2026-12-29", kind: .calisthenics, name: first.name,
                         sets: [WorkSet(reps: 6, loadKG: 0)])
        let unrelated = log(kind: .walk, name: first.name)
        let rows = [first, unrelated, second]
        let templates = ManualStrengthRepeat.templates(from: rows)
        XCTAssertEqual(templates.map(\.id), [second.id, first.id])
        XCTAssertEqual(templates[0].kind, .calisthenics)
        XCTAssertEqual(templates[1].kind, .lift)
        XCTAssertEqual(templates.map(\.name), [first.name, first.name], "No label normalization or grouping")
        XCTAssertEqual(rows, [first, unrelated, second])
    }

    func testMergedOrUnsafeLegacyInputsRemainUntouchedAndAreNotOffered() {
        let valid = log(date: "2024-02-29")
        let duplicateSet = WorkSet(reps: 5, loadKG: 20)
        let tooMany = (0...ManualStrengthRepeat.maxSetsPerTemplate).map { _ in WorkSet(reps: 1, loadKG: 0) }
        let unsafe = [
            log(name: " "), log(date: "2026-02-29"), log(date: "2026-13-01"),
            log(date: "not a date"), log(minutes: 0), log(sets: []),
            log(sets: [WorkSet(reps: 0, loadKG: 10)]),
            log(sets: [WorkSet(reps: 101, loadKG: 10)]),
            log(sets: [WorkSet(reps: 8, loadKG: -1)]),
            log(sets: [WorkSet(reps: 8, loadKG: Double.greatestFiniteMagnitude)]),
            log(sets: [duplicateSet, duplicateSet]), log(sets: tooMany),
            log(mergedFrom: [log()]), log(mergedFrom: []),
            log(name: String(repeating: "é", count: ManualStrengthRepeat.maxTemplateLabelBytes))
        ]
        let all = unsafe + [valid]
        XCTAssertEqual(ManualStrengthRepeat.templates(from: all).map(\.id), [valid.id])
        XCTAssertEqual(all, unsafe + [valid], "Exclusion is only presentation, not deletion or clamping")
    }

    func testDuplicateRecordIDIsAmbiguousEvenWhenContentMatches() {
        let row = log()
        let selection = ManualStrengthRepeat.templates(from: [row]).first!
        XCTAssertTrue(ManualStrengthRepeat.templates(from: [row, row]).isEmpty)
        let other = log(id: row.id, name: "Different label")
        XCTAssertTrue(ManualStrengthRepeat.templates(from: [row, other]).isEmpty)
        XCTAssertNil(ManualStrengthRepeat.confirmedDraft(from: selection, confirmed: true,
                                                          activities: [row, other]))
    }

    func testCancelAndStaleSourceDoNotAllocateIDsOrAlterAnyRows() {
        let row = log()
        let selection = ManualStrengthRepeat.templates(from: [row]).first!
        var edited = row
        edited.name = "Corrected name"
        var editedSets = row
        editedSets.sets[0].reps = 10
        var calls = 0
        let generator = { calls += 1; return UUID() }
        XCTAssertNil(ManualStrengthRepeat.confirmedDraft(from: selection, confirmed: false,
                                                          activities: [row], makeID: generator))
        for current in [[edited], [editedSets], []] {
            XCTAssertNil(ManualStrengthRepeat.confirmedDraft(from: selection, confirmed: true,
                                                              activities: current, makeID: generator))
        }
        XCTAssertEqual(calls, 0, "Confirmation and stale-source admission precede identifier allocation")
        XCTAssertEqual(row.name, "Custom bench press")
        XCTAssertEqual(row.sets.first?.reps, 8)
    }

    func testConfirmedTemplateOnlyCopiesEditableSetInputsAndAllocatesDistinctFreshIDs() {
        let first = WorkSet(reps: 8, loadKG: 42.5)
        let second = WorkSet(reps: 10, loadKG: 0)
        let row = log(date: "2025-12-12", name: "My freeform lift", sets: [first, second])
        let other = log(date: "2026-01-01")
        let source = ManualStrengthRepeat.templates(from: [row]).first!
        let currentFormID = UUID(), currentSetID = UUID()
        let draftID = UUID(), newFirst = UUID(), newSecond = UUID()
        var issued = [row.id, first.id, other.id, currentFormID, draftID,
                      draftID, second.id, currentSetID, newFirst, newFirst, newSecond]
        let draft = ManualStrengthRepeat.confirmedDraft(
            from: source, confirmed: true, activities: [row, other],
            excluding: [currentFormID, currentSetID], makeID: { issued.removeFirst() })
        XCTAssertEqual(draft?.id, draftID)
        XCTAssertEqual(draft?.kind, row.kind)
        XCTAssertEqual(draft?.name, row.name)
        XCTAssertEqual(draft?.sets, [WorkSet(id: newFirst, reps: first.reps, loadKG: first.loadKG),
                                     WorkSet(id: newSecond, reps: second.reps, loadKG: second.loadKG)])
        XCTAssertTrue(issued.isEmpty)
        XCTAssertEqual(row.sets, [first, second])
        XCTAssertNil(ManualStrengthRepeat.confirmedDraft(from: source, confirmed: true,
                                                          activities: [row], makeID: { row.id }),
                     "Collision exhaustion fails closed rather than reusing a persisted identity")
    }

    func testOnlyExistingExplicitSaveWritesNewRecordAndRetainsOriginal() throws {
        let suite = "ManualStrengthRepeat-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let revisions = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: revisions)
        }
        let store = ActivityStore(defaults: defaults, revisionDirectory: revisions)
        let original = log(date: "2025-12-12", notes: "Original notes")
        XCTAssertTrue(store.save(original))
        let selection = try XCTUnwrap(ManualStrengthRepeat.templates(from: store.manualActivities()).first)
        let pending = try XCTUnwrap(ManualStrengthRepeat.confirmedDraft(
            from: selection, confirmed: true, activities: store.manualActivities()))
        XCTAssertEqual(store.manualActivities(), [original], "Selecting or preparing a previous log does not save")
        let new = ManualActivity(id: pending.id, dateKey: "2026-12-30", kind: pending.kind,
                                 name: pending.name, minutes: 31, sets: pending.sets, notes: "Actual workout")
        XCTAssertTrue(store.save(new))
        let result = store.manualActivities()
        XCTAssertEqual(result.count, 2)
        XCTAssertTrue(result.contains(original))
        XCTAssertTrue(result.contains(new))
        XCTAssertFalse(new.id == original.id)
        XCTAssertFalse(new.sets[0].id == original.sets[0].id)
        XCTAssertEqual(new.dateKey, "2026-12-30")
        XCTAssertEqual(new.minutes, 31)
        XCTAssertEqual(new.notes, "Actual workout")
        XCTAssertNil(new.mergedFrom)
    }

    func testNonCopiedNotesAndDurationDoNotBecomeTemplateInputs() {
        let row = log(minutes: 40, notes: "Original notes")
        let source = ManualStrengthRepeat.templates(from: [row]).first!
        var changed = row
        changed.minutes = 50
        changed.notes = "Corrected notes"
        // Neither field participates in the temporary draft or its contents.
        let result = ManualStrengthRepeat.confirmedDraft(from: source, confirmed: true, activities: [changed])
        XCTAssertEqual(result?.name, row.name)
        XCTAssertEqual(result?.sets.first?.reps, row.sets[0].reps)
        XCTAssertEqual(result?.sets.first?.loadKG, row.sets[0].loadKG)
        XCTAssertEqual(changed.notes, "Corrected notes")
        XCTAssertEqual(changed.minutes, 50)
    }

    func testTemplatesAreBoundedNewestFirstWithDeterministicSameDayOrdering() {
        let rows = (1...28).map { day in log(date: String(format: "2026-12-%02d", day)) }
        let first = log(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, date: "2026-12-29")
        let second = log(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, date: "2026-12-29")
        let all = rows + [second, first]
        let offered = ManualStrengthRepeat.templates(from: all)
        XCTAssertEqual(offered.count, ManualStrengthRepeat.maxTemplates)
        XCTAssertEqual(offered.prefix(2).map(\.id), [first.id, second.id])
        XCTAssertEqual(offered.last?.dateKey, "2026-12-19")
        XCTAssertEqual(ManualStrengthRepeat.templates(from: Array(all.reversed())), offered)
    }

    func testRestoredTopLevelOriginalRepeatedInAnotherLineageIsNotSelectable() {
        let original = log(name: "Restored original")
        let source = ManualStrengthRepeat.templates(from: [original]).first!
        let merge = log(name: "Merged", mergedFrom: [original, log()])
        let unrelated = log(name: "Unambiguous")
        let archive = [original, merge, unrelated]
        XCTAssertEqual(ManualStrengthRepeat.templates(from: archive).map(\.id), [unrelated.id])
        var calls = 0
        XCTAssertNil(ManualStrengthRepeat.confirmedDraft(from: source, confirmed: true,
                                                          activities: archive, makeID: { calls += 1; return UUID() }))
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(archive, [original, merge, unrelated])
    }

    func testNestedRetainedIDsAreReservedAndBothActualUndoOperationsRemainPossible() throws {
        let suite = "ManualStrengthNested-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let revisions = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: revisions)
        }
        let store = ActivityStore(defaults: defaults, revisionDirectory: revisions)
        let a = log(name: "A"), b = log(name: "B"), c = log(name: "C")
        for row in [a, b, c] { XCTAssertTrue(store.save(row)) }
        let inner = try store.mergeManual(ids: [a.id, b.id], name: "Inner retained")
        let outer = try store.mergeManual(ids: [inner.id, c.id], name: "Outer retained")
        var editedOuter = outer
        // The original sets can now exist ONLY in retained ancestry.
        editedOuter.sets = [WorkSet(reps: 9, loadKG: 12)]
        XCTAssertTrue(store.save(editedOuter))
        let independent = log(name: "Repeat this unmerged log")
        XCTAssertTrue(store.save(independent))
        let before = store.manualActivities()
        let selection = try XCTUnwrap(ManualStrengthRepeat.templates(from: before).first(where: { $0.id == independent.id }))
        let newID = UUID(), newSetID = UUID()
        var candidates = [a.id, a.sets[0].id, inner.id, c.id, newID, b.id, b.sets[0].id, newSetID]
        let pending = try XCTUnwrap(ManualStrengthRepeat.confirmedDraft(
            from: selection, confirmed: true, activities: before, makeID: { candidates.removeFirst() }))
        XCTAssertTrue(candidates.isEmpty)
        XCTAssertEqual(pending.id, newID)
        XCTAssertEqual(pending.sets[0].id, newSetID)
        XCTAssertEqual(store.manualActivities(), before, "Preparing the repeat must not alter either nested original")
        let repeated = ManualActivity(id: pending.id, dateKey: "2026-12-30", kind: pending.kind,
                                      name: pending.name, minutes: 30, sets: pending.sets, notes: "")
        XCTAssertTrue(store.save(repeated))
        XCTAssertTrue(store.manualActivities().contains(editedOuter))
        try store.undoManualMerge(id: outer.id)
        XCTAssertTrue(store.manualActivities().contains(inner))
        try store.undoManualMerge(id: inner.id)
        let restored = store.manualActivities()
        XCTAssertEqual(restored.count, 5)
        for row in [a, b, c, independent, repeated] { XCTAssertTrue(restored.contains(row)) }
    }

    func testMalformedIdentityLineageAndDepthOrCountBudgetFailClosedOnlyForRepeat() {
        let safe = log()
        let selection = ManualStrengthRepeat.templates(from: [safe]).first!
        let sameID = UUID()
        let child = log(id: sameID)
        let malformed = log(id: sameID, mergedFrom: [child])
        var deep = log()
        for _ in 0...ManualStrengthRepeat.maxLineageDepth {
            deep = log(mergedFrom: [deep])
        }
        // The same value is copied into the array by value; no real archive
        // is touched. Reject before unbounded traversal or UUID allocation.
        let excessRecords = Array(repeating: log(), count: ManualStrengthRepeat.maxLineageRecords + 1)
        var calls = 0
        for rows in [[safe, malformed], [safe, deep], excessRecords] {
            XCTAssertTrue(ManualStrengthRepeat.templates(from: rows).isEmpty)
            XCTAssertNil(ManualStrengthRepeat.confirmedDraft(from: selection, confirmed: true, activities: rows,
                                                              makeID: { calls += 1; return UUID() }))
        }
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(safe, log(id: safe.id, sets: safe.sets))
        XCTAssertEqual(ManualStrengthRepeat.templates(from: [safe]).count, 1, "Only the repeat convenience is gated")
    }

    func testIdentityReferenceBudgetStopsBeforeScanningAnOversizedSetArray() {
        let safe = log()
        let selection = ManualStrengthRepeat.templates(from: [safe]).first!
        let repeatedSet = WorkSet(reps: 1, loadKG: 0)
        let excessive = log(sets: Array(repeating: repeatedSet, count: ManualStrengthRepeat.maxLineageIDReferences))
        let archive = [safe, excessive]
        XCTAssertTrue(ManualStrengthRepeat.templates(from: archive).isEmpty)
        var calls = 0
        XCTAssertNil(ManualStrengthRepeat.confirmedDraft(from: selection, confirmed: true, activities: archive,
                                                          makeID: { calls += 1; return UUID() }))
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(excessive.sets.count, ManualStrengthRepeat.maxLineageIDReferences)
    }
}
