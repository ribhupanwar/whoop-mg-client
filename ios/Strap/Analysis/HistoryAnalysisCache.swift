import CryptoKit
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Durable work checkpoints. A fingerprint covers the exact input, settings and
/// recipe version; a completed unit is reusable across app termination/relaunch.
/// Owned exclusively by the history analysis worker, on a separate connection.
final class HistoryAnalysisCache {
    // Bump whenever a cached sleep/day calculation changes its meaning.
    static let recipe = 7

    // PR #106 changed the daily RHR statistic from minimum to median.
    // Keep staged-night checkpoints reusable while refreshing daily metrics.
    static func dailyKey(_ dateKey: String) -> String { "day-accuracy-v3:\(dateKey)" }
    static func incrementalDailyKey(_ dateKey: String) -> String { "day-incremental-v1:\(dateKey)" }

    /// Dependency-aware incremental day feature summary stored alongside `DayMetrics`.
    /// Covers continuous incremental HRV monoid (`IncrementalHrvSummary`), ENMO
    /// immobility stats, and wearing HR centered moments (`RunningMoments`) so
    /// archive hydration reuses unchanged days across relaunches.
    struct DailyIncrementalCheckpoint: Codable, Equatable {
        let dateKey: String
        let sampleCount: Int
        let firstUnix: Int?
        let lastUnix: Int?
        let sleepDependencies: [String]
        let nightlyHRV: IncrementalHrvSummary
        let enmoSampleCount: Int
        let enmoMeanG: Double?
        let immobileFraction: Double?
        let hrMoments: RunningMoments
    }

    struct Ticket: Equatable, Hashable {
        let key: String
        let fingerprint: String
    }

    /// Receipts describe the tier that actually supplied a decodable value.
    /// L1 may contain a computed value whose optional SQLite write failed.
    enum LookupOutcome: String, Sendable {
        case l1, l2, miss, failed
        case noTicket = "no_ticket"
        case unavailable
    }

    /// `persisted` means the exact checkpoint write returned successfully;
    /// it does not certify the raw archive or a canonical metrics publication.
    enum WriteOutcome: String, Sendable {
        case persisted, failed
        case noTicket = "no_ticket"
        case unavailable
        case notRequested = "not_requested"
    }

    struct TelemetrySnapshot: Equatable, Sendable {
        let l1Hits: Int
        let l2Hits: Int
        let misses: Int
        let stores: Int // encoded store attempts, not durable writes
        let persistedWrites: Int
        let failedWrites: Int
        let noTicketWrites: Int
        let noTicketReads: Int
        let failedReads: Int
        let l1EntryCount: Int
        let l1PayloadBytes: Int
        let totalHashNanoseconds: UInt64
        let fingerprintedSampleCount: UInt64
    }

    private struct MemoryEntry {
        let fingerprint: String
        let payload: Data
        var lastAccessTick: UInt64
    }

    private let database: HistoryDatabase
    private let encoder = JSONEncoder()
    private let lock = NSLock()
    private var memoryCache: [String: MemoryEntry] = [:]
    private let maxMemoryEntries: Int
    private let maxMemoryBytes: Int
    private var memoryPayloadBytes = 0
    private var memoryWarningObserver: NSObjectProtocol?
    private var accessCounter: UInt64 = 0
    private var l1Hits = 0
    private var l2Hits = 0
    private var misses = 0
    private var stores = 0
    private var persistedWrites = 0
    private var failedWrites = 0
    private var noTicketWrites = 0
    private var noTicketReads = 0
    private var failedReads = 0
    private var totalHashNanoseconds: UInt64 = 0
    private var fingerprintedSampleCount: UInt64 = 0
    private(set) var lastError: String?

    init(url: URL, maxMemoryEntries: Int = 96, maxMemoryBytes: Int = 16 * 1024 * 1024) throws {
        database = try HistoryDatabase(url: url)
        self.maxMemoryEntries = max(8, maxMemoryEntries)
        self.maxMemoryBytes = max(0, maxMemoryBytes)
        encoder.outputFormatting = [.sortedKeys]
        #if canImport(UIKit)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: nil
        ) { [weak self] _ in self?.invalidateMemoryCache() }
        #endif
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    /// Zero-allocation canonical SHA-256 fingerprint across `context` and every field
    /// of every `V18Sample` + `BandRecordHeader`. Preserves bit-exact invalidation across
    /// field edits, optional nil-vs-value changes, timezone changes, and sample order.
    func ticket<T: Encodable>(key: String, samples: [V18Sample], context: T,
                              shouldContinue: () -> Bool = { true }) -> Ticket? {
        ticket(key: key, sampleSlices: [samples[...]], context: context, shouldContinue: shouldContinue)
    }

