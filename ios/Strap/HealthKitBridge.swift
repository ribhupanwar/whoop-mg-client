import Combine
import CoreLocation
import Foundation
import HealthKit

/// Optional Apple Health workout export and user-initiated profile import.
///
/// Currently only sessions the band actually measured are written, as workouts with
/// their real start and end. No estimate (VO2 max,
/// SpO2 candidate, calories) is written, and every workout carries an
/// external UUID built from its start second so a replayed drain cannot
/// duplicate it in Health.
final class HealthKitBridge: ObservableObject {
    enum State: Equatable {
        case off
        case unavailable
        case denied
        case ready
        case failed(String)

        var text: String {
            switch self {
            case .off: return "Off — nothing is written to Health"
            case .unavailable: return "HealthKit is not available on this device"
            case .denied: return "Write access was declined in the Health app"
            case .ready: return "On — workouts export; other health categories authorized separately"
            case .failed(let message): return "Not enabled — \(message)"
            }
        }

        var isOn: Bool { self == .ready }
    }

    @Published private(set) var state: State = .off

    /// Marks the records this app created, so the user can tell them apart.
    static let sourceKey = "com.ribhupanwar.strap.source"

    static let detectedSource = "strap-band"
    var isDetectedActivityDeleted: (ActivitySession) -> Bool = { _ in false }

    struct ExportSampleRecord {
        let recordID: UUID
        let object: HKObject?
        let externalUUID: String?
        let sourceTag: String?
        let startDate: Date
        let endDate: Date
        let categoryValue: Int?
        let quantityDoubleValue: Double?

        init(sample: HKSample) {
            self.recordID = sample.uuid
            self.object = sample
            self.externalUUID = sample.metadata?[HKMetadataKeyExternalUUID] as? String
            self.sourceTag = sample.metadata?[HealthKitBridge.sourceKey] as? String
            self.startDate = sample.startDate
            self.endDate = sample.endDate
            self.categoryValue = (sample as? HKCategorySample)?.value
            if let q = sample as? HKQuantitySample {
                self.quantityDoubleValue = q.quantity.doubleValue(for: .secondUnit(with: .milli))
            } else {
                self.quantityDoubleValue = nil
            }
        }

        init(
            externalUUID: String?,
            sourceTag: String?,
            startDate: Date,
            endDate: Date,
            categoryValue: Int? = nil,
            quantityDoubleValue: Double? = nil
        ) {
            self.recordID = UUID()
            self.object = nil
            self.externalUUID = externalUUID
            self.sourceTag = sourceTag
            self.startDate = startDate
            self.endDate = endDate
            self.categoryValue = categoryValue
            self.quantityDoubleValue = quantityDoubleValue
        }
    }

    struct ExportWorkoutRecord: Equatable {
        let object: HKObject?
        let externalUUID: String?
        let syncIdentifier: String?
        let syncVersion: Int?
        let sourceTag: String?
        let startDate: Date
        let endDate: Date
        let activityType: HKWorkoutActivityType
        let steps: Int?
        let meanHR: Int?

        init(workout: HKWorkout) {
            self.object = workout
            self.externalUUID = workout.metadata?[HKMetadataKeyExternalUUID] as? String
            self.syncIdentifier = workout.metadata?[HKMetadataKeySyncIdentifier] as? String
            self.syncVersion = (workout.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue
            self.sourceTag = workout.metadata?[HealthKitBridge.sourceKey] as? String
            self.startDate = workout.startDate
            self.endDate = workout.endDate
            self.activityType = workout.workoutActivityType
            self.steps = (workout.metadata?["com.ribhupanwar.strap.steps"] as? NSNumber)?.intValue
            self.meanHR = (workout.metadata?["com.ribhupanwar.strap.meanHR"] as? NSNumber)?.intValue
        }

        init(
            externalUUID: String?,
            syncIdentifier: String? = nil,
            syncVersion: Int? = nil,
            sourceTag: String?,
            startDate: Date,
            endDate: Date,
            activityType: HKWorkoutActivityType,
            steps: Int? = nil,
            meanHR: Int? = nil
        ) {
            self.object = nil
            self.externalUUID = externalUUID
            self.syncIdentifier = syncIdentifier
            self.syncVersion = syncVersion
            self.sourceTag = sourceTag
            self.startDate = startDate
            self.endDate = endDate
            self.activityType = activityType
            self.steps = steps
            self.meanHR = meanHR
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.externalUUID == rhs.externalUUID
                && lhs.syncIdentifier == rhs.syncIdentifier
                && lhs.syncVersion == rhs.syncVersion
                && lhs.sourceTag == rhs.sourceTag
                && lhs.startDate == rhs.startDate
                && lhs.endDate == rhs.endDate
                && lhs.activityType == rhs.activityType
                && lhs.steps == rhs.steps
                && lhs.meanHR == rhs.meanHR
        }
    }

    struct AuthorizationBackend {
        var isHealthDataAvailable: @MainActor () -> Bool
        var requestAuthorization: @MainActor () async throws -> Void
        var workoutAuthorized: @MainActor () -> Bool
    }

    struct NightlyExportBackend {
        var isHealthDataAvailable: () -> Bool
        var sleepAuthorized: () -> Bool
        var rmssdAuthorized: () -> Bool
        var existingSamples: (_ type: HKSampleType, _ predicate: NSPredicate) async -> [ExportSampleRecord]?
        var saveSamples: (_ samples: [HKSample]) async -> Bool
        var deleteRecords: (_ records: [ExportSampleRecord]) async -> Bool
        var ownedSourcePredicate: () -> NSPredicate = { HKQuery.predicateForObjects(from: HKSource.default()) }
    }

    struct WorkoutExportBackend {
        var isHealthDataAvailable: () -> Bool
        var workoutAuthorized: () -> Bool
        var existingWorkouts: (_ predicate: NSPredicate) async -> [ExportWorkoutRecord]?
        var saveWorkout: (_ start: Date, _ end: Date, _ type: HKWorkoutActivityType, _ metadata: [String: Any]) async -> Bool
        var deleteRecords: (_ records: [ExportWorkoutRecord]) async -> Bool
        var ownedSourcePredicate: () -> NSPredicate = { HKQuery.predicateForObjects(from: HKSource.default()) }
    }

    enum ExportItemOutcome: Equatable {
        case unchanged
        case saved
        case queryFailed
        case ownershipConflict
        case saveFailed
        case deleteFailed
        case cancelled
    }

    struct ExportReconciliationReport: Equatable {
        enum Status: Equatable {
            case idle, unavailable, blocked, partial, succeeded, cancelled
        }

        let status: Status
        let processed: Int
        let saved: Int
        let unchanged: Int
        let queryFailures: Int
        let ownershipConflicts: Int
        let saveFailures: Int
        let deleteFailures: Int

        var hadFailures: Bool { queryFailures + ownershipConflicts + saveFailures + deleteFailures > 0 }

        static func summarize(
            available: Bool,
            ready: Bool,
            cancelled: Bool,
            outcomes: [ExportItemOutcome]
        ) -> Self {
            if cancelled || outcomes.contains(.cancelled) {
                return summarize(status: .cancelled, outcomes: outcomes)
            }
            guard available, ready else {
                return summarize(status: .unavailable, outcomes: outcomes)
            }
            if outcomes.isEmpty {
                return summarize(status: .idle, outcomes: outcomes)
            }
            let saved = outcomes.filter { $0 == .saved }.count
            let unchanged = outcomes.filter { $0 == .unchanged }.count
            let qFail = outcomes.filter { $0 == .queryFailed }.count
            let conflicts = outcomes.filter { $0 == .ownershipConflict }.count
            let sFail = outcomes.filter { $0 == .saveFailed }.count
            let dFail = outcomes.filter { $0 == .deleteFailed }.count
            let status: Status
            if qFail + conflicts + sFail + dFail == 0 {
                status = .succeeded
            } else if saved == 0 && unchanged == 0 && dFail == 0 {
                status = .blocked
            } else {
                status = .partial
            }
            return ExportReconciliationReport(
                status: status,
                processed: outcomes.count,
                saved: saved,
                unchanged: unchanged,
                queryFailures: qFail,
                ownershipConflicts: conflicts,
                saveFailures: sFail,
                deleteFailures: dFail
            )
        }

