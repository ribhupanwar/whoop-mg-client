import Foundation

/// A small, local troubleshooting receipt, not a sensor export, backup, or
/// integrity check. Only fixed diagnostic codes and scalar observations enter
/// this schema. It never reads preferences, raw captures, logs, or diary data.
enum QuickDiagnosticReport {
    static let maximumBytes = 32 * 1024

    struct BuildEvidence: Codable, Equatable, Sendable {
        enum RevisionState: String, Codable, Sendable {
            case exactEmbedded, abbreviatedEmbedded, unavailable
        }

        let revisionState: RevisionState
        let exactEmbeddedRevision: String?
        let abbreviatedRevision: String?
        let appVersion: String?
        let appBuild: String?
        let algorithmVersion: Int?

        init(embeddedRevision: String?, appVersion: String?, appBuild: String?, algorithmVersion: Int?) {
            let hex = embeddedRevision.flatMap(Self.hexRevision)
            if let hex, hex.utf8.count == 40 || hex.utf8.count == 64 {
                revisionState = .exactEmbedded
                exactEmbeddedRevision = hex
                abbreviatedRevision = nil
            } else if let hex {
                revisionState = .abbreviatedEmbedded
                exactEmbeddedRevision = nil
                abbreviatedRevision = String(hex.prefix(7))
            } else {
                revisionState = .unavailable
                exactEmbeddedRevision = nil
                abbreviatedRevision = nil
            }
            self.appVersion = QuickDiagnosticReport.numericVersion(appVersion)
            self.appBuild = QuickDiagnosticReport.numericVersion(appBuild)
            self.algorithmVersion = QuickDiagnosticReport.nonnegative(algorithmVersion)
        }

        /// Synthesized Codable decoding does not go through the constructor.
        /// Require the exact canonical technical representation at export.
        var isSanitized: Bool {
            self == Self(embeddedRevision: exactEmbeddedRevision ?? abbreviatedRevision,
                         appVersion: appVersion, appBuild: appBuild, algorithmVersion: algorithmVersion)
        }

        static func capture(bundle: Bundle = .main, algorithmVersion: Int?) -> Self {
            Self(embeddedRevision: bundle.object(forInfoDictionaryKey: "StrapBuildRevision") as? String,
                 appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                 appBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                 algorithmVersion: algorithmVersion)
        }

        private static func hexRevision(_ value: String) -> String? {
            guard (7...64).contains(value.utf8.count),
                  // Only a genuine full commit identifier is called exact.
                  value.utf8.count <= 40 || value.utf8.count == 64,
                  value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
            else { return nil }
            return value.lowercased()
        }
    }

    enum Connection: String, Codable, Sendable, CaseIterable {
        case unpaired, disconnected, scanning, connecting, discoveringServices
        case preparingNotifications, authenticating, awaitingSystemPairing
        case ready, synchronizing, reconnecting
        case bluetoothOff, permissionDenied, unavailable, bluetoothStarting, failed
    }

    enum SyncPhase: String, Codable, Sendable, CaseIterable {
        case idle, preparing, receiving, validating, saving, analyzing, awaitingSleepEvidence, complete, failed
    }

    enum PendingReason: String, Codable, Sendable, CaseIterable {
        case incompleteHistory, unsavedArchive, historyError, persistenceStalled
        case revisionPending, recoveryPending, recoveryRunning, hydrationPending
        case canonicalWorker, canonicalSnapshot, metricsRefresh, upgradeReconciliation
        case stressHydration, morningWork, foregroundIntent, clockPreflight, positiveBacklog
        case repairPending, urgentFollowUp, busyFirmware, memoryPressureRelief
    }