    /// Hash ordered, disjoint slices as one logical input sequence. The byte
    /// stream and recipe remain identical to the historical contiguous-array
    /// fingerprint, so existing on-disk checkpoint rows are still usable.
    func ticket<T: Encodable>(key: String, sampleSlices: [ArraySlice<V18Sample>], context: T,
                              shouldContinue: () -> Bool = { true }) -> Ticket? {
        let startNs = DispatchTime.now().uptimeNanoseconds
        var visited = 0
        defer {
            let elapsed = DispatchTime.now().uptimeNanoseconds &- startNs
            lock.lock()
            totalHashNanoseconds &+= elapsed
            fingerprintedSampleCount &+= UInt64(visited)
            lock.unlock()
        }
        guard shouldContinue() else { return nil }
        do {
            var hasher = SHA256()
            // Version tag isolates canonical digests from older JSON-encoded fingerprints cleanly
            // without changing `Self.recipe` or triggering unnecessary app-wide sleep migrations.
            withUnsafeBytes(of: UInt8(0xC1)) { hasher.update(bufferPointer: $0) }
            let contextData = try encoder.encode(context)
            Self.hashInt(contextData.count, into: &hasher)
            hasher.update(data: contextData)
            let count = sampleSlices.reduce(0) { $0 + $1.count }
            Self.hashInt(count, into: &hasher)
            for slice in sampleSlices {
                for sample in slice {
                    if visited.isMultiple(of: 256), !shouldContinue() { return nil }
                    Self.feedCanonicalSample(sample, into: &hasher)
                    visited += 1
                }
            }
            guard shouldContinue() else { return nil }
            let digestBytes = hasher.finalize()
            let digest = Self.hexString(digestBytes)
            return Ticket(key: "recipe:\(Self.recipe):\(key)", fingerprint: "canon-v2:\(digest)")
        } catch {
            lock.lock()
            lastError = error.localizedDescription
            lock.unlock()
            return nil
        }
    }

    /// The logical key namespaces the value but is not part of its digest.
    /// Use only for a second value with exactly the same rows and context.
    func pairedTicket(from ticket: Ticket?, key: String) -> Ticket? {
        guard let ticket else { return nil }
        return Ticket(key: "recipe:\(Self.recipe):\(key)", fingerprint: ticket.fingerprint)
    }

    /// All consumers must use the same immutable, ordered input array. This is
    /// an exact computation checkpoint, not an archive/completion receipt.
    struct ExactWindowCheckpoint {
        fileprivate let detector: Ticket?
        fileprivate let verifiedBuild: Bool
    }

    enum CaptureWindowMetric: String {
        case restingHR, restingHRV, steps, respiration, oxygen
    }

    private struct CompletedWindowValue<Value: Codable>: Codable {
        let value: Value
    }

    /// Detect accidental corruption or a mixed-up value from another exact
    /// key/input. This checksum is not a signature or source authority.
    private struct SealedWindowValue: Codable {
        let payload: Data
        let integritySHA256: String
    }

    private static func captureWindowIntegrity(payload: Data, ticket: Ticket) -> String {
        var hasher = SHA256()
        hashString("capture-window-metric-integrity-v1", into: &hasher)
        hashString(ticket.key, into: &hasher)
        hashString(ticket.fingerprint, into: &hasher)
        hashInt(payload.count, into: &hasher)
        hasher.update(data: payload)
        return hexString(hasher.finalize())
    }

