import Foundation
import HealthKit

/// Imported HealthKit source records stay separate from band-derived RMSSD and
/// Recovery. HealthKit HRV is SDNN and must never be relabelled RMSSD.
enum AppleHealthImport {
    static let key = "strap.appleHealth.import.samples.v1"
    struct Record: Codable, Equatable, Identifiable {
        let id: UUID
        let type: String
        let sourceBundle: String
        let startUnix: Double
        let endUnix: Double
        let timezone: String?
        let values: [String: Double]
        let unit: String?
    }

    struct ImportBackend {
        var isHealthDataAvailable: () -> Bool
        var requestAuthorization: (_ types: [HKSampleType]) async throws -> Void
        var queryRecords: (_ type: HKSampleType, _ predicate: NSPredicate, _ options: HKQueryOptions, _ from: Date, _ through: Date) async throws -> [Record]
    }

    static func sampleQueryOptions() -> HKQueryOptions {
        []
    }

    /// True whenever `[startUnix, endUnix]` intersects `[from, through]`,
    /// so overnight sleep and workout intervals crossing range boundaries are included.
    static func overlapsRequestedRange(startUnix: Double, endUnix: Double, from start: Date, through end: Date) -> Bool {
        guard start < end, startUnix.isFinite, endUnix.isFinite, endUnix >= startUnix else { return false }
        let queryStart = start.timeIntervalSince1970
        let queryEnd = end.timeIntervalSince1970
        if endUnix == startUnix {
            return startUnix >= queryStart && startUnix <= queryEnd
        }
        return endUnix > queryStart && startUnix < queryEnd
    }

    static func load(defaults: UserDefaults = .standard) throws -> [Record] {
        try defaults.data(forKey: key).map { try JSONDecoder().decode([Record].self, from: $0) } ?? []
    }

    static func run(from start: Date, through end: Date, defaults: UserDefaults = .standard) async throws -> Int {
        try await run(from: start, through: end, defaults: defaults, backend: nil)
    }

    static func run(
        from start: Date,
        through end: Date,
        defaults: UserDefaults = .standard,
        backend: ImportBackend?
    ) async throws -> Int {
        guard start < end else {
            throw PersistenceDiagnostics.Failure(message: "Apple Health is unavailable or the date range is invalid.")
        }
        let quantities: [(HKQuantityTypeIdentifier, HKUnit, String)] = [
            (.heartRate, HKUnit.count().unitDivided(by: .minute()), "bpm"),
            (.restingHeartRate, HKUnit.count().unitDivided(by: .minute()), "bpm"),
            (.heartRateVariabilitySDNN, .secondUnit(with: .milli), "ms SDNN"),
            (.respiratoryRate, HKUnit.count().unitDivided(by: .minute()), "breaths/min"),
            (.oxygenSaturation, .percent(), "%"), (.stepCount, .count(), "count"),
            (.activeEnergyBurned, .kilocalorie(), "kcal")]
        let quantityTypes = quantities.compactMap { HKObjectType.quantityType(forIdentifier: $0.0) }
        guard let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            throw PersistenceDiagnostics.Failure(message: "Sleep analysis category is unavailable in HealthKit.")
        }
        let workout = HKObjectType.workoutType()
        let types: [HKSampleType] = quantityTypes + [sleep, workout]

        let resolvedBackend: ImportBackend
        if let backend {
            resolvedBackend = backend
        } else {
            let health = HKHealthStore()
            resolvedBackend = ImportBackend(
                isHealthDataAvailable: { HKHealthStore.isHealthDataAvailable() },
                requestAuthorization: { authTypes in
                    try await health.requestAuthorization(toShare: [], read: Set(authTypes.map { $0 as HKObjectType }))
                },
                queryRecords: { type, predicate, _, _, _ in
                    let samples: [HKSample] = try await withCheckedThrowingContinuation { continuation in
                        health.execute(HKSampleQuery(sampleType: type, predicate: predicate,
                            limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, rows, error in
                            if let error { continuation.resume(throwing: error) }
                            else { continuation.resume(returning: rows ?? []) }
                        })
                    }
                    return samples.compactMap { sample in
                        var values: [String: Double] = [:]
                        var unit: String?
                        if let quantity = sample as? HKQuantitySample,
                           let mapping = quantities.first(where: { $0.0.rawValue == type.identifier }) {
                            let value = quantity.quantity.doubleValue(for: mapping.1)
                            guard value.isFinite else { return nil }
                            values["value"] = value
                            unit = mapping.2
                        } else if let category = sample as? HKCategorySample {
                            // Store exact HealthKit category value without fabricating sleep stages.
                            values["categoryValue"] = Double(category.value)
                        } else if let hkWorkout = sample as? HKWorkout {
                            values["activityType"] = Double(hkWorkout.workoutActivityType.rawValue)
                            values["durationSeconds"] = hkWorkout.duration
                            if let distance = hkWorkout.totalDistance {
                                values["distanceMeters"] = distance.doubleValue(for: .meter())
                            }
                        }
                        return Record(
                            id: sample.uuid,
                            type: type.identifier,
                            sourceBundle: sample.sourceRevision.source.bundleIdentifier,
                            startUnix: sample.startDate.timeIntervalSince1970,
                            endUnix: sample.endDate.timeIntervalSince1970,
                            timezone: sample.metadata?[HKMetadataKeyTimeZone] as? String,
                            values: values,
                            unit: unit
                        )
                    }
                }
            )
        }

        guard resolvedBackend.isHealthDataAvailable() else {
            throw PersistenceDiagnostics.Failure(message: "Apple Health is unavailable or the date range is invalid.")
        }
        try Task.checkCancellation()
        try await resolvedBackend.requestAuthorization(types)
        try Task.checkCancellation()

        let options = sampleQueryOptions()
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: options)
        var imported: [Record] = []
        for type in types {
            try Task.checkCancellation()
            let batch = try await resolvedBackend.queryRecords(type, predicate, options, start, end)
            for row in batch where overlapsRequestedRange(
                startUnix: row.startUnix, endUnix: row.endUnix, from: start, through: end
            ) {
                imported.append(row)
            }
        }
        try Task.checkCancellation()
        return try mergeAndPersist(imported, defaults: defaults)
    }

    static func mergeAndPersist(_ imported: [Record], defaults: UserDefaults = .standard) throws -> Int {
        var existing = Dictionary(try load(defaults: defaults).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let before = existing.count
        for row in imported where existing[row.id] == nil {
            existing[row.id] = row
        }
        let data = try JSONEncoder().encode(existing.values.sorted {
            if $0.startUnix != $1.startUnix { return $0.startUnix < $1.startUnix }
            return $0.id.uuidString < $1.id.uuidString
        })
        defaults.set(data, forKey: key)
        return existing.count - before
    }
}
