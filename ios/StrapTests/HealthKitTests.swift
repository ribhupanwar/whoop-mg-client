import HealthKit
import XCTest
@testable import Strap

final class HealthKitMappingTests: XCTestCase {
    func testGaitKindsMapToWorkoutTypes() {
        XCTAssertEqual(HealthKitBridge.activityType(for: "run"), .running)
        XCTAssertEqual(HealthKitBridge.activityType(for: "walk"), .walking)
        XCTAssertEqual(HealthKitBridge.activityType(for: "lift"), .traditionalStrengthTraining)
        // An HR-only session must not claim to be running or lifting.
        XCTAssertEqual(HealthKitBridge.activityType(for: "workout"), .other)
        XCTAssertEqual(HealthKitBridge.activityType(for: "cardio"), .other)
    }

    func testExternalIDIsStableAndDistinct() {
        XCTAssertEqual(
            HealthKitBridge.externalID(startUnix: 1_700_000_000),
            "strap-session-1700000000"
        )
        XCTAssertNotEqual(
            HealthKitBridge.externalID(startUnix: 1_700_000_000),
            HealthKitBridge.externalID(startUnix: 1_700_000_001)
        )
    }

    func testDetectedDeletionRequiresAppSourceAndBandWorkoutIdentifiers() throws {
        // The unsigned test host cannot create a default HealthKit source.
        let source = NSPredicate(value: false)
        let predicate = HealthKitBridge.detectedWorkoutDeletionPredicate(
            startTimes: [1_700_000_000], sourcePredicate: source
        )
        let compound = try XCTUnwrap(predicate as? NSCompoundPredicate)
        XCTAssertEqual(compound.compoundPredicateType, .and)
        let parts = try XCTUnwrap(compound.subpredicates as? [NSPredicate])
        XCTAssertEqual(parts, [
            source,
            HKQuery.predicateForObjects(withMetadataKey: HealthKitBridge.sourceKey, operatorType: .equalTo,
                                        value: "strap-band"),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID,
                                        allowedValues: ["strap-session-1700000000"])
        ])
    }

    func testWorkoutLookupMatchesTheAppSourceAndLegacyExternalID() throws {
        let source = NSPredicate(value: false)
        let id = HealthKitBridge.externalID(startUnix: 1_700_000_000)
        let predicate = HealthKitBridge.workoutLookupPredicate(id: id, sourcePredicate: source)
        let compound = try XCTUnwrap(predicate as? NSCompoundPredicate)
        XCTAssertEqual(compound.compoundPredicateType, .and)
        XCTAssertEqual(compound.subpredicates as? [NSPredicate], [
            source,
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID,
                                        operatorType: .equalTo, value: id)
        ])
    }

    func testECGRequiresAppleWatchProductAttribution() {
        XCTAssertTrue(AppleWatchECGReader.isAppleWatch(productType: "Watch6,4"))
        XCTAssertFalse(AppleWatchECGReader.isAppleWatch(productType: "iPhone16,2"))
        XCTAssertFalse(AppleWatchECGReader.isAppleWatch(productType: nil))
    }

    func testHealthKitDefaultsOff() throws {
        XCTAssertFalse(AppSettings().healthKitEnabled)
        let roundTrip = try JSONDecoder().decode(
            AppSettings.self, from: JSONEncoder().encode(AppSettings())
        )
        XCTAssertFalse(roundTrip.healthKitEnabled)
    }

    func testLegacySettingsWithoutTheKeyStillLoad() throws {
        let legacy = Data(#"{"age":41,"designPreview":true}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacy)
        XCTAssertEqual(decoded.age, 41)
        XCTAssertTrue(decoded.designPreview)
        XCTAssertFalse(decoded.healthKitEnabled)
    }
}