    enum AnalysisStage: String, Codable, Sendable { case preparing, nights, days, finishing }
    enum Preparation: String, Codable, Sendable {
        case sampleSummary, restingHR, restingHRV, sleepPeriods, sleepSessions, awakeStrain
        case steps, activities, stressWindows, stressEngine, respiration, oxygen, stressShares
        case boundaryEvidence, retainedSessions, dailyIndex, firstDay, historicalSleepRepair
        case canonicalStrainReconciliation, dailyMetricsMerge, stressCalibration, awakeStressShare
        case outsideWorkoutStressShare, stressSeries, retainedLiveRR, stressV2, stressV3Reference
        case stressV3, incrementalSummary, latestSleepReport, restDiagnostics, dailySleepReports
    }
    struct ProgressObservation: Codable, Equatable, Sendable {
        let stage: AnalysisStage
        let preparation: Preparation?
        let completed: Int?
        let total: Int?
        let reused: Int?
        let secondsSinceLastProgress: Int?
    }
    enum IncidentStage: String, Codable, Sendable {
        case notificationReadiness, rangeWrite, commandWrite, firmwareResponse, firstFrame
        case backlogWithoutRecords, emptyRecoveryWithoutRange, persistence
        case sequenceContinuity, markerVerification, burstVerification
    }
    struct Incident: Codable, Equatable, Sendable {
        // This is the last retained peer-scoped incident, not necessarily the
        // current pass and never an assertion about firmware causation.
        let stage: IncidentStage
        let secondsSinceObserved: Int?
    }
    struct SyncEvidence: Codable, Equatable, Sendable {
        let connection: Connection
        let phase: SyncPhase
        let handshakeConfirmed: Bool
        let canonicalMetricsPending: Bool
        let incompleteHistory: Bool
        let pendingReasons: [PendingReason]
        let reportedPagesBehind: Int?
        let pendingArchiveWrites: Int?
        let pendingHistoryFlushes: Int?
        let secondsSinceLastDurableCompletion: Int?
        let progress: ProgressObservation?
        let lastRetainedIncident: Incident?
    }
    struct TransferEvidence: Codable, Equatable, Sendable {
        // Current/latest local transfer only. ACKs are correlated burst
        // acknowledgements, not the number of individual samples.
        let samplesObserved: Int?
        let samplesReportedDurable: Int?
        let acknowledgedBursts: Int?
        let missingPackets: Int?
        let sequenceGaps: Int?
        let unacknowledgedTokens: Bool
        let unrecoverableMissing: Bool
    }

    enum IMUStage: String, Codable, Sendable {
        // These are positive observations of the fixed route counters,
        // not a current producer, valid sample coverage or cause of loss.
        case observed
        case dedicatedCandidateObserved = "dedicated_candidate_observed"

        init?(decodedByRoute: [String: Int]) {
            if ["type43_imu", "v21_hist"].contains(where: { decodedByRoute[$0, default: 0] > 0 }) {
                self = .observed
            } else if ["type51_raw", "type52_raw"].contains(where: { decodedByRoute[$0, default: 0] > 0 }) {
                // Dedicated layouts remain research candidates, not
                // qualified motion samples. Never infer non-transmission
                // from an unrelated data characteristic or a command ACK.
                self = .dedicatedCandidateObserved
            } else {
                return nil
            }
        }
    }
    enum RejectionReason: String, Codable, Sendable, CaseIterable {
        case revisionBufferFull = "revision_buffer_full"
        case staleBufferedHR = "type40_stale_buffered"
        case invalidV20 = "type43_v20_invalid"
        case invalidR16 = "type43_r16_invalid"
        case unknownType43 = "type43_unrecognized"
        case malformedIMU = "type43_imu_malformed"
        case invalidType51 = "type51_invalid"
        case invalidType52 = "type52_invalid"
        case invalidHR = "type40_invalid"
        case outsideDrain = "historical_outside_drain_or_data_route"
        case outsideDrainLegacy = "historical_outside_drain"
        case opticalSourceUnresolved = "optical_source_unresolved"
        case v24SourceUnresolved = "v24_source_unresolved"
        case puffinIncomplete = "puffin_incomplete_envelope"
        case statusIncomplete = "status_incomplete_envelope"
        case eventIncomplete = "event_incomplete_envelope"
        case eventDuplicateOrLate = "event_duplicate_or_late"
        case rangeUncorrelated = "history_range_uncorrelated"
        case alarmUncorrelated = "alarm_uncorrelated_response"
        case clockReset = "type40_clock_reset"
    }
    struct ReasonCount: Codable, Equatable, Sendable {
        let reason: RejectionReason
        let count: Int
    }
    struct PipelineEvidence: Codable, Equatable, Sendable {
        let notificationChunks: Int?
        let reassembledFrames: Int?
        let droppedBytes: Int?
        let badFrames: Int?
        let imuStage: IMUStage?
        let knownRejections: [ReasonCount]
        let otherRejections: Int
        let passiveWireRejectedChunks: Int?
        let passiveWireFlushFailures: Int?

