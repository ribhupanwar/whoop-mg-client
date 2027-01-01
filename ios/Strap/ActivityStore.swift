import Foundation

// MARK: - Manual activities

// ActivityKind is declared in Shared/ActivityKind.swift and compiled into all targets.

/// One set of a lift: reps at a load. The band sends no load, so this is
/// always self-reported.
struct WorkSet: Codable, Equatable, Identifiable {
    var id = UUID()
    var reps: Int
    var loadKG: Double
    /// Optional RIR-anchored RPE (1...10), where RIR = 10 - RPE.
    var rpe: Int? = nil
    /// Optional unilateral flag; when true, total reps and volume count both sides.
    var perSide: Bool? = nil

    static func repsInReserve(forRPE rpe: Int) -> Int? {
        guard (1...10).contains(rpe) else { return nil }
        return 10 - rpe
    }

    var repsInReserve: Int? {
        rpe.flatMap(Self.repsInReserve(forRPE:))
    }

    var hasValidRPE: Bool {
        guard let rpe else { return true }
        return (1...10).contains(rpe)
    }

    var effectiveReps: Int? {
        guard reps > 0 else { return nil }
        guard perSide == true else { return reps }
        let doubled = reps.multipliedReportingOverflow(by: 2)
        return doubled.overflow ? nil : doubled.partialValue
    }

    /// The set is self-reported. Invalid legacy values remain stored, but
    /// cannot become a measured zero or trap while formatting a summary.
    var volumeKG: Double? {
        guard hasValidRPE, let totalReps = effectiveReps, loadKG.isFinite, loadKG >= 0 else { return nil }
        let volume = Double(totalReps) * loadKG
        guard Int(exactly: volume.rounded()) != nil else { return nil }
        return volume
    }
}

/// One validation contract for persistence and both manual-set displays.
/// Check the aggregate as well as individual fields: otherwise individually
/// valid sets can overflow the total rep count or the rounded volume.
struct ManualSetTotals: Equatable {
    let reps: Int
    let volumeKG: Double
    let roundedVolumeKG: Int

    static func calculate(_ sets: [WorkSet]) -> ManualSetTotals? {
        var reps = 0
        var volume = 0.0
        for set in sets {
            guard let setReps = set.effectiveReps, let setVolume = set.volumeKG else { return nil }
            let sum = reps.addingReportingOverflow(setReps)
            guard !sum.overflow else { return nil }
            reps = sum.partialValue
            volume += setVolume
            guard volume.isFinite else { return nil }
        }
        guard let rounded = Int(exactly: volume.rounded()) else { return nil }
        return ManualSetTotals(reps: reps, volumeKG: volume, roundedVolumeKG: rounded)
    }

    static func parseLoad(_ input: String, decimalSeparator: String = Locale.current.decimalSeparator ?? ".") -> Double? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decimalSeparator.isEmpty,
              decimalSeparator == "." || !trimmed.contains(".") else { return nil }
        let localized = trimmed.replacingOccurrences(of: decimalSeparator, with: ".")
        // Permit local decimal keypad digits without accepting arbitrary
        // Unicode numbers (such as superscripts or fractions).
        let normalized = String(localized.map { character -> Character in
            guard character.unicodeScalars.count == 1,
                  let scalar = character.unicodeScalars.first,
                  CharacterSet.decimalDigits.contains(scalar),
                  let digit = character.wholeNumberValue, (0...9).contains(digit) else { return character }
            return Character(String(digit))
        })
        // Keep the raw text until saving; a failed numeric parse must not
        // silently retain the old load or become zero. Accept decimal forms,
        // including a pasted exponent; grouping separators are not accepted.
        guard normalized.range(of: #"^[+]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$"#,
                               options: .regularExpression) != nil,
              let load = Double(normalized), load.isFinite, load >= 0 else { return nil }
        // Reject a nonzero value that underflowed to zero.
        let mantissa = normalized.split(whereSeparator: { $0 == "e" || $0 == "E" }).first
        if load == 0, mantissa?.contains(where: { "123456789".contains($0) }) == true { return nil }
        return load
    }

    static func formatLoad(_ load: Double, decimalSeparator: String = Locale.current.decimalSeparator ?? ".") -> String {
        var text = String(load)
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text.replacingOccurrences(of: ".", with: decimalSeparator)
    }

    static func resolvingEdits(_ sets: [WorkSet], editedLoads: [UUID: String],
                               decimalSeparator: String = Locale.current.decimalSeparator ?? ".") -> [WorkSet]? {
        var resolved = sets
        for index in resolved.indices {
            guard let text = editedLoads[resolved[index].id] else { continue }
            guard let load = parseLoad(text, decimalSeparator: decimalSeparator) else { return nil }
            resolved[index].loadKG = load
        }
        guard calculate(resolved) != nil else { return nil }
        return resolved
    }

    static let invalidMessage = "Enter positive repetitions and a finite, nonnegative load. The combined total must fit in the supported numeric range."

    var summary: String { "\(reps) reps · \(roundedVolumeKG) kg" }
}