        private static func summarize(status: Status, outcomes: [ExportItemOutcome]) -> Self {
            ExportReconciliationReport(
                status: status,
                processed: outcomes.count,
                saved: outcomes.filter { $0 == .saved }.count,
                unchanged: outcomes.filter { $0 == .unchanged }.count,
                queryFailures: outcomes.filter { $0 == .queryFailed }.count,
                ownershipConflicts: outcomes.filter { $0 == .ownershipConflict }.count,
                saveFailures: outcomes.filter { $0 == .saveFailed }.count,
                deleteFailures: outcomes.filter { $0 == .deleteFailed }.count
            )
        }
    }

    private let store = HKHealthStore()
    private var authorizationBackendOverride: AuthorizationBackend?
    // Only the latest still-active authorization request may publish a result.
    private var authorizationRequestID = UUID()
    private var exportBackendOverride: NightlyExportBackend?
    private var workoutBackendOverride: WorkoutExportBackend?
    private var activeExportTask: Task<Void, Never>?
    private var pendingExportSnapshot: (days: [DayMetrics], sessions: [SleepSession], excludedSleepIDs: Set<String>, pendingBounds: [SleepSession], authorizationID: UUID)?
    private(set) var completedSerializedExportPasses = 0
    @Published private(set) var lastNightlyExportReport: ExportReconciliationReport?
    @Published private(set) var lastWorkoutExportReport: ExportReconciliationReport?

    @MainActor
    func configureAuthorizationBackendForTesting(_ backend: AuthorizationBackend?) {
        authorizationBackendOverride = backend
    }

    @MainActor
    func configureExportBackendForTesting(_ backend: NightlyExportBackend?, ready: Bool = true) {
        exportBackendOverride = backend.map { backend in
            var testBackend = backend
            testBackend.ownedSourcePredicate = { NSPredicate(value: true) }
            return testBackend
        }
        if ready { state = .ready }
    }

    @MainActor
    func configureWorkoutBackendForTesting(_ backend: WorkoutExportBackend?, ready: Bool = true) {
        workoutBackendOverride = backend.map { backend in
            var testBackend = backend
            testBackend.ownedSourcePredicate = { NSPredicate(value: true) }
            return testBackend
        }
        if ready { state = .ready }
    }
    private var workoutsInFlight = Set<String>()

    /// Permissions for supported Health categories. Authorization does not
    /// itself publish values: each metric needs its own validated export path.
    /// In particular, candidate SpO2 and inferred VO2 max are not auto-written.
    private var shareTypes: Set<HKSampleType> {
        var types: [HKSampleType?] = [
            HKObjectType.workoutType(),
            HKObjectType.quantityType(forIdentifier: .heartRate),
            HKObjectType.quantityType(forIdentifier: .restingHeartRate),
            HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN),
            HKObjectType.quantityType(forIdentifier: .stepCount),
            HKObjectType.quantityType(forIdentifier: .activeEnergyBurned),
            HKObjectType.quantityType(forIdentifier: .respiratoryRate),
            HKObjectType.quantityType(forIdentifier: .oxygenSaturation),
            HKObjectType.quantityType(forIdentifier: .vo2Max),
            HKObjectType.categoryType(forIdentifier: .sleepAnalysis)
        ]
        if let rmssd = Self.rmssdQuantityType() {
            types.append(rmssd)
        }
        return Set(types.compactMap { $0 })
    }

    private var readTypes: Set<HKObjectType> {
        Set(shareTypes.map { $0 as HKObjectType })
    }

    @MainActor
    func importProfile() async throws -> AppleHealthProfile {
        guard HKHealthStore.isHealthDataAvailable() else { return AppleHealthProfile() }
        let quantities = [.height, .bodyMass, .leanBodyMass] as [HKQuantityTypeIdentifier]
        let metrics = quantities.compactMap { HKObjectType.quantityType(forIdentifier: $0) }
        let characteristics = [HKCharacteristicTypeIdentifier.dateOfBirth, .biologicalSex]
            .compactMap { HKObjectType.characteristicType(forIdentifier: $0) }
        var read = Set<HKObjectType>()
        metrics.forEach { read.insert($0) }
        characteristics.forEach { read.insert($0) }
        try await store.requestAuthorization(toShare: [], read: read)

        let biological = try? store.biologicalSex().biologicalSex
        let sex: Sex? = biological == .male ? .male : (biological == .female ? .female : nil)
        let birth = (try? store.dateOfBirthComponents()).map { ProfileBirthDate($0) }
        let height = await latestProfileSample(.height)?.quantity.doubleValue(for: .meterUnit(with: .centi))
        let weight = await latestProfileSample(.bodyMass)?.quantity.doubleValue(for: .gramUnit(with: .kilo))
        let lean = await latestProfileSample(.leanBodyMass).flatMap { sample -> ProfileBodyMeasurement? in
            let kilograms = sample.quantity.doubleValue(for: .gramUnit(with: .kilo))
            guard kilograms.isFinite, kilograms > 0 else { return nil }
            return ProfileBodyMeasurement(kilograms: kilograms, date: sample.endDate,
                                          source: sample.sourceRevision.source.name)
        }
        return AppleHealthProfile(
            birthDate: birth.flatMap { $0.age(on: Date()) == nil ? nil : $0 }, sex: sex,
            heightCM: height.flatMap { (100...250).contains($0) ? $0 : nil },
            weightKG: weight.flatMap { (30...300).contains($0) ? $0 : nil }, leanMass: lean)
    }