final class RecordedRunRelayTests: XCTestCase {
    @MainActor
    func testExplicitRecordedSportMapping() {
        XCTAssertEqual(RecordedRunHealthRelay.activityType("run"), .running)
        XCTAssertEqual(RecordedRunHealthRelay.activityType("treadmill"), .running)
        XCTAssertEqual(RecordedRunHealthRelay.activityType("trailRun"), .running)
        XCTAssertEqual(RecordedRunHealthRelay.activityType("walk"), .walking)
        XCTAssertEqual(RecordedRunHealthRelay.activityType("cycling"), .cycling)
        XCTAssertNil(RecordedRunHealthRelay.activityType("unknown"))
        XCTAssertNil(RecordedRunHealthRelay.activityType("lift"))
    }

    func testExportPauseAndHRTimestampsRoundTrip() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var run = WorkoutSession(id: UUID(), activityKind: "run", activityLabel: "Run",
            startedAt: start, endedAt: start.addingTimeInterval(90), phase: .saved)
        run.exportHeartRate = [.init(unix: 1_700_000_010, bpm: 140)]
        run.exportPauses = [.init(start: start.addingTimeInterval(30), end: start.addingTimeInterval(40))]
        let decoded = try JSONDecoder().decode(WorkoutSession.self, from: JSONEncoder().encode(run))
        XCTAssertEqual(decoded.exportHeartRate, run.exportHeartRate)
        XCTAssertEqual(decoded.exportPauses, run.exportPauses)
        run.exportPauses = nil
        run.exportHeartRate = nil
        let legacy = try JSONDecoder().decode(WorkoutSession.self, from: JSONEncoder().encode(run))
        XCTAssertNil(legacy.exportPauses)
        XCTAssertNil(legacy.exportHeartRate)
    }
}

final class HealthKitReconciliationIntegrityTests: XCTestCase {
    private func sleepSession(
        startUnix: Int,
        endUnix: Int,
        sourceStartUnix: Int? = nil,
        sourceEndUnix: Int? = nil,
        stage: SleepStage = .light,
        isEdited: Bool = false
    ) -> SleepSession {
        let sStart = sourceStartUnix ?? startUnix
        let sEnd = sourceEndUnix ?? endUnix
        let minutes = Double(endUnix - startUnix) / 60.0
        let staging = SleepStaging(
            segments: [SleepStageSegment(startUnix: startUnix, endUnix: endUnix, stage: stage)],
            deepMinutes: stage == .deep ? minutes : 0,
            lightMinutes: stage == .light ? minutes : 0,
            remMinutes: stage == .rem ? minutes : 0,
            wakeMinutes: 0,
            epochs: max(1, (endUnix - startUnix) / 30),
            hrCoverage: 1.0,
            reason: nil
        )
        return SleepSession(
            version: SleepSession.algorithmVersion,
            sourceStartUnix: sStart,
            startUnix: startUnix,
            endUnix: endUnix,
            staging: staging,
            heartRate: [],
            movementBouts: 0,
            isEdited: isEdited,
            sourceEndUnix: sEnd,
            bandSleepConfirmed: true,
            timezoneIdentifier: "UTC"
        )
    }

    private final class StatefulSleepStore {
        var records: [HealthKitBridge.ExportSampleRecord] = []
        var queryFailuresRemaining = 0
        var saveFailuresRemaining = 0
        var deleteFailuresRemaining = 0
        var saveCalls = 0
        var deleteCalls = 0
        var failAfterFirstSave: Bool = false