    private func loadSealedWindowValue<Value: Codable>(_ type: Value.Type, ticket: Ticket)
        -> CompletedWindowValue<Value>? {
        var verified: CompletedWindowValue<Value>?
        _ = loadReportingOutcome(SealedWindowValue.self, ticket: ticket, validating: { sealed in
            guard Self.captureWindowIntegrity(payload: sealed.payload, ticket: ticket) == sealed.integritySHA256,
                  let decoded = try? JSONDecoder().decode(CompletedWindowValue<Value>.self, from: sealed.payload) else {
                return false
            }
            verified = decoded
            return true
        })
        return verified
    }

    private func saveSealedWindowValue<Value: Codable>(_ value: Value, ticket: Ticket) {
        do {
            let payload = try autoreleasepool { try encoder.encode(CompletedWindowValue(value: value)) }
            let sealed = SealedWindowValue(payload: payload,
                integritySHA256: Self.captureWindowIntegrity(payload: payload, ticket: ticket))
            save(sealed, ticket: ticket)
        } catch {
            lock.lock()
            lastError = error.localizedDescription
            failedWrites += 1
            lock.unlock()
        }
    }

    /// Reuse the existing detector digest for raw-only capture metrics instead
    /// of hashing the whole archive once per phase. Keep the detector's exact
    /// previous key, context bytes and recipe (including local/debug builds).
    func exactWindowCheckpoint(samples: [V18Sample], calendar: Calendar,
                               build: SleepUpgradeReconciliation.BuildStamp = .current(),
                               shouldContinue: () -> Bool = { true }) -> ExactWindowCheckpoint {
        struct Context: Codable {
            let build: SleepUpgradeReconciliation.BuildStamp
            let onsetRecipe: Int
            let calendar: Calendar
            let operatingSystem: String
        }
        let context = Context(build: build,
                              onsetRecipe: SleepDetect.onsetRecipe, calendar: calendar,
                              operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString)
        let detector = ticket(key: "sleep-detector-exact-window-v1", samples: samples,
                              context: context, shouldContinue: shouldContinue)
        // The production IPA embeds the full source revision. Do not introduce
        // cross-install metric reuse for an unknown or shortened local build.
        let revision = build.buildRevision.utf8
        let verifiedBuild = revision.count == 40 && revision.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
        return ExactWindowCheckpoint(detector: detector, verifiedBuild: verifiedBuild)
    }

    /// Save completed independent phases even if a later phase is cancelled.
    /// Optional values (including an observed unavailable result) are wrapped so
    /// a genuine nil result is distinguishable from a cache miss. These
    /// checkpoints contain computational outputs only, never source authority,
    /// settings-dependent scores, publication or upgrade settlement state.
    func captureWindowValue<Value: Codable>(
        _ metric: CaptureWindowMetric, checkpoint: ExactWindowCheckpoint,
        shouldContinue: () -> Bool, compute: () -> Value
    ) -> Value? {
        guard shouldContinue() else { return nil }
        let metricTicket = checkpoint.verifiedBuild
            ? pairedTicket(from: checkpoint.detector, key: "capture-window-metric-v1:\(metric.rawValue)")
            : nil
        if let metricTicket,
           let saved = loadSealedWindowValue(Value.self, ticket: metricTicket) {
            return shouldContinue() ? .some(saved.value) : nil
        }
        guard shouldContinue() else { return nil }
        let value = compute()
        guard shouldContinue() else { return nil }
        if let metricTicket { saveSealedWindowValue(value, ticket: metricTicket) }
        return .some(value)
    }

    /// Exact-window detector reuse. A changed sample, ordering, calendar or
    /// app build invalidates the result. Never splice sleep boundaries from
    /// an earlier prefix: detection uses whole-window evidence.
    func sleepPeriods(samples: [V18Sample], calendar: Calendar,
                      traceSink: SleepDetect.TraceSink? = nil,
                      shouldContinue: () -> Bool = { true }) -> (periods: [SleepPeriod], reused: Bool) {
        let checkpoint = exactWindowCheckpoint(samples: samples, calendar: calendar, shouldContinue: shouldContinue)
        return sleepPeriods(samples: samples, calendar: calendar, checkpoint: checkpoint,
                            traceSink: traceSink, shouldContinue: shouldContinue)
    }