    private func latestProfileSample(_ identifier: HKQuantityTypeIdentifier) async -> HKQuantitySample? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        let date = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let predicate = HKQuery.predicateForSamples(withStart: nil, end: Date(), options: .strictEndDate)
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: 1, sortDescriptors: [date]) {
                _, samples, _ in
                continuation.resume(returning: samples?.first as? HKQuantitySample)
            }
            store.execute(query)
        }
    }

    /// Stable across drains and relaunches: the session's first second.
    static func externalID(startUnix: Int) -> String {
        "strap-session-\(startUnix)"
    }

    /// Gait labels map to the matching Health workout type; an HR-only
    /// session is "other" because the band did not say what it was.
    static func activityType(for kind: String) -> HKWorkoutActivityType {
        switch kind.lowercased() {
        case "run", "trailrun", "outdoorrun", "indoorrun", "intervalrun", "treadmill":
            return .running
        case "walk", "indoorwalk", "commuting", "dogwalking", "strollerwalking":
            return .walking
        case "lift", "strengthtraining", "weightlifting", "powerlifting":
            return .traditionalStrengthTraining
        case "cycling", "spin", "cyclingindoor", "mountainbiking":
            return .cycling
        case "swimming":
            return .swimming
        case "hiking":
            return .hiking
        case "yoga", "hotyoga":
            return .yoga
        case "rowing":
            return .rowing
        case "elliptical":
            return .elliptical
        case "hiit":
            return .highIntensityIntervalTraining
        default:
            return .other
        }
    }

    @MainActor
    @discardableResult
    func activate() async -> Bool {
        guard !Task.isCancelled else { return false }
        let requestID = UUID()
        authorizationRequestID = requestID
        // The previous intent's queued snapshot must never inherit this grant.
        pendingExportSnapshot = nil
        let backend = authorizationBackendOverride ?? AuthorizationBackend(
            isHealthDataAvailable: HKHealthStore.isHealthDataAvailable,
            requestAuthorization: { try await self.store.requestAuthorization(toShare: self.shareTypes, read: self.readTypes) },
            workoutAuthorized: { self.store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized }
        )
        guard backend.isHealthDataAvailable() else {
            state = .unavailable
            return false
        }
        do {
            try await backend.requestAuthorization()
            guard authorizationRequestID == requestID, !Task.isCancelled else { return false }
            state = backend.workoutAuthorized() ? .ready : .denied
        } catch {
            guard authorizationRequestID == requestID, !Task.isCancelled else { return false }
            state = .failed(error.localizedDescription)
        }
        return state.isOn
    }

    @MainActor
    func deactivate() {
        authorizationRequestID = UUID()
        pendingExportSnapshot = nil
        state = .off
    }

    /// A suspended call cannot transfer its permission to a later enablement.
    @MainActor
    private func authorizationIsCurrent(_ authorizationID: UUID) -> Bool {
        authorizationRequestID == authorizationID && !Task.isCancelled
    }

    @MainActor
    private func authorizationAllowsWork(_ authorizationID: UUID) -> Bool {
        state == .ready && authorizationIsCurrent(authorizationID)
    }

    @MainActor
    func export(_ sessions: [ActivitySession]) async {
        let authorizationID = authorizationRequestID
        guard state == .ready else {
            lastWorkoutExportReport = ExportReconciliationReport.summarize(
                available: resolvedWorkoutBackend().isHealthDataAvailable(),
                ready: false,
                cancelled: Task.isCancelled,
                outcomes: []
            )
            return
        }
        // Multiple sync passes may return the same workout in one batch.
        var seen = Set<Int>()
        var outcomes: [ExportItemOutcome] = []
        for session in sessions.sorted(by: { $0.startUnix < $1.startUnix }) {
            if !authorizationAllowsWork(authorizationID) {
                outcomes.append(.cancelled)
                break
            }
            guard seen.insert(session.startUnix).inserted else { continue }
            if let outcome = await exportDetectedWorkout(session, authorizationID: authorizationID) {
                outcomes.append(outcome)
            }
        }
        guard authorizationRequestID == authorizationID || state == .off else { return }
        lastWorkoutExportReport = ExportReconciliationReport.summarize(
            available: resolvedWorkoutBackend().isHealthDataAvailable(),
            ready: state == .ready,
            cancelled: Task.isCancelled || authorizationRequestID != authorizationID,
            outcomes: outcomes
        )
    }

    @MainActor
    func export(_ session: ActivitySession) async {
        let authorizationID = authorizationRequestID
        let outcome = await exportDetectedWorkout(session, authorizationID: authorizationID)
        let outcomes = outcome.map { [$0] } ?? []
        guard authorizationRequestID == authorizationID || state == .off else { return }
        lastWorkoutExportReport = ExportReconciliationReport.summarize(
            available: resolvedWorkoutBackend().isHealthDataAvailable(),
            ready: state == .ready,
            cancelled: Task.isCancelled || authorizationRequestID != authorizationID,
            outcomes: outcomes
        )
    }

    @MainActor
    private func exportDetectedWorkout(_ session: ActivitySession, authorizationID: UUID) async -> ExportItemOutcome? {
        guard state == .ready, session.endUnix > session.startUnix,
              !isDetectedActivityDeleted(session) else { return nil }
        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        let backend = resolvedWorkoutBackend(authorizationID: authorizationID)
        guard backend.isHealthDataAvailable(), backend.workoutAuthorized() else { return .cancelled }

        let id = Self.externalID(startUnix: session.startUnix)
        guard workoutsInFlight.insert(id).inserted else { return nil }
        defer { workoutsInFlight.remove(id) }

        let syncID = "strap-detected-\(session.startUnix)"
        let predicate = Self.workoutLookupPredicate(id: id, sourcePredicate: backend.ownedSourcePredicate(),
                                                   syncID: syncID)
        let queried = await backend.existingWorkouts(predicate)
        guard authorizationIsCurrent(authorizationID) else { return .cancelled }
        guard let existingAll = queried else { return .queryFailed }
        guard authorizationAllowsWork(authorizationID), !isDetectedActivityDeleted(session) else { return .cancelled }

        // External UUID remains the legacy lookup key; HealthKit itself reconciles by
        // SyncIdentifier/version, not by our custom source tag.
        func hasOwnershipConflict(_ records: [ExportWorkoutRecord]) -> Bool {
            records.contains {
                ($0.syncIdentifier == syncID && ($0.sourceTag != Self.detectedSource || $0.externalUUID != id))
                    || ($0.externalUUID == id && $0.sourceTag == nil)
            }
        }
        guard !hasOwnershipConflict(existingAll) else { return .ownershipConflict }
        func owned(_ records: [ExportWorkoutRecord]) -> [ExportWorkoutRecord] {
            records.filter { $0.externalUUID == id && $0.sourceTag == Self.detectedSource }
        }
        let detectedOwned = owned(existingAll)

        let start = Date(timeIntervalSince1970: TimeInterval(session.startUnix))
        let end = Date(timeIntervalSince1970: TimeInterval(session.endUnix + 1))
        let type = Self.activityType(for: session.kind)
        let targetSteps: Int? = session.steps > 0 ? session.steps : nil
        let targetMeanHR: Int? = session.meanHR.map { Int($0.rounded()) }

        func matchesTarget(_ record: ExportWorkoutRecord) -> Bool {
            abs(record.startDate.timeIntervalSince(start)) <= 1
                && abs(record.endDate.timeIntervalSince(end)) <= 1
                && record.activityType == type
                && record.steps == targetSteps
                && record.meanHR == targetMeanHR
        }

        func canonicalIndex(in records: [ExportWorkoutRecord]) -> Int? {
            let latest = records.filter { $0.syncIdentifier == syncID }.compactMap(\.syncVersion).max()
            return records.firstIndex {
                $0.syncIdentifier == syncID && ($0.syncVersion ?? 0) > 0
                    && $0.syncVersion == latest && matchesTarget($0)
            }
        }
        @MainActor
        func cleanExtras(_ records: [ExportWorkoutRecord], keeping index: Int, saved: Bool) async -> ExportItemOutcome {
            let extras = records.enumerated().compactMap { $0.offset == index ? nil : $0.element }
            guard !extras.isEmpty else { return saved ? .saved : .unchanged }
            guard authorizationAllowsWork(authorizationID), !isDetectedActivityDeleted(session) else { return .cancelled }
            let deleted = await backend.deleteRecords(extras)
            guard authorizationAllowsWork(authorizationID) else { return .cancelled }
            return deleted ? .saved : .deleteFailed
        }
        if let index = canonicalIndex(in: detectedOwned) {
            return await cleanExtras(detectedOwned, keeping: index, saved: false)
        }

        let prior = detectedOwned.filter { $0.syncIdentifier == syncID }.compactMap(\.syncVersion).max() ?? 0
        guard prior < Int.max else { return .saveFailed }
        let nextSyncVersion = max(1, prior + 1)

        var metadata: [String: Any] = [
            HKMetadataKeyExternalUUID: id,
            HKMetadataKeySyncIdentifier: syncID,
            HKMetadataKeySyncVersion: nextSyncVersion,
            Self.sourceKey: Self.detectedSource
        ]
        if let targetSteps {
            metadata["com.ribhupanwar.strap.steps"] = targetSteps
        }
        if let targetMeanHR {
            metadata["com.ribhupanwar.strap.meanHR"] = targetMeanHR
        }

        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        let savedOk = await backend.saveWorkout(start, end, type, metadata)
        // An already-issued underlying save can finish; do not attest or
        // request a new cleanup under a different authorization.
        guard authorizationIsCurrent(authorizationID) else { return .cancelled }
        guard savedOk else { return .saveFailed }

        if isDetectedActivityDeleted(session) {
            await deleteDetectedWorkouts(startTimes: [session.startUnix])
            return .cancelled
        }
        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        // A successful builder call does not prove this revision won. HealthKit may
        // already have replaced the previous object; never delete from the stale query.
        let refreshedResult = await backend.existingWorkouts(predicate)
        guard authorizationIsCurrent(authorizationID) else { return .cancelled }
        guard let refreshed = refreshedResult else { return .queryFailed }
        guard authorizationAllowsWork(authorizationID), !isDetectedActivityDeleted(session) else { return .cancelled }
        guard !hasOwnershipConflict(refreshed) else { return .ownershipConflict }
        let current = owned(refreshed)
        guard let index = canonicalIndex(in: current), (current[index].syncVersion ?? 0) >= nextSyncVersion
        else { return .saveFailed }
        return await cleanExtras(current, keeping: index, saved: true)
    }

    static func detectedWorkoutDeletionPredicate(startTimes: [Int], sourcePredicate: NSPredicate) -> NSPredicate {
        NSCompoundPredicate(andPredicateWithSubpredicates: [
            sourcePredicate,
            HKQuery.predicateForObjects(withMetadataKey: sourceKey, operatorType: .equalTo,
                                        value: detectedSource),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID,
                                        allowedValues: startTimes.map { externalID(startUnix: $0) })
        ])
    }

    @MainActor
    func deleteDetectedWorkouts(startTimes: [Int]) async {
        guard state == .ready, !Task.isCancelled,
              !startTimes.isEmpty, Bundle.main.bundleIdentifier != nil else { return }
        let requestID = authorizationRequestID
        let sourcePredicate = HKQuery.predicateForObjects(from: HKSource.default())
        let predicate = Self.detectedWorkoutDeletionPredicate(startTimes: startTimes, sourcePredicate: sourcePredicate)
        let error = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            store.deleteObjects(of: HKObjectType.workoutType(), predicate: predicate) { success, _, error in
                continuation.resume(returning: success ? nil : (error?.localizedDescription ?? "Workout could not be removed from Apple Health."))
            }
        }
        if let error, state == .ready, authorizationRequestID == requestID, !Task.isCancelled {
            state = .failed(error)
        }
    }

    @MainActor
    func export(live record: LiveActivityRecord) async {
        let authorizationID = authorizationRequestID
        guard authorizationAllowsWork(authorizationID) else { return }
        let id = Self.externalID(startUnix: record.startedUnix)
        guard workoutsInFlight.insert(id).inserted else { return }
        defer { workoutsInFlight.remove(id) }
        let backend = resolvedWorkoutBackend(authorizationID: authorizationID)
        guard backend.isHealthDataAvailable(), backend.workoutAuthorized() else { return }
        let predicate = Self.workoutLookupPredicate(id: id, sourcePredicate: backend.ownedSourcePredicate())
        // Preserve the old duplicate policy across all app-owned workout sources.
        // A failed query is not evidence that the workout is absent.
        guard let existing = await backend.existingWorkouts(predicate),
              existing.isEmpty, authorizationAllowsWork(authorizationID) else { return }
        let start = Date(timeIntervalSince1970: TimeInterval(record.startedUnix))
        let end = Date(timeIntervalSince1970: TimeInterval(record.endedUnix))
        guard end > start else { return }
        var metadata: [String: Any] = [
            HKMetadataKeyExternalUUID: id,
            HKMetadataKeySyncIdentifier: id,
            HKMetadataKeySyncVersion: 1,
            Self.sourceKey: "strap-live"
        ]
        if let meanHR = record.meanHR {
            metadata["com.ribhupanwar.strap.meanHR"] = Int(meanHR.rounded())
        }
        // Live records do not currently preserve a verified sport classification.
        // Export as .other rather than mislabeling them as runs for WHOOP/Strava.
        _ = await backend.saveWorkout(start, end, .other, metadata)
    }

    static func workoutLookupPredicate(id: String, sourcePredicate: NSPredicate, syncID: String? = nil) -> NSPredicate {
        let external = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID,
                                                    operatorType: .equalTo, value: id)
        var identity: NSPredicate = external
        if let syncID {
            identity = NSCompoundPredicate(orPredicateWithSubpredicates: [
                external, HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier,
                                                       operatorType: .equalTo, value: syncID)
            ])
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: [sourcePredicate, identity])
    }

    /// Keep compatibility with workouts saved before HealthKit sync IDs were added.
    @MainActor
    private func existingWorkouts(predicate: NSPredicate, authorizationID: UUID) async -> [ExportWorkoutRecord]? {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        for attempt in 0..<3 {
            guard authorizationAllowsWork(authorizationID) else { return nil }
            do {
                return try await withCheckedThrowingContinuation { continuation in
                    let query = HKSampleQuery(
                        sampleType: HKObjectType.workoutType(),
                        predicate: predicate,
                        limit: HKObjectQueryNoLimit,
                        sortDescriptors: nil
                    ) { _, samples, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else {
                            let rows = (samples as? [HKWorkout] ?? []).map(ExportWorkoutRecord.init(workout:))
                            continuation.resume(returning: rows)
                        }
                    }
                    store.execute(query)
                }
            } catch let error as HKError where error.code == .errorDatabaseInaccessible && attempt < 2 {
                try? await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
            } catch {
                return nil
            }
        }
        return nil
    }

    @MainActor
    private func resolvedWorkoutBackend(authorizationID: UUID? = nil) -> WorkoutExportBackend {
        if let override = workoutBackendOverride { return override }
        let authorizationID = authorizationID ?? authorizationRequestID
        let storeRef = store
        return WorkoutExportBackend(
            isHealthDataAvailable: { HKHealthStore.isHealthDataAvailable() },
            workoutAuthorized: {
                storeRef.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized
            },
            existingWorkouts: { [weak self] predicate in
                guard let self else { return nil }
                return await self.existingWorkouts(predicate: predicate, authorizationID: authorizationID)
            },
            saveWorkout: { [weak self] start, end, type, metadata in
                guard let self else { return false }
                return await self.saveReturningSuccess(start: start, end: end, type: type, metadata: metadata, authorizationID: authorizationID)
            },
            deleteRecords: { [weak self] records in
                guard let self else { return false }
                let objects = records.compactMap(\.object)
                guard objects.count == records.count else { return false }
                guard !objects.isEmpty else { return true }
                return await self.deleteExactObjects(objects, authorizationID: authorizationID)
            }
        )
    }

    @MainActor
    private func saveReturningSuccess(
        start: Date,
        end: Date,
        type: HKWorkoutActivityType,
        metadata: [String: Any],
        authorizationID: UUID
    ) async -> Bool {
        guard end > start, authorizationAllowsWork(authorizationID) else { return false }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = type
        configuration.locationType = .unknown
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        do {
            try await builder.beginCollection(at: start)
            guard authorizationAllowsWork(authorizationID) else {
                builder.discardWorkout()
                return false
            }
            try await builder.addMetadata(metadata)
            guard authorizationAllowsWork(authorizationID) else {
                builder.discardWorkout()
                return false
            }
            try await builder.endCollection(at: end)
            guard authorizationAllowsWork(authorizationID) else {
                builder.discardWorkout()
                return false
            }
            _ = try await builder.finishWorkout()
            return authorizationIsCurrent(authorizationID)
        } catch {
            if authorizationAllowsWork(authorizationID) { state = .failed(error.localizedDescription) }
            return false
        }
    }

    // MARK: - OpenStrap Native Nightly RMSSD & Sleep Writer (Phase 14, AGPL-3.0 Attribution)

    static let rmssdIdentifier = HKQuantityTypeIdentifier(
        rawValue: "HKQuantityTypeIdentifierHeartRateVariabilityRMSSD"
    )

    static func rmssdQuantityType() -> HKQuantityType? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        guard #available(iOS 27.0, *) else { return nil }
        return HKObjectType.quantityType(forIdentifier: rmssdIdentifier)
    }

    /// Runtime + HealthKit authorization verification helper for RMSSD writes
    /// (distinct from SDNN — never writes RMSSD into SDNN fields).
    static func isRmssdAuthorized(in store: HKHealthStore) -> Bool {
        guard let type = rmssdQuantityType() else { return false }
        return store.authorizationStatus(for: type) == .sharingAuthorized
    }

    /// Stable noon-to-noon anchor window for an exclusive sleep end (`endUnix - 1`
    /// is the inclusive final second so a wake around noon stays in the proper window),
    /// preferring the session's recorded timezone when present.
    static func noonToNoonWindow(
        endingAtUnix endUnix: Int,
        timezoneIdentifier: String? = nil,
        calendar baseCalendar: Calendar = .current
    ) -> (start: Date, end: Date)? {
        guard endUnix > 0 else { return nil }
        var calendar = baseCalendar
        if let timezoneIdentifier, let zone = TimeZone(identifier: timezoneIdentifier) {
            calendar.timeZone = zone
        }
        let inclusiveEnd = Date(timeIntervalSince1970: TimeInterval(max(0, endUnix - 1)))
        var noonComps = calendar.dateComponents([.year, .month, .day], from: inclusiveEnd)
        noonComps.hour = 12
        noonComps.minute = 0
        noonComps.second = 0
        guard let todayNoon = calendar.date(from: noonComps),
              let yesterdayNoon = calendar.date(byAdding: .day, value: -1, to: todayNoon),
              let tomorrowNoon = calendar.date(byAdding: .day, value: 1, to: todayNoon) else { return nil }
        if inclusiveEnd >= todayNoon {
            return (todayNoon, tomorrowNoon)
        }
        return (yesterdayNoon, todayNoon)
    }

    private static func calendarForSession(_ session: SleepSession, base: Calendar = .current) -> Calendar {
        var cal = base
        if let tz = session.timezoneIdentifier, let zone = TimeZone(identifier: tz) {
            cal.timeZone = zone
        }
        return cal
    }

    private static func logicalSleepDayKey(for session: SleepSession, calendar baseCalendar: Calendar = .current) -> String {
        let cal = calendarForSession(session, base: baseCalendar)
        if let window = noonToNoonWindow(endingAtUnix: session.endUnix, timezoneIdentifier: session.timezoneIdentifier, calendar: cal) {
            let anchor = window.end.addingTimeInterval(-1)
            return JournalStore.dayKey(for: anchor, calendar: cal)
        }
        let inclusiveEnd = Date(timeIntervalSince1970: TimeInterval(max(0, session.endUnix - 1)))
        return JournalStore.dayKey(for: inclusiveEnd, calendar: cal)
    }

    /// Stable logical sleep export identity anchored to each session's source
    /// start second rather than a coarse time bucket, keeping disjoint naps and
    /// fragmented overnight segments isolated across relaunches and exports.
    static func sleepExternalUUID(for session: SleepSession, calendar baseCalendar: Calendar = .current) -> String {
        let cal = calendarForSession(session, base: baseCalendar)
        let dayKey = logicalSleepDayKey(for: session, calendar: cal)
        let anchorStart = session.sourceStartUnix > 0 ? session.sourceStartUnix : session.startUnix
        switch session.classification {
        case .nap:
            return "strap-sleep-nap-\(dayKey)-\(anchorStart)"
        case .overnight, .pendingCandidate:
            return "strap-sleep-overnight-\(dayKey)-\(anchorStart)"
        }
    }

    // Read-side migration only. Never write the coarse historical identity.
    static func legacySleepExternalUUID(for session: SleepSession, calendar baseCalendar: Calendar = .current) -> String {
        let cal = calendarForSession(session, base: baseCalendar)
        let dayKey = logicalSleepDayKey(for: session, calendar: cal)
        switch session.classification {
        case .nap:
            let window = noonToNoonWindow(
                endingAtUnix: session.endUnix,
                timezoneIdentifier: session.timezoneIdentifier,
                calendar: cal
            )
            let bucket: Int
            if let window {
                bucket = max(0, Int(((Double(session.sourceStartUnix) - window.start.timeIntervalSince1970) / 14_400.0).rounded()))
            } else {
                bucket = max(0, session.sourceStartUnix / 14_400)
            }
            return "strap-sleep-nap-\(dayKey)-b\(bucket)"
        case .overnight, .pendingCandidate:
            return "strap-sleep-overnight-\(dayKey)"
        }
    }

    static func rmssdExternalUUID(dateKey: String) -> String {
        "strap-rmssd-\(dateKey)"
    }

    /// True only when a session carries verified complete staging and positive
    /// asleep duration from confirmed hardware wear or an explicit owner edit.
    static func isQualifiedAsleepSession(_ session: SleepSession) -> Bool {
        guard session.isComplete,
              session.classification != .pendingCandidate,
              session.endUnix > session.startUnix,
              session.timeInBedHours > 0,
              (session.bandSleepConfirmed == true || session.isEdited),
              !session.staging.segments.isEmpty else {
            return false
        }
        return (session.asleepHours ?? 0) > 0
    }

    static func sleepSamples(
        for session: SleepSession,
        sleepType: HKCategoryType,
        calendar: Calendar = .current
    ) -> [HKCategorySample] {
        guard session.classification != .pendingCandidate,
              session.endUnix > session.startUnix,
              session.timeInBedHours > 0,
              (session.bandSleepConfirmed == true || session.isEdited) else { return [] }
        let start = Date(timeIntervalSince1970: TimeInterval(session.startUnix))
        let end = Date(timeIntervalSince1970: TimeInterval(session.endUnix))
        let extUUID = sleepExternalUUID(for: session, calendar: calendar)
        let metadata: [String: Any] = [
            HKMetadataKeyExternalUUID: extUUID,
            Self.sourceKey: session.classification == .nap ? "strap-sleep-nap" : "strap-sleep-overnight"
        ]
        var out: [HKCategorySample] = [
            HKCategorySample(
                type: sleepType,
                value: HKCategoryValueSleepAnalysis.inBed.rawValue,
                start: start,
                end: end,
                metadata: metadata
            )
        ]
        // Unqualified or unstaged intervals remain inBed ONLY — never claim full-interval asleepUnspecified.
        guard isQualifiedAsleepSession(session) else {
            return out
        }
        for segment in session.staging.segments where segment.endUnix > segment.startUnix {
            let sStart = Date(timeIntervalSince1970: TimeInterval(segment.startUnix))
            let sEnd = Date(timeIntervalSince1970: TimeInterval(segment.endUnix))
            let value: HKCategoryValueSleepAnalysis
            switch segment.stage {
            case .wake: value = .awake
            case .light: value = .asleepCore
            case .deep: value = .asleepDeep
            case .rem: value = .asleepREM
            }
            out.append(HKCategorySample(type: sleepType, value: value.rawValue, start: sStart, end: sEnd, metadata: metadata))
        }
        return out
    }

    static func qualifiedRmssdMilliseconds(for day: DayMetrics) -> Double? {
        guard day.state == "sleep", day.sleepDurationReliable == true,
              day.hrvWindowSeconds >= 300,
              let ln = day.lnRMSSD, ln.isFinite else { return nil }
        let ms = exp(ln)
        guard ms.isFinite, (5.0...350.0).contains(ms) else { return nil }
        return ms
    }

    @MainActor
    private func resolvedExportBackend(authorizationID: UUID? = nil) -> NightlyExportBackend {
        if let override = exportBackendOverride { return override }
        let authorizationID = authorizationID ?? authorizationRequestID
        let storeRef = store
        return NightlyExportBackend(
            isHealthDataAvailable: { HKHealthStore.isHealthDataAvailable() },
            sleepAuthorized: {
                guard let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return false }
                return storeRef.authorizationStatus(for: sleepType) == .sharingAuthorized
            },
            rmssdAuthorized: {
                Self.isRmssdAuthorized(in: storeRef)
            },
            existingSamples: { [weak self] type, predicate in
                guard let self else { return nil }
                return await self.existingSamples(of: type, predicate: predicate, authorizationID: authorizationID)?.map(ExportSampleRecord.init(sample:))
            },
            saveSamples: { [weak self] samples in
                guard let self else { return false }
                return await self.saveSamples(samples, authorizationID: authorizationID)
            },
            deleteRecords: { [weak self] records in
                guard let self else { return false }
                let objects = records.compactMap(\.object)
                guard objects.count == records.count else { return false }
                guard !objects.isEmpty else { return true }
                return await self.deleteExactObjects(objects, authorizationID: authorizationID)
            }
        )
    }

    /// Serialized HealthKit export: concurrent callers coalesce onto the latest
    /// snapshot so overlapping writes/deletes cannot race across HealthKit queries.
    @MainActor
    func exportNightlyMetrics(days: [DayMetrics], sessions: [SleepSession],
                              excludedSleepSessionIDs: Set<String> = [],
                              excludedPendingBounds: [SleepSession] = []) async {
        guard !Task.isCancelled else {
            lastNightlyExportReport = .summarize(available: resolvedExportBackend().isHealthDataAvailable(),
                                                 ready: state == .ready, cancelled: true, outcomes: [])
            return
        }
        pendingExportSnapshot = (days, sessions, excludedSleepSessionIDs, excludedPendingBounds, authorizationRequestID)
        if let running = activeExportTask {
            await running.value
            return
        }
        let task = Task { @MainActor [weak self] in
            while let self, let snapshot = self.pendingExportSnapshot {
                self.pendingExportSnapshot = nil
                // Keep one serialized worker until its issued operation
                // finishes; it may then consume a newer, independently tagged snapshot.
                guard snapshot.authorizationID == self.authorizationRequestID else { continue }
                await self.runSerializedExportPass(days: snapshot.days, sessions: snapshot.sessions,
                                                   excludedSleepSessionIDs: snapshot.excludedSleepIDs,
                                                   excludedPendingBounds: snapshot.pendingBounds,
                                                   authorizationID: snapshot.authorizationID)
                self.completedSerializedExportPasses += 1
            }
            self?.activeExportTask = nil
        }
        activeExportTask = task
        await task.value
    }

    @MainActor
    private func runSerializedExportPass(days: [DayMetrics], sessions: [SleepSession],
                                         excludedSleepSessionIDs: Set<String>, excludedPendingBounds: [SleepSession],
                                         authorizationID: UUID) async {
        guard authorizationRequestID == authorizationID else { return }
        let backend = resolvedExportBackend(authorizationID: authorizationID)
        let available = backend.isHealthDataAvailable()
        guard authorizationAllowsWork(authorizationID), available else {
            lastNightlyExportReport = ExportReconciliationReport.summarize(
                available: available, ready: state == .ready, cancelled: Task.isCancelled, outcomes: []
            )
            return
        }
        var outcomes: [ExportItemOutcome] = []
        if let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
           backend.sleepAuthorized() {
            let qualified = sessions.filter {
                !excludedSleepSessionIDs.contains($0.lifecycleID)
                    && $0.classification != .pendingCandidate
                    && $0.endUnix > $0.startUnix
                    && ($0.bandSleepConfirmed == true || $0.isEdited)
            }
            // Protect every active identity, not just the suffix being exported.
            // Distinct edited sessions may have overlapping source envelopes.
            let activeExternalUUIDs = Set(sessions.map { Self.sleepExternalUUID(for: $0) })
            var verifiedIDs = Set<String>()
            var retirements: [(index: Int, records: [ExportSampleRecord])] = []
            for session in qualified.suffix(14) {
                if !authorizationAllowsWork(authorizationID) {
                    outcomes.append(.cancelled)
                    break
                }
                let extUUID = Self.sleepExternalUUID(for: session)
                let samples = Self.sleepSamples(for: session, sleepType: sleepType)
                guard !samples.isEmpty else { continue }
                let outcome = await reconcileSleepExport(
                    session: session,
                    sleepType: sleepType,
                    externalUUID: extUUID,
                    activeExternalUUIDs: activeExternalUUIDs,
                    with: samples,
                    backend: backend,
                    authorizationID: authorizationID,
                    deferSuperseded: { retirements.append((outcomes.count, $0)) }
                )
                outcomes.append(outcome)
                if outcome == .saved || outcome == .unchanged { verifiedIDs.insert(extUUID) }
            }
            // Cross-ID retirements are a second phase: neither an overlapping first
            // save nor a failed/cancelled second save can erase a sibling's legacy rows.
            if !outcomes.contains(where: { $0 != .saved && $0 != .unchanged }) {
                let protectedLegacy = Set<String>(sessions.compactMap { session -> String? in
                    verifiedIDs.contains(Self.sleepExternalUUID(for: session))
                        ? nil : Self.legacySleepExternalUUID(for: session)
                })
                var retired = Set<UUID>()
                for item in retirements {
                    guard authorizationAllowsWork(authorizationID) else {
                        outcomes[item.index] = .cancelled
                        break
                    }
                    let obsolete = item.records.filter { row in
                        guard let id = row.externalUUID, !protectedLegacy.contains(id) else { return false }
                        return retired.insert(row.recordID).inserted
                    }
                    guard !obsolete.isEmpty else { continue }
                    let deleted = await backend.deleteRecords(obsolete)
                    guard authorizationAllowsWork(authorizationID) else {
                        outcomes[item.index] = .cancelled
                        break
                    }
                    outcomes[item.index] = deleted ? .saved : .deleteFailed
                }
            }
        }
        // Do not re-export a prior qualified same-night value while its fresh
        // evaluation is pending, including callers still holding older days.
        let activeExcludedNights = sessions.filter {
            excludedSleepSessionIDs.contains($0.lifecycleID) && $0.startUnix > 0 && $0.endUnix > $0.startUnix
        }
        let activeExcludedIDs = Set(activeExcludedNights.map(\.lifecycleID))
        // BandLink's valid prior-record bounds remain protected only while the
        // same pending lifecycle is active. A separate qualified primary on
        // this date does not lose its own RMSSD export.
        let excludedNights = activeExcludedNights + excludedPendingBounds.filter {
            activeExcludedIDs.contains($0.lifecycleID) && SleepSession.validConfirmedWakeBounds($0)
        }
        // Native HealthKit RMSSD (distinct from SDNN — never writes RMSSD into SDNN).
        if let rmssdType = Self.rmssdQuantityType(), backend.rmssdAuthorized() {
            for day in days.suffix(14) {
                if !authorizationAllowsWork(authorizationID) {
                    outcomes.append(.cancelled)
                    break
                }
                guard !ProvisionalHeldWakeEvaluation.masksDay(day, primaryPendingDays: [], pendingSessions: excludedNights),
                      let ms = Self.qualifiedRmssdMilliseconds(for: day),
                      let endUnix = day.sleepEndUnix,
                      let window = Self.noonToNoonWindow(endingAtUnix: endUnix + 1),
                      window.end > window.start else { continue }
                let time = Date(timeIntervalSince1970: TimeInterval(endUnix))
                let extUUID = Self.rmssdExternalUUID(dateKey: day.dateKey)
                let sample = HKQuantitySample(
                    type: rmssdType,
                    quantity: HKQuantity(unit: .secondUnit(with: .milli), doubleValue: ms),
                    start: time,
                    end: time,
                    metadata: [
                        HKMetadataKeyExternalUUID: extUUID,
                        Self.sourceKey: "strap-rmssd"
                    ]
                )
                let outcome = await saveReplacingExternalID(
                    of: rmssdType,
                    externalUUID: extUUID,
                    expectedSourceTag: "strap-rmssd",
                    with: [sample],
                    backend: backend,
                    authorizationID: authorizationID
                )
                outcomes.append(outcome)
            }
        }
        guard authorizationRequestID == authorizationID || state == .off else { return }
        lastNightlyExportReport = ExportReconciliationReport.summarize(
            available: available,
            ready: state == .ready,
            cancelled: Task.isCancelled || authorizationRequestID != authorizationID,
            outcomes: outcomes
        )
    }

    /// Reconciles STRAP-owned sleep records across stable logical identities AND
    /// superseded overlapping identities sharing the same classification tag
    /// (`strap-sleep-overnight` vs `strap-sleep-nap`). Aborts cleanly if existing
    /// samples cannot be queried, saves replacements BEFORE deleting superseded
    /// records, and avoids writing duplicate copies when retrying cleanup.
    @MainActor
    private func reconcileSleepExport(
        session: SleepSession,
        sleepType: HKCategoryType,
        externalUUID: String,
        activeExternalUUIDs: Set<String>,
        with samples: [HKCategorySample],
        backend: NightlyExportBackend,
        authorizationID: UUID,
        deferSuperseded: ([ExportSampleRecord]) -> Void
    ) async -> ExportItemOutcome {
        guard !samples.isEmpty else { return .unchanged }
        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        let expectedSourceTag = session.classification == .nap ? "strap-sleep-nap" : "strap-sleep-overnight"
        let start = Date(timeIntervalSince1970: TimeInterval(session.startUnix))
        let end = Date(timeIntervalSince1970: TimeInterval(session.endUnix))
        let overlapStartUnix = min(session.startUnix, session.sourceStartUnix > 0 ? session.sourceStartUnix : session.startUnix)
        let overlapEndUnix = max(session.endUnix, session.sourceEndUnix ?? session.endUnix)
        let overlapStart = Date(timeIntervalSince1970: TimeInterval(overlapStartUnix))
        let overlapEnd = Date(timeIntervalSince1970: TimeInterval(overlapEndUnix))
        let searchStart: Date
        let searchEnd: Date
        if session.classification == .nap {
            searchStart = overlapStart.addingTimeInterval(-3600)
            searchEnd = overlapEnd.addingTimeInterval(3600)
        } else if let window = Self.noonToNoonWindow(
            endingAtUnix: session.endUnix,
            timezoneIdentifier: session.timezoneIdentifier
        ) {
            searchStart = min(overlapStart, window.start)
            searchEnd = max(overlapEnd, window.end)
        } else {
            searchStart = overlapStart.addingTimeInterval(-6 * 3600)
            searchEnd = overlapEnd.addingTimeInterval(6 * 3600)
        }

        let sourcePred = backend.ownedSourcePredicate()
        let tagPred = HKQuery.predicateForObjects(
            withMetadataKey: Self.sourceKey,
            operatorType: .equalTo,
            value: expectedSourceTag
        )
        let windowPred = HKQuery.predicateForSamples(
            withStart: searchStart,
            end: searchEnd,
            options: []
        )
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [sourcePred, tagPred, windowPred])
        let queryResult = await backend.existingSamples(sleepType, predicate)
        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        guard let queried = queryResult else { return .queryFailed }

        let matchingOwned = queried.filter { record in
            guard record.sourceTag == expectedSourceTag else { return false }
            if record.externalUUID == externalUUID { return true }
            // Overlap can identify obsolete records, but it cannot supersede
            // a distinct identity still present in the current snapshot.
            if let otherID = record.externalUUID, activeExternalUUIDs.contains(otherID) {
                return false
            }
            return record.startDate < overlapEnd && record.endDate > overlapStart
        }
        let result = await reconcileMatchedRecords(
            matchingOwned: matchingOwned.filter { $0.externalUUID == externalUUID },
            externalUUID: externalUUID,
            incoming: samples,
            backend: backend,
            authorizationID: authorizationID
        )
        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        if result == .saved || result == .unchanged {
            let superseded = matchingOwned.filter { $0.externalUUID != nil && $0.externalUUID != externalUUID }
            if !superseded.isEmpty {
                if result == .saved {
                    guard authorizationAllowsWork(authorizationID) else { return .cancelled }
                    let refreshedResult = await backend.existingSamples(sleepType, predicate)
                    guard authorizationAllowsWork(authorizationID) else { return .cancelled }
                    guard let refreshed = refreshedResult else { return .queryFailed }
                    let own = refreshed.filter { $0.sourceTag == expectedSourceTag && $0.externalUUID == externalUUID }
                    guard unmatchedExtrasIfSubsetPresent(in: own, matching: samples) != nil else { return .saveFailed }
                }
                deferSuperseded(superseded)
            }
        }
        return result
    }

    /// Queries existing app-owned objects for `externalUUID` ONLY, aborts if the
    /// query fails, skips redundant saves on retry, and saves new samples BEFORE
    /// deleting superseded copies.
    @MainActor
    private func saveReplacingExternalID(
        of type: HKSampleType,
        externalUUID: String,
        expectedSourceTag: String,
        with samples: [HKSample],
        backend: NightlyExportBackend,
        authorizationID: UUID
    ) async -> ExportItemOutcome {
        guard !samples.isEmpty else { return .unchanged }
        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        let sourcePred = backend.ownedSourcePredicate()
        let idPred = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeyExternalUUID,
            operatorType: .equalTo,
            value: externalUUID
        )
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [sourcePred, idPred])

        let queryResult = await backend.existingSamples(type, predicate)
        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        guard let queried = queryResult else { return .queryFailed }
        let matchingOwned = queried.filter {
            $0.externalUUID == externalUUID && $0.sourceTag == expectedSourceTag
        }
        return await reconcileMatchedRecords(
            matchingOwned: matchingOwned,
            externalUUID: externalUUID,
            incoming: samples,
            backend: backend,
            authorizationID: authorizationID
        )
    }

    @MainActor
    private func reconcileMatchedRecords(
        matchingOwned: [ExportSampleRecord],
        externalUUID: String,
        incoming: [HKSample],
        backend: NightlyExportBackend,
        authorizationID: UUID
    ) async -> ExportItemOutcome {
        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        let currentExact = matchingOwned.filter { $0.externalUUID == externalUUID }
        let superseded = matchingOwned.filter { $0.externalUUID != externalUUID }

        if let leftoverDuplicates = unmatchedExtrasIfSubsetPresent(in: currentExact, matching: incoming) {
            let toDelete = superseded + leftoverDuplicates
            if toDelete.isEmpty {
                return .unchanged
            }
            guard authorizationAllowsWork(authorizationID) else { return .cancelled }
            let deleteOk = await backend.deleteRecords(toDelete)
            guard authorizationAllowsWork(authorizationID) else { return .cancelled }
            return deleteOk ? .saved : .deleteFailed
        }

        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        let savedOk = await backend.saveSamples(incoming)
        guard authorizationAllowsWork(authorizationID) else { return .cancelled }
        guard savedOk else { return .saveFailed }

        if !matchingOwned.isEmpty {
            guard authorizationAllowsWork(authorizationID) else { return .cancelled }
            let deleteOk = await backend.deleteRecords(matchingOwned)
            guard authorizationAllowsWork(authorizationID) else { return .cancelled }
            return deleteOk ? .saved : .deleteFailed
        }
        return .saved
    }

    private func unmatchedExtrasIfSubsetPresent(
        in currentExact: [ExportSampleRecord],
        matching incoming: [HKSample]
    ) -> [ExportSampleRecord]? {
        guard currentExact.count >= incoming.count else { return nil }
        var remaining = currentExact
        for sample in incoming {
            guard let idx = remaining.firstIndex(where: { recordMatchesSample($0, sample) }) else {
                return nil
            }
            remaining.remove(at: idx)
        }
        return remaining
    }

    private func recordMatchesSample(_ a: ExportSampleRecord, _ b: HKSample) -> Bool {
        if abs(a.startDate.timeIntervalSince(b.startDate)) > 1 ||
           abs(a.endDate.timeIntervalSince(b.endDate)) > 1 {
            return false
        }
        if let qb = b as? HKQuantitySample {
            let incomingVal = qb.quantity.doubleValue(for: .secondUnit(with: .milli))
            guard let existingVal = a.quantityDoubleValue,
                  abs(existingVal - incomingVal) <= 1e-6 else {
                return false
            }
        }
        if let cb = b as? HKCategorySample, a.categoryValue != cb.value {
            return false
        }
        return true
    }

    @MainActor
    private func existingSamples(of type: HKSampleType, predicate: NSPredicate, authorizationID: UUID) async -> [HKSample]? {
        guard authorizationAllowsWork(authorizationID) else { return nil }
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, objects, error in
                if error != nil {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: objects ?? [])
                }
            }
            store.execute(query)
        }
    }

    private func recordsMatch(_ existing: [ExportSampleRecord], _ incoming: [HKSample]) -> Bool {
        guard existing.count == incoming.count else { return false }
        let lhs = existing.sorted { ($0.startDate, $0.endDate) < ($1.startDate, $1.endDate) }
        let rhs = incoming.sorted { ($0.startDate, $0.endDate) < ($1.startDate, $1.endDate) }
        for (a, b) in zip(lhs, rhs) {
            if abs(a.startDate.timeIntervalSince(b.startDate)) > 1 ||
               abs(a.endDate.timeIntervalSince(b.endDate)) > 1 {
                return false
            }
            if let qb = b as? HKQuantitySample {
                let incomingVal = qb.quantity.doubleValue(for: .secondUnit(with: .milli))
                guard let existingVal = a.quantityDoubleValue,
                      abs(existingVal - incomingVal) <= 1e-6 else {
                    return false
                }
            }
            if let cb = b as? HKCategorySample, a.categoryValue != cb.value {
                return false
            }
        }
        return true
    }

    @MainActor
    private func saveSamples(_ samples: [HKSample], authorizationID: UUID) async -> Bool {
        guard authorizationAllowsWork(authorizationID) else { return false }
        return await withCheckedContinuation { continuation in
            store.save(samples) { saved, error in
                continuation.resume(returning: saved && error == nil)
            }
        }
    }

    @MainActor
    private func deleteExactObjects(_ objects: [HKObject], authorizationID: UUID) async -> Bool {
        guard authorizationAllowsWork(authorizationID) else { return false }
        return await withCheckedContinuation { continuation in
            store.delete(objects) { success, error in
                continuation.resume(returning: success && error == nil)
            }
        }
    }

}