        func backend() -> HealthKitBridge.NightlyExportBackend {
            HealthKitBridge.NightlyExportBackend(
                isHealthDataAvailable: { true },
                sleepAuthorized: { true },
                rmssdAuthorized: { false },
                existingSamples: { [unowned self] _, _ in
                    if self.queryFailuresRemaining > 0 {
                        self.queryFailuresRemaining -= 1
                        return nil
                    }
                    return self.records
                },
                saveSamples: { [unowned self] samples in
                    self.saveCalls += 1
                    if self.saveFailuresRemaining > 0 {
                        self.saveFailuresRemaining -= 1
                        return false
                    }
                    for sample in samples {
                        self.records.append(HealthKitBridge.ExportSampleRecord(sample: sample))
                    }
                    if self.failAfterFirstSave {
                        self.saveFailuresRemaining = 1
                    }
                    return true
                },
                deleteRecords: { [unowned self] toDelete in
                    self.deleteCalls += 1
                    if self.deleteFailuresRemaining > 0 {
                        self.deleteFailuresRemaining -= 1
                        return false
                    }
                    for target in toDelete {
                        if let idx = self.records.firstIndex(where: {
                            $0.externalUUID == target.externalUUID
                                && $0.sourceTag == target.sourceTag
                                && abs($0.startDate.timeIntervalSince(target.startDate)) <= 1
                                && abs($0.endDate.timeIntervalSince(target.endDate)) <= 1
                                && $0.categoryValue == target.categoryValue
                        }) {
                            self.records.remove(at: idx)
                        }
                    }
                    return true
                }
            )
        }
    }

    @MainActor
    func testDisjointNapsInSameFourHourBucketAndFragmentedOvernightsSurviveRelaunchAndSupersession() async {
        // 2026-12-10 12:00:00 UTC = 1_796_904_000
        let noonUTC = 1_796_904_000
        let nap1 = sleepSession(startUnix: noonUTC + 30 * 60, endUnix: noonUTC + 50 * 60, stage: .deep)   // 12:30-12:50
        let nap2 = sleepSession(startUnix: noonUTC + 90 * 60, endUnix: noonUTC + 110 * 60, stage: .light) // 13:30-13:50
        XCTAssertEqual(nap1.classification, .nap)
        XCTAssertEqual(nap2.classification, .nap)
        XCTAssertNotEqual(
            HealthKitBridge.sleepExternalUUID(for: nap1),
            HealthKitBridge.sleepExternalUUID(for: nap2)
        )

        // Two fragmented overnight sessions in the same noon-to-noon night: 23:00-02:00 & 03:30-06:30
        let nightBase = noonUTC - 12 * 3600 // 00:00
        let frag1 = sleepSession(startUnix: nightBase - 3600, endUnix: nightBase + 2 * 3600)
        let frag2 = sleepSession(startUnix: nightBase + 3 * 3600 + 1800, endUnix: nightBase + 6 * 3600 + 1800)
        XCTAssertEqual(frag1.classification, .overnight)
        XCTAssertEqual(frag2.classification, .overnight)
        XCTAssertNotEqual(
            HealthKitBridge.sleepExternalUUID(for: frag1),
            HealthKitBridge.sleepExternalUUID(for: frag2)
        )

        let store = StatefulSleepStore()
        let bridge = HealthKitBridge()
        bridge.configureExportBackendForTesting(store.backend())

        await bridge.exportNightlyMetrics(days: [], sessions: [frag1, frag2, nap1, nap2])
        XCTAssertEqual(bridge.lastNightlyExportReport?.status, .succeeded)
        // Each session produces 1 inBed + 1 stage sample = 8 total samples.
        XCTAssertEqual(store.records.count, 8)
        XCTAssertEqual(store.saveCalls, 4)

        // Relaunch (new bridge) + repeated reconciliation is completely idempotent (0 writes, 0 deletes).
        let relaunched = HealthKitBridge()
        relaunched.configureExportBackendForTesting(store.backend())
        let savesBefore = store.saveCalls
        let deletesBefore = store.deleteCalls
        await relaunched.exportNightlyMetrics(days: [], sessions: [frag1, frag2, nap1, nap2])
        XCTAssertEqual(relaunched.lastNightlyExportReport?.status, .succeeded)
        XCTAssertEqual(relaunched.lastNightlyExportReport?.unchanged, 4)
        XCTAssertEqual(store.saveCalls, savesBefore)
        XCTAssertEqual(store.deleteCalls, deletesBefore)
        XCTAssertEqual(store.records.count, 8)

        // Explicit supersession: merged overnight session [23:00-06:30] replaces BOTH fragments while keeping BOTH naps!
        let mergedOvernight = sleepSession(
            startUnix: nightBase - 3600,
            endUnix: nightBase + 6 * 3600 + 1800,
            sourceStartUnix: nightBase - 3600,
            sourceEndUnix: nightBase + 6 * 3600 + 1800
        )
        await relaunched.exportNightlyMetrics(days: [], sessions: [mergedOvernight, nap1, nap2])
        XCTAssertEqual(relaunched.lastNightlyExportReport?.status, .succeeded)
        XCTAssertEqual(store.records.count, 6) // 2 (merged overnight) + 2 (nap1) + 2 (nap2)
        XCTAssertTrue(store.records.contains { $0.externalUUID == HealthKitBridge.sleepExternalUUID(for: nap1) })
        XCTAssertTrue(store.records.contains { $0.externalUUID == HealthKitBridge.sleepExternalUUID(for: nap2) })
    }