    func sleepPeriods(samples: [V18Sample], calendar: Calendar, checkpoint: ExactWindowCheckpoint,
                      traceSink: SleepDetect.TraceSink? = nil,
                      shouldContinue: () -> Bool = { true }) -> (periods: [SleepPeriod], reused: Bool) {
        let ticket = checkpoint.detector
        guard shouldContinue() else { return ([], false) }
        if let periods = load([SleepPeriod].self, ticket: ticket) {
            traceSink?(["gate": "exactWindowCheckpoint", "verdict": "reused", "periodCount": periods.count])
            return (periods, true)
        }
        let periods = SleepDetect.detect(samples, calendar: calendar, traceSink: traceSink)
        if shouldContinue() { save(periods, ticket: ticket) }
        return (periods, false)
    }

    func load<T: Decodable>(_ type: T.Type, ticket: Ticket?) -> T? {
        loadReportingOutcome(type, ticket: ticket).value
    }

    func loadReportingOutcome<T: Decodable>(_ type: T.Type, ticket: Ticket?,
                                             validating: (T) -> Bool = { _ in true })
        -> (value: T?, outcome: LookupOutcome) {
        guard let ticket else {
            lock.lock()
            noTicketReads += 1
            lock.unlock()
            return (nil, .noTicket)
        }
        lock.lock()
        if var cached = memoryCache[ticket.key], cached.fingerprint == ticket.fingerprint {
            accessCounter &+= 1
            cached.lastAccessTick = accessCounter
            memoryCache[ticket.key] = cached
            let payload = cached.payload
            lock.unlock()
            if let decoded = try? JSONDecoder().decode(type, from: payload), validating(decoded) {
                lock.lock()
                l1Hits += 1
                lock.unlock()
                PerformanceProfiler.recordCacheLookup(l1Hit: true, l2Hit: false)
                return (decoded, .l1)
            }
        } else {
            lock.unlock()
        }

        do {
            if let data = try database.cachedPayload(key: ticket.key, fingerprint: ticket.fingerprint),
               let diskValue = try? autoreleasepool(invoking: { try JSONDecoder().decode(type, from: data) }),
               validating(diskValue) {
                // The original bytes are already the validated checkpoint. Do
                // not serialize the decoded object again to populate L1.
                storeMemory(key: ticket.key, fingerprint: ticket.fingerprint, data: data, countStore: false)
                lock.lock()
                l2Hits += 1
                lock.unlock()
                PerformanceProfiler.recordCacheLookup(l1Hit: false, l2Hit: true)
                return (diskValue, .l2)
            }
            lock.lock()
            misses += 1
            lock.unlock()
            PerformanceProfiler.recordCacheLookup(l1Hit: false, l2Hit: false)
            return (nil, .miss)
        } catch {
            lock.lock()
            lastError = error.localizedDescription
            misses += 1
            failedReads += 1
            lock.unlock()
            PerformanceProfiler.recordCacheLookup(l1Hit: false, l2Hit: false)
            return (nil, .failed)
        }
    }

    @discardableResult
    func save<T: Encodable>(_ value: T, ticket: Ticket?) -> WriteOutcome {
        guard let ticket else {
            lock.lock()
            noTicketWrites += 1
            lock.unlock()
            return .noTicket
        }
        do {
            // Sorted keys match the existing SQLite encoder. Encode once,
            // share the immutable Data with L1, and bind it directly for L2.
            let encoded = try autoreleasepool { try encoder.encode(value) }
            storeMemory(key: ticket.key, fingerprint: ticket.fingerprint, data: encoded, countStore: true)
            try database.cacheEncoded(encoded, key: ticket.key, fingerprint: ticket.fingerprint)
            lock.lock()
            persistedWrites += 1
            lock.unlock()
            return .persisted
        } catch {
            lock.lock()
            lastError = error.localizedDescription
            failedWrites += 1
            lock.unlock()
            return .failed
        }
    }

    func invalidateMemoryCache(forKey key: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let key {
            removeMemoryEntry(key)
        } else {
            memoryCache.removeAll(keepingCapacity: false)
            memoryPayloadBytes = 0
        }
    }