/// Opt-in runner relay, independent of the existing band summary exporter.
@MainActor
final class RecordedRunHealthRelay: ObservableObject {
    static let shared = RecordedRunHealthRelay()
    static let enabledKey = "strap.strava.recordedRunRelay"
    @Published private(set) var status = "Not connected"
    @Published private(set) var busy = false
    private let health = HKHealthStore()
    private let defaults = UserDefaults.standard
    private let completedKey = "strap.strava.healthRelayCompleted"
    private let partialKey = "strap.strava.healthRelayPartial"

    static func activityType(_ kind: String) -> HKWorkoutActivityType? {
        let value = kind.lowercased()
        if value.contains("run") || value.contains("treadmill") { return .running }
        if value.contains("walk") { return .walking }
        if value.contains("cycl") || value.contains("bik") { return .cycling }
        return nil
    }

    private var types: Set<HKSampleType> {
        var result: Set<HKSampleType> = [HKObjectType.workoutType(), HKSeriesType.workoutRoute()]
        for id: HKQuantityTypeIdentifier in [.heartRate, .distanceWalkingRunning, .distanceCycling] {
            if let type = HKObjectType.quantityType(forIdentifier: id) { result.insert(type) }
        }
        return result
    }

    func authorize() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable(), !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            try await health.requestAuthorization(toShare: types, read: Set(types.map { $0 as HKObjectType }))
            let allowed = types.allSatisfy { health.authorizationStatus(for: $0) == .sharingAuthorized }
            status = allowed ? "Apple Health write access ready · connect WorkoutPort separately" :
                "Allow workouts, routes, heart rate and distance in Apple Health"
            return allowed
        } catch {
            status = error.localizedDescription
            return false
        }
    }

    private func workouts(_ predicate: NSPredicate) async throws -> [HKWorkout] {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: HKObjectType.workoutType(), predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: samples as? [HKWorkout] ?? []) }
            }
            health.execute(query)
        }
    }

    private func mark(_ id: String, key: String) {
        var ids = Set(defaults.stringArray(forKey: key) ?? [])
        ids.insert(id)
        defaults.set(ids.sorted(), forKey: key)
    }

    func hasCompletedOrPartialExport(sessionID: UUID) -> Bool {
        let id = "strap-recorded-\(sessionID.uuidString)"
        let completed = defaults.stringArray(forKey: completedKey) ?? []
        let partial = defaults.stringArray(forKey: partialKey) ?? []
        return completed.contains(id) || partial.contains(id)
    }

    /// The workout may already exist when its asynchronous finalization returns.
    /// A route is a separate, not-yet-issued privacy-sensitive operation.
    static func mayFinalizePendingRoute(relayEnabled: Bool, cancelled: Bool) -> Bool {
        relayEnabled && !cancelled
    }

    func export(_ session: WorkoutSession) async {
        guard defaults.bool(forKey: Self.enabledKey), !busy else { return }
        guard session.phase == .saved, let end = session.endedAt, end > session.startedAt,
              let type = Self.activityType(session.activityKind) else {
            status = "Select a saved running, walking or cycling workout."
            return
        }
        let id = "strap-recorded-\(session.id.uuidString)"
        guard !(defaults.stringArray(forKey: completedKey) ?? []).contains(id) else {
            status = "Already exported to Apple Health. Check WorkoutPort for Strava status."
            return
        }
        guard !(defaults.stringArray(forKey: partialKey) ?? []).contains(id) else {
            status = "Workout may already exist in Health with an incomplete route. Check Health or use TCX; automatic retry blocked to prevent duplicates."
            return
        }
        guard types.allSatisfy({ health.authorizationStatus(for: $0) == .sharingAuthorized }) else {
            status = "Apple Health permissions required."
            return
        }
        busy = true
        defer { busy = false }
        do {
            // Conservative conflict handling: never replace an existing workout.
            // An overlapping STRAP or watch workout may already have synced.
            let predicate = HKQuery.predicateForSamples(withStart: session.startedAt, end: end, options: [])
            let existing = try await workouts(predicate)
            guard !existing.contains(where: { $0.startDate < end && session.startedAt < $0.endDate }) else {
                status = "Overlapping Health workout exists. Skipped to prevent duplicate Strava uploads; use TCX only if not already synced."
                return
            }
            let start = session.startedAt.timeIntervalSince1970
            let finish = end.timeIntervalSince1970
            var seenRoute = Set<Double>()
            let locations = session.route.sorted { $0.unix < $1.unix }.compactMap { p -> CLLocation? in
                guard p.unix.isFinite, (start...finish).contains(p.unix),
                      p.latitude.isFinite, (-90...90).contains(p.latitude),
                      p.longitude.isFinite, (-180...180).contains(p.longitude),
                      p.accuracyMeters.isFinite, p.accuracyMeters >= 0,
                      seenRoute.insert(p.unix).inserted else { return nil }
                return CLLocation(coordinate: CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude),
                                  altitude: 0, horizontalAccuracy: p.accuracyMeters, verticalAccuracy: -1,
                                  timestamp: Date(timeIntervalSince1970: p.unix))
            }
            var routeBuilder: HKWorkoutRouteBuilder?
            if locations.count >= 2 {
                let route = HKWorkoutRouteBuilder(healthStore: health, device: .local())
                for offset in stride(from: 0, to: locations.count, by: 500) {
                    try await route.insertRouteData(Array(locations[offset..<min(offset + 500, locations.count)]))
                }
                routeBuilder = route
            }
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = type
            configuration.locationType = session.hasGPS ? .outdoor : .unknown
            let builder = HKWorkoutBuilder(healthStore: health, configuration: configuration, device: .local())
            try await builder.beginCollection(at: session.startedAt)
            try await builder.addMetadata([
                HKMetadataKeyExternalUUID: id,
                HKMetadataKeySyncIdentifier: id,
                HKMetadataKeySyncVersion: 1,
                HealthKitBridge.sourceKey: "strap-recorded",
                "com.ribhupanwar.strap.activeSeconds": session.metrics.elapsedSeconds
            ])
            var samples: [HKSample] = []
            if let hrType = HKObjectType.quantityType(forIdentifier: .heartRate) {
                var seenHR = Set<Double>()
                let unit = HKUnit.count().unitDivided(by: .minute())
                for hr in (session.exportHeartRate ?? []).sorted(by: { $0.unix < $1.unix }) where
                    hr.unix.isFinite && (start...finish).contains(hr.unix) &&
                    (35...220).contains(hr.bpm) && seenHR.insert(hr.unix).inserted {
                    let date = Date(timeIntervalSince1970: hr.unix)
                    samples.append(HKQuantitySample(type: hrType, quantity: HKQuantity(unit: unit, doubleValue: Double(hr.bpm)), start: date, end: date))
                }
            }
            let distanceID: HKQuantityTypeIdentifier = type == .cycling ? .distanceCycling : .distanceWalkingRunning
            if session.metrics.distanceMeters.isFinite, session.metrics.distanceMeters > 0,
               let distanceType = HKObjectType.quantityType(forIdentifier: distanceID) {
                samples.append(HKQuantitySample(type: distanceType,
                    quantity: HKQuantity(unit: .meter(), doubleValue: session.metrics.distanceMeters),
                    start: session.startedAt, end: end))
            }
            for offset in stride(from: 0, to: samples.count, by: 500) {
                let batch = Array(samples[offset..<min(offset + 500, samples.count)])
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    builder.add(batch) { success, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if success {
                            continuation.resume(returning: ())
                        } else {
                            continuation.resume(throwing: NSError(
                                domain: "Strap.HealthKitBridge", code: 2,
                                userInfo: [NSLocalizedDescriptionKey: "Could not add workout samples"]
                            ))
                        }
                    }
                }
            }
            let pauses = (session.exportPauses ?? []).filter {
                $0.start >= session.startedAt && $0.end <= end && $0.end > $0.start
            }.sorted { $0.start < $1.start }
            let events = pauses.flatMap { pause in
                [HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: pause.start, duration: 0), metadata: nil),
                 HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: pause.end, duration: 0), metadata: nil)]
            }
            if !events.isEmpty {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    builder.addWorkoutEvents(events) { success, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if success {
                            continuation.resume(returning: ())
                        } else {
                            continuation.resume(throwing: NSError(
                                domain: "Strap.HealthKitBridge", code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "Could not add workout pause events"]
                            ))
                        }
                    }
                }
            }
            try await builder.endCollection(at: end)
            guard defaults.bool(forKey: Self.enabledKey) else { builder.discardWorkout(); return }
            // Record attempted finalization before committing; a locked device
            // can save successfully yet return no workout. Never blindly retry.
            mark(id, key: partialKey)
            guard let workout = try await builder.finishWorkout() else {
                status = "Workout may be saved while device is locked. Check Apple Health before retrying."
                return
            }
            if let routeBuilder {
                guard Self.mayFinalizePendingRoute(
                    relayEnabled: defaults.bool(forKey: Self.enabledKey),
                    cancelled: Task.isCancelled
                ) else {
                    // Retain the attempted workout receipt. Never undo an
                    // issued workout, claim the route was saved, or auto-retry.
                    status = "Workout saved to Apple Health; GPS route not exported because the relay was turned off or export was cancelled. Check Health before retrying."
                    return
                }
                _ = try await routeBuilder.finishRoute(with: workout, metadata: nil)
            }
            mark(id, key: completedKey)
            status = "Saved to Apple Health · \(locations.count) GPS points · check WorkoutPort for Strava delivery"
        } catch {
            status = "Health export incomplete: \(error.localizedDescription). Local workout retained; check Health before retry."
        }
    }
}