/// A self-entered session. Never mixed into strain or recovery — those stay
/// sensor-derived. Manual entries are the log, not a measurement.
struct ManualActivity: Codable, Equatable, Identifiable {
    var id = UUID()
    var dateKey: String
    var kind: ActivityKind
    var name: String
    var minutes: Int
    var sets: [WorkSet]
    var notes: String
    let mergedFrom: [ManualActivity]?

    init(
        id: UUID = UUID(),
        dateKey: String,
        kind: ActivityKind,
        name: String,
        minutes: Int,
        sets: [WorkSet] = [],
        notes: String = "",
        mergedFrom: [ManualActivity]? = nil
    ) {
        self.id = id
        self.dateKey = dateKey
        self.kind = kind
        self.name = name
        self.minutes = minutes
        self.sets = sets
        self.notes = notes
        self.mergedFrom = mergedFrom
    }

    var setTotals: ManualSetTotals? { ManualSetTotals.calculate(sets) }
    var totalReps: Int? { setTotals?.reps }
    var volumeKG: Double? { setTotals?.volumeKG }

    var summary: String {
        if kind.usesSets, !sets.isEmpty {
            guard let totals = setTotals else { return "\(sets.count) sets · totals unavailable" }
            return "\(sets.count) sets · \(totals.summary)"
        }
        return "\(minutes) min"
    }
}

// MARK: - Live sessions

/// One measured live HR session from the standard heart-rate profile.
struct LiveActivityRecord: Codable, Equatable, Identifiable {
    var id = UUID()
    var dateKey: String
    let startedUnix: Int
    let endedUnix: Int
    let meanHR: Double?
    let maxHR: Int?
    let beats: Int
    let hrv: HrvResult
    /// Seconds spent in each Karvonen zone (Z1…Z5). Empty when zones were
    /// unavailable, so the UI can say so instead of showing zeros.
    let zoneSeconds: [Int]

    var seconds: Int { max(0, endedUnix - startedUnix) }
    var minutes: Double { Double(seconds) / 60.0 }
}

enum LiveZones {
    /// Each sample stands for the gap until the next one (1–5 s). Heart rates
    /// below Z1 or above max HR count toward no zone.
    static func seconds(samples: [LiveSample], zones: [HRZone]?) -> [Int] {
        guard let zones, !zones.isEmpty else { return [] }
        var buckets = [Int](repeating: 0, count: zones.count)
        let valid = samples.filter { (25...230).contains($0.heartRate) }
        let ordered = Dictionary(valid.map { ($0.unix, $0) }, uniquingKeysWith: { _, last in last })
            .values.sorted { $0.unix < $1.unix }
        for (index, sample) in ordered.enumerated() {
            let next = index + 1 < ordered.count ? ordered[index + 1].unix : sample.unix + 1
            let gap = next - sample.unix
            let span = gap > 30 ? 1 : max(1, min(5, gap))
            let hr = Double(sample.heartRate)
            if let index = Karvonen.zoneIndex(heartRate: hr, zones: zones),
               let zoneIndex = zones.firstIndex(where: { $0.index == index }) {
                buckets[zoneIndex] += span
            }
        }
        return buckets
    }
}