    func telemetrySnapshot() -> TelemetrySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return TelemetrySnapshot(
            l1Hits: l1Hits,
            l2Hits: l2Hits,
            misses: misses,
            stores: stores,
            persistedWrites: persistedWrites,
            failedWrites: failedWrites,
            noTicketWrites: noTicketWrites,
            noTicketReads: noTicketReads,
            failedReads: failedReads,
            l1EntryCount: memoryCache.count,
            l1PayloadBytes: memoryPayloadBytes,
            totalHashNanoseconds: totalHashNanoseconds,
            fingerprintedSampleCount: fingerprintedSampleCount
        )
    }

    func night(samples: [V18Sample], period: SleepPeriod, correctedTimes: [Int]?,
               timezoneIdentifier: String? = TimeZone.current.identifier) -> (SleepSession, Bool) {
        struct Context: Codable {
            let algorithm: Int
            let sourceStart: Int
            let sourceEnd: Int
            let resumptionWake: Int?
            let times: [Int]?
            let timezoneIdentifier: String?
            let timezoneProvenanceRecipe: Int
        }
        let times = SleepCorrectionStore.validated(correctedTimes)
        let start = times?.first ?? period.startUnix
        let end = times?.last ?? (period.endUnix + 1)
        let rows = samples.filter { start <= $0.unix && $0.unix < end }
        let context = Context(algorithm: SleepSession.algorithmVersion,
                              sourceStart: period.startUnix, sourceEnd: period.endUnix,
                              resumptionWake: period.resumptionWakeUnix, times: times,
                              timezoneIdentifier: timezoneIdentifier, timezoneProvenanceRecipe: 1)
        let ticket = ticket(key: "night:\(period.startUnix)", samples: rows, context: context)
        if let saved = load(SleepSession.self, ticket: ticket) { return (saved, true) }
        let startMs = DispatchTime.now().uptimeNanoseconds
        let fresh = SleepSession.make(samples: rows, period: period, correctedTimes: times, timezoneIdentifier: timezoneIdentifier)
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds &- startMs) / 1_000_000.0
        PerformanceProfiler.recordAnalysisDurationMs(elapsedMs)
        save(fresh, ticket: ticket)
        return (fresh, false)
    }

    private func storeMemory(key: String, fingerprint: String, data: Data, countStore: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if countStore { stores += 1 }
        // Replace stale entries even when the new payload cannot be cached.
        // L1 contains derived, reconstructible bytes only; the SQLite save is
        // still performed by the caller for every value.
        removeMemoryEntry(key)
        guard maxMemoryBytes > 0, data.count <= maxMemoryBytes else { return }
        // Evict before insertion; subtraction avoids an overflowing sum.
        while memoryCache.count >= maxMemoryEntries || memoryPayloadBytes > maxMemoryBytes - data.count {
            guard let oldest = memoryCache.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick })?.key else { return }
            removeMemoryEntry(oldest)
        }
        accessCounter &+= 1
        memoryCache[key] = MemoryEntry(fingerprint: fingerprint, payload: data, lastAccessTick: accessCounter)
        memoryPayloadBytes += data.count
    }

    /// Caller holds lock. Budget accounts for retained encoded payload bytes,
    /// not Foundation/Dictionary overhead or the active decoder's transient work.
    private func removeMemoryEntry(_ key: String) {
        if let removed = memoryCache.removeValue(forKey: key) {
            memoryPayloadBytes -= removed.payload.count
        }
    }

    // MARK: - Canonical binary SHA-256 encoder (zero heap allocation per sample)

    private static func feedCanonicalSample(_ sample: V18Sample, into hasher: inout SHA256) {
        // Header fields
        hashInt(sample.header.version, into: &hasher)
        hashInt(sample.header.flags, into: &hasher)
        hashUInt32(sample.header.recordIndex, into: &hasher)
        hashUInt32(sample.header.unix, into: &hasher)
        hashInt(sample.header.subsecQ15, into: &hasher)

        // Core biometric fields
        hashInt(sample.heartRate, into: &hasher)
        hashInt(sample.rrIntervalsMS.count, into: &hasher)
        for rr in sample.rrIntervalsMS { hashInt(rr, into: &hasher) }

        hashOptionalDouble(sample.dynamicAccelG, into: &hasher)
        hashOptionalDouble(sample.gravityXG, into: &hasher)
        hashOptionalDouble(sample.gravityYG, into: &hasher)
        hashOptionalDouble(sample.gravityZG, into: &hasher)
        hashOptionalInt(sample.stepCounter, into: &hasher)
        hashOptionalInt(sample.stepCadence, into: &hasher)
        hashOptionalInt(sample.activityClass, into: &hasher)
        hashOptionalDouble(sample.skinTempC, into: &hasher)
        hashOptionalDouble(sample.tempAux1C, into: &hasher)
        hashOptionalDouble(sample.tempAux2C, into: &hasher)
        hashOptionalInt(sample.sleepStateByte, into: &hasher)
        hashOptionalInt(sample.sleepState, into: &hasher)
        hashOptionalInt(sample.cardiacFlags, into: &hasher)
        hashOptionalInt(sample.hrQualityFlags, into: &hasher)
        hashOptionalInt(sample.spo2CandidateRaw, into: &hasher)
        hashOptionalInt(sample.spo2CandidatePct, into: &hasher)
        hashString(sample.spo2CandidateKind.rawValue, into: &hasher)
        hashOptionalDouble(sample.signalQualityLogVariance, into: &hasher)
        hashOptionalInt(sample.psnrB, into: &hasher)
        hashOptionalInt(sample.psnrA, into: &hasher)
        hashBool(sample.rrPaddingValid, into: &hasher)
        hashOptionalInt(sample.nativeRespRateRPM, into: &hasher)
        hashOptionalInt(sample.heartRateAlt, into: &hasher)
        hashOptionalInt(sample.statusWord, into: &hasher)
        hashOptionalInt(sample.statusWord1, into: &hasher)
        hashOptionalInt(sample.statusWord2, into: &hasher)
        hashOptionalInt(sample.rrDeclaredCount, into: &hasher)
        hashOptionalInt(sample.rrInvalidSlotMask, into: &hasher)
        if let aux = sample.auxiliaryDiagnostics {
            hashBool(true, into: &hasher)
            for offset in V18AuxiliaryDiagnostics.offsets {
                hashOptionalInt(aux.rawByte(at: offset), into: &hasher)
            }
        } else {
            hashBool(false, into: &hasher)
        }
    }

    @inline(__always)
    private static func hashUInt32(_ value: UInt32, into hasher: inout SHA256) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { hasher.update(bufferPointer: $0) }
    }

    @inline(__always)
    private static func hashInt(_ value: Int, into hasher: inout SHA256) {
        var le = Int64(value).littleEndian
        withUnsafeBytes(of: &le) { hasher.update(bufferPointer: $0) }
    }

    @inline(__always)
    private static func hashBool(_ value: Bool, into hasher: inout SHA256) {
        var byte: UInt8 = value ? 1 : 0
        withUnsafeBytes(of: &byte) { hasher.update(bufferPointer: $0) }
    }

    @inline(__always)
    private static func hashOptionalInt(_ value: Int?, into hasher: inout SHA256) {
        if let value {
            hashBool(true, into: &hasher)
            hashInt(value, into: &hasher)
        } else {
            hashBool(false, into: &hasher)
        }
    }

    @inline(__always)
    private static func hashOptionalDouble(_ value: Double?, into hasher: inout SHA256) {
        if let value {
            hashBool(true, into: &hasher)
            // Normalize -0.0 to +0.0 and NaN payloads cleanly for deterministic hashing.
            let canonicalBits: UInt64 = value.isNaN
                ? Double.nan.bitPattern
                : (value == 0 ? 0.0.bitPattern : value.bitPattern)
            var le = canonicalBits.littleEndian
            withUnsafeBytes(of: &le) { hasher.update(bufferPointer: $0) }
        } else {
            hashBool(false, into: &hasher)
        }
    }

    @inline(__always)
    private static func hashString(_ value: String, into hasher: inout SHA256) {
        let utf8 = Array(value.utf8)
        hashInt(utf8.count, into: &hasher)
        utf8.withUnsafeBytes { hasher.update(bufferPointer: $0) }
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    private static func hexString(_ digest: SHA256.Digest) -> String {
        var bytes = [UInt8](repeating: 0, count: 64)
        var i = 0
        for b in digest {
            bytes[i] = hexDigits[Int(b >> 4)]
            bytes[i + 1] = hexDigits[Int(b & 0x0F)]
            i += 2
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