    @MainActor
    func testEditedDisjointNapsWithOverlappingSourceEnvelopesDoNotSupersedeActiveIdentity() async {
        let noonUTC = 1_796_904_000
        let first = sleepSession(
            startUnix: noonUTC + 30 * 60, endUnix: noonUTC + 48 * 60,
            sourceStartUnix: noonUTC + 30 * 60, sourceEndUnix: noonUTC + 62 * 60, isEdited: true
        )
        let second = sleepSession(
            startUnix: noonUTC + 50 * 60, endUnix: noonUTC + 70 * 60,
            sourceStartUnix: noonUTC + 42 * 60, sourceEndUnix: noonUTC + 70 * 60, isEdited: true
        )
        XCTAssertEqual(first.classification, .nap)
        XCTAssertEqual(second.classification, .nap)
        let firstID = HealthKitBridge.sleepExternalUUID(for: first)
        let secondID = HealthKitBridge.sleepExternalUUID(for: second)
        XCTAssertNotEqual(firstID, secondID)

        let store = StatefulSleepStore()
        let bridge = HealthKitBridge()
        bridge.configureExportBackendForTesting(store.backend())
        await bridge.exportNightlyMetrics(days: [], sessions: [first, second])
        XCTAssertEqual(store.records.filter { $0.externalUUID == firstID }.count, 2)
        XCTAssertEqual(store.records.filter { $0.externalUUID == secondID }.count, 2)
        let priorSaves = store.saveCalls
        let priorDeletes = store.deleteCalls

        let relaunched = HealthKitBridge()
        relaunched.configureExportBackendForTesting(store.backend())
        await relaunched.exportNightlyMetrics(days: [], sessions: [second, first])
        XCTAssertEqual(store.saveCalls, priorSaves)
        XCTAssertEqual(store.deleteCalls, priorDeletes)
        XCTAssertEqual(store.records.count, 4)

        // Active identity outside the 14-item export suffix still needs
        // protection when a later session's source envelope overlaps it.
        let later = (1...13).map { offset in
            sleepSession(startUnix: noonUTC + offset * 86_400 + 30 * 60,
                         endUnix: noonUTC + offset * 86_400 + 50 * 60)
        }
        await relaunched.exportNightlyMetrics(days: [], sessions: [first, second] + later)
        XCTAssertEqual(store.records.filter { $0.externalUUID == firstID }.count, 2)
        XCTAssertEqual(store.records.filter { $0.externalUUID == secondID }.count, 2)
    }