        init(notificationChunks: Int?, reassembledFrames: Int?, droppedBytes: Int?, badFrames: Int?,
             imuStage: IMUStage?, rejectedByRoute: [String: Int],
             passiveWireRejectedChunks: Int?, passiveWireFlushFailures: Int?) {
            self.notificationChunks = QuickDiagnosticReport.nonnegative(notificationChunks)
            self.reassembledFrames = QuickDiagnosticReport.nonnegative(reassembledFrames)
            self.droppedBytes = QuickDiagnosticReport.nonnegative(droppedBytes)
            self.badFrames = QuickDiagnosticReport.nonnegative(badFrames)
            self.imuStage = imuStage
            self.knownRejections = RejectionReason.allCases.compactMap { reason in
                guard let count = rejectedByRoute[reason.rawValue], count > 0 else { return nil }
                return ReasonCount(reason: reason, count: count)
            }
            // Never serialize arbitrary route names, even if an upstream
            // diagnostic accidentally embeds a peer ID or foreign text.
            var other = 0
            for (key, count) in rejectedByRoute where count > 0 && RejectionReason(rawValue: key) == nil {
                let (sum, overflow) = other.addingReportingOverflow(count)
                other = overflow ? Int.max : sum
            }
            self.otherRejections = other
            self.passiveWireRejectedChunks = QuickDiagnosticReport.nonnegative(passiveWireRejectedChunks)
            self.passiveWireFlushFailures = QuickDiagnosticReport.nonnegative(passiveWireFlushFailures)
        }
    }

    enum Vital: String, Codable, Sendable, CaseIterable { case respiration, oxygen, rhr, hrv, temperature }
    enum VitalState: String, Codable, Sendable {
        case notObserved, unavailable, calibrating, candidate, withinPersonalRange, outsidePersonalRange
    }
    enum MetricsFreshness: String, Codable, Sendable { case current, recalculating }
    enum OxygenEvidence: String, Codable, Sendable {
        case hardwareDerivedCandidate, multipleEmitterConfigsUnverifiedWavelengths
        case singleEmitterConfigInsufficient, blockedNoQualifiedOpticalSignal
    }
    enum RespiratoryAgreement: String, Codable, Sendable {
        case corroborated, singleSourceV18, singleSourceOptical, discordant, unavailable
    }
    struct VitalObservation: Codable, Equatable, Sendable {
        let vital: Vital
        let state: VitalState
        let baselineDays: Int?

        // Structural output check only; without the underlying reading this
        // does not independently verify a measurement or a baseline.
        var isSanitized: Bool {
            if vital == .oxygen && baselineDays != nil { return false }
            if let baselineDays, baselineDays < 0 { return false }
            switch state {
            case .withinPersonalRange, .outsidePersonalRange:
                return vital != .oxygen && vital != .temperature && (baselineDays ?? 0) >= 7
            case .candidate: return vital == .oxygen || vital == .temperature
            case .calibrating: return vital != .oxygen && vital != .temperature
            case .notObserved, .unavailable: return true
            }
        }
    }
    struct MetricsEvidence: Codable, Equatable, Sendable {
        let freshness: MetricsFreshness
        let readings: [VitalObservation]
        let oxygenEvidence: OxygenEvidence?
        let respiratoryAgreement: RespiratoryAgreement?
    }
    enum RRReason: String, Codable, Sendable {
        case disconnected, handshakePending, charging, offWristOrPoorContact, noEligibleConsumer
        case historyOwnership, healthyRR, normalOptionalRRGap, prolongedAbsentRR
        case boundedRearmCooldown, rrUnavailableAfterBoundedRecovery
    }
    struct StressGates: Codable, Equatable, Sendable {
        let baselineAdmission: Bool
        let rrCoverage: Bool
        let motionEligibility: Bool
        let wristContact: Bool
        let historicalSync: Bool
        let cachePublished: Bool
        let staleTimestamps: Bool
        let eligibleCalibrationDays: Int?
        let modelVersion: Int?
    }
    struct StressEvidence: Codable, Equatable, Sendable {
        // Gate telemetry from the existing source-qualified V2 result.
        // No metric computation or stress-score publication is triggered.
        let storedGates: StressGates?
        let rrStreamReason: RRReason?
    }