// MARK: - Formatting

enum ActivityFormat {
    /// Minutes as h:mm, the same shape the dashboard uses for weekly zone time.
    static func clock(minutes: Double) -> String {
        let seconds = Int((minutes * 60).rounded())
        return String(format: "%d:%02d", seconds / 3600, (seconds % 3600) / 60)
    }

    /// Milliseconds as a whole number with an optional unit.
    static func whole(_ value: Double?, unit: String = "") -> String? {
        guard let value else { return nil }
        return String(format: "%.0f", value) + unit
    }
}


struct WhoopWorkout: Codable, Equatable, Identifiable {
    let id: String
    let sportName: String
    let startUnix: Int
    let endUnix: Int
    let strain: Double?
    let averageHeartRate: Int?
    var sportID: Int? = nil

    var activityIcon: String {
        ActivityIconRegistry.importedKind(sportID: sportID, sportName: sportName).icon
    }
}

enum WhoopWorkoutImport {
    private struct Page: Decodable {
        let records: [Record]
        let next_token: String?
    }
    private struct Record: Decodable {
        let id: String
        let sport_name: String
        let sport_id: Int?
        let start: Date
        let end: Date
        let score: Score?
    }
    private struct Score: Decodable {
        let strain: Double?
        let average_heart_rate: Int?
    }

    /// One authorized WHOOP API v2 workout page; paginate using next_token.
    static func decodePage(_ data: Data) throws -> (workouts: [WhoopWorkout], nextToken: String?) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            guard let date = fractional.date(from: value) ?? plain.date(from: value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO-8601 workout timestamp")
            }
            return date
        }
        let page = try decoder.decode(Page.self, from: data)
        let workouts = page.records.compactMap { item -> WhoopWorkout? in
            guard item.end > item.start, !item.id.isEmpty else { return nil }
            return WhoopWorkout(
                id: item.id, sportName: item.sport_name,
                startUnix: Int(item.start.timeIntervalSince1970),
                endUnix: Int(item.end.timeIntervalSince1970),
                strain: item.score?.strain,
                averageHeartRate: item.score?.average_heart_rate, sportID: item.sport_id
            )
        }
        return (workouts, page.next_token)
    }
}

// MARK: - Persistence

/// UserDefaults-backed activity log. Manual entries, measured live sessions
/// and band-detected sessions are stored separately so none can be mistaken
/// for another.
private struct DeletedDetectedActivity: Codable, Equatable {
    let startUnix: Int
    let endUnix: Int
    let deletedAtUnix: Int
}