    @MainActor
    func testLiveWorkoutLookupFailsClosedAndDoesNotDuplicateOwnedRecords() async {
        let start = 1_796_900_000
        let id = HealthKitBridge.externalID(startUnix: start)
        let record = LiveActivityRecord(
            dateKey: "2026-12-10", startedUnix: start, endedUnix: start + 1200,
            meanHR: 132, maxHR: 150, beats: 2000, hrv: HrvResult.empty, zoneSeconds: []
        )
        let bridge = HealthKitBridge()
        var stored: [HealthKitBridge.ExportWorkoutRecord] = []
        var queryFails = true
        var saves = 0
        bridge.configureWorkoutBackendForTesting(.init(
            isHealthDataAvailable: { true },
            workoutAuthorized: { true },
            existingWorkouts: { predicate in
                XCTAssertEqual(predicate, HealthKitBridge.workoutLookupPredicate(
                    id: id, sourcePredicate: NSPredicate(value: true)
                ))
                return queryFails ? nil : stored
            },
            saveWorkout: { startDate, endDate, type, metadata in
                saves += 1
                XCTAssertEqual(type, .other)
                XCTAssertEqual(metadata[HealthKitBridge.sourceKey] as? String, "strap-live")
                stored.append(HealthKitBridge.ExportWorkoutRecord(
                    externalUUID: id, syncIdentifier: id, syncVersion: 1,
                    sourceTag: "strap-live", startDate: startDate, endDate: endDate, activityType: type
                ))
                return true
            },
            deleteRecords: { _ in XCTFail("Live workout export must not delete"); return false }
        ))
        await bridge.export(live: record)
        XCTAssertEqual(saves, 0, "Query failure must not be treated as absence")
        queryFails = false
        await bridge.export(live: record)
        XCTAssertEqual(saves, 1)
        await bridge.export(live: record)
        XCTAssertEqual(saves, 1, "Replayed live record must not duplicate an existing owned workout")
    }

    @MainActor
    func testSleepExportQuerySaveDeleteFailuresCancellationAndSourceIsolation() async {
        let noonUTC = 1_796_904_000
        let nap = sleepSession(startUnix: noonUTC + 30 * 60, endUnix: noonUTC + 50 * 60)
        let otherAppRecord = HealthKitBridge.ExportSampleRecord(
            externalUUID: HealthKitBridge.sleepExternalUUID(for: nap),
            sourceTag: "com.other.sleepapp",
            startDate: Date(timeIntervalSince1970: TimeInterval(noonUTC + 30 * 60)),
            endDate: Date(timeIntervalSince1970: TimeInterval(noonUTC + 50 * 60)),
            categoryValue: HKCategoryValueSleepAnalysis.inBed.rawValue
        )
        let staleStranded = HealthKitBridge.ExportSampleRecord(
            externalUUID: "strap-sleep-nap-legacy-bucket",
            sourceTag: "strap-sleep-nap",
            startDate: Date(timeIntervalSince1970: TimeInterval(noonUTC + 32 * 60)),
            endDate: Date(timeIntervalSince1970: TimeInterval(noonUTC + 48 * 60)),
            categoryValue: HKCategoryValueSleepAnalysis.inBed.rawValue
        )

        let store = StatefulSleepStore()
        store.records = [otherAppRecord, staleStranded]
        let bridge = HealthKitBridge()
        bridge.configureExportBackendForTesting(store.backend())

        // 1. Query failure blocks export without saving duplicates or deleting anything.
        store.queryFailuresRemaining = 1
        await bridge.exportNightlyMetrics(days: [], sessions: [nap])
        XCTAssertEqual(bridge.lastNightlyExportReport?.status, .blocked)
        XCTAssertEqual(bridge.lastNightlyExportReport?.queryFailures, 1)
        XCTAssertEqual(store.saveCalls, 0)
        XCTAssertEqual(store.records.count, 2)

        // 2. Replacement save failure preserves existing records cleanly.
        store.saveFailuresRemaining = 1
        await bridge.exportNightlyMetrics(days: [], sessions: [nap])
        XCTAssertEqual(bridge.lastNightlyExportReport?.status, .blocked)
        XCTAssertEqual(bridge.lastNightlyExportReport?.saveFailures, 1)
        XCTAssertEqual(store.deleteCalls, 0)
        XCTAssertEqual(store.records.count, 2)

        // 3. Delete failure leaves replacement saved and reports .partial; retry deletes stale WITHOUT duplicate save!
        store.deleteFailuresRemaining = 1
        await bridge.exportNightlyMetrics(days: [], sessions: [nap])
        XCTAssertEqual(bridge.lastNightlyExportReport?.status, .partial)
        XCTAssertEqual(bridge.lastNightlyExportReport?.deleteFailures, 1)
        XCTAssertEqual(store.saveCalls, 2) // (attempt 1 failed before adding, attempt 2 saved 1 batch)
        XCTAssertEqual(store.records.count, 4) // otherApp + staleStranded + 2 new nap samples

        let savesBeforeRetry = store.saveCalls
        await bridge.exportNightlyMetrics(days: [], sessions: [nap])
        XCTAssertEqual(bridge.lastNightlyExportReport?.status, .succeeded)
        XCTAssertEqual(store.saveCalls, savesBeforeRetry, "Retry after delete failure must not save duplicate samples")
        XCTAssertEqual(store.records.count, 3) // otherApp untouched + 2 new nap samples
        XCTAssertTrue(store.records.contains { $0.sourceTag == "com.other.sleepapp" })

        // 4. Cancellation reports .cancelled without writing duplicates.
        let cancelledTask = Task { @MainActor in
            await bridge.exportNightlyMetrics(days: [], sessions: [nap])
        }
        cancelledTask.cancel()
        await cancelledTask.value
        XCTAssertEqual(store.saveCalls, savesBeforeRetry)
    }