    struct MemoryEvidence: Codable, Equatable, Sendable {
        let currentFootprintBytes: UInt64?
        let availableAppMemoryBytes: UInt64?
        let latestTransferPeakSampledFootprintBytes: UInt64?

        init(currentFootprintBytes: UInt64?, availableAppMemoryBytes: UInt64?,
             latestTransferPeakSampledFootprintBytes: UInt64?) {
            self.currentFootprintBytes = currentFootprintBytes.flatMap { $0 > 0 ? $0 : nil }
            self.availableAppMemoryBytes = availableAppMemoryBytes
            self.latestTransferPeakSampledFootprintBytes = latestTransferPeakSampledFootprintBytes.flatMap { $0 > 0 ? $0 : nil }
        }
    }

    struct BandEvidence: Codable, Equatable, Sendable {
        let firmwareVersion: String?
        let sync: SyncEvidence
        let transfer: TransferEvidence?
        let pipeline: PipelineEvidence
        let stress: StressEvidence
        let memory: MemoryEvidence
        let firmwareProvenance: FirmwareProvenanceLedger.Summary?

        init(firmwareVersion: String?, sync: SyncEvidence, transfer: TransferEvidence?,
             pipeline: PipelineEvidence, stress: StressEvidence, memory: MemoryEvidence,
             firmwareProvenance: FirmwareProvenanceLedger.Summary? = nil) {
            self.firmwareVersion = QuickDiagnosticReport.firmwareVersion(firmwareVersion)
            self.sync = sync
            self.transfer = transfer
            self.pipeline = pipeline
            self.stress = stress
            self.memory = memory
            self.firmwareProvenance = firmwareProvenance
        }
    }

    enum FilePresence: String, Codable, Sendable { case present, missing, unavailable }
    enum IntegrityCheck: String, Codable, Sendable { case notPerformed }
    struct FileObservation: Codable, Equatable, Sendable {
        let presence: FilePresence
        let bytes: Int64?
    }
    struct ArchiveEvidence: Codable, Equatable, Sendable {
        let historyDatabase: FileObservation
        let historyWAL: FileObservation
        let recoveryMarker: FileObservation
        let integrityCheck: IntegrityCheck
    }

    struct Snapshot: Codable, Equatable, Sendable {
        let sampledAt: Date
        let build: BuildEvidence
        let band: BandEvidence
        let metrics: MetricsEvidence
    }

    struct Report: Codable, Equatable, Sendable {
        let formatVersion: Int
        let purpose: String
        let snapshot: Snapshot
        let archiveObservedAt: Date
        let archive: ArchiveEvidence
        let limitations: [String]
    }

    struct Failure: LocalizedError {
        var errorDescription: String? { "Quick diagnostics could not be created. Original data is unchanged." }
    }

    static func nonnegative(_ value: Int?) -> Int? {
        value.flatMap { $0 >= 0 ? $0 : nil }
    }

    static func ageSeconds(since date: Date?, now: Date) -> Int? {
        guard let date else { return nil }
        let age = now.timeIntervalSince(date)
        guard age.isFinite, age >= 0 else { return nil }
        return Int(exactly: floor(age))
    }