final class ActivityStore {
    private let detectedLock = NSRecursiveLock()
    private var detectedRevision: UInt64 = 0
    private var cachedDetected: [ActivitySession]?
    private var cachedDeletions: [DeletedDetectedActivity]?
    private let defaults: UserDefaults
    private let manualRevisionDirectory: URL
    private(set) var lastManualWriteError: String?
    static var revisionArchiveDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("captures/activity-revisions", isDirectory: true)
    }
    private let manualKey = "strap.activities.v1"
    private let liveKey = "strap.live.sessions.v1"
    private let detectedKey = "strap.detected.activities.v1"
    private let deletedDetectedKey = "strap.detected.activities.deleted.v1"
    private let whoopKey = "strap.whoop.official.workouts.v1"

    init(defaults: UserDefaults = .standard, revisionDirectory: URL? = nil) {
        self.defaults = defaults
        self.manualRevisionDirectory = revisionDirectory ?? (defaults === UserDefaults.standard
            ? Self.revisionArchiveDirectory
            : FileManager.default.temporaryDirectory.appendingPathComponent("STRAP-activity-revisions-" + UUID().uuidString))
    }

    func manualActivities() -> [ManualActivity] {
        guard let data = defaults.data(forKey: manualKey),
              let saved = try? JSONDecoder().decode([ManualActivity].self, from: data) else {
            return []
        }
        return saved.sorted { $0.dateKey < $1.dateKey }
    }

    func liveActivities() -> [LiveActivityRecord] {
        guard let data = defaults.data(forKey: liveKey),
              let saved = try? JSONDecoder().decode([LiveActivityRecord].self, from: data) else {
            return []
        }
        return saved.sorted { $0.startedUnix < $1.startedUnix }
    }

    private func strictManualActivities() throws -> [ManualActivity] {
        guard let original = defaults.object(forKey: manualKey) else { return [] }
        guard let bytes = original as? Data else {
            throw PersistenceDiagnostics.Failure(message: "Original activity history could not be read; it was preserved.")
        }
        return try JSONDecoder().decode([ManualActivity].self, from: bytes)
    }

    private func archiveManualRevision(_ original: Data, directory: URL? = nil) throws {
        let destination = directory ?? manualRevisionDirectory
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let archive = destination.appendingPathComponent(PersistenceDiagnostics.digest(original) + ".json")
        if FileManager.default.fileExists(atPath: archive.path) {
            guard try Data(contentsOf: archive) == original else {
                throw PersistenceDiagnostics.Failure(message: "Activity archive conflict; original history preserved.")
            }
        } else { try original.write(to: archive, options: .atomic) }
    }

    private func persistManual(_ items: [ManualActivity]) throws {
        let bytes = try JSONEncoder().encode(items)
        if let original = defaults.data(forKey: manualKey) { try archiveManualRevision(original) }
        defaults.set(bytes, forKey: manualKey)
    }

    @discardableResult
    func save(_ activity: ManualActivity) -> Bool {
        do {
            guard activity.setTotals != nil else {
                throw PersistenceDiagnostics.Failure(message: ManualSetTotals.invalidMessage)
            }
            var items = try strictManualActivities()
            if let index = items.firstIndex(where: { $0.id == activity.id }) { items[index] = activity }
            else { items.append(activity) }
            try persistManual(items)
            lastManualWriteError = nil
            return true
        } catch { lastManualWriteError = error.localizedDescription; return false }
    }

    @discardableResult
    func restoreMissingManual(_ activity: ManualActivity) throws -> Bool {
        var items = try strictManualActivities()
        guard !items.contains(where: { $0.id == activity.id }) else { return false }
        // Restore is an explicit recovery of retained history, not a new
        // measurement. Preserve legacy invalid sets exactly; totals stay nil
        // until the owner explicitly corrects them.
        items.append(activity)
        try persistManual(items)
        return true
    }

    @discardableResult
    func mergeManual(ids: Set<UUID>, name: String) throws -> ManualActivity {
        guard ids.count >= 2, let original = defaults.data(forKey: manualKey) else {
            throw PersistenceDiagnostics.Failure(message: "Select at least two manual entries.")
        }
        let items = try JSONDecoder().decode([ManualActivity].self, from: original)
        let selected = items.filter { ids.contains($0.id) }
        guard selected.count == ids.count, let first = selected.first,
              selected.allSatisfy({ $0.dateKey == first.dateKey && $0.kind == first.kind && $0.minutes >= 0 }) else {
            throw PersistenceDiagnostics.Failure(message: "Merge only existing manual entries of the same type and date.")
        }
        var minutes = 0
        for item in selected {
            let sum = minutes.addingReportingOverflow(item.minutes)
            guard !sum.overflow else { throw PersistenceDiagnostics.Failure(message: "Combined duration is too large.") }
            minutes = sum.partialValue
        }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let merged = ManualActivity(dateKey: first.dateKey, kind: first.kind,
            name: title.isEmpty ? first.kind.label + " (merged)" : title, minutes: minutes,
            sets: selected.flatMap(\.sets), notes: selected.map { $0.name + ": " + $0.notes }.joined(separator: "\n"),
            mergedFrom: selected)
        guard merged.setTotals != nil else {
            throw PersistenceDiagnostics.Failure(message: ManualSetTotals.invalidMessage)
        }
        try archiveManualRevision(original)
        let updated = items.filter { !ids.contains($0.id) } + [merged]
        defaults.set(try JSONEncoder().encode(updated), forKey: manualKey)
        return merged
    }

    func undoManualMerge(id: UUID) throws {
        guard let original = defaults.data(forKey: manualKey) else {
            throw PersistenceDiagnostics.Failure(message: "Manual history is unavailable.")
        }
        let items = try JSONDecoder().decode([ManualActivity].self, from: original)
        guard let merged = items.first(where: { $0.id == id }),
              let retained = merged.mergedFrom, !retained.isEmpty else {
            throw PersistenceDiagnostics.Failure(message: "No retained merge originals found.")
        }
        var updated = items.filter { $0.id != id }
        for row in retained {
            if let existing = updated.first(where: { $0.id == row.id }) {
                guard existing == row else {
                    throw PersistenceDiagnostics.Failure(message: "An original entry was changed separately; undo cancelled to preserve it.")
                }
            } else { updated.append(row) }
        }
        try archiveManualRevision(original)
        defaults.set(try JSONEncoder().encode(updated), forKey: manualKey)
    }

    @discardableResult
    func deleteManual(id: UUID) -> Bool {
        do {
            let items = try strictManualActivities()
            guard items.contains(where: { $0.id == id }) else { lastManualWriteError = nil; return true }
            try persistManual(items.filter { $0.id != id })
            lastManualWriteError = nil
            return true
        } catch { lastManualWriteError = error.localizedDescription; return false }
    }

    // Never overwrite an unreadable live-session archive with an empty decoded list.
    private func readableLiveActivities() -> [LiveActivityRecord]? {
        guard let original = defaults.object(forKey: liveKey) else { return [] }
        guard let bytes = original as? Data else { return nil }
        return try? JSONDecoder().decode([LiveActivityRecord].self, from: bytes)
    }

    enum LiveSaveReceipt: Equatable {
        case persisted(UUID), unreadableArchive, encodingFailed, writeUnverified
    }

    private static let liveLock = NSLock()

    // Gate publication/export on a synchronized local write and exact readback.
    // Never hold the persistence lock while calling an observer.
    @discardableResult
    func saveLive(_ record: LiveActivityRecord, onPersisted: ((LiveActivityRecord) -> Void)? = nil) -> LiveSaveReceipt {
        let receipt = persistLive(record)
        if case .persisted = receipt { onPersisted?(record) }
        return receipt
    }

    private func persistLive(_ record: LiveActivityRecord) -> LiveSaveReceipt {
        Self.liveLock.lock()
        defer { Self.liveLock.unlock() }
        guard var items = readableLiveActivities() else { return .unreadableArchive }
        if let index = items.firstIndex(where: { $0.id == record.id }) { items[index] = record }
        else { items.append(record) }
        guard let data = try? JSONEncoder().encode(items) else { return .encodingFailed }
        defaults.set(data, forKey: liveKey)
        guard defaults.synchronize(), defaults.data(forKey: liveKey) == data else { return .writeUnverified }
        return .persisted(record.id)
    }

    func deleteLive(id: UUID) {
        Self.liveLock.lock()
        defer { Self.liveLock.unlock() }
        guard let existing = readableLiveActivities() else { return }
        let items = existing.filter { $0.id != id }
        if let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: liveKey)
        }
    }

    func whoopWorkouts() -> [WhoopWorkout] {
        guard let data = defaults.data(forKey: whoopKey),
              let saved = try? JSONDecoder().decode([WhoopWorkout].self, from: data) else {
            return []
        }
        return saved.sorted { $0.startUnix < $1.startUnix }
    }

    func mergeWhoopWorkouts(_ incoming: [WhoopWorkout]) {
        var byID = Dictionary(uniqueKeysWithValues: whoopWorkouts().map { ($0.id, $0) })
        for var item in incoming {
            item.sportID = item.sportID ?? byID[item.id]?.sportID
            byID[item.id] = item
        }
        if let data = try? JSONEncoder().encode(Array(byID.values)) {
            defaults.set(data, forKey: whoopKey)
        }
    }

    // MARK: - Band-detected sessions

    private func loadedDeletedSessionsLocked() -> [DeletedDetectedActivity] {
        if let cached = cachedDeletions { return cached }
        guard let data = defaults.data(forKey: deletedDetectedKey),
              let saved = try? JSONDecoder().decode([DeletedDetectedActivity].self, from: data) else {
            cachedDeletions = []
            return []
        }
        cachedDeletions = saved
        return saved
    }

    private func loadedDetectedSessionsLocked(deletions: [DeletedDetectedActivity]) -> [ActivitySession] {
        let saved: [ActivitySession]
        if let cached = cachedDetected {
            saved = cached
        } else if let data = defaults.data(forKey: detectedKey),
                  let loaded = try? JSONDecoder().decode([ActivitySession].self, from: data) {
            cachedDetected = loaded
            saved = loaded
        } else {
            cachedDetected = []
            saved = []
        }
        return saved.filter { session in !deletions.contains { Self.matches(session, deletion: $0) } }
            .sorted { $0.startUnix < $1.startUnix }
    }

    func detectedActivities() -> [ActivitySession] {
        detectedLock.lock()
        defer { detectedLock.unlock() }
        let deletions = loadedDeletedSessionsLocked()
        return loadedDetectedSessionsLocked(deletions: deletions)
    }

    /// Hides a deleted band session across replays whose boundaries shift slightly.
    func isDetectedDeleted(_ session: ActivitySession) -> Bool {
        detectedLock.lock()
        defer { detectedLock.unlock() }
        return loadedDeletedSessionsLocked().contains { Self.matches(session, deletion: $0) }
    }

    func deletedDetectedStartTimes() -> [Int] {
        detectedLock.lock()
        defer { detectedLock.unlock() }
        return Array(Set(loadedDeletedSessionsLocked().map(\.startUnix))).sorted()
    }

    private struct DetectedSnapshot {
        let revision: UInt64
        let activities: [ActivitySession]
        let deletions: [DeletedDetectedActivity]
    }

    private func stageDetectedLocked(_ activities: [ActivitySession], deletions: [DeletedDetectedActivity]) -> DetectedSnapshot {
        cachedDetected = activities
        cachedDeletions = deletions
        detectedRevision &+= 1
        return DetectedSnapshot(revision: detectedRevision, activities: activities, deletions: deletions)
    }

    private func isLatestDetectedSnapshot(_ snapshot: DetectedSnapshot) -> Bool {
        detectedLock.lock()
        defer { detectedLock.unlock() }
        return detectedRevision == snapshot.revision
    }

    private func persistDetected(_ snapshot: DetectedSnapshot) {
        guard let activities = try? JSONEncoder().encode(snapshot.activities),
              let deletions = try? JSONEncoder().encode(snapshot.deletions) else { return }
        let write = {
            // UserDefaults can synchronously notify observers. Run delivery on
            // main without holding a lock that a reader or another writer needs.
            guard self.isLatestDetectedSnapshot(snapshot) else { return }
            if !snapshot.deletions.isEmpty {
                self.defaults.set(deletions, forKey: self.deletedDetectedKey)
            }
            // A reentrant observer may have staged and saved a newer snapshot.
            guard self.isLatestDetectedSnapshot(snapshot) else { return }
            self.defaults.set(activities, forKey: self.detectedKey)
        }
        if Thread.isMainThread {
            write()
        } else {
            DispatchQueue.main.async(execute: write)
        }
    }

    func deleteDetected(_ session: ActivitySession, now: Date = Date()) {
        let snapshot: DetectedSnapshot? = {
            detectedLock.lock()
            defer { detectedLock.unlock() }
            // Preserve unreadable saved activity or deletion records.
            if let original = defaults.data(forKey: detectedKey),
               (try? JSONDecoder().decode([ActivitySession].self, from: original)) == nil { return nil }
            if let original = defaults.data(forKey: deletedDetectedKey),
               (try? JSONDecoder().decode([DeletedDetectedActivity].self, from: original)) == nil { return nil }

            var deletions = loadedDeletedSessionsLocked()
            if !deletions.contains(where: { Self.matches(session, deletion: $0) }) {
                deletions.append(DeletedDetectedActivity(
                    startUnix: session.startUnix, endUnix: session.endUnix,
                    deletedAtUnix: Int(now.timeIntervalSince1970)
                ))
            }
            let remaining = loadedDetectedSessionsLocked(deletions: deletions)
            return stageDetectedLocked(remaining, deletions: deletions)
        }()

        if let snapshot { persistDetected(snapshot) }
    }

    private static func matches(_ session: ActivitySession, deletion: DeletedDetectedActivity) -> Bool {
        let shared = min(session.endUnix, deletion.endUnix) - max(session.startUnix, deletion.startUnix) + 1
        let shorter = min(session.durationS, deletion.endUnix - deletion.startUnix + 1)
        return shared > 0 && shorter > 0 && Double(shared) >= Double(shorter) * 0.5
    }

    /// Keeps one row per real session. The band replays overlapping history,
    /// so a session that overlaps an already-stored one is merged rather than
    /// appended, and the longer measurement wins.
    func mergeDetected(_ sessions: [ActivitySession], now: Date = Date()) {
        guard !sessions.isEmpty else { return }
        let snapshot: DetectedSnapshot? = {
            detectedLock.lock()
            defer { detectedLock.unlock() }
            // A corrupt existing archive must not be silently replaced by the
            // latest sync batch. Preserve the original bytes for recovery.
            if let existing = defaults.data(forKey: detectedKey),
               (try? JSONDecoder().decode([ActivitySession].self, from: existing)) == nil {
                return nil
            }
            if let original = defaults.data(forKey: deletedDetectedKey),
               (try? JSONDecoder().decode([DeletedDetectedActivity].self, from: original)) == nil {
                return nil
            }
            let deletions = loadedDeletedSessionsLocked()
            var items = (loadedDetectedSessionsLocked(deletions: deletions) + sessions).filter { session in
                !deletions.contains(where: { Self.matches(session, deletion: $0) })
            }
            var changed = true
            while changed {
                changed = false
                outer: for i in items.indices {
                    for j in items.indices where j > i {
                        guard Self.overlaps(items[i], items[j]) else { continue }
                        let a = items[i], b = items[j]
                        var winner = Self.preferredMergedSession(a, b)
                        if winner.correctionID == nil {
                            winner.correctionID = a.correctionID ?? b.correctionID
                        }
                        items[i] = winner
                        items.remove(at: j)
                        changed = true
                        break outer
                    }
                }
            }
            items = items.sorted { $0.startUnix < $1.startUnix }
            return stageDetectedLocked(items, deletions: deletions)
        }()

        if let snapshot { persistDetected(snapshot) }
    }

    private static func preferredMergedSession(_ a: ActivitySession, _ b: ActivitySession) -> ActivitySession {
        let rankA = a.effectiveProvenanceRank
        let rankB = b.effectiveProvenanceRank
        if rankA != rankB {
            return rankA > rankB ? a : b
        }
        if a.durationS != b.durationS {
            return a.durationS > b.durationS ? a : b
        }
        let confA = a.confidence ?? 0.0
        let confB = b.confidence ?? 0.0
        if abs(confA - confB) > 1e-6 {
            return confA > confB ? a : b
        }
        return a.startUnix <= b.startUnix ? a : b
    }

    static func overlaps(_ a: ActivitySession, _ b: ActivitySession) -> Bool {
        let shared = min(a.endUnix, b.endUnix) - max(a.startUnix, b.startUnix) + 1
        guard shared > 0 else { return false }
        let shorter = min(a.durationS, b.durationS)
        return Double(shared) >= Double(shorter) * 0.5
    }
}