    @MainActor
    func testDetectedWorkoutRevisionReconciliationSyncVersionAndManualIsolation() async {
        let start = 1_796_900_000
        let v1Session = ActivitySession(
            startUnix: start, endUnix: start + 1200, kind: "workout",
            steps: 0, meanHR: 132, walkTicks: 0, runTicks: 0
        )
        let manualLiveSameStart = HealthKitBridge.ExportWorkoutRecord(
            externalUUID: HealthKitBridge.externalID(startUnix: start),
            syncIdentifier: HealthKitBridge.externalID(startUnix: start),
            syncVersion: 1,
            sourceTag: "strap-recorded",
            startDate: Date(timeIntervalSince1970: TimeInterval(start)),
            endDate: Date(timeIntervalSince1970: TimeInterval(start + 1201)),
            activityType: .running
        )

        var stored: [HealthKitBridge.ExportWorkoutRecord] = [manualLiveSameStart]
        var queryFails = 0
        var saveFails = 0
        var deleteFails = 0
        var savedMetadataVersions: [Int] = []
        var saveCount = 0

        let bridge = HealthKitBridge()
        bridge.configureWorkoutBackendForTesting(.init(
            isHealthDataAvailable: { true },
            workoutAuthorized: { true },
            existingWorkouts: { _ in
                if queryFails > 0 { queryFails -= 1; return nil }
                return stored
            },
            saveWorkout: { startDate, endDate, type, metadata in
                saveCount += 1
                if saveFails > 0 { saveFails -= 1; return false }
                let ver = (metadata[HKMetadataKeySyncVersion] as? Int) ?? 1
                savedMetadataVersions.append(ver)
                stored.append(HealthKitBridge.ExportWorkoutRecord(
                    externalUUID: metadata[HKMetadataKeyExternalUUID] as? String,
                    syncIdentifier: metadata[HKMetadataKeySyncIdentifier] as? String,
                    syncVersion: ver,
                    sourceTag: metadata[HealthKitBridge.sourceKey] as? String,
                    startDate: startDate,
                    endDate: endDate,
                    activityType: type,
                    steps: metadata["com.ribhupanwar.strap.steps"] as? Int,
                    meanHR: metadata["com.ribhupanwar.strap.meanHR"] as? Int
                ))
                return true
            },
            deleteRecords: { toDelete in
                if deleteFails > 0 { deleteFails -= 1; return false }
                for target in toDelete {
                    if let idx = stored.firstIndex(of: target) { stored.remove(at: idx) }
                }
                return true
            }
        ))

        // 1. Initial export saves detected v1 beside strap-recorded without modifying strap-recorded.
        await bridge.export(v1Session)
        XCTAssertEqual(bridge.lastWorkoutExportReport?.status, .succeeded)
        XCTAssertEqual(savedMetadataVersions, [1])
        XCTAssertEqual(stored.filter { $0.sourceTag == HealthKitBridge.detectedSource }.count, 1)
        XCTAssertEqual(stored.filter { $0.sourceTag == "strap-recorded" }.count, 1)

        // 2. Identical replay skips cleanly (idempotent, syncVersion stays at 1).
        await bridge.export(v1Session)
        XCTAssertEqual(bridge.lastWorkoutExportReport?.status, .succeeded)
        XCTAssertEqual(bridge.lastWorkoutExportReport?.unchanged, 1)
        XCTAssertEqual(saveCount, 1)

        // 3. Revised end time + exercise label + save failure safety -> preserves v1, increments version on retry.
        let v2Session = ActivitySession(
            startUnix: start, endUnix: start + 2400, kind: "run",
            steps: 3200, meanHR: 158, walkTicks: 0, runTicks: 2400
        )
        saveFails = 1
        await bridge.export(v2Session)
        XCTAssertEqual(bridge.lastWorkoutExportReport?.status, .blocked)
        XCTAssertEqual(stored.first { $0.sourceTag == HealthKitBridge.detectedSource }?.syncVersion, 1)

        // Retry with delete failure -> saves v2, reports .partial, then second retry cleans up v1 WITHOUT saving v3.
        deleteFails = 1
        await bridge.export(v2Session)
        XCTAssertEqual(bridge.lastWorkoutExportReport?.status, .partial)
        XCTAssertEqual(savedMetadataVersions, [1, 2])
        XCTAssertEqual(stored.filter { $0.sourceTag == HealthKitBridge.detectedSource }.count, 2)

        let savesBeforeCleanupRetry = saveCount
        await bridge.export(v2Session)
        XCTAssertEqual(bridge.lastWorkoutExportReport?.status, .succeeded)
        XCTAssertEqual(saveCount, savesBeforeCleanupRetry, "Cleanup retry must not write a duplicate workout")
        let remainingDetected = stored.filter { $0.sourceTag == HealthKitBridge.detectedSource }
        XCTAssertEqual(remainingDetected.count, 1)
        XCTAssertEqual(remainingDetected.first?.syncVersion, 2)
        XCTAssertEqual(remainingDetected.first?.activityType, .running)
        XCTAssertEqual(remainingDetected.first?.endDate, Date(timeIntervalSince1970: TimeInterval(start + 2401)))
        // Manual/recorded workout sharing the same startUnix remained completely untouched.
        XCTAssertEqual(stored.filter { $0.sourceTag == "strap-recorded" }, [manualLiveSameStart])

        // 4. Query failure blocks without writing.
        queryFails = 1
        let v3Session = ActivitySession(
            startUnix: start, endUnix: start + 2600, kind: "cycling",
            steps: 0, meanHR: 148, walkTicks: 0, runTicks: 0
        )
        await bridge.export([v3Session])
        XCTAssertEqual(bridge.lastWorkoutExportReport?.status, .blocked)
        XCTAssertEqual(saveCount, savesBeforeCleanupRetry)
    }