    /// Firmware/app versions are technical metadata, not a band name or
    /// arbitrary string. No malformed, overlong or identifying text passes.
    static func numericVersion(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= 32,
              value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
              }) else { return nil }
        return value
    }

    static func firmwareVersion(_ value: String?) -> String? {
        guard let value = numericVersion(value) else { return nil }
        let parts = value.split(separator: ".")
        // The verified Gen5 HELLO contains three UInt8 components and a
        // UInt32 unreleased component. Arbitrary DIS display strings are
        // never passed through, even when superficially numeric.
        guard parts.count == 4, let a = UInt8(parts[0]), let b = UInt8(parts[1]),
              let c = UInt8(parts[2]), let d = UInt32(parts[3]) else { return nil }
        return "\(a).\(b).\(c).\(d)"
    }

    static func observeFile(at url: URL) -> FileObservation {
        do {
            // Stat only: never open a live SQLite database or its WAL, and
            // never read the marker payload, which can contain filenames.
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = (attributes[.size] as? NSNumber)?.int64Value, bytes >= 0 else {
                return .init(presence: .unavailable, bytes: nil)
            }
            return .init(presence: .present, bytes: bytes)
        } catch {
            let error = error as NSError
            let missing = error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
            return .init(presence: missing ? .missing : .unavailable, bytes: nil)
        }
    }

    static func observeArchive(support: URL) -> ArchiveEvidence {
        let history = support.appendingPathComponent("strap-history-v18.sqlite")
        return .init(historyDatabase: observeFile(at: history),
                     historyWAL: observeFile(at: URL(fileURLWithPath: history.path + "-wal")),
                     recoveryMarker: observeFile(at: HistoryCorruptionRecovery.markerURL(for: history)),
                     integrityCheck: .notPerformed)
    }

    static func write(snapshot: Snapshot, support: URL, cancellation: Progress? = nil,
                      destinationDirectory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        func checkCancellation() throws {
            if cancellation?.isCancelled == true { throw CancellationError() }
        }
        try checkCancellation()
        // Defensive serialization boundary. The adapters only produce one
        // observation per known code; reject malformed/oversized input before
        // encoding rather than rendering an arbitrary collection.
        let reasons = snapshot.band.sync.pendingReasons
        let rejections = snapshot.band.pipeline.knownRejections
        let vitals = snapshot.metrics.readings
        guard snapshot.sampledAt.timeIntervalSince1970.isFinite,
              Int64(exactly: floor(snapshot.sampledAt.timeIntervalSince1970)) != nil,
              snapshot.build.isSanitized,
              snapshot.band.firmwareVersion == firmwareVersion(snapshot.band.firmwareVersion),
              reasons.count <= PendingReason.allCases.count,
              Set(reasons.map(\.rawValue)).count == reasons.count,
              rejections.count <= RejectionReason.allCases.count,
              Set(rejections.map(\.reason.rawValue)).count == rejections.count,
              vitals.count <= Vital.allCases.count,
              Set(vitals.map(\.vital.rawValue)).count == vitals.count,
              vitals.allSatisfy(\.isSanitized) else { throw Failure() }
        let report = Report(formatVersion: 1, purpose: "strap-quick-diagnostics",
            snapshot: snapshot, archiveObservedAt: Date(), archive: observeArchive(support: support),
            limitations: [
                "Runtime state and counters are observations of the current or last local pass, not a cross-store transaction or proof of complete history. Firmware version may be the last cached observation.",
                "An absent retained incident or no observed errors does not prove data integrity. No SQLite integrity check, raw snapshot or restore validation was performed.",
                "Metric states describe the existing personal-range presentation, not clinical validation. Oxygen and temperature estimates are not verified measured comparisons. Unavailable memory, missing observations and unsupported measurements remain unavailable; a sampled peak is not the process lifetime maximum.",
                "IMU stage reports only observed motion routes or dedicated candidate routes. Generic notification/drop counts are not proof an IMU producer failed.",
                "No raw records, logs, device identifiers, biometric values, nutrition diary or location data are included."
            ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode(report)
        guard bytes.count <= maximumBytes else { throw Failure() }
        try checkCancellation()
        let url = destinationDirectory.appendingPathComponent("STRAP-quick-diagnostics-" + UUID().uuidString + ".json")
        guard !FileManager.default.fileExists(atPath: url.path) else { throw Failure() }
        try bytes.write(to: url, options: .atomic)
        do { try checkCancellation() }
        catch { try? FileManager.default.removeItem(at: url); throw error }
        return url
    }
}