    func testAppleHealthImportIncludesBoundaryOvernightIntervalsAndPreservesProvenanceAndNoStages() async throws {
        XCTAssertEqual(AppleHealthImport.sampleQueryOptions(), [])

        let suite = "strap.import.integrity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let dayStart = Date(timeIntervalSince1970: 1_796_860_800) // 2026-12-10 00:00 UTC
        let dayEnd = dayStart.addingTimeInterval(24 * 3600)       // 2026-12-11 00:00 UTC

        // Crosses `from` boundary (22:30 Dec 9 -> 06:45 Dec 10)
        let earlyOvernight = AppleHealthImport.Record(
            id: UUID(), type: HKCategoryTypeIdentifier.sleepAnalysis.rawValue,
            sourceBundle: "com.apple.health.watch",
            startUnix: dayStart.timeIntervalSince1970 - 5400,
            endUnix: dayStart.timeIntervalSince1970 + 24300,
            timezone: "America/New_York",
            values: ["categoryValue": Double(HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue)],
            unit: nil
        )
        // Crosses `through` boundary (23:00 Dec 10 -> 07:15 Dec 11)
        let lateOvernight = AppleHealthImport.Record(
            id: UUID(), type: HKCategoryTypeIdentifier.sleepAnalysis.rawValue,
            sourceBundle: "com.thirdparty.sleepapp",
            startUnix: dayEnd.timeIntervalSince1970 - 3600,
            endUnix: dayEnd.timeIntervalSince1970 + 26100,
            timezone: "UTC",
            values: ["categoryValue": Double(HKCategoryValueSleepAnalysis.inBed.rawValue)],
            unit: nil
        )
        // Strictly outside window (Dec 8) must be excluded.
        let outside = AppleHealthImport.Record(
            id: UUID(), type: HKCategoryTypeIdentifier.sleepAnalysis.rawValue,
            sourceBundle: "com.apple.health.watch",
            startUnix: dayStart.timeIntervalSince1970 - 48 * 3600,
            endUnix: dayStart.timeIntervalSince1970 - 40 * 3600,
            timezone: "UTC",
            values: ["categoryValue": 0],
            unit: nil
        )

        var seenOptions: [HKQueryOptions] = []
        var failQuery = false
        let backend = AppleHealthImport.ImportBackend(
            isHealthDataAvailable: { true },
            requestAuthorization: { _ in },
            queryRecords: { type, _, options, _, _ in
                seenOptions.append(options)
                if failQuery {
                    throw PersistenceDiagnostics.Failure(message: "Simulated HealthKit query error")
                }
                if type.identifier == HKCategoryTypeIdentifier.sleepAnalysis.rawValue {
                    return [earlyOvernight, lateOvernight, outside]
                }
                return []
            }
        )

        let added1 = try await AppleHealthImport.run(from: dayStart, through: dayEnd, defaults: defaults, backend: backend)
        XCTAssertEqual(added1, 2)
        XCTAssertTrue(seenOptions.allSatisfy { $0 == [] })

        let loaded = try AppleHealthImport.load(defaults: defaults)
        XCTAssertEqual(loaded.count, 2)
        // Exact original timestamps, source bundles, and raw unfabricated category values preserved.
        XCTAssertEqual(loaded[0].startUnix, earlyOvernight.startUnix)
        XCTAssertEqual(loaded[0].endUnix, earlyOvernight.endUnix)
        XCTAssertEqual(loaded[0].sourceBundle, "com.apple.health.watch")
        XCTAssertEqual(loaded[0].timezone, "America/New_York")
        XCTAssertEqual(loaded[0].values["categoryValue"], Double(HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue))
        XCTAssertEqual(loaded[1].sourceBundle, "com.thirdparty.sleepapp")
        XCTAssertEqual(loaded[1].values["categoryValue"], Double(HKCategoryValueSleepAnalysis.inBed.rawValue))

        // Idempotent retry adds 0 duplicates and preserves stored records.
        let added2 = try await AppleHealthImport.run(from: dayStart, through: dayEnd, defaults: defaults, backend: backend)
        XCTAssertEqual(added2, 0)
        XCTAssertEqual(try AppleHealthImport.load(defaults: defaults), loaded)

        // Failed query throws cleanly without wiping retained records.
        failQuery = true
        do {
            _ = try await AppleHealthImport.run(from: dayStart, through: dayEnd, defaults: defaults, backend: backend)
            XCTFail("Expected query error")
        } catch {
            XCTAssertEqual(try AppleHealthImport.load(defaults: defaults), loaded)
        }
    }
}
