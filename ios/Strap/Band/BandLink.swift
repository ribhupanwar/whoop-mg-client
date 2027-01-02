import Combine
import CoreBluetooth
import Foundation
#if canImport(UIKit)
import UIKit
#endif
import WidgetKit

enum BandStatus: Equatable {
    case unpaired
    case idle
    case poweredOff
    case unauthorized
    case unsupported
    case scanning
    case deviceFound(String)
    case connecting(String)
    case authenticating
    case connected(String)
    case streaming(bpm: Int)
    case draining
    case ready
    case disconnected(String)
    case reconnecting(attempt: Int)
    case failed(String)

    var title: String {
        switch self {
        case .unpaired: return "No band paired — tap Pair a Device"
        case .idle: return "Not connected"
        case .poweredOff: return "Bluetooth is off"
        case .unauthorized: return "Bluetooth permission denied"
        case .unsupported: return "Bluetooth LE unsupported"
        case .scanning: return "Searching for your WHOOP band…"
        case .deviceFound(let name): return "Found \(name)"
        case .connecting(let name): return "Connecting to \(name)…"
        case .authenticating: return "Pairing — accept the Bluetooth prompt"
        case .connected(let name): return "Connected to \(name)"
        case .streaming(let bpm): return "Streaming live (\(bpm) BPM)"
        case .draining: return "Reading stored history…"
        case .ready: return "Connected"
        case .disconnected(let message): return "Disconnected (\(message))"
        case .reconnecting(let attempt): return "Reconnecting (attempt \(attempt))…"
        case .failed(let message): return message
        }
    }

    var isConnected: Bool {
        switch self {
        case .authenticating, .connected, .streaming, .draining, .ready: return true
        default: return false
        }
    }

    var isReady: Bool {
        switch self {
        case .ready, .connected, .streaming: return true
        default: return false
        }
    }
}

struct BandHelloExchange {
    let sequence: UInt8
    var writeCompleted = false
    private(set) var responseReceived = false
    private(set) var lastNonSuccessResult: UInt8?
    private(set) var helloInfo: Gen5HelloInfo?

    init(sequence: UInt8) { self.sequence = sequence }

    var isConfirmed: Bool { writeCompleted && responseReceived }

    mutating func receive(_ frame: [UInt8]) {
        guard frame.count >= 5,
              frame[0] == BandPacket.commandResponse || frame[0] == BandPacket.puffinCommandResponse,
              frame[2] == BandCommand.clientHello.rawValue,
              frame[3] == sequence else { return }
        guard frame[4] == 1 else {
            lastNonSuccessResult = frame[4]
            return
        }
        responseReceived = true
        if let info = Gen5HelloInfo.decodeFromCommandResponse(frame) {
            helloInfo = info
        }
    }
}

/// Connection-local battery evidence. Vendor readings are preferred when fresh;
/// standard GATT is an explicitly identified fallback, not proof of calibration.
/// The 15-minute freshness window is provisional pending paired hardware testing.
struct BandBatteryEvidence {
    enum Source: String, Codable, Equatable, CaseIterable {
        case hello, statusPacket, standardGATT
    }
    struct Reading: Equatable {
        let percent: Int
        let observedAt: Date
        let source: Source
    }
    static let maxAge: TimeInterval = 15 * 60
    private var readings: [Source: Reading] = [:]

    mutating func record(_ percent: Double, source: Source, at now: Date) {
        guard percent.isFinite, (0...100).contains(percent) else { return }
        if let previous = readings[source], previous.observedAt > now { return }
        readings[source] = Reading(percent: Int(round(percent)), observedAt: now, source: source)
    }

    func best(at now: Date, authenticated: Bool) -> Reading? {
        guard authenticated else { return nil }
        let fresh = readings.values.filter {
            let age = now.timeIntervalSince($0.observedAt)
            return age >= 0 && age <= Self.maxAge
        }
        return fresh.filter { $0.source != .standardGATT }.max {
            if $0.observedAt == $1.observedAt { return $0.source == .hello && $1.source == .statusPacket }
            return $0.observedAt < $1.observedAt
        } ?? fresh.first { $0.source == .standardGATT }
    }

    func disagreement(at now: Date, authenticated: Bool) -> Bool {
        guard let vendor = best(at: now, authenticated: authenticated),
              vendor.source != .standardGATT, let standard = readings[.standardGATT] else { return false }
        let age = now.timeIntervalSince(standard.observedAt)
        return age >= 0 && age <= Self.maxAge && abs(vendor.percent - standard.percent) >= 5
    }
}

/// Absolute offsets survive eviction; trim only the contiguous durable prefix.
/// Bounds limit this stage, not the total process memory footprint.
struct HistoryDrainBuffer<Element> {
    let capacity: Int
    private(set) var base = 0
    private var head = 0
    private var elements: [Element] = []
    init(capacity: Int = 32_768) { self.capacity = max(1, capacity) }
    var count: Int { base + (elements.count - head) }
    var retainedCount: Int { elements.count - head }
    mutating func append(_ element: Element) -> Bool {
        guard retainedCount < capacity else { return false }
        elements.append(element)
        return true
    }
    func suffix(from absoluteOffset: Int) -> [Element] {
        let dropCount = max(0, absoluteOffset - base) + head
        guard dropCount < elements.count else { return [] }
        return Array(elements[dropCount...])
    }
    @discardableResult
    mutating func evictDurablePrefix(through absoluteOffset: Int) -> Bool {
        guard absoluteOffset >= base, absoluteOffset <= count else { return false }
        let removed = absoluteOffset - base
        guard removed > 0 else { return true }
        head += removed
        base = absoluteOffset
        if head >= elements.count {
            elements.removeAll(keepingCapacity: false)
            head = 0
        } else if head >= 512 && head * 2 >= elements.count {
            // Amortize O(1) prefix evictions by compacting only once at least half is evicted.
            elements.removeFirst(head)
            head = 0
        }
        return true
    }
}

private final class HistoryAnalysisCancellation {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

// Internal visibility allows @testable regression coverage of the real snapshot schema.
struct SavedBandMetrics: Codable {
    let days: [DayMetrics]
    let summary: CaptureSummary?
    let sleepAnalysis: SleepAnalysis?
    let estimatedSleepPerformance: Double?

    /// A manual End Sleep receipt is written before the asynchronous metrics
    /// snapshot. Restore it before exposing a potentially older summary to UI.
    static func restoringManualWake(in summary: CaptureSummary?, defaults: UserDefaults) -> CaptureSummary? {
        guard var restored = summary, restored.latestSleepWakePending,
              let session = restored.latestSleepSession,
              session.matchesManualWake(
                  sessionID: defaults.string(forKey: "strap.manuallyEndedSleepSessionID"),
                  confirmedAtUnix: defaults.object(forKey: "strap.manuallyEndedSleepAtUnix") as? Int
              ) else { return summary }
        restored.confirmedWakeSessionID = session.lifecycleID
        return restored
    }
}

struct DrainStats: Equatable {
    var frames = 0
    var samples = 0
    var acks = 0
}

/// One live heart-rate reading. Standard 0x2A37 or Type-40, not the proprietary history.
struct LiveSample: Codable, Equatable, Identifiable {
    let unix: Int
    let heartRate: Int
    let rrIntervalsMS: [Int]
    let rrDeclaredCount: Int?
    let rrInvalidSlotMask: Int?

    init(
        unix: Int,
        heartRate: Int,
        rrIntervalsMS: [Int],
        rrDeclaredCount: Int? = nil,
        rrInvalidSlotMask: Int? = nil
    ) {
        self.unix = unix
        self.heartRate = heartRate
        self.rrIntervalsMS = rrIntervalsMS
        self.rrDeclaredCount = rrDeclaredCount
        self.rrInvalidSlotMask = rrInvalidSlotMask
    }

    var id: Int { unix }

    /// Preserve invalid RR slots as `0` discontinuity sentinels so RMSSD cannot
    /// treat non-adjacent valid beats (`[800, 0, 820]`) as successive intervals.
    var rrWithInvalidBoundaries: [Int] {
        guard let declared = rrDeclaredCount,
              (0..<(Int.bitWidth - 1)).contains(declared),
              let mask = rrInvalidSlotMask, mask >= 0, mask < (1 << declared),
              declared - mask.nonzeroBitCount == rrIntervalsMS.count else {
            return rrIntervalsMS
        }
        var result: [Int] = []
        var acceptedIndex = 0
        for slot in 0..<declared {
            if mask & (1 << slot) != 0 {
                result.append(0)
            } else {
                result.append(rrIntervalsMS[acceptedIndex])
                acceptedIndex += 1
            }
        }
        return result
    }
}

/// A decoded small preference or an immutable oversized preference snapshot.
/// The latter streams its rows, preserving deterministic migration identities.
enum LegacyLiveRRInput {
    static let diagnosticLimit = 3600
    static let eagerDecodeByteLimit = 1024 * 1024

    case samples([LiveSample])
    case encoded(Data)

    init(preferences: Data?) {
        guard let preferences else { self = .samples([]); return }
        if preferences.count <= Self.eagerDecodeByteLimit,
           let rows = try? JSONDecoder().decode([LiveSample].self, from: preferences) {
            self = .samples(rows)
        } else {
            self = .encoded(preferences)
        }
    }

    func forEach(_ consume: (LiveSample) throws -> Void) throws {
        switch self {
        case .samples(let rows):
            try rows.forEach(consume)
        case .encoded(let data):
            let decoder = JSONDecoder()
            try LegacyJSONObjectArray.read(data) { row in
                try autoreleasepool {
                    try consume(decoder.decode(LiveSample.self, from: row))
                }
            }
        }
    }

    func diagnosticTail() throws -> [LiveSample] {
        if case .samples(let rows) = self {
            return Array(rows.suffix(Self.diagnosticLimit))
        }
        // Fixed-size ring: preserve input order, including retransmissions.
        var tail: [LiveSample] = []
        tail.reserveCapacity(Self.diagnosticLimit)
        var next = 0
        try forEach { row in
            if tail.count < Self.diagnosticLimit {
                tail.append(row)
            } else {
                tail[next] = row
                next = (next + 1) % Self.diagnosticLimit
            }
        }
        guard next != 0 else { return tail }
        var ordered = Array(tail[next...])
        ordered.append(contentsOf: tail[..<next])
        return ordered
    }
}

struct LiveSessionSummary: Codable, Equatable {
    let startedUnix: Int
    let endedUnix: Int
    let seconds: Int
    let meanHR: Double?
    let maxHeartRate: Int?
    let beats: Int
    let hrv: HrvResult
}

/// Central admission policy for optional, memory-heavy history work. Current
/// day scoring and durable acquisition are never subject to research admission.
enum HistoryResearchAdmission {
    static func allowsOptional(foregroundOrForegroundOnly: Bool, drainActive: Bool,
                               pressureActive: Bool, canonicalActive: Bool,
                               morningActive: Bool, recoveryActive: Bool,
                               savingActive: Bool) -> Bool {
        foregroundOrForegroundOnly && !drainActive && !pressureActive &&
            !canonicalActive && !morningActive && !recoveryActive && !savingActive
    }

    static func mayStartOptionalLane(allowed: Bool, hydrationRunning: Bool,
                                     reportRunning: Bool, backfillRunning: Bool) -> Bool {
        allowed && !hydrationRunning && !reportRunning && !backfillRunning
    }

    static func deferCanonical(morningActive: Bool, pressureActive: Bool) -> Bool {
        morningActive || pressureActive
    }
}

/// The band link: scan, bond, drain stored history, and stream live HR.
///
/// Sequence observed on real hardware: subscribe first, write CLIENT_HELLO
/// (0x91) with response to trigger the just-works bond, then GET_DATA_RANGE
/// and SEND_HISTORICAL_DATA with empty bodies. Every HISTORY_END token is
/// echoed back with HISTORICAL_DATA_RESULT. Commands are spaced ~120 ms.
/// BLE is one-central: turn the phone's own Bluetooth pairing to the band off.
final class BandLink: NSObject, ObservableObject {
    private let preferencesWriter = BackgroundPreferencesWriter()
    private var lastLiveRRSaveAt = Date.distantPast

    static let commandSpacing: TimeInterval = 0.12
    static let drainIdleSeconds: TimeInterval = 30
    static let drainEmptySeconds: TimeInterval = 25
    static let drainMaxSeconds: TimeInterval = 3600

    @Published private(set) var status: BandStatus = .idle
    @Published private(set) var deviceSetupPhase: BandDeviceSetupPhase?
    @Published private(set) var pairingFailure: String?
    @Published private(set) var bandName: String?
    @Published private(set) var firmwareRevision: String?
    @Published private(set) var hardwareRevision: String?
    @Published private(set) var serialNumber: String?
    @Published private(set) var modelNumber: String?
    @Published private(set) var isBroadcastingHR: Bool = false
    @Published private(set) var wristState: WristContactState = .unknown
    @Published private(set) var isWearing: Bool = false
    @Published private(set) var isCharging: Bool = false
    @Published private(set) var chargingObservedAt: Date?
    /// nil means no charging evidence on this link; keep legacy Bool for producer guards.
    var observedChargingState: Bool? { chargingObservedAt == nil ? nil : isCharging }
    // Connection-local pack attachment evidence, independent of charging current.
    @Published private(set) var batteryPackAttached: Bool?
    @Published private(set) var isBonded: Bool = false
    @Published private(set) var lastDoubleTapAt: Date?
    @Published private(set) var lastWristStateChangeAt: Date?
    @Published private(set) var lastCommandResponse: BandCommandResult?
    @Published private(set) var commandFailureCount: Int = 0
    @Published private(set) var nativeSensorSnapshot: NativeSensorSnapshot?
    @Published private(set) var nativeDeepTelemetry = NativeDeepTelemetry()
    @Published private(set) var liveWorkoutSteps: LiveWorkoutStepReading?
    private var liveWorkoutStepAccumulator = LiveWorkoutStepAccumulator()
    private var liveWorkoutStepSession: UUID?
    private var finalizedWorkoutStepSession: UUID?
    private var finalizedWorkoutStepsBySession: [UUID: LiveWorkoutStepReading] = [:]
    private var workoutIMURequested = false
    private var workoutIMULastSent: (sequence: UInt8, enabled: Bool)?
    private var workoutIMURejectedState: Bool?
    private var workoutIMURetryAfter: Date?
    private var workoutStepRecordingRequested = false
    private var imuProducerActive = false
    private var rawIMUStartLastSentSeq: UInt8?
    private var rawIMUStopLastSentSeq: UInt8?
    private var lastHardwareEventTimestamps: [UInt16: (generation: UInt64, deviceID: String?, unix: UInt32, subsec: UInt16, contactEpoch: UInt64)] = [:]
    private var liveContactFence = ExplicitOffEventFence()
    // Preferred/cached identity and a non-quarantined clock are not proof of a live peer.
    private var authenticatedContactScope: ExplicitOffEventFence.Scope? {
        guard hrBondConfirmed, pendingPairID == nil,
              let peer = peripheral, peer.state == .connected,
              peer.identifier.uuidString == preferredBandID,
              historyClock.permitsHistory(on: peer.identifier) else { return nil }
        return .init(peer: peer.identifier, generation: connectionGeneration,
                     clockRevision: historyClock.revision)
    }
    // Contact ordering uses the real authenticated scope in release.
    // The DEBUG-only fixture has no peripheral and cannot send real BLE.
    private var contactOrderingScope: ExplicitOffEventFence.Scope? {
        #if DEBUG
        if peripheral == nil, let scope = contactClockFixtureScope, hrBondConfirmed { return scope }
        #endif
        return authenticatedContactScope
    }
    private var contactOrderingUptime: TimeInterval {
        #if DEBUG
        if peripheral == nil, let uptime = contactClockFixtureUptime { return uptime }
        #endif
        return ProcessInfo.processInfo.systemUptime
    }
    #if DEBUG
    private var contactClockFixtureScope: ExplicitOffEventFence.Scope?
    private var contactClockFixtureUptime: TimeInterval?
    #endif
    @Published private(set) var bandDataLocked: Bool? = nil
    @Published private(set) var rawIMUCaptureFeatureEnabled: Bool = false
    @Published private(set) var rawIMUCaptureActive: Bool = false
    @Published private(set) var rawIMUCaptureLabel: String = "rest"
    @Published private(set) var rawIMUCaptureStatus: String?
    @Published private(set) var lastRawCapturePath: String?
    private var rawCaptureWriter: CaptureWriter?
    private var rawCaptureSource: String?
    private let passiveLiveWireCapture = PassiveLiveWireCapture()
    private var rawCaptureDeadline: DispatchWorkItem?
    private var rawPipelineSessionCounter = 1
    private var backgroundObserver: NSObjectProtocol?
    private var memoryWarningObserver: NSObjectProtocol?
    private var memoryPressureRelief: DispatchWorkItem?
    private var deepReportRunning = false
    private var deepReportCancellation: HistoryAnalysisCancellation?
    private var deepReportPending = false

    private var allowsHistoryResearch: Bool {
        HistoryResearchAdmission.allowsOptional(
            foregroundOrForegroundOnly: historyForegroundActive || !backgroundSyncEnabled,
            drainActive: drainStartedAt != nil, pressureActive: memoryPressureRelief != nil,
            canonicalActive: isAnalyzingHistory || canonicalWorkerLease.isActive, morningActive: morningPassRunning,
            recoveryActive: historyRecoveryRunning || canonicalProjectionProbeInFlight, savingActive: isSavingHistory)
    }

    private var optionalHistoryLaneAvailable: Bool {
        HistoryResearchAdmission.mayStartOptionalLane(allowed: allowsHistoryResearch,
            hydrationRunning: revisionHydrationInFlight, reportRunning: deepReportRunning,
            backfillRunning: historicalBackfillRunning)
    }

    private func updateHistoryResearchAvailability() {
        archiveWriter.setOpticalMaintenancePaused(!allowsHistoryResearch)
        guard allowsHistoryResearch else {
            cancelHistoricalBackfill()
            cancelDeepReport()
            revisionHydrationCancellation?.cancel()
            return
        }
        guard optionalHistoryLaneAvailable else {
            if memoryPressureRelief != nil {
                clearRetainedDeepBuffersIfIdle(maxTailFrames: 128)
            }
            return
        }
        // Hydration owns the inputs to deep reports. Do not load a second
        // snapshot while a report still holds the previous raw arrays.
        if revisionHydrationPending {
            hydrateRevisionEvidenceSnapshot(force: true)
        }
        guard optionalHistoryLaneAvailable else { return }
        if deepReportPending, let deviceID = activeRevisionDeviceID {
            let frames = retainedDeepFramesDeviceID == deviceID ? retainedDeepFrames : []
            refreshRetainedDeepEvidenceReports(expectedDeviceID: deviceID, deepFrames: frames)
        }
        guard optionalHistoryLaneAvailable else { return }
        scheduleHistoricalBackfillIfIdle()
    }

    private func cancelDeepReport() {
        if let deepReportCancellation {
            deepReportPending = true
            deepReportCancellation.cancel()
        }
    }

    private var withholdsExtendedHydration: Bool {
        memoryPressureRelief != nil && upgradeReconciliationPending && upgradeWithholdsStaleScores
    }

    private func handleHistoryMemoryPressure() {
        // Bounded pre-eviction facts only. A matching generation or completion
        // date is not an archive-content receipt; never use these diagnostics
        // to bypass hydration, settlement, cancellation or scoring.
        let pressureBefore = "hydrationPending=\(historyNeedsHydration) metricsPending=\(metricsRefreshPending) " +
            "stampCurrent=\(upgradeCanonicalPublicationCurrent) acceptedGenerationMatches=\(canonicalSleepGeneration > 0 && acceptedMetricRevision == canonicalSleepGeneration) " +
            "completionDatesMatch=\(lastHistorySyncAt != nil && lastHistorySyncAt == lastPublishedHistorySyncAt) " +
            "workerActive=\(canonicalWorkerLease.isActive) snapshotPending=\(canonicalSnapshotRequest != nil) " +
            "upgradePending=\(upgradeReconciliationPending) withholdArmed=\(upgradeWithholdsStaleScores) " +
            "localWorkPending=\(upgradeSettlementLocalWorkPending) unsaved=\(hasUnsavedArchiveRecords) incomplete=\(hasIncompleteHistory)"
        var evictedExtendedWindow = false
        cancelHistoricalBackfill()
        archiveWriter.discardExtendedHydration()
        if let first = retainedHistoricalSamples.first, let last = retainedHistoricalSamples.last,
           Double(last.unix) - Double(first.unix) > Double(SleepUpgradeReconciliation.steadyHydrationWindowSeconds) {
            // SQLite and the saved metrics remain authoritative. Release the
            // hydrated upgrade window and resume its analysis after relief.
            evictedExtendedWindow = true
            historyNeedsHydration = true
            metricsRefreshPending = true
            cancelCanonicalHistoryAnalysis(.memoryPressure)
            retainedHistoricalSamples.removeAll(keepingCapacity: false)
        }
        // These are reconstructible, source-scoped SQLite snapshots, not
        // acquisition buffers. Preserve the last published scoring results.
        if isAnalyzingHistory {
            metricsRefreshPending = true
            cancelCanonicalHistoryAnalysis(.memoryPressure)
        }
        if activeRevisionDeviceID != nil {
            revisionHydrationPending = true
            revisionHydratedDeviceID = nil
        }
        let releasedDeepFrames = retainedDeepFrames.count
        let releasedIMUSummaries = retainedIMUSummaries.count
        retainedDeepFrames.removeAll(keepingCapacity: false)
        retainedDeepFramesDeviceID = nil
        retainedIMUSummaries.removeAll(keepingCapacity: false)
        retainedIMUSummariesDeviceID = nil
        featureProviderSnapshot = nil
        BLEDiagnosticLog.shared.log("memoryPressure releasedDeepFrames=\(releasedDeepFrames) releasedIMUSummaries=\(releasedIMUSummaries) " +
            "before[\(pressureBefore)] evictedExtendedWindow=\(evictedExtendedWindow) " +
            "afterHydrationPending=\(historyNeedsHydration) afterMetricsPending=\(metricsRefreshPending)")
        // Only optional pass diagnostics are evicted. Keep uncommitted samples and raw captures.
        drainDiagnosticsTruncated = drainDiagnosticsTruncated || !drainDiagnosticSamples.isEmpty
        drainDiagnosticSamples.removeAll(keepingCapacity: false)
        memoryPressureRelief?.cancel()
        let relief = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.memoryPressureRelief = nil
            // Report the actual existing relief decision, not an additional
            // hydration or claim that the next request will be admitted.
            let nextWindow = self.upgradeReconciliationPending && self.upgradeWithholdsStaleScores ? "upgrade" : "steady"
            BLEDiagnosticLog.shared.log("memoryPressure relief requestMetrics=\(self.metricsRefreshPending) hydrationPending=\(self.historyNeedsHydration) windowPolicy=\(nextWindow)")
            if self.metricsRefreshPending { self.recalculateRetainedMetrics() }
            self.updateHistoryResearchAvailability()
        }
        memoryPressureRelief = relief
        updateHistoryResearchAvailability()
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: relief)
    }
    private var thermalWarningObserver: NSObjectProtocol?
    private var powerStateObserver: NSObjectProtocol?
    @Published private(set) var liveIMUTelemetry: NativeDeepTelemetry.Motion?
    @Published private(set) var liveIMURhythm = IMURhythmWindow()
    private var liveR20PulseVerifier = V20MultiChannelPulseEvidence()
    @Published private(set) var dedicatedIMURaw: DedicatedIMURawRecord?
    @Published private(set) var gen5R10Candidate: Gen5R10RawCandidate?
    @Published private(set) var oxygenWindowEvidence: OxygenWindowEvidence?
    @Published private(set) var opticalRRComparison: OpticalRRRespirationComparison?
    @Published private(set) var nativeIMUClassifierReport: NativeIMUClassifierEvidence.Report?
    @Published private(set) var opticalRRFusion: OpticalRRFusionEvidence?
    @Published private(set) var completedOpticalBursts: [V26RespiratoryEvidence.Candidate] = []
    @Published private(set) var completedV20OpticalBursts: [V20OpticalRespiratoryEvidence.Candidate] = []
    @Published private(set) var featureProviderSnapshot: PhysiologicalFeatureProvider.Snapshot?
    @Published private(set) var multimodalSleepReport: SleepStager.MultimodalFeatureReport?
    @Published private(set) var respiratoryEvidenceSummary: RespiratoryEvidenceSummary?
    @Published private(set) var oxygenPipelineAssessment: OxygenPipelineAssessment?
    @Published private(set) var activityMotionReport: ActivityMotionIntelligence.Report?
    @Published private(set) var continuousActivityReport: PhysiologicalFeatureProvider.Snapshot.ContinuousActivityAndGymReport?
    @Published private(set) var persistedContinuousWorkouts: [ContinuousActivityIntelligence.ContinuousSession] = []
    @Published private(set) var persistedShadowGymSets: [GymExerciseIntelligence.ExerciseSetSegment] = []
    @Published private(set) var hasMoreContinuousWorkouts: Bool = false
    struct AssessmentIdentity: Equatable {
        let deviceID: String?
        let archiveRevision: Int
    }

    @Published private(set) var recoveryIncomplete: Bool = false
    @Published private(set) var lastRecoveryAudit: HistoricalArchiveWriter.RecoveryAuditReport?
    @Published private(set) var assessmentIdentity = AssessmentIdentity(deviceID: nil, archiveRevision: 0)
    private var archiveRevisionCounter = 0
    private var oxygenWindowEvidenceSessionID: String?
    private var oxygenWindowEvidenceArchiveRevision: Int?

    private func syncAssessmentIdentity() {
        let next = AssessmentIdentity(deviceID: activeRevisionDeviceID, archiveRevision: archiveRevisionCounter)
        if assessmentIdentity != next {
            assessmentIdentity = next
        }
    }
    private var retainedDeepFrames: [[UInt8]] = []
    private var retainedDeepFramesDeviceID: String?
    private var retainedIMUSummaries: [PhysiologicalFeatureProvider.V21SecondSummary] = []
    private var retainedIMUSummariesDeviceID: String?
    private var pendingIMUClassifierEvidence = NativeIMUClassifierEvidence()
    private var completedIMUClassifierEvidence = NativeIMUClassifierEvidence()
    private struct PendingRevisionEntry {
        let id: UUID
        let source: String
        let frame: [UInt8]
        var handoffSequence: UInt64?
        var persistenceFailed = false
    }

    private struct RevisionHandoff {
        let upToSequence: UInt64
        let batches: [HistoricalArchiveWriter.RevisionBatch]
        var hasBatches: Bool { !batches.isEmpty }
    }

    private var pendingNativeDeepTelemetry = NativeDeepTelemetry()
    private var pendingRevisionEntries: [PendingRevisionEntry] = []
    private var liveRevisionFlushWork: DispatchWorkItem?
    private var lastLiveRevisionHydrationAt: Date?
    private var historicalBackfillPending = true
    private var historicalBackfillRunning = false
    private var historicalBackfillCancellation: HistoryAnalysisCancellation?
    private var historicalBackfillWork: DispatchWorkItem?
    private var revisionHandoffSequence: UInt64 = 0
    private var revisionPersistenceFailed: Bool {
        pendingRevisionEntries.contains { $0.persistenceFailed }
    }
    private var revisionHydrationGeneration = 0
    private var revisionHydrationInFlight = false
    private var revisionHydrationCancellation: HistoryAnalysisCancellation?
    private var revisionHydrationPending = false
    private var revisionHydratedDeviceID: String?
    private var opticalBurstLedger = OpticalBurstReconciliationLedger()
    private static let maxPendingRevisionEntries = 4096
    private static let liveRevisionFlushInterval: TimeInterval = 5.0
    private static let liveRevisionFlushThreshold = 64
    private static let liveRevisionHydrationMinInterval: TimeInterval = 10.0
    private let customCaptureDirectory: URL?
    private let customArchiveURL: URL?
    @Published private(set) var durableRevisionFrameCounts: [Int: Int] = [:]

    private var activeRevisionDeviceID: String? {
        if let peerID = peripheral?.identifier.uuidString, !peerID.isEmpty {
            if pendingPairID != nil && !hrBondConfirmed { return nil }
            if let preferred = preferredBandID, !preferred.isEmpty, preferred != peerID {
                return hrBondConfirmed ? peerID : nil
            }
            return peerID
        }
        guard let preferred = preferredBandID, !preferred.isEmpty else { return nil }
        return preferred
    }

    private func queuePendingRevisionFrame(_ frame: [UInt8], source: String) {
        guard !source.isEmpty else { return }
        if pendingRevisionEntries.count >= Self.maxPendingRevisionEntries {
            if drainStartedAt != nil {
                stopHistoryAtCapacity("pending revision buffer budget")
                pendingPipelineDiagnostics.recordRejected("revision_buffer_full")
                return
            }
            let unqueued = pendingRevisionEntries.filter { $0.handoffSequence == nil }.count
            if unqueued > 0 {
                flushLivePendingRevisionsNow(forceHydrate: false)
            }
            // Buffer is genuinely saturated (including in-flight entries); reject explicitly rather than silent drop.
            pendingPipelineDiagnostics.recordRejected("revision_buffer_full")
            return
        }
        pendingRevisionEntries.append(PendingRevisionEntry(
            id: UUID(),
            source: source,
            frame: frame,
            handoffSequence: nil
        ))
        if drainStartedAt == nil {
            let unqueued = pendingRevisionEntries.reduce(into: 0) { count, entry in
                if entry.handoffSequence == nil { count += 1 }
            }
            scheduleLiveRevisionFlushIfNeeded(
                delay: Self.liveRevisionFlushInterval,
                immediate: unqueued >= Self.liveRevisionFlushThreshold
            )
        }
    }

    private func scheduleLiveRevisionFlushIfNeeded(
        delay: TimeInterval = BandLink.liveRevisionFlushInterval,
        immediate: Bool = false
    ) {
        guard drainStartedAt == nil else { return }
        if immediate {
            liveRevisionFlushWork?.cancel()
            liveRevisionFlushWork = nil
            flushLivePendingRevisionsNow(forceHydrate: false)
            return
        }
        guard liveRevisionFlushWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.liveRevisionFlushWork = nil
            guard self.drainStartedAt == nil else { return }
            self.flushLivePendingRevisionsNow(forceHydrate: false)
        }
        liveRevisionFlushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, delay), execute: work)
    }

    private func flushLivePendingRevisionsNow(forceHydrate: Bool = false, completion: (() -> Void)? = nil) {
        liveRevisionFlushWork?.cancel()
        liveRevisionFlushWork = nil
        let revisionHandoff = snapshotPendingRevisionBatchesForArchiveEnqueue()
        guard revisionHandoff.hasBatches else {
            completion?()
            return
        }
        // Live 0x2B flushes serialize on archiveWriter.queue without mutating
        // `isSavingHistory` so they never stall BLE stream watchdogs or sleep/recovery metrics.
        archiveWriter.persistRecordsReportingProgress(
            [],
            revisionBatches: revisionHandoff.batches
        ) { [weak self] result in
            guard let self else {
                completion?()
                return
            }
            switch result {
            case .success:
                self.completeRevisionHandoff(revisionHandoff, succeeded: true)
                self.hasUnsavedArchiveRecords = self.revisionPersistenceFailed
                let now = Date()
                let shouldHydrate = forceHydrate
                    || (self.lastLiveRevisionHydrationAt.map {
                        now.timeIntervalSince($0) >= Self.liveRevisionHydrationMinInterval
                    } ?? true)
                if shouldHydrate {
                    self.lastLiveRevisionHydrationAt = now
                    self.hydrateRevisionEvidenceSnapshot(force: true)
                }
            case .failure(let error):
                self.completeRevisionHandoff(revisionHandoff, succeeded: false)
                self.hasUnsavedArchiveRecords = true
                self.syncBlockedRecoveryAudit(error)
                self.historySyncError = "Live sensor revision persistence failed; buffered frames retained: " + error.localizedDescription
            }
            completion?()
        }
    }

    private func snapshotPendingRevisionBatchesForArchiveEnqueue() -> RevisionHandoff {
        var nextSeq = revisionHandoffSequence
        var grouped: [String: [[UInt8]]] = [:]
        var order: [String] = []
        var stampedAny = false
        for idx in pendingRevisionEntries.indices where pendingRevisionEntries[idx].handoffSequence == nil {
            if !stampedAny {
                nextSeq &+= 1
                revisionHandoffSequence = nextSeq
                stampedAny = true
            }
            pendingRevisionEntries[idx].handoffSequence = nextSeq
            let source = pendingRevisionEntries[idx].source
            if grouped[source] == nil {
                order.append(source)
            }
            grouped[source, default: []].append(pendingRevisionEntries[idx].frame)
        }
        let batches = order.compactMap { source in
            grouped[source].map { HistoricalArchiveWriter.RevisionBatch(source: source, frames: $0) }
        }
        return RevisionHandoff(upToSequence: nextSeq, batches: batches)
    }

    private func completeRevisionHandoff(_ handoff: RevisionHandoff, succeeded: Bool) {
        // Only the exact submitted batch can be retired. An empty or later
        // successful transaction does not prove an earlier failed batch durable.
        guard handoff.hasBatches else { return }
        if succeeded {
            pendingRevisionEntries.removeAll { $0.handoffSequence == handoff.upToSequence }
        } else {
            // Keep source-tagged payloads and make them eligible for retry.
            // Preserve the failure flag until this entry actually commits.
            for index in pendingRevisionEntries.indices
                where pendingRevisionEntries[index].handoffSequence == handoff.upToSequence {
                pendingRevisionEntries[index].handoffSequence = nil
                pendingRevisionEntries[index].persistenceFailed = true
            }
        }
    }

    private func resetPublishedRevisionTelemetry(incrementGeneration: Bool = true) {
        if incrementGeneration {
            revisionHydrationGeneration += 1
        }
        revisionHydrationInFlight = false
        revisionHydrationCancellation?.cancel()
        revisionHydrationCancellation = nil
        revisionHydrationPending = false
        revisionHydratedDeviceID = nil
        durableRevisionFrameCounts = [:]
        completedOpticalBursts = []
        completedV20OpticalBursts = []
        opticalBurstLedger.reset()
        oxygenWindowEvidence = nil
        oxygenWindowEvidenceSessionID = nil
        oxygenWindowEvidenceArchiveRevision = nil
        completedIMUClassifierEvidence = NativeIMUClassifierEvidence()
        pendingIMUClassifierEvidence = NativeIMUClassifierEvidence()
        nativeDeepTelemetry = NativeDeepTelemetry()
        pendingNativeDeepTelemetry = NativeDeepTelemetry()
        passiveECG = nil
        pendingNativeRoutes = RemainingNativeRoutes()
        remainingNativeRoutes = pendingNativeRoutes
        nativeIMUClassifierReport = nil
        opticalRRFusion = nil
        opticalRRComparison = nil
        featureProviderSnapshot = nil
        multimodalSleepReport = nil
        respiratoryEvidenceSummary = nil
        oxygenPipelineAssessment = nil
        activityMotionReport = nil
        continuousActivityReport = nil
        persistedContinuousWorkouts = []
        retainedDeepFrames = []
        retainedDeepFramesDeviceID = nil
        retainedIMUSummaries = []
        retainedIMUSummariesDeviceID = nil
        syncAssessmentIdentity()
    }
    private var lastStatusPacket: WhoopStatusPacket?
    private var lastStatusObservedAt: Date?
    @Published private(set) var gen5HelloInfo: Gen5HelloInfo?
    @Published private(set) var lastClockDriftObservation: ClockDriftObservation?
    @Published private(set) var lastPuffinPackEvent: PuffinPackEvent?
    @Published private(set) var batteryVoltageMV: Int?
    @Published private(set) var batteryPackPercent: Double?
    @Published private(set) var batteryPackSerial: String?
    @Published private(set) var conditionPagesBehind: Int?
    @Published private(set) var conditionWristStateRaw: UInt8?
    private var lastConditionBacklogSyncAt: Date?
    @Published private(set) var ingestQuarantined: Bool = false
    @Published private(set) var fallbackDatingActive = false
    private var clockDriftDetector = ClockDriftDetector()
    private var dataRangeCrcGate = DataRangeCrcGate()
    private var dataRangeFallbackDater = DataRangeFallbackDater()
    private var ingestQuarantineLedger = IngestQuarantineLedger()
    private var backgroundSyncCompletion: ((Bool) -> Bool)?
    private var backgroundSyncSession: BackgroundSyncExecutionSession?
    private var hasActiveBackgroundSyncBudget: Bool {
        // The callback may already be stale while expiration waits on main.
        // A nil session is reserved for the explicit synthetic test seam.
        backgroundSyncCompletion != nil && (backgroundSyncSession?.isActive ?? true)
    }
    private var backgroundSyncEnabled = false
    private var wristOffDebounceTask: Task<Void, Never>?
    private let sensorLeaseRegistry = LiveSensorLeaseRegistry()
    private var foregroundLeaseToken: SensorConsumerLeaseToken?
    private var workoutLeaseTokens: [UUID: SensorConsumerLeaseToken] = [:]
    private var watchRelayLeaseToken: SensorConsumerLeaseToken?
    private var stressMonitorLeaseToken: SensorConsumerLeaseToken?
    private var rawIMUCaptureLeaseToken: SensorConsumerLeaseToken?
    private var postConnectProbeToken: SensorConsumerLeaseToken?
    private var liveSessionLeaseToken: SensorConsumerLeaseToken?
    private var lastRealtimeHRCommandedState: Bool?
    // Startup isolation is a bounded scheduling precaution, not a claim
    // that foreground commands caused the firmware's silent offload.
    private var preparingHistoryAfterHello = false
    private var deferredStartupRealtimeHR = false
    private var deferredPostConnectAlarm = false
    private static let startupControlHoldSeconds: TimeInterval = 35

    private var historyStartupControlsHeld: Bool {
        if preparingHistoryAfterHello || clockPreflightPendingHistoryStart { return true }
        guard let started = drainStartedAt, historicalRecordFrames == 0,
              !historyCompletionReceived, historyAbortReason == nil else { return false }
        return Date().timeIntervalSince(started) < Self.startupControlHoldSeconds
    }

    private func resumeDeferredHistoryStartupControls() {
        guard !historyStartupControlsHeld, hrBondConfirmed,
              simulatedCommandChannelForTesting || peripheral?.state == .connected else { return }
        if deferredStartupRealtimeHR {
            deferredStartupRealtimeHR = false
            syncSensorStreamPlan(reason: "history_startup_released")
        }
        if deferredPostConnectAlarm {
            syncWakeAlarm(force: true, automatic: true)
        }
    }
    private var simulatedCommandChannelForTesting = false
    private var hasDirtyLiveRRUserDefaults = false
    private(set) var liveRRArchiveWriteCountForTesting = 0
    @Published private(set) var activeSensorStreamPlan: SensorStreamPlan = .idle
    @Published private(set) var currentPowerBudget: StrapPowerBudgetPolicy = .evaluate(
        isForeground: true,
        isLowPowerModeEnabled: false,
        thermalState: .nominal,
        batteryLevel: nil,
        isCharging: false,
        hasCriticalSensorLease: false
    )
    // Explicit firmware contact evidence is stronger than an HR-only packet.
    private var explicitOffBody = false
    // Candidate acquisition grace period, not a firmware-derived constant.
    private static let hrStabilizationWindowSeconds: TimeInterval = 15
    private(set) var hrStabilizationUntil: Date?

    func startHRStabilization(now: Date = Date()) {
        hrStabilizationUntil = now.addingTimeInterval(Self.hrStabilizationWindowSeconds)
    }

    @discardableResult
    func acquireSensorLease(_ kind: SensorConsumerLeaseKind,
                            reason: String,
                            ttlSeconds: TimeInterval? = nil,
                            now: Date = Date()) -> SensorConsumerLeaseToken {
        let token = sensorLeaseRegistry.acquireLease(kind, reason: reason, ttlSeconds: ttlSeconds, now: now)
        syncSensorStreamPlan(now: now, reason: "acquire_\(kind.rawValue)")
        return token
    }

    func releaseSensorLease(_ token: SensorConsumerLeaseToken, now: Date = Date()) {
        _ = sensorLeaseRegistry.releaseLease(token, now: now)
        syncSensorStreamPlan(now: now, reason: "release_\(token.kind.rawValue)")
    }

    func currentSensorStreamPlan(now: Date = Date()) -> SensorStreamPlan {
        let plan = sensorLeaseRegistry.currentPlan(now: now)
        if activeSensorStreamPlan != plan { activeSensorStreamPlan = plan }
        return plan
    }

    @discardableResult
    func refreshPowerBudgetPolicy(
        isLowPowerModeEnabled: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
        now: Date = Date()
    ) -> StrapPowerBudgetPolicy {
        let level: Float? = batteryPercent.map { Float($0) / 100.0 }
        let policy = sensorLeaseRegistry.evaluatePowerBudget(
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            thermalState: thermalState,
            batteryLevel: level,
            isCharging: isCharging,
            now: now
        )
        if currentPowerBudget != policy { currentPowerBudget = policy }
        return policy
    }

    @discardableResult
    func handlePowerOrThermalConstraintChange(
        reason: String,
        isLowPowerModeEnabled: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
        now: Date = Date()
    ) -> StrapPowerBudgetPolicy {
        let wasDeferred = currentPowerBudget.deferNonUrgentHistoryPolling
        let policy = refreshPowerBudgetPolicy(
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            thermalState: thermalState,
            now: now
        )
        BLEDiagnosticLog.shared.log("\(reason) tier=\(policy.tier.rawValue) wasDeferred=\(wasDeferred) deferring=\(policy.deferNonUrgentHistoryPolling) drainActive=\(drainStartedAt != nil) pendingFlushes=\(pendingHistoryFlushes)")
        if wasDeferred && !policy.deferNonUrgentHistoryPolling {
            refreshAutomaticHistoryIfDue()
        }
        return policy
    }

    func setWorkoutLiveSessionActive(_ active: Bool, sessionID: UUID, now: Date = Date()) {
        if active {
            if workoutLeaseTokens[sessionID] == nil {
                rrConsumerActivatedAt = rrConsumerActivatedAt ?? now
                workoutLeaseTokens[sessionID] = acquireSensorLease(
                    .activeWorkout,
                    reason: "workout_\(sessionID.uuidString)",
                    now: now
                )
            }
        } else if let token = workoutLeaseTokens.removeValue(forKey: sessionID) {
            releaseSensorLease(token, now: now)
            if !hasActiveEligibleRRConsumer(now: now) {
                rrConsumerActivatedAt = nil
                rrRearmAttempts = 0
            }
        }
    }

    func setWatchWorkoutRelayActive(_ active: Bool, reason: String = "watch_workout", now: Date = Date()) {
        if active {
            if watchRelayLeaseToken == nil {
                watchRelayLeaseToken = acquireSensorLease(.watchRelay, reason: reason, now: now)
            }
        } else if let token = watchRelayLeaseToken {
            watchRelayLeaseToken = nil
            releaseSensorLease(token, now: now)
        }
    }

    func setLiveStressMonitorActive(_ active: Bool, now: Date = Date()) {
        if active {
            if stressMonitorLeaseToken == nil {
                rrConsumerActivatedAt = rrConsumerActivatedAt ?? now
                stressMonitorLeaseToken = acquireSensorLease(.liveStressMonitor, reason: "stress_view", now: now)
            }
        } else if let token = stressMonitorLeaseToken {
            stressMonitorLeaseToken = nil
            releaseSensorLease(token, now: now)
            if !hasActiveEligibleRRConsumer(now: now) {
                rrConsumerActivatedAt = nil
                rrRearmAttempts = 0
            }
        }
        _ = evaluateRRStreamHealth(now: now, generation: connectionGeneration)
    }

    private func syncSensorStreamPlan(now: Date = Date(), reason: String) {
        guard firmwareBLELease == nil else { return }
        let plan = sensorLeaseRegistry.currentPlan(now: now)
        if activeSensorStreamPlan != plan {
            activeSensorStreamPlan = plan
        }
        _ = refreshPowerBudgetPolicy(now: now)
        reconcileRealtimeHeartRateStream(reason: reason, plan: plan)
    }

    /// Reconcile volatile vendor realtime HR streaming (`0x03 [0x01/0x00]`) and standard
    /// GATT broadcast against active consumer leases rather than background history syncs.
    private func reconcileRealtimeHeartRateStream(reason: String, plan: SensorStreamPlan? = nil) {
        let currentPlan = plan ?? currentSensorStreamPlan()
        let desired = currentPlan.enableRealtimeHRStream || isLiveSession || isBroadcastingHR
        let critical = isLiveSession || isBroadcastingHR ||
            currentPlan.activeConsumerKinds.contains(where: { $0.isCriticalUserSession })
        // Do not start a new opportunistic producer while negotiating history.
        // Explicit live sessions and turning a producer OFF remain immediate.
        if desired, !critical, historyStartupControlsHeld,
           lastRealtimeHRCommandedState != true {
            deferredStartupRealtimeHR = true
            return
        }
        deferredStartupRealtimeHR = false
        if desired {
            ensureHeartRateStream()
        }
        let channelReady = simulatedCommandChannelForTesting || (commandCharacteristic != nil && peripheral?.state == .connected)
        guard hrBondConfirmed, channelReady else {
            return
        }
        if desired {
            guard lastRealtimeHRCommandedState != true else { return }
            lastRealtimeHRCommandedState = true
            BLEDiagnosticLog.shared.log("realtimeHR -> ON (\(reason)) consumers=\(currentPlan.activeConsumerKinds.map(\.rawValue).sorted().joined(separator: ","))")
            enqueue(BandCommand.realtimeHROn.rawValue, body: [0x01])
        } else if lastRealtimeHRCommandedState == true {
            lastRealtimeHRCommandedState = false
            BLEDiagnosticLog.shared.log("realtimeHR -> OFF (\(reason)) no active consumer lease")
            enqueue(BandCommand.realtimeHROn.rawValue, body: [0x00])
        }
    }
    var acceptsUnconfirmedWearHR: Bool { !explicitOffBody }
    static let wristOffDebounceInterval: TimeInterval = 45.0
    @Published private(set) var isRebooting = false
    @Published private(set) var rebootMessage: String?
    private var rebootExpectedDisconnect = false
    @Published private(set) var lastHistoryRecordCount = 0
    @Published private(set) var lastHistorySyncAt: Date?
    @Published private(set) var batteryPercent: Int?
    @Published private(set) var batteryObservedAt: Date?
    @Published private(set) var batterySource: BandBatteryEvidence.Source?
    @Published private(set) var lastBandBatteryReading: LastBandBatteryReading?
    private var batteryEvidence = BandBatteryEvidence()
    private var lastBatteryConflictAt: Date?
    @Published private(set) var firmwareChangeNotice: String?
    private let firmwareProvenanceStore = FirmwareProvenanceStore()
    private var firmwareProvenanceSessionID = UUID().uuidString
    @Published private(set) var liveHeartRate: Int?
    @Published private(set) var recentLiveHR: [LiveSample] = []
    @Published private(set) var liveDayStrain: Double?
    @Published private(set) var liveDayRawStrain: Double = 0.0
    private var liveDayStrainKey: String = ""
    var liveDayStrainDateKey: String { liveDayStrainKey }
    private var lastLiveStrainSampleUnix: Int?
    /// Cached Stress Engine V2 result from the latest analysis pass.
    /// Runs in parallel with the existing StressWindows estimator; does not
    /// replace protected HRV/RHR/Recovery metrics.
    private var configuredRestingHR: Double?
    @Published private(set) var lastLiveHRAt: Date?
    @Published private(set) var liveHRNotificationCount = 0
    @Published private(set) var liveRRIntervalsMS: [Int] = []
    @Published private(set) var archivedLiveRRSamples: [LiveSample] = []
    @Published private(set) var persistedLiveRRCount: Int?
    private var pendingLiveRRRecords: [LiveRRRecord] = []
    private var liveRRSourceWindows = LiveRRSourceWindows()
    // Personal calibration is not attributed to whichever band is connected.
    private var personalStressReferenceSnapshot: (reference: StressEngineV2.QuietAwakeReference, modelVersion: Int)?
    private var verifiedV2StressWindows = LiveRRSourceWindows()
    private var verifiedV2StressToken: String?
    private var shadowMeasurementWindows = LiveMeasurementShadowWindow()
    private var lastMaxVerifiedBandTimeByGeneration: (generation: UInt64, maxUnix: Double)?
    @Published private(set) var liveClockDiagnostics = LiveClockDiagnostics()
    @Published private(set) var liveStressEstimate: StressEngineV2.StressMinute?
    @Published private(set) var liveStressV3Estimate: StressEngineV3.Point?
    @Published private(set) var persistedStressMinutes: [StressEngineV2.StressMinute] = []
    private var lastLiveStressAttemptUnix: Int?
    private var persistedStressDayKey: String?
    private var persistedStressTimezoneID: String?
    private var persistedStressDeviceID: String?
    private var stressHydrationPending = true
    private var stressWriteGeneration = 0
    private var foregroundObserver: NSObjectProtocol?
    private var dayChangeObserver: NSObjectProtocol?
    private var timezoneChangeObserver: NSObjectProtocol?
    private var liveRRFlushWork: DispatchWorkItem?
    private var liveRRMigrationComplete = false
    private var liveRRRetryPending = false
    @Published private(set) var type40RRPackets = 0
    @Published private(set) var type40HRPackets = 0
    @Published private(set) var standardHRPackets = 0
    private var lastType40HRAt: Date?
    private var lastValidRRAt: Date?
    private var rrConsumerActivatedAt: Date?
    private var rrRearmAttempts = 0
    private var lastRRRearmAt: Date?
    private var recentType40RRTimestamps: [Date] = []
    private var recentStandard2A37RRTimestamps: [Date] = []
    @Published private(set) var rrStreamDiagnostics = RRStreamDiagnostics()
    private var staleHRReconnects = 0
    private var commandDeadline: DispatchWorkItem?
    private var currentWriteID: UUID?
    private var commandWriteTimedOut = false
    private var linkGeneration = UUID()
    @Published private(set) var standardRRPackets = 0
    @Published private(set) var historyRRRecords = 0
    @Published private(set) var historyRRDeclared = 0
    @Published private(set) var historyRRAccepted = 0
    @Published private(set) var historyRRRejected = 0
    @Published private(set) var historyUndecodableFrames = 0
    @Published private(set) var historyVersionCounts: [Int: Int] = [:]
    @Published private(set) var liveSamples: [LiveSample] = []
    @Published private(set) var sessionStartedUnix: Int?
    @Published private(set) var lastLiveSession: LiveSessionSummary?
    @Published private(set) var summary: CaptureSummary?
    private var wakeActionPublicationLogGate = HomeSleepPresentation.WakeActionPublicationLogGate()
    @Published private(set) var lastSleepAnalysis: SleepAnalysis?
    @Published private(set) var estimatedSleepPerformance: Double?
    @Published private(set) var immediateRecoveryDay: DayMetrics?
    /// True only while current-night Sleep/Recovery is still awaiting a validated
    /// current-generation publication during an upgrade reconciliation.
    @Published private(set) var isReconcilingSleepUpgrade = false
    /// True while background historical DayMetrics reconciliation and durable
    /// build-stamp settlement remain pending after an upgrade or mismatch launch.
    @Published private(set) var isHistoricalUpgradeReconciling = false
    private var upgradeReconciliationPending = false
    private var upgradeWithholdsStaleScores = false
    private var upgradeSettlementToken = 0
    private var canonicalSleepGeneration = 0
    private var retainedHistoryRevision = 0
    private var validatedCurrentNightGeneration: Int?
    /// Exact sleep and retained-history revisions observed at the latest
    /// canonical full-history publication. Durable settlement requires all of
    /// them to remain current through persistence completion.
    private var lastCanonicalReconciliation: SleepUpgradeReconciliation.CanonicalReconciliationStamp?

    // An original direct observation must be accepted and durably saved
    // before it can become runtime boundary authority. A descendant only
    // describes an already accepted same-bound evaluation of that original
    // witness, not new physiological wake confirmation or a durable save.
    private struct ConfirmedWakeSourceScope: Equatable {
        let owner: CanonicalProjectionOwner
        let sourceToken: String
        let connection: UInt64
    }
    private struct WakeAuthoritySubject: Equatable {
        let validated: SleepSession
        let current: SleepSession
    }
    private struct WakeAuthorityKey: Equatable {
        let source: ConfirmedWakeSourceScope
        let version: Int
        let sourceStart: Int
        let start: Int
        let end: Int
        let sourceEnd: Int?
        let timezone: String?
        let resumption: Int?

        init(source: ConfirmedWakeSourceScope, session: SleepSession) {
            self.source = source
            version = session.version
            sourceStart = session.sourceStartUnix
            start = session.startUnix
            end = session.endUnix
            sourceEnd = session.sourceEndUnix
            timezone = session.timezoneIdentifier
            resumption = session.resumptionWakeUnix
        }
    }
    private struct DirectMeasuredWakeOrigin: Equatable {
        let key: WakeAuthorityKey
        let observed: SleepSession
        let canonicalGeneration: Int
        let sleepGeneration: Int
        let retainedRevision: Int
        let syncGeneration: Int
    }
    private struct MeasuredWakeAuthority: Equatable {
        let origin: DirectMeasuredWakeOrigin
        let subject: WakeAuthoritySubject
        let canonicalGeneration: Int
        let sleepGeneration: Int
        let correctionRevision: Int
        let wakeRevision: Int
        let retainedRevision: Int
        let syncGeneration: Int
    }
    private struct WakeAuthoritySnapshot {
        let key: WakeAuthorityKey
        let subject: WakeAuthoritySubject
        let measured: MeasuredWakeAuthority?
    }
    // An enqueued direct observation is not an authority. Only the existing
    // clean, current, successful snapshot callback can install its origin.
    private struct DirectWakeAcceptanceCandidate {
        let key: WakeAuthorityKey
        let observed: SleepSession
        let canonicalGeneration: Int
        let sleepGeneration: Int
        let correctionRevision: Int
        let wakeRevision: Int
        let retainedRevision: Int
        let syncGeneration: Int
    }
    private var measuredWakeAuthority: MeasuredWakeAuthority?

    private var confirmedWakeSourceScope: ConfirmedWakeSourceScope? {
        guard let sourceToken = manualWakeActionSourceToken, !sourceToken.isEmpty else { return nil }
        return .init(owner: canonicalProjectionOwner, sourceToken: sourceToken, connection: connectionGeneration)
    }

    private func currentHeldWakeSubject(source: ConfirmedWakeSourceScope,
                                        calendar: Calendar = .current) -> WakeAuthoritySubject? {
        // Do not newly invoke primary selection's duration arithmetic on
        // impossible persisted bounds merely to acquire optional authority.
        guard let summary, let sessions = summary.sleepSessions,
              sessions.allSatisfy({
                  $0.startUnix > 0 && $0.endUnix > $0.startUnix &&
                      $0.endUnix <= Int(UInt32.max) + 1
              }),
              let subject = summary.heldWakeAuthoritySubject(sourceToken: source.sourceToken, calendar: calendar),
              SleepSession.validConfirmedWakeBounds(subject.validated), subject.validated.isComplete,
              SleepSession.validConfirmedWakeBounds(subject.current),
              WakeAuthorityKey(source: source, session: subject.validated) ==
                  WakeAuthorityKey(source: source, session: subject.current) else { return nil }
        return WakeAuthoritySubject(validated: subject.validated, current: subject.current)
    }

    private func currentMeasuredWakeAuthority(
        source: ConfirmedWakeSourceScope, subject: WakeAuthoritySubject
    ) -> MeasuredWakeAuthority? {
        guard let measured = measuredWakeAuthority,
              measured.origin.key == WakeAuthorityKey(source: source, session: subject.validated),
              measured.subject == subject,
              measured.canonicalGeneration == canonicalSleepGeneration,
              measured.sleepGeneration == sleepPublicationGeneration,
              measured.correctionRevision == sleepCorrectionRevision,
              measured.wakeRevision == manualWakeRevision,
              measured.retainedRevision <= retainedHistoryRevision,
              measured.syncGeneration <= historySyncGeneration else { return nil }
        return measured
    }

    /// Match source-bound exact manual receipt or original durable direct
    /// witness plus exact current runtime lineage. A restored generic ID
    /// cannot establish authority, nor can the caller supply a source token.
    private func wakeAuthoritySnapshot(calendar: Calendar = .current) -> WakeAuthoritySnapshot? {
        guard let source = confirmedWakeSourceScope,
              let subject = currentHeldWakeSubject(source: source, calendar: calendar) else { return nil }
        let key = WakeAuthorityKey(source: source, session: subject.validated)
        let measured = currentMeasuredWakeAuthority(source: source, subject: subject)
        let defaults = UserDefaults.standard
        typealias Receipt = HomeSleepPresentation.ManualWakeActionReceipt
        if defaults.string(forKey: "strap.manuallyEndedSleepSessionID") == subject.validated.lifecycleID,
           let tap = defaults.object(forKey: "strap.manuallyEndedSleepAtUnix") as? Int,
           let receipt = Receipt.load(from: defaults),
           let exact = Receipt.make(session: subject.validated, confirmedAtUnix: tap, sourceToken: source.sourceToken),
           receipt == exact {
            return WakeAuthoritySnapshot(key: key, subject: subject, measured: measured)
        }
        guard measured != nil else { return nil }
        return WakeAuthoritySnapshot(key: key, subject: subject, measured: measured)
    }

    /// A first durable direct mint can arrive during another worker's actual
    /// calculation. Only a changed effective boundary that may alter this
    /// result requires the existing bounded retry, not another identical
    /// descendant of the same boundary. No invisible generation increments.
    private static func wakeAuthorityRequiresReevaluation(
        captured: WakeAuthorityKey?, current: WakeAuthorityKey?,
        heldResult: Bool, evaluated: [SleepSession], evaluatedBeforeRetention: [SleepSession] = []
    ) -> Bool {
        guard captured != current else { return false }
        if heldResult { return true }
        guard let current else { return false }
        func containsExpandedWindow(_ sessions: [SleepSession]) -> Bool {
            sessions.contains {
                !$0.isEdited && $0.endUnix > current.end &&
                    max($0.startUnix, current.start) < min($0.endUnix, current.end)
            }
        }
        // The pre-retention windows actually fed activity/strain calculations.
        // A later retained old boundary does not make those inputs equivalent.
        return containsExpandedWindow(evaluatedBeforeRetention) || containsExpandedWindow(evaluated)
    }

    /// Advance descendant synchronously at the existing main publication
    /// boundary, after its actual generation update. Retain only the fixed
    /// original durable origin and exact same accepted subject; a failed or
    /// delayed later save cannot revoke the old durable evidence or create
    /// new durable evidence. Never modify confirmed wake or score state.
    private func advanceMeasuredWakeLineage(
        from prior: MeasuredWakeAuthority?, evaluated: SleepSession?,
        canonical: Int, sleep: Int, calendar: Calendar = .current
    ) {
        guard let prior, measuredWakeAuthority == prior,
              canonicalSleepGeneration == canonical, sleepPublicationGeneration == sleep,
              canonical == prior.canonicalGeneration || canonical == prior.canonicalGeneration + 1,
              sleep == prior.sleepGeneration || sleep == prior.sleepGeneration + 1,
              let source = confirmedWakeSourceScope,
              let subject = currentHeldWakeSubject(source: source, calendar: calendar),
              prior.origin.key == WakeAuthorityKey(source: source, session: subject.validated),
              subject == prior.subject || evaluated == subject.current,
              prior.correctionRevision == sleepCorrectionRevision,
              prior.wakeRevision == manualWakeRevision,
              prior.retainedRevision <= retainedHistoryRevision,
              prior.syncGeneration <= historySyncGeneration else {
            measuredWakeAuthority = nil
            return
        }
        measuredWakeAuthority = MeasuredWakeAuthority(origin: prior.origin, subject: subject,
            canonicalGeneration: canonical, sleepGeneration: sleep,
            correctionRevision: sleepCorrectionRevision, wakeRevision: manualWakeRevision,
            retainedRevision: retainedHistoryRevision, syncGeneration: historySyncGeneration)
    }

    private func acceptDirectWakeOriginIfCurrent(_ candidate: DirectWakeAcceptanceCandidate?) {
        guard let candidate, !hasIncompleteHistory, !hasUnsavedArchiveRecords,
              confirmedWakeSourceScope == candidate.key.source,
              let subject = currentHeldWakeSubject(source: candidate.key.source),
              summary?.latestHeldWakeEvaluationPending != true,
              subject.current == candidate.observed, subject.validated == candidate.observed,
              summary?.confirmedWakeSessionID == candidate.observed.lifecycleID,
              candidate.key == WakeAuthorityKey(source: candidate.key.source, session: candidate.observed),
              canonicalSleepGeneration == candidate.canonicalGeneration,
              sleepPublicationGeneration == candidate.sleepGeneration,
              sleepCorrectionRevision == candidate.correctionRevision,
              manualWakeRevision == candidate.wakeRevision,
              retainedHistoryRevision == candidate.retainedRevision,
              historySyncGeneration == candidate.syncGeneration else { return }
        if currentMeasuredWakeAuthority(source: candidate.key.source, subject: subject) != nil {
            return // Already the exact effective bound; no new authority key.
        }
        let origin = DirectMeasuredWakeOrigin(key: candidate.key, observed: candidate.observed,
            canonicalGeneration: candidate.canonicalGeneration, sleepGeneration: candidate.sleepGeneration,
            retainedRevision: candidate.retainedRevision, syncGeneration: candidate.syncGeneration)
        measuredWakeAuthority = MeasuredWakeAuthority(origin: origin, subject: subject,
            canonicalGeneration: candidate.canonicalGeneration, sleepGeneration: candidate.sleepGeneration,
            correctionRevision: candidate.correctionRevision, wakeRevision: candidate.wakeRevision,
            retainedRevision: candidate.retainedRevision, syncGeneration: candidate.syncGeneration)
    }
    private var immediateSleepRequest = 0
    private var manualWakeRevision = 0
    private var morningPassRunning = false
    private var canonicalDeferredForMorning = false
    private var morningPassPending = false
    private var pendingMorningReason: String?
    private var lastMorningPassAt = Date.distantPast
    private var lastMorningEvaluatedTailUnix: Int?
    private let morningMetricsQueue = DispatchQueue(label: "strap.morning.metrics", qos: .userInitiated)
    @Published private(set) var isAnalyzingHistory = false
    @Published private(set) var isSavingHistory = false
    @Published private(set) var historyProgress: HistoryProgress?
    @Published private(set) var historySyncError: String?
    @Published private var storedHistoryOffloadIncident: HistoryOffloadIncident?

    var historySyncPresentation: HistorySyncPresentation {
        HistorySyncPresentation(
            preparing: clockPreflightPendingHistoryStart,
            receiving: drainStartedAt != nil,
            validating: drainStartedAt != nil && (pendingHistoryFlushes > 0 || historyCompletionFlushPending),
            saving: isSavingHistory,
            analyzing: isAnalyzingHistory,
            failed: historySyncError != nil || (hasIncompleteHistory && lastHistoryOffloadIncident != nil),
            incomplete: hasIncompleteHistory,
            hasDurableCompletion: lastHistorySyncAt != nil,
            metricsPending: isCanonicalMetricsPending,
            awaitingSleepEvidence: canPresentSavedHistoryAwaitingSleepEvidence
        )
    }

    /// Read-only quick diagnostic projection. It observes the existing
    /// main-thread state, without requesting a drain, hydration, analysis or
    /// database check. No raw records, owner IDs, names or error strings.
    @MainActor
    func quickDiagnosticState(at now: Date) -> QuickDiagnosticReport.BandEvidence {
        let flags: [(Bool, QuickDiagnosticReport.PendingReason)] = [
            (hasIncompleteHistory, .incompleteHistory),
            (hasUnsavedArchiveRecords, .unsavedArchive),
            (historySyncError != nil, .historyError),
            (historyPersistenceStalled, .persistenceStalled),
            (revisionPersistenceFailed || !pendingRevisionEntries.isEmpty, .revisionPending),
            (historyRecoveryPending, .recoveryPending),
            (historyRecoveryRunning, .recoveryRunning),
            (historyNeedsHydration, .hydrationPending),
            (canonicalWorkerLease.isActive, .canonicalWorker),
            (canonicalSnapshotRequest != nil, .canonicalSnapshot),
            (metricsRefreshPending, .metricsRefresh),
            (upgradeReconciliationPending, .upgradeReconciliation),
            (stressHydrationPending, .stressHydration),
            (morningPassRunning || morningPassPending, .morningWork),
            (foregroundHistoryIntent.pendingAt != nil, .foregroundIntent),
            (clockPreflightPendingHistoryStart ||
                (status.isReady && hrBondConfirmed && clockPreflightCompletedGeneration != connectionGeneration), .clockPreflight),
            ((conditionPagesBehind ?? 0) > 0, .positiveBacklog),
            (historyAbortReason != nil || historyRestartWork != nil || historyRepairCooldownUntil != nil
                || historySequenceRetryParked || awaitingOffBodyBacklogRetry, .repairPending),
            (urgentFollowUpReason != nil, .urgentFollowUp),
            (firmwareBLELease != nil, .busyFirmware),
            (memoryPressureRelief != nil, .memoryPressureRelief)
        ]
        let incident = lastHistoryOffloadIncident.flatMap { value -> QuickDiagnosticReport.Incident? in
            guard let stage = QuickDiagnosticReport.IncidentStage(rawValue: value.stage.rawValue) else { return nil }
            return .init(stage: stage, secondsSinceObserved: QuickDiagnosticReport.ageSeconds(since: value.observedAt, now: now))
        }
        let sync = QuickDiagnosticReport.SyncEvidence(
            connection: .init(connectionPresentation), phase: .init(historySyncPresentation),
            handshakeConfirmed: hrBondConfirmed, canonicalMetricsPending: isCanonicalMetricsPending,
            incompleteHistory: hasIncompleteHistory, pendingReasons: flags.compactMap { $0.0 ? $0.1 : nil },
            reportedPagesBehind: QuickDiagnosticReport.nonnegative(conditionPagesBehind),
            pendingArchiveWrites: QuickDiagnosticReport.nonnegative(pendingArchiveWrites),
            pendingHistoryFlushes: QuickDiagnosticReport.nonnegative(pendingHistoryFlushes),
            secondsSinceLastDurableCompletion: QuickDiagnosticReport.ageSeconds(since: lastHistorySyncAt, now: now),
            progress: historyProgress.map { .init($0, now: now) }, lastRetainedIncident: incident)
        // Generation increments only on actual drain admission. No prior
        // pass means unknown, not a synthetic zero-sample successful pass.
        let transfer: QuickDiagnosticReport.TransferEvidence? = historySyncGeneration > 0
            ? .init(samplesObserved: QuickDiagnosticReport.nonnegative(drainStartedAt != nil ? capturedSamples.count : drainStats.samples),
                    samplesReportedDurable: QuickDiagnosticReport.nonnegative(historyDurableRecords),
                    acknowledgedBursts: QuickDiagnosticReport.nonnegative(drainAcks),
                    missingPackets: QuickDiagnosticReport.nonnegative(missingPacketCount),
                    sequenceGaps: QuickDiagnosticReport.nonnegative(sequenceGapCount),
                    unacknowledgedTokens: transferIntegrityTracker.hasUnacknowledgedTokens,
                    unrecoverableMissing: transferIntegrityTracker.hasUnrecoverableMissing)
            : nil
        let pipeline = rawPipelineDiagnostics
        let dataRoute = "fd4b0005_data"
        let pipelineEvidence = QuickDiagnosticReport.PipelineEvidence(
            notificationChunks: pipeline.notificationChunksByCharacteristic[dataRoute],
            reassembledFrames: pipeline.reassembledFramesByCharacteristic[dataRoute],
            droppedBytes: pipeline.reassemblyDroppedBytesByCharacteristic[dataRoute],
            badFrames: pipeline.reassemblyBadFramesByCharacteristic[dataRoute],
            imuStage: .init(decodedByRoute: pipeline.decodedByRoute),
            rejectedByRoute: pipeline.rejectedByRoute,
            passiveWireRejectedChunks: pipeline.passiveWireCoverage?.rejectedChunks,
            passiveWireFlushFailures: pipeline.passiveWireCoverage?.flushFailures)
        // Use existing source-qualified stored V2 diagnostics, not the
        // expensive live stress presentation/series builder. No scores.
        let stressGates = stressEngineV2?.diagnostics
        let stress = QuickDiagnosticReport.StressEvidence(
            storedGates: stressGates.map {
                .init(baselineAdmission: $0.baselineAdmission, rrCoverage: $0.rrCoverage,
                      motionEligibility: $0.motionEligibility, wristContact: $0.wristContact,
                      historicalSync: $0.historicalSync, cachePublished: $0.cachePublished,
                      staleTimestamps: $0.staleTimestamps,
                      eligibleCalibrationDays: QuickDiagnosticReport.nonnegative($0.eligibleCalibrationDays),
                      modelVersion: QuickDiagnosticReport.nonnegative($0.modelVersion))
            },
            rrStreamReason: .init(rawValue: rrStreamDiagnostics.reason.rawValue))
        let memory = QuickDiagnosticReport.MemoryEvidence(
            currentFootprintBytes: HistoryProcessResources.read()?.footprintBytes,
            availableAppMemoryBytes: PersistenceDiagnostics.availableMemoryBytes(),
            latestTransferPeakSampledFootprintBytes: historySyncGeneration > 0 ? performanceMetrics.peakSampledProcessBytes : nil)
        return .init(firmwareVersion: firmwareRevision, sync: sync, transfer: transfer,
                     pipeline: pipelineEvidence, stress: stress, memory: memory,
                     firmwareProvenance: firmwareProvenanceStore.ledger.summary())
    }

    /// The transfer and canonical snapshot can be saved while the latest
    /// night still lacks qualifying sleep boundary evidence. Only the UI
    /// distinguishes that wait; canonical settlement and scoring stay pending.
    private var canPresentSavedHistoryAwaitingSleepEvidence: Bool {
        guard let receipt = sleepEvidenceWaitReceipt else { return false }
        let work = upgradeSettlementLocalWorkPending || isHistoricalUpgradeReconciling
            || canonicalWorkerLease.isActive || canonicalSnapshotRequest != nil
            || canonicalRetryAfterWorkerExit != nil || pendingCanonicalProjectionOwner != nil
            || canonicalDeferredForMorning || morningRecoveryWork != nil
            || stressHydrationPending || memoryPressureRelief != nil
            || !historyForegroundActive || !status.isReady
            || foregroundHistoryIntent.pendingAt != nil || foregroundMaintenanceWork != nil
            || urgentFollowUpReason != nil || (conditionPagesBehind ?? 0) > 0
            || clockPreflightPendingHistoryStart || clockPreflightCompletedGeneration != connectionGeneration
            || firmwareBLELease != nil || historyAbortReason != nil || historyRestartWork != nil
            || historyRepairCooldownUntil != nil || historySequenceRetryParked
        let clean = !hasIncompleteHistory && !hasUnsavedArchiveRecords && historySyncError == nil
            && !historyPersistenceStalled && !revisionPersistenceFailed && pendingRevisionEntries.isEmpty
            && pendingArchiveWrites == 0 && pendingHistoryFlushes == 0 && !historyCompletionFlushPending
        return receipt.canDisplay(current: currentSleepEvidenceWaitIdentity(),
            publishedAt: lastPublishedHistorySyncAt, acceptedRevision: acceptedMetricRevision,
            canonicalCurrent: upgradeCanonicalPublicationCurrent,
            upgradePending: upgradeReconciliationPending,
            boundaryPending: summary?.latestSleepPublicationPending == true,
            operationalWorkPending: work, cleanArchive: clean)
    }

    private func currentSleepEvidenceWaitIdentity() -> HistorySyncPresentation.SleepEvidenceWaitReceipt? {
        guard let transfer = currentForegroundReceiptIdentity,
              cleanForegroundReceipt?.identity == transfer, let completedAt = lastHistorySyncAt,
              HistoryArchiveMergePolicy.publicationElapsedMilliseconds(since: completedAt) != nil else { return nil }
        return .init(request: metricsRequest, canonicalGeneration: canonicalSleepGeneration,
                     settlementToken: upgradeSettlementToken, transfer: transfer, completedAt: completedAt)
    }

    /// True whenever durable archive state or in-flight/deferred analysis has not
    /// yet settled into a persisted canonical metrics snapshot matching `lastHistorySyncAt`.
    var isCanonicalMetricsPending: Bool {
        if isAnalyzingHistory || isHistoricalUpgradeReconciling || upgradeReconciliationPending { return true }
        if metricsRefreshPending || hasUnsavedArchiveRecords || stressHydrationPending { return true }
        if morningPassRunning || morningPassPending { return true }
        if let syncedAt = lastHistorySyncAt,
           lastPublishedHistorySyncAt != syncedAt ||
            HistoryArchiveMergePolicy.publicationElapsedMilliseconds(since: syncedAt) == nil { return true }
        return false
    }

    var lastHistoryOffloadIncident: HistoryOffloadIncident? {
        guard let incident = storedHistoryOffloadIncident, incident.belongs(to: preferredBandID) else { return nil }
        return incident
    }

    var awaitingOffBodyBacklogRetry: Bool {
        offBodyBacklogRetryDecision() == .waiting
    }

    var canRetryHistoryRecovery: Bool {
        !awaitingOffBodyBacklogRetry && connectionPresentation == .ready && drainStartedAt == nil && historyAbortReason == nil
            && !isSavingHistory && !isAnalyzingHistory && !clockPreflightPendingHistoryStart
            && (historyRestartWork == nil || historyRepairCooldownUntil != nil)
    }
    @Published private(set) var packetGapCount = 0
    @Published private(set) var duplicatePacketCount = 0
    @Published private(set) var missingPacketCount = 0
    @Published private(set) var sequenceGapCount = 0
    @Published private(set) var richerRetransmissionCount = 0
    @Published private(set) var incompleteHistoryReason: String?
    @Published private(set) var performanceMetrics = ConnectionPerformanceMetrics()
    @Published private(set) var lastPacketReceivedAt: Date?
    private var pendingArchiveWrites = 0
    private var hasUnsavedArchiveRecords = false
    @Published private(set) var historicalRestQualityReason = "Loading retained historical records…"
    private var metricsRequest = 0
    /// Advances only after a meaningful change to published sleep state. A full-history
    /// result captured before such a change must not overwrite it, even at the same tail.
    private var sleepPublicationGeneration = 0
    // Read-only identity for the existing published UI snapshot, not a new
    // durable epoch or scheduler.
    var sleepPresentationGeneration: Int { sleepPublicationGeneration }
    /// Bounded reruns after a full-history result is rejected in one trigger episode.
    private var fullRecalcRetryAttempts = 0
    /// True only while dispatching an immediate internal retry of recalculateRetainedMetrics.
    /// Independent external episodes always reset fullRecalcRetryAttempts to 0.
    private var nextFullRecalcIsInternalRetry = false
    /// Attempt number of the morning pass currently running (0 for external triggers).
    private var morningRetryAttempts = 0
    /// True when the pending coalesced morning request came from an external trigger
    /// rather than an internal mid-query invalidation retry.
    private var pendingMorningIsExternal = false
    /// Scheduled recovery after a morning result exhausted its retry budget.
    private var morningRecoveryWork: DispatchWorkItem?
    /// Monotonic token invalidating cancelled or superseded recovery timers.
    private var morningRecoveryToken = 0
    /// Recovery passes armed since the last external trigger or accepted publication.
    private var morningRecoveryEpisodes = 0
    private var metricsRefreshPending = false
    private var sleepCorrectionRevision = 0
    private var lastCheckpointCount = 0
    private var durableChunkPrefix = 0
    private var transferStartedAt: Date?
    private var transferResourcesAtStart: HistoryProcessResources?
    private var transferBytes = 0
    private var historyBytesAfterAcceptance = 0
    private var historyRejectedDataCallbacks = 0
    private var historyOffloadDataEvidence = HistoryOffloadDataEvidence()
    @Published private(set) var historyTransferBytesPerSecond: Double = 0
    @Published private(set) var historyDurableRecords = 0
    private var lastCheckpointAt = Date.distantPast
    private lazy var archiveWriter = HistoricalArchiveWriter(
        url: historicalArchiveURL,
        captureDirectory: capturesDirectoryURL,
        onStepEvidenceCommitted: { [weak self] in self?.refreshRecordedTodaySteps() }
    )
    private var analysisCancellation: HistoryAnalysisCancellation?
    private var canonicalWorkerLease = CanonicalHistoryWorkerLease()
    // Diagnostic-only throttle. It never participates in scheduling admission.
    private var lastForegroundHoldDeniedUptime: TimeInterval?
    // One diagnostic-only observation after a genuinely scoped background
    // cancellation. Retain only the request ordinal, never another input or
    // peer identity. Never participates in hold admission or worker ownership.
    private var backgroundCancelledCanonicalRequestForDiagnostic: Int?
    // Only a result rejection's existing bounded internal retry uses this
    // single handoff. Keep its retry budget until actual worker release.
    private var canonicalRetryAfterWorkerExit: (request: Int, action: () -> Void)?
    private var cleanForegroundReceipt: ForegroundHistoryIntent.CleanReceipt?
    // Separate volatile positive-frontier proof; never restore it across a
    // process, pairing, link or intervening history generation.
    private var priorPositiveHistoryCompletion: WarmEmptyDrainScope.PositiveCompletion?
    private var warmEmptyDrainScope: WarmEmptyDrainScope?
    private var warmPriorEmptyDrainFrontier: HistoricalArchiveWriter.WarmPriorEmptyDrainFrontier?
    private var warmEmptyDrainRecheck: HistoricalArchiveWriter.WarmEmptyDrainRecheck?
    private var acknowledgedNewZeroCheckpoint = false
    private var emptyRangeObservationFence = EmptyRangeObservationFence()
    private var historyZeroRangeReceipt: EmptyRangeObservationFence.Receipt?
    // Distinct from memory ownership: a low-priority foreground replay may
    // allow the already-accepted current canonical snapshot to persist first.
    private var canonicalSnapshotRequest: Int?
    // Volatile input proof for the ordinary foreground hold; not a worker
    // lease or a persisted completion receipt.
    private var ordinaryForegroundCanonicalScope: ForegroundHistoryIntent.CanonicalInputScope?
    // Only an actual ordinary hold can release a positive status backlog
    // ahead of the independent status-poll cooldown.
    private var ordinaryForegroundHoldArmed = false
    @Published private var sleepEvidenceWaitReceipt: HistorySyncPresentation.SleepEvidenceWaitReceipt?
    private var recoveryCancellation: HistoryAnalysisCancellation?
    private var foregroundHistoryIntent = ForegroundHistoryIntent()
    private var historyForegroundActive: Bool { foregroundHistoryIntent.isActive }
    private var foregroundMaintenanceWork: DispatchWorkItem?
    private var foregroundMaintenanceGeneration: UInt64 = 0
    private var foregroundDrainActivationAt: Date?
    private var foregroundProtocolReadyAt: Date?
    @Published private(set) var lastPublishedHistorySyncAt: Date?
    @Published private(set) var acceptedMetricRevision: Int = 0
    private var historyRecoveryPending = true
    private var historyRecoveryRunning = false
    private var historyNeedsHydration = false
    private var canonicalProjectionProbeInFlight = false
    // Coalesce only a real new foreground/recovery/drain request. A failed
    // attempt never re-arms itself. Pending work cannot cross source identity.
    private struct CanonicalProjectionOwner: Equatable {
        let preferred: String?
        let pendingPair: String?
        let active: String?
    }
    private var canonicalProjectionOwner: CanonicalProjectionOwner {
        CanonicalProjectionOwner(preferred: preferredBandID, pendingPair: pendingPairID,
                                  active: activeRevisionDeviceID)
    }
    private var pendingCanonicalProjectionOwner: CanonicalProjectionOwner?
    // Bound same-tail repair hints, not genuine new raw tails or pending work.
    private struct CanonicalSameTailRepair: Equatable {
        let tail: Int
        let sessionID: String?
        let correction: Int
        let wake: Int
        let oldStressModel: Int?
        let preferredSource: String?
    }
    private var lastSameTailRepair: CanonicalSameTailRepair?
    #if DEBUG
    private var advanceProjectionProbeGenerationForTesting = false
    private var canonicalProjectionProbeObserverForTesting: ((Bool) -> Void)?
    // A one-shot observation after the actual worker has been enqueued. Tests
    // can deliver a system event before its main-queue result is accepted.
    var canonicalWorkerEnqueuedForLifecycleTesting: ((Int) -> Void)?
    #endif
    private var consecutiveForegroundRecoverySlices = 0
    private static let maxForegroundRecoverySlicesPerCycle = 2
    private let analysisQueue = DispatchQueue(label: "strap.history.analysis", qos: .userInitiated, autoreleaseFrequency: .workItem)

    var latestSleepSession: SleepSession? { latestSleepSession(calendar: .current) }

    private func latestSleepSession(calendar: Calendar) -> SleepSession? {
        // Recipe versions invalidate calculation caches, not the recorded night.
        summary?.latestSleepSession(calendar: calendar)
    }
    private(set) var daysPresentationRevision: UInt64 = 0
    @Published private(set) var days: [DayMetrics] = [] {
        didSet { daysPresentationRevision &+= 1 }
    }
    /// Persistent captured-step lower bound, never a claimed complete-day total.
    @Published private(set) var capturedTodayFromLedger: Int?
    @Published private(set) var capturedTodayStepAt: Date?
    @Published private(set) var capturedTodayIncreaseAt: Date?
    @Published private(set) var capturedTodayLedgerDayKey: String?
    private let stepLedgerReadQueue = DispatchQueue(label: "strap.steps.durable", qos: .utility)
    private let stepWidgetCoalescer = WidgetReloadCoalescer(minimumInterval: 60)
    private var stepLedgerUpdateGeneration = 0
    private var stepLedgerReadInFlight = false
    private var stepLedgerRefreshPending = false
    private var capturedTodayLedgerSource: String?
    private var capturedTodayLedgerTimeZone: TimeZone?

    // A saved verified association is useful offline, but an in-progress
    // pairing and an unpaired state cannot certify another peer's ledger.
    private var stepLedgerPresentationSource: String? {
        guard pendingPairID == nil else { return nil }
        return DurableStepObservation.verifiedSource(preferredBandID)
    }

    var recordedTodayFromLedger: Int? {
        guard let source = stepLedgerPresentationSource, source == capturedTodayLedgerSource,
              capturedTodayLedgerTimeZone == Calendar.current.timeZone,
              capturedTodayLedgerDayKey == JournalStore.dayKey(for: Date()) else { return nil }
        return capturedTodayFromLedger
    }

    @Published private(set) var drainStats = DrainStats()
    @Published private(set) var lastDataRangeResponse: DataRangeResponse?
    @Published private(set) var isStrapStuck = false
    @Published private(set) var lastCapturePath: String?
    @Published private var failedHistoryCapture: FailedHistoryCapture?
    private var historyFailureCaptureGeneration: Int?
    // A later empty pass must never displace a sequence-gap capture.
    @Published private var backlogHistoryCapture: FailedHistoryCapture?
    private var backlogCaptureGeneration: Int?
    private var confirmedScopedFrameCount = 0

    var backlogHistoryCaptureShareURL: URL? {
        guard let capture = backlogHistoryCapture, let generation = backlogCaptureGeneration,
              capture.generation == generation else { return nil }
        return shareURL(for: capture)
    }

    var failedHistoryCaptureShareURL: URL? {
        shareURL(for: failedHistoryCapture)
    }

    private func shareURL(for candidate: FailedHistoryCapture?) -> URL? {
        guard let capture = candidate,
              capture.belongs(to: preferredBandID, pairing: pendingPairID != nil),
              let info = try? capture.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false,
              let size = info.fileSize, size > 0, Int64(size) <= FailedHistoryCapture.maxShareBytes
        else { return nil }
        return capture.url
    }
    @Published private(set) var isLiveSession = false
    @Published var lastMessage: String?
    /// Straps seen in the current discovery pass, strongest signal first.
    @Published private(set) var discoveredBands: [DiscoveredBand] = []
    @Published private(set) var isFindingBands = false
    /// The band this phone last connected to. Bands of the same model share a
    /// name, so the stored peripheral identifier is what pins the choice.
    @Published private(set) var preferredBandID: String?
    @Published private(set) var preferredBandName: String?

    private enum Keys {
        static let days = "strap.days.v1"
        static let metricsSnapshot = "strap.band.metrics.snapshot.v1"
        static let reconciledBuildStamp = "strap.band.reconciled_build_stamp.v1"
        static let incompleteHistory = "strap.history.incomplete.v1"
        static let historyOffloadIncident = "strap.history.offload.incident.v1"
        static let summary = "strap.capture.summary.v1"
        static let sleepAnalysis = "strap.sleep.analysis.v1"
        static let capturePath = "strap.capture.path.v1"
        static let preferredBandID = "strap.band.preferred.id.v1"
        static let preferredBandName = "strap.band.preferred.name.v1"
        static let liveRRArchive = "strap.live.rr.samples.v1"
        static let retainedHistoryCount = "strap.history.retained.count.v1"
        static let bondRecoveryPausePrefix = "strap.band.bondRecoveryPause.v1."
        static let cachedFirmware = "strap.band.cached_firmware_revision"
        static let firmwareDeviceScopeMap = "strap.band.firmware_device_scope_map_v1"
        static let cachedHardware = "strap.band.cached_hardware_revision"
        static let cachedSerial = "strap.band.cached_serial_number"
        static let cachedModel = "strap.band.cached_model_number"
        static let broadcastHREnabled = "strap.band.broadcast_hr_enabled"
        static let rawIMUCaptureFeatureEnabled = "strap.raw_imu.feature_enabled.v1"
        static let rawCapturePath = "strap.raw_imu.capture.path.v1"
        static let pendingIMUStopDevice = "strap.raw_imu.pendingStopDevice.v1"
        static let lastPublishedHistorySyncAt = "strap.history.lastPublishedCanonical.v1"
        static let publishedMetricRevision = "strap.history.publishedRevision.v1"
    }

    private struct PendingCommand {
        let opcode: UInt8
        let body: [UInt8]
        let expectResponse: Bool
        let priority: BandCommandPriority
        let generation: UInt64
        var onWrite: (() -> Void)? = nil
        var onFailure: ((String) -> Void)? = nil
        var contactClockReanchorID: UUID? = nil
    }

    private struct PendingAlarmConfirmation: Equatable {
        let deviceID: String
        let generation: UInt64
        let opcode: UInt8
        let targetEpoch: Int?
        let targetDate: Date?
        let isArmed: Bool
    }

    @Published private(set) var bandAlarmMessage = "Connect your band to sync the wake alarm."
    @Published private(set) var buzzMessage = ""
    @Published private(set) var testingBuzz = false
    private var nextBandAlarm: Date?
    private var syncedAlarmMinutes: Int?
    private var syncedAlarmEpoch: Int?
    private var alarmWasDisabled = false
    private var alarmWritePending = false
    private var alarmAwaitingConfirmation: PendingAlarmConfirmation?
    private var alarmCommandExchange: HistoryCommandExchange?
    private var alarmConfirmationDeadline: DispatchWorkItem?
    // Runtime-only: legacy saved alarm confirmations may include the
    // unverified readback fixture. Only a correlated SET response on this
    // authenticated link can support a current acknowledgement badge.
    private var currentAlarmAcknowledgement: PendingAlarmConfirmation?
    private var lastBuzzAt: Date?
    private var lastAlarmAttempt: Date?

    var currentBandAlarmAcknowledgedEpoch: Int? {
        guard hrBondConfirmed, pendingPairID == nil,
              simulatedCommandChannelForTesting || (peripheral?.state == .connected && commandCharacteristic != nil),
              !alarmWritePending, alarmAwaitingConfirmation == nil,
              let ack = currentAlarmAcknowledgement,
              ack.opcode == BandHaptics.alarmOpcode, ack.isArmed,
              ack.generation == connectionGeneration,
              let source = stressDeviceID ?? peripheral?.identifier.uuidString,
              !source.isEmpty, ack.deviceID == source,
              let epoch = ack.targetEpoch, epoch > 0,
              Date(timeIntervalSince1970: TimeInterval(epoch)) > Date() else { return nil }
        return epoch
    }

    func isCurrentBandAlarmAcknowledged(for date: Date?) -> Bool {
        guard let date, let current = currentBandAlarmAcknowledgedEpoch,
              let target = Int(exactly: date.timeIntervalSince1970.rounded(.towardZero)) else { return false }
        return target == current
    }

    var canTestBuzz: Bool {
        peripheral?.state == .connected && commandCharacteristic != nil && hrBondConfirmed && !testingBuzz
    }

    func testBuzz() {
        guard firmwareBLELease == nil else { return }
        guard canTestBuzz else { buzzMessage = "Connect your band before testing vibration."; return }
        guard lastBuzzAt.map({ Date().timeIntervalSince($0) >= 3 }) ?? true else { return }
        lastBuzzAt = Date()
        testingBuzz = true
        buzzMessage = "Sending test buzz…"
        enqueuePendingCommand(PendingCommand(
            opcode: BandHaptics.buzzOpcode,
            body: BandHaptics.buzzBody,
            expectResponse: true,
            priority: .normal,
            generation: connectionGeneration,
            onWrite: { [weak self] in
                self?.testingBuzz = false
                self?.buzzMessage = "Test command delivered. Did you feel the band buzz?"
            },
            onFailure: { [weak self] error in
                self?.testingBuzz = false
                self?.buzzMessage = "Test buzz failed: " + error
            }
        ))
    }

    /// The band stores a timestamp, so its next alarm does not depend on an
    /// iOS timer firing in the background. Reconnect/open the app after waking
    /// to program the following day; the phone notification repeats daily.
    func syncWakeAlarm(force: Bool = false, automatic: Bool = false) {
        guard firmwareBLELease == nil else { return }
        let now = Date()
        let plan = WakeAlarm.bandSyncPlan(
            weeklyEnabled: WakeAlarm.isEnabled,
            weeklyNextDate: WakeAlarm.nextWakeDate(after: now),
            oneTimeDate: WakeAlarm.oneTimeAlarmDate(after: now),
            syncedEpoch: syncedAlarmEpoch,
            alarmWasDisabled: alarmWasDisabled,
            bandConfirmedEpoch: WakeAlarm.bandConfirmedEpoch,
            force: force,
            now: now
        )
        guard WakeAlarm.hasPreference || plan.isArmed || syncedAlarmEpoch != nil else {
            deferredPostConnectAlarm = false
            return
        }
        // Never delay a user-initiated alarm change. Only the reconnect refresh
        // and automatic watchdog traffic wait for the short history startup.
        if automatic, historyStartupControlsHeld {
            deferredPostConnectAlarm = deferredPostConnectAlarm || force
            return
        }
        guard simulatedCommandChannelForTesting || (peripheral?.state == .connected && commandCharacteristic != nil),
              hrBondConfirmed else {
            bandAlarmMessage = plan.isArmed ? "Reconnect strap to arm the next wake alarm on your band." : "Alarm off. Reconnect to cancel any previously sent band alarm."
            return
        }
        guard !alarmWritePending else { return }
        if !force, let lastAlarmAttempt, now.timeIntervalSince(lastAlarmAttempt) < 30 { return }
        guard plan.shouldSendCommand else { return }
        if WakeAlarm.isEnabled && !plan.isArmed && WakeAlarm.oneTimeAlarmDate(after: now) == nil && WakeAlarm.schedule.contains(where: \.isEnabled) {
            bandAlarmMessage = "Could not calculate the next wake time."
            return
        }
        let body = plan.targetDate.flatMap(BandHaptics.alarmBody) ?? BandHaptics.disableBody
        let opcode = plan.isArmed ? BandHaptics.alarmOpcode : BandHaptics.disableOpcode
        let targetEpoch = plan.targetEpoch
        let targetDate = plan.targetDate
        let boundDeviceID = stressDeviceID ?? peripheral?.identifier.uuidString ?? ""
        let boundGeneration = connectionGeneration
        deferredPostConnectAlarm = false
        alarmWritePending = true
        lastAlarmAttempt = now
        alarmConfirmationDeadline?.cancel()
        alarmConfirmationDeadline = nil
        alarmAwaitingConfirmation = PendingAlarmConfirmation(
            deviceID: boundDeviceID,
            generation: boundGeneration,
            opcode: opcode,
            targetEpoch: targetEpoch,
            targetDate: targetDate,
            isArmed: plan.isArmed
        )
        bandAlarmMessage = plan.isArmed ? "Sending the next wake alarm to your band…" : "Cancelling the band alarm…"
        enqueuePendingCommand(PendingCommand(
            opcode: opcode,
            body: body,
            expectResponse: true,
            priority: .normal,
            generation: connectionGeneration,
            onWrite: { [weak self] in
                guard let self else { return }
                self.alarmWritePending = false
                self.alarmCommandExchange?.noteWrite()
                self.armAlarmConfirmationDeadline(deviceID: boundDeviceID, generation: boundGeneration)
                self.bandAlarmMessage = plan.targetDate.map {
                    "Wake alarm delivered for " + $0.formatted(date: .abbreviated, time: .shortened) + " · awaiting firmware confirmation."
                } ?? "Band alarm cancellation delivered · awaiting firmware confirmation."
            },
            onFailure: { [weak self] error in
                self?.alarmConfirmationDeadline?.cancel()
                self?.alarmConfirmationDeadline = nil
                self?.alarmWritePending = false
                self?.alarmAwaitingConfirmation = nil
                self?.alarmCommandExchange = nil
                self?.currentAlarmAcknowledgement = nil
                WakeAlarm.bandConfirmedEpoch = nil
                self?.bandAlarmMessage = "Band alarm could not be sent: " + error
            }
        ))
    }

    private func armAlarmConfirmationDeadline(deviceID: String, generation: UInt64) {
        alarmConfirmationDeadline?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.handleAlarmConfirmationTimeout(deviceID: deviceID, generation: generation)
        }
        alarmConfirmationDeadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: work)
    }

    private func handleAlarmConfirmationTimeout(deviceID: String, generation: UInt64) {
        guard connectionGeneration == generation,
              let pending = alarmAwaitingConfirmation,
              pending.deviceID == deviceID,
              pending.generation == generation else { return }
        alarmConfirmationDeadline = nil
        alarmAwaitingConfirmation = nil
        alarmCommandExchange = nil
        alarmWritePending = false
        currentAlarmAcknowledgement = nil
        WakeAlarm.bandConfirmedEpoch = nil
        syncedAlarmEpoch = nil
        bandAlarmMessage = "Band did not confirm alarm response. Phone alert remains active."
    }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var commandCharacteristic: CBCharacteristic?
    private var batteryCharacteristic: CBCharacteristic?
    private var notifyCharacteristics: [CBCharacteristic] = []
    private var reassemblers: [CBUUID: FrameReassembler] = [:]
    private var subscribed: Set<CBUUID> = []
    private var helloExchange: BandHelloExchange?
    private var helloBondProbe = false
    private var helloBondProbeAttempted = false
    private var handshakeDeadline: DispatchWorkItem?
    private var handshakeFailures = 0
    private var handshakeFailureCountedOnLink = false
    private var bondRecoveryPausedAt: Date? {
        didSet {
            guard let id = preferredBandID, pendingPairID == nil else { return }
            persistRecoveryPause(bondRecoveryPausedAt, for: id)
        }
    }

    private func persistRecoveryPause(_ date: Date?, for id: String) {
        let key = Keys.bondRecoveryPausePrefix + id
        if let date { UserDefaults.standard.set(date, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func isBondRecoveryPauseActive(at now: Date = Date()) -> Bool {
        ReconnectBackoffPolicy.isRecoveryPauseActive(pausedAt: bondRecoveryPausedAt, now: now)
    }

    /// Consumes an expired recovery pause once and persists a fresh cooldown
    /// floor so app relaunch cannot turn one bounded probe into unlimited probes.
    private func beginBoundedRecoveryProbeIfPaused(now: Date = Date(), for id: String) -> Bool {
        guard let paused = bondRecoveryPausedAt else { return true }
        guard !ReconnectBackoffPolicy.isRecoveryPauseActive(pausedAt: paused, now: now) else { return false }
        bondRecoveryPausedAt = nil
        persistRecoveryPause(now, for: id)
        handshakeFailures = 2 // one bounded retry before pausing again
        lastConnectionRepair = "Bounded bond recovery probe"
        return true
    }

    private func noteHandshakeFailure() {
        guard !handshakeFailureCountedOnLink else { return }
        handshakeFailureCountedOnLink = true
        handshakeFailures += 1
        if handshakeFailures >= 3 {
            wantsConnection = false
            bondRecoveryPausedAt = Date()
        }
    }
    @Published private(set) var pendingPairID: String?
    @Published private(set) var connectionRSSI: Int?
    @Published private(set) var lastConnectionRepair: String?
    private var lastRSSIRequestAt: Date?
    private var reconnectNotBefore: Date?
    private var explicitlyDisconnected = false
    private var pendingPairDeadline: DispatchWorkItem?
    @Published private(set) var lastPairingModeEventAt: Date?
    @Published private(set) var lastConnectionRequestAt: Date?
    @Published private(set) var transportLifecycle: BandTransportLifecycleState = .unpaired
    @Published private(set) var lastDisconnectionReason: BandDisconnectionReason?
    @Published private(set) var staleCallbackRejections: Int = 0
    @Published private(set) var connectionGeneration: UInt64 = 1

    private var generationGate = BandConnectionGenerationGate()
    private var restorationCoordinator = BandRestoredStateCoordinator()
    private var restoredRearmPeer: UUID?
    private var restoredCCCDRearm = RestoredCCCDRearmTracker()
    private var discoveryGate = BandDiscoverySubscriptionGate()
    private var initialNotificationRegistration = BandInitialNotificationRegistration()
    private var initialRegistrationWake: DispatchWorkItem?
    private var rejectedDataCallbackLogged = false
    private var restoredConnectingDeadline: DispatchWorkItem?
    private var singleFlightConnectTargetID: UUID?
    private static let restoredConnectingTimeoutSeconds: TimeInterval = 15

    /// Public read-only stage helps distinguish GATT connection from an
    /// authenticated Gen5 stream when the live packet counter stays at zero.
    var hrConnectionDiagnostic: String {
        guard isConnected else { return "Bluetooth disconnected" }
        guard commandCharacteristic != nil else { return "Waiting for WHOOP command characteristic" }
        guard handshakeStarted else { return "WHOOP handshake has not started" }
        guard hrBondConfirmed else { return "WHOOP hello/bond acknowledgement pending" }
        let standard: String
        if standardHRPackets > 0 {
            standard = "standard HR packets: \(standardHRPackets)"
        } else if hrCharacteristic == nil {
            standard = "standard HR characteristic unavailable"
        } else if hrCharacteristic?.isNotifying == true {
            standard = "standard HR subscribed, awaiting its first packet"
        } else {
            standard = "standard HR notifications not enabled"
        }
        return "WHOOP authenticated · \(standard) · vendor Type-40 packets: \(type40HRPackets)"
    }

    private var wantsConnection = false
    private var handshakeStarted = false
    private var helloAttempts = 0
    private var scanTimeout: DispatchWorkItem?
    private var pickerTimeout: DispatchWorkItem?
    /// True while the picker owns the scan: sightings are listed, not connected.
    private var pickerMode = false
    private var discoveredPeripherals: [String: CBPeripheral] = [:]

    private var firmwareBLELease: FirmwareBLELease?
    private var firmwareIdentityReads: [CBUUID: (value: String, at: Date)] = [:]
    private var commandQueue: [PendingCommand] = []
    private var commandInFlight = false
    private var commandSeq: UInt8 = 1

    private var captureWriter: CaptureWriter?
    private var activeCaptureSource: String?
    // Authenticated ownership at this drain admission, never inferred when
    // an archive callback returns or a retry commits pending raw rows.
    private var activeStepEvidenceSource: String?
    private var historyDecoder: HistoryNotificationDecoder?
    private var pendingHistoryFlushes = 0
    private var historyPersistenceStalled = false
    private var lastChunkCount = 0
    private var lastSyncAttempt: Date?
    private var emptySyncStreak = 0
    private var automaticSyncTimer: Timer?
    private var continuationAttempts = 0
    private var continuationFrontier: Int?
    private var newestInsertedThisPass: Int?
    private var recordDedupTracker = HistoryRecordDedupTracker()
    private var durablePrefixTracker = ContiguousDurablePrefixTracker()
    private var transferIntegrityTracker = HistoryTransferIntegrityTracker()
    private var checkpointSequence: UInt64 = 0
    private var burstUniqueValidatedCount = 0
    private var burstCorruptBytes = false
    private var lastBurstUndecodableCount = 0
    private var corruptFrameCount = 0
    private var unknownRecordCount = 0
    private var consecutiveHighPriorityDispatches = 0
    private var urgentFollowUpReason: String?
    private(set) var commandEmissionLogForTesting: [(opcode: UInt8, body: [UInt8], generation: UInt64)] = []
    private var pendingBackgroundSyncReadyTimeout: DispatchWorkItem?
    private var bluetoothInterruptedAt: Date?
    private var connectAttemptStartedAt: Date?
    private var didConnectAt: Date?
    private var historyClock = HistoryClockGate()
    private var strapReportedNewestUnix: Int?
    private var stuckDetector = StuckStrapDetector(stuckAfterSeconds: 60.0, behindGapSeconds: 300)
    @Published private(set) var passiveECG: MGEcgPacket?
    @Published private(set) var remainingNativeRoutes = RemainingNativeRoutes()
    private var pendingNativeRoutes = RemainingNativeRoutes()
    private var nativeRoutesPublishedAt: Date?
    @Published private(set) var rawPipelineDiagnostics = RawPipelineDiagnostics()
    private var pendingPipelineDiagnostics = RawPipelineDiagnostics()
    private var pipelineDiagnosticsPublishedAt: Date?
    @Published private(set) var currentBandModel: String?
    private var historySyncGeneration = 0
    private var capturedSamples = HistoryDrainBuffer<V18Sample>()
    // Exact in-pass index deduplication remains unchanged. Bound the number of
    // admitted unique records until disk-backed identity is independently verified.
    private static let historyPassRecordLimit = 131_072
    private static let historyDiagnosticLimit = 32_768
    private static let historyPendingFlushLimit = 8
    private var drainCoverage = HistoryCoverage.Accumulator()
    private var offloadStepDiagnostics = OffloadStepDiagnostics()
    private var drainDiagnosticSamples: [V18Sample] = []
    private var drainDiagnosticsTruncated = false
    private var retainedHistoricalSamples: [V18Sample] = []
    /// Live R-R is diagnostic-only until a verified sleep/rest window exists.
    /// Never mix it into overnight recovery or bridge missing seconds.
    var liveRRQualityDiagnostic: String {
        let records = archivedLiveRRSamples.sorted { $0.unix < $1.unix }
        guard !records.isEmpty else { return "No archived live R-R packets yet" }
        let beats = records.reduce(0) { $0 + $1.rrIntervalsMS.count }
        var longest = 0
        var current = 0
        var previous: Int?
        for sample in records {
            if let last = previous {
                if sample.unix == last { continue }
                current = sample.unix == last + 1 ? current + 1 : 1
            } else {
                current = 1
            }
            longest = max(longest, current)
            previous = sample.unix
        }
        let coverage = liveRRSourceWindows.coverage(at: Int(Date().timeIntervalSince1970))
        let sources = coverage.map { item in
            let duration = String(format: "%.1f", item.beatDurationSeconds)
            return "\(item.source): \(item.validBeats) plausible beats, \(item.observedSeconds)/300 receipt seconds, \(duration)s beat time, longest \(item.longestContiguousSeconds)s"
        }.joined(separator: " · ")
        let archive = "Live R-R archive: \(beats) beats / \(records.count) seconds; longest contiguous: \(longest)s (not overnight HRV)"
        return sources.isEmpty ? archive : archive + "\nRecent source-separated evidence: " + sources + " (not stress scores)"
    }

    /// Export the exact retained channels for this displayed night and bounded
    /// surrounding context. Only the saved sleep window has staged labels.
    /// The file stays local until the user explicitly shares it.
    @MainActor
    func exportSleepDiagnostics() async throws -> URL {
        let exported = try await prepareSleepDiagnosticsExport(expectedSession: nil)
        return exported.url
    }

    @MainActor
    func exportSleepDiagnosticsWithCoverage(expectedSession: SleepSession) async throws -> SleepDiagnostics.LocalExport {
        try await prepareSleepDiagnosticsExport(expectedSession: expectedSession)
    }

    @MainActor
    private func prepareSleepDiagnosticsExport(expectedSession: SleepSession?) async throws -> SleepDiagnostics.LocalExport {
        guard !isAnalyzingHistory, let session = latestSleepSession else { throw SleepDiagnostics.ExportError.noNight }
        if let expectedSession {
            guard expectedSession == session else { throw CancellationError() }
            try Task.checkCancellation()
        }
        // The in-memory analysis window may start exactly at detected sleep
        // onset. Fetch the preceding 30 minutes from the durable raw archive
        // instead of exporting only the currently retained analysis samples.
        let lookback = 30 * 60
        let lookahead = SleepDiagnostics.maximumPostSleepSeconds
        guard session.startUnix < session.endUnix else { throw SleepDiagnostics.ExportError.noNight }
        let archiveEnd = SleepDiagnostics.contextEnd(session.endUnix, postSleepSeconds: lookahead)
        let (candidateStart, overflow) = session.startUnix.subtractingReportingOverflow(lookback)
        let archiveStart = overflow ? Int.min : candidateStart
        let archiveRows = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[V18Sample], Error>) in
            archiveWriter.samples(from: archiveStart, through: archiveEnd - 1) { result in
                continuation.resume(with: result)
            }
        }
        if let expectedSession {
            guard latestSleepSession == expectedSession else { throw CancellationError() }
            try Task.checkCancellation()
        }
        let samples = HistoricalCaptureRecovery.merged(retainedHistoricalSamples + archiveRows)
            .values.sorted { $0.unix < $1.unix }
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sleep-exports", isDirectory: true)
        let exported = try await Task.detached(priority: .utility) {
            try SleepDiagnostics.writeWithCoverage(samples: samples, session: session, directory: directory,
                                                   preSleepSeconds: lookback, postSleepSeconds: lookahead)
        }.value
        if let expectedSession {
            guard latestSleepSession == expectedSession else { throw CancellationError() }
            try Task.checkCancellation()
        }
        return exported
    }

    @MainActor private var stagingExportInFlight = false

    /// Opt-in replay of the saved sleep window from the durable V18 archive.
    /// Never publishes candidate stages or changes recovery. Return individual
    /// CSV URLs so the owner can share them together without a ZIP dependency.
    @MainActor
    func exportSleepStagingDiagnostics() async throws -> [URL] {
        guard !stagingExportInFlight else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "A staging export is already running."])
        }
        stagingExportInFlight = true
        defer { stagingExportInFlight = false }
        guard !isAnalyzingHistory, !isReconcilingSleepUpgrade,
              let session = latestSleepSession,
              session.endUnix > session.startUnix,
              session.endUnix - session.startUnix <= 24 * 3600 else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: "A saved sleep window of up to 24 hours is required."
            ])
        }
        let period = SleepPeriod(startUnix: session.startUnix, endUnix: session.endUnix - 1,
                                 quietFraction: 0, meanHR: 0, wakeEvents: session.movementBouts)
        let timezone = Calendar.current.timeZone.identifier
        let revision = Bundle.main.object(forInfoDictionaryKey: "StrapBuildRevision") as? String
        let rows = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[V18Sample], Error>) in
            archiveWriter.samples(from: period.startUnix, through: period.endUnix) {
                continuation.resume(with: $0)
            }
        }
        guard latestSleepSession == session, !isAnalyzingHistory, !isReconcilingSleepUpgrade else {
            throw CancellationError()
        }
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sleep-staging-exports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let urls = try await Task.detached(priority: .utility) {
            let provenance = [
                "Source: durable V18 archive; not a snapshot of the original in-memory analysis",
                "Session: \(session.lifecycleID)",
                "Timezone: \(timezone)",
                "Build: \(revision ?? "unknown")",
                "Window: \(period.startUnix)..<\(period.endUnix + 1)",
                "Rows: \(rows.count)",
                "Shadow diagnostics only; not PSG labels or production results"
            ].joined(separator: "\n") + "\n"
            do {
                let names = try SleepStagingDiagnosticsExport.writeDiagnostics(
                    samples: rows, period: period, timezoneIdentifier: timezone,
                    sessionID: session.lifecycleID, to: directory)
                try SleepStagingDiagnosticsExport.write(["provenance.txt": provenance], to: directory)
                // Keep the new export plus two recent older exports. Cleanup is
                // best effort and cannot turn a successful export into a failure.
                _ = try? SleepStagingExportCleanup.prune(root: directory.deletingLastPathComponent(),
                    keepCount: max(0, SleepStagingExportCleanup.defaultKeepCount - 1), keep: [directory])
                return (names + ["provenance.txt"]).sorted().map { directory.appendingPathComponent($0) }
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }.value
        guard latestSleepSession == session, !isAnalyzingHistory, !isReconcilingSleepUpgrade else {
            try? FileManager.default.removeItem(at: directory)
            throw CancellationError()
        }
        return urls
    }

    /// Read the committed supplemental archive off the UI/sync path.
    /// Cancellation propagates to the bounded streaming scan. No writes,
    /// BLE commands or changes to the published sleep/activity scores.
    func recordedSensorEvidence(startUnix: Int, endUnix: Int) async throws -> ArchivedSensorResearch.WindowReport {
        let databaseURL = archiveWriter.databaseURL
        let task = Task.detached(priority: .utility) {
            let database = try HistoryDatabase(url: databaseURL, readOnly: true)
            return try ArchivedSensorResearch.runWindow(database: database,
                startUnix: startUnix, endUnix: endUnix,
                shouldContinue: { !Task.isCancelled })
        }
        return try await withTaskCancellationHandler(operation: {
            try await task.value
        }, onCancel: { task.cancel() })
    }

    func exportActivityDecisions() async throws -> URL {
        guard let end = retainedHistoricalSamples.last?.unix else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [
                NSLocalizedDescriptionKey: "No retained band samples are available to evaluate."
            ])
        }
        let start = end - 24 * 3600 + 1
        let contextStart = start - ActivityDetect.baselineMaxAgeS
        let restingHR = summary?.restingHeartRate
        let maxHR = self.maxHR
        let sleep = (summary?.sleepSessions ?? []).map {
            SleepPeriod(startUnix: $0.startUnix, endUnix: $0.endUnix - 1,
                        quietFraction: 0, meanHR: 0, wakeEvents: $0.movementBouts)
        }
        let rows = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[V18Sample], Error>) in
            archiveWriter.samples(from: contextStart, through: end) { continuation.resume(with: $0) }
        }
        let zone = TimeZone.current.identifier
        let revision = Bundle.main.object(forInfoDictionaryKey: "StrapBuildRevision") as? String
        let databaseURL = archiveWriter.databaseURL
        return try await Task.detached(priority: .utility) {
            struct Report: Encodable {
                let source = "Replay of the last 24 hours of retained V18 history with up to 15 minutes of baseline context"
                let algorithm = "concurrent-evidence-v1"
                let build: String?
                let timezone: String
                let windowStartUnix: Int
                let firstUnix: Int?
                let lastUnix: Int?
                let inputSamples: Int
                let decisions: [ActivityDecision]
                let detected: [ActivitySession]
                let recordedSensorEvidence: ArchivedSensorResearch.WindowReport?
                let note = "Detector replay only. Existing stored activities, edits, and deletions are not modified."
            }
            var decisions: [ActivityDecision] = []
            let detected = ActivityDetect.detect(rows, sleepPeriods: sleep, restingHR: restingHR, maxHR: maxHR) {
                if $0.endUnix >= start { decisions.append($0) }
            }
            // A supplemental read must never block the existing diagnostic export.
            let evidence = try? ArchivedSensorResearch.runWindow(database: HistoryDatabase(url: databaseURL, readOnly: true),
                startUnix: start, endUnix: end + 1)
            let report = Report(build: revision, timezone: zone, windowStartUnix: start,
                                firstUnix: rows.first?.unix, lastUnix: rows.last?.unix,
                                inputSamples: rows.count, decisions: decisions,
                                detected: detected.filter { $0.endUnix >= start },
                                recordedSensorEvidence: evidence)
            let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("activity-diagnostics", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try DerivedDiagnosticReportCache.write(encoder.encode(report), kind: .activity,
                prefix: "activity-decisions", directory: directory)
        }.value
    }

    /// Export anonymized passive per-layer pipeline diagnostics (BLE notification ->
    /// reassembly/CRC -> parsed inner -> raw JSONL -> decoder) plus missing-frame stage
    /// without storing peripheral UUIDs, serial numbers, or personal biometrics.
    func exportPipelineDiagnostics() throws -> URL {
        publishPipelineDiagnostics(force: true)
        struct ExportPayload: Codable {
            let build: String?
            let missingRawIMUStage: String
            let rawCaptureFileName: String?
            let historyCaptureFileName: String?
            let type43Frames: Int
            let type51Frames: Int
            let type52Frames: Int
            let memfaultChunks: Int
            let memfaultBytes: Int
            let pipeline: RawPipelineDiagnostics
        }
        let payload = ExportPayload(
            build: Bundle.main.object(forInfoDictionaryKey: "StrapBuildRevision") as? String,
            missingRawIMUStage: pendingPipelineDiagnostics.diagnoseRawIMUPipeline().rawValue,
            rawCaptureFileName: lastRawCapturePath.map { URL(fileURLWithPath: $0).lastPathComponent },
            historyCaptureFileName: lastCapturePath.map { URL(fileURLWithPath: $0).lastPathComponent },
            type43Frames: pendingNativeRoutes.type43Frames,
            type51Frames: pendingNativeRoutes.type51Frames,
            type52Frames: pendingNativeRoutes.type52Frames,
            memfaultChunks: pendingNativeRoutes.memfaultChunks,
            memfaultBytes: pendingNativeRoutes.memfaultBytes,
            pipeline: pendingPipelineDiagnostics
        )
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pipeline-diagnostics", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try DerivedDiagnosticReportCache.write(encoder.encode(payload), kind: .pipeline,
            prefix: "raw-pipeline-diagnostics", directory: directory)
    }

    private var historicalArchiveURL: URL {
        customArchiveURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("strap-history-v18.json")
    }

    @MainActor
    func archivedECGSegments() async throws -> [ArchivedECGSegment] {
        guard let source = activeRevisionDeviceID else { return [] }
        let databaseURL = archiveWriter.databaseURL
        let segments = try await Task.detached(priority: .utility) {
            try ArchivedECGSegment.latest(in: databaseURL, source: source)
        }.value
        try Task.checkCancellation()
        guard activeRevisionDeviceID == source else { throw CancellationError() }
        return segments
    }

    private var capturesDirectoryURL: URL {
        customCaptureDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("captures", isDirectory: true)
    }

    /// Called only after the ledger actor has completed its read/write. Keep
    /// the Home display, existing workout card and WidgetKit App Group snapshot
    /// consistent with the same measured band-counter observation.
    @MainActor
    private func applyCapturedStepSnapshot(_ captured: DailyStepLedger.TodaySnapshot, now: Date) {
        capturedTodayFromLedger = captured.steps
        capturedTodayStepAt = captured.lastObservedAt
        capturedTodayIncreaseAt = captured.lastIncreaseAt
        capturedTodayLedgerDayKey = JournalStore.dayKey(for: now)

        let today = JournalStore.dayKey(for: now)
        let archived = days.first(where: { $0.dateKey == today })?.steps
        let count = DailyStepLedger.bestRecordedMinimum(archive: archived, ledger: captured.steps)
        let snapshot = StepWidgetSnapshot(
            recordedDayKey: today, recordedMinimum: count, lastObservedAt: captured.lastObservedAt,
            lastIncreaseAt: captured.lastIncreaseAt,
            connectedAtWrite: isConnected, writtenAt: now
        )
        if !snapshot.hasSameReading(as: StepWidgetSnapshot.load()), snapshot.save() {
            stepWidgetCoalescer.requestReload {
                WidgetCenter.shared.reloadTimelines(ofKind: StepWidgetSnapshot.widgetKind)
            }
        }

        let phase = WorkoutRecorder.shared.phase
        let workoutActive = phase == .recording || phase == .paused
        // The workout coordinator observes the published ledger snapshot and
        // sends one coherent ActivityKit state (HR, steps, calories and strain).
        // Do not refresh stale HR through a second step-only update.
        let measuredHR = LiveHeartRateState.fresh(
            liveHeartRate, receivedAt: lastLiveHRAt, connected: isConnected, now: now
        )
        let estimatedStrain = liveDayStrainDateKey == today ? liveDayStrain : nil
        CapturedStepsLiveActivityController.shared.reconcile(
            snapshot, workoutActive: workoutActive,
            heartRate: measuredHR, estimatedStrain: estimatedStrain
        )
    }

    /// Read transaction-owned source receipts across relaunch, calendar
    /// midnight and timezone change. The old preference ledger remains intact
    /// but is not proof of a current device or a successfully committed retry.
    func refreshRecordedTodaySteps() {
        stepLedgerUpdateGeneration &+= 1
        let source = stepLedgerPresentationSource
        let now = Date()
        let calendar = Calendar.current
        let day = JournalStore.dayKey(for: now, calendar: calendar)
        if capturedTodayLedgerSource != source || capturedTodayLedgerTimeZone != calendar.timeZone ||
            capturedTodayLedgerDayKey != day {
            capturedTodayLedgerSource = source
            capturedTodayLedgerTimeZone = calendar.timeZone
            capturedTodayFromLedger = nil
            capturedTodayStepAt = nil
            capturedTodayIncreaseAt = nil
            capturedTodayLedgerDayKey = day
            // A nil-only clear is not a read result. A repeated refresh of
            // this same scope must not strand the preceding widget reading.
            // Never overwrite a subsequently accepted current result.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stepLedgerPresentationSource == source,
                      self.capturedTodayLedgerSource == source,
                      self.capturedTodayLedgerTimeZone == calendar.timeZone,
                      Calendar.current.timeZone == calendar.timeZone,
                      self.capturedTodayLedgerDayKey == day,
                      JournalStore.dayKey(for: Date()) == day,
                      self.capturedTodayFromLedger == nil, self.capturedTodayStepAt == nil else { return }
                self.applyCapturedStepSnapshot(.init(steps: nil, lastObservedAt: nil, lastIncreaseAt: nil), now: now)
            }
        }
        guard source != nil else {
            stepLedgerRefreshPending = false
            return
        }
        if stepLedgerReadInFlight {
            stepLedgerRefreshPending = true
            return
        }
        startDurableStepRead()
    }

    private func startDurableStepRead() {
        guard !stepLedgerReadInFlight, let source = stepLedgerPresentationSource else { return }
        stepLedgerReadInFlight = true
        stepLedgerRefreshPending = false
        let generation = stepLedgerUpdateGeneration
        let now = Date()
        let calendar = Calendar.current
        let day = JournalStore.dayKey(for: now, calendar: calendar)
        let databaseURL = archiveWriter.databaseURL
        // A bounded WAL read never blocks the ACK owner's serial writer.
        stepLedgerReadQueue.async { [weak self] in
            let result = Result {
                try HistoryDatabase(url: databaseURL, readOnly: true)
                    .durableStepSnapshot(source: source, now: now, calendar: calendar)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.stepLedgerReadInFlight = false
                if self.stepLedgerUpdateGeneration == generation,
                   self.stepLedgerPresentationSource == source,
                   Calendar.current.timeZone == calendar.timeZone,
                   JournalStore.dayKey(for: Date()) == day {
                    self.capturedTodayLedgerSource = source
                    self.capturedTodayLedgerTimeZone = calendar.timeZone
                    switch result {
                    case .success(let snapshot):
                        self.applyCapturedStepSnapshot(snapshot, now: now)
                    case .failure:
                        // Missing old schema or an unavailable read cannot
                        // certify stale source evidence. Raw sync is separate.
                        self.applyCapturedStepSnapshot(.init(steps: nil, lastObservedAt: nil, lastIncreaseAt: nil), now: now)
                    }
                }
                if self.stepLedgerRefreshPending { self.startDurableStepRead() }
            }
        }
    }

    // Preserve the distinction between a completed read, clean persistence
    // with no verified empty-drain frontier, and a terminal failure.
    enum HistoryArchiveMergeOutcome: Equatable {
        case hydrated
        case persistedOnly(verifiedEmptyDrainFrontierUnix: Int?)
        // Committed raw data survives, but the local analysis read failed.
        // This is not an eligible transfer-completion or freshness outcome.
        case committedHydrationFailed
        case failed

        var didHydrate: Bool { self == .hydrated }
        var durablyClean: Bool {
            switch self {
            case .hydrated, .persistedOnly: return true
            case .committedHydrationFailed, .failed: return false
            }
        }
        var verifiedEmptyDrainFrontierUnix: Int? {
            if case .persistedOnly(let frontier) = self { return frontier }
            return nil
        }
    }

    private func continueAfterHydratedArchive(_ outcome: HistoryArchiveMergeOutcome, _ continuation: () -> Void) {
        guard outcome.didHydrate else {
            historyNeedsHydration = true
            metricsRefreshPending = true
            return
        }
        continuation()
    }

    /// Serial disk work never blocks BLE callbacks or SwiftUI. The writer owns
    /// the latest archive so recovery and a live drain cannot overwrite each other.
    private func mergeHistoricalArchive(
        _ incoming: [V18Sample], retriesRemaining: Int = 2, historyGeneration: Int? = nil,
        stepEvidenceSource: String? = nil, persistOnly: Bool = false, emptyDrainDeviceID: String? = nil,
        emptyDrainRecheck: HistoricalArchiveWriter.WarmEmptyDrainRecheck? = nil,
        completion: @escaping (HistoryArchiveMergeOutcome) -> Void
    ) {
        pendingArchiveWrites += 1
        isSavingHistory = true
        updateHistoryResearchAvailability()
        func releaseWriterSlot(_ owner: BandLink) {
            owner.pendingArchiveWrites -= 1
            owner.isSavingHistory = owner.pendingArchiveWrites > 0
            if !owner.isSavingHistory {
                // Let the merge callback schedule canonical/morning work first.
                DispatchQueue.main.async { [weak owner] in
                    owner?.updateHistoryResearchAvailability()
                    owner?.resumePendingCanonicalProjectionProbe()
                }
            }
        }
        func retry(_ owner: BandLink, delayed: Bool) {
            let enqueue = { [weak owner] in
                guard let owner else {
                    completion(.failed)
                    return
                }
                // Keep the slot reserved until its replacement is enqueued.
                owner.pendingArchiveWrites -= 1
                owner.mergeHistoricalArchive([], retriesRemaining: retriesRemaining - 1,
                    historyGeneration: historyGeneration, stepEvidenceSource: stepEvidenceSource,
                    persistOnly: persistOnly, emptyDrainDeviceID: emptyDrainDeviceID, emptyDrainRecheck: emptyDrainRecheck,
                    completion: completion)
            }
            if delayed {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: enqueue)
            } else {
                enqueue()
            }
        }
        func retryFailedRevisionHandoff(_ owner: BandLink) -> Bool {
            // An earlier queued write can fail after this attempt took its snapshot.
            // A successful empty write cannot retire that failed batch.
            guard retriesRemaining > 0, owner.pendingRevisionEntries.contains(where: {
                $0.persistenceFailed && $0.handoffSequence == nil
            }) else { return false }
            retry(owner, delayed: false)
            return true
        }
        func recordPersistOnlyCommit(_ owner: BandLink, progress: HistoryDatabase.CommitProgress,
                                     revisionHandoff: RevisionHandoff) {
            owner.completeRevisionHandoff(revisionHandoff, succeeded: true)
            owner.hasUnsavedArchiveRecords = owner.revisionPersistenceFailed
            if progress.newestInserted != nil || progress.changed > 0 || !incoming.isEmpty {
                owner.retainedHistoryRevision &+= 1
            }
            if historyGeneration == owner.historySyncGeneration { owner.noteInsertedHistory(progress) }
            if revisionHandoff.hasBatches {
                owner.hydrateRevisionEvidenceSnapshot(force: true)
            } else {
                owner.hydrateRevisionEvidenceIfNeeded()
            }
        }
        func completePersistOnly(_ owner: BandLink, progress: HistoryDatabase.CommitProgress,
                                 revisionHandoff: RevisionHandoff) {
            recordPersistOnlyCommit(owner, progress: progress, revisionHandoff: revisionHandoff)
            if retryFailedRevisionHandoff(owner) { return }
            releaseWriterSlot(owner)
            let outcome: HistoryArchiveMergeOutcome = owner.revisionPersistenceFailed
                ? .failed : .persistedOnly(verifiedEmptyDrainFrontierUnix: progress.verifiedEmptyDrainFrontierUnix)
            completion(outcome)
            if outcome.durablyClean, owner.historyForegroundActive {
                if progress.newestInserted != nil || progress.changed > 0 {
                    owner.scheduleMorningMetrics(reason: "checkpoint_persisted")
                }
                owner.recalculateRetainedMetrics()
            }
        }
        // During an active historical drain, checkpoints only persist rows.
        // A full 72-hour JSON hydration is unnecessary until the drain ends.
        if persistOnly || withholdsExtendedHydration || HistoryArchiveMergePolicy.route(foregroundActive: historyForegroundActive,
            drainActive: drainStartedAt != nil, canonicalWorkerActive: canonicalWorkerLease.isActive) == .persistOnly {
            // Commit decoded records without hydrating the 72-hour analysis
            // window while backgrounded or while a drain is running.
            historyNeedsHydration = true
            let revisionHandoff = snapshotPendingRevisionBatchesForArchiveEnqueue()
            archiveWriter.persistRecordsReportingProgress(
                incoming,
                revisionBatches: revisionHandoff.batches, stepEvidenceSource: stepEvidenceSource,
                emptyDrainDeviceID: emptyDrainDeviceID, emptyDrainRecheck: emptyDrainRecheck
            ) { [weak self] result in
                guard let self else {
                    completion(.failed)
                    return
                }
                defer { self.resumePendingForegroundHistory() }
                switch result {
                case .success(let progress):
                    completePersistOnly(self, progress: progress, revisionHandoff: revisionHandoff)
                case .failure(let error):
                    self.completeRevisionHandoff(revisionHandoff, succeeded: false)
                    self.hasUnsavedArchiveRecords = true
                    self.syncBlockedRecoveryAudit(error)
                    self.historySyncError = "History save failed; raw records retained: " + error.localizedDescription
                    if retriesRemaining > 0 {
                        retry(self, delayed: true)
                    } else {
                        releaseWriterSlot(self)
                        completion(.failed)
                    }
                }
            }
            return
        }
        // The serial archive queue reads all previously committed rows.
        // A later persist-only merge will mark hydration pending again.
        historyNeedsHydration = false
        let revisionHandoff = snapshotPendingRevisionBatchesForArchiveEnqueue()
        let hydrationWindow = SleepUpgradeReconciliation.hydrationWindowSeconds(
            upgradePending: upgradeReconciliationPending && upgradeWithholdsStaleScores,
            summary: summary,
            days: days
        )
        archiveWriter.mergeReportingCommitAndHydrationProgress(
            incoming,
            revisionBatches: revisionHandoff.batches, stepEvidenceSource: stepEvidenceSource,
            windowSeconds: hydrationWindow, incremental: true
        ) { [weak self] result in
            guard let self else {
                completion(.failed)
                return
            }
            defer { self.resumePendingForegroundHistory() }
            switch result {
            case .success(let report):
                let merged: (samples: [V18Sample], progress: HistoryDatabase.CommitProgress)
                switch report.hydration {
                case .success(let samples):
                    merged = (samples, report.progress)
                case .failure(let error):
                    self.syncBlockedRecoveryAudit(error)
                    // The writer delivered a successful durable commit receipt.
                    // Retire only its handoff, retain the original analysis
                    // window, and retry hydration under the same slot reservation.
                    self.historyNeedsHydration = true
                    self.metricsRefreshPending = true
                    recordPersistOnlyCommit(self, progress: report.progress, revisionHandoff: revisionHandoff)
                    self.lastMessage = self.revisionPersistenceFailed
                        ? "Local analysis could not load; other archive work remains pending."
                        : "History records saved; the local analysis window could not load. Metrics remain pending."
                    BLEDiagnosticLog.shared.log("history hydration failed after durable commit; retryAvailable=\(retriesRemaining > 0)")
                    if retriesRemaining > 0 {
                        retry(self, delayed: true)
                    } else {
                        releaseWriterSlot(self)
                        // This outcome cannot certify a transfer, empty-drain
                        // frontier, successful analysis, or canonical settlement.
                        completion(self.revisionPersistenceFailed ? .failed : .committedHydrationFailed)
                    }
                    return
                }
                if !HistoryArchiveMergePolicy.mayInstallHydratedWindow(
                    requestedSeconds: hydrationWindow,
                    steadyWindowSeconds: SleepUpgradeReconciliation.steadyHydrationWindowSeconds,
                    extendedHydrationWithheld: self.withholdsExtendedHydration) {
                    // The write already committed; only the late extended
                    // hydration is declined. Do not return .hydrated or
                    // acknowledge a new canonical analysis from this buffer.
                    self.archiveWriter.discardExtendedHydration()
                    self.historyNeedsHydration = true
                    self.metricsRefreshPending = true
                    completePersistOnly(self, progress: merged.progress, revisionHandoff: revisionHandoff)
                    return
                }
                self.completeRevisionHandoff(revisionHandoff, succeeded: true)
                self.hasUnsavedArchiveRecords = self.revisionPersistenceFailed
                let previousCount = self.retainedHistoricalSamples.count
                let previousFirst = self.retainedHistoricalSamples.first?.unix
                let previousLast = self.retainedHistoricalSamples.last?.unix
                self.retainedHistoricalSamples = merged.samples
                self.lastHistoryRecordCount = merged.samples.count
                if merged.progress.newestInserted != nil
                    || merged.progress.changed > 0
                    || merged.samples.count != previousCount
                    || merged.samples.first?.unix != previousFirst
                    || merged.samples.last?.unix != previousLast {
                    self.retainedHistoryRevision &+= 1
                }
                // The global raw hydration has no per-row band ownership.
                // Only transaction-owned source receipts feed the step ledger.
                self.refreshRecordedTodaySteps()
                if historyGeneration == self.historySyncGeneration {
                    self.noteInsertedHistory(merged.progress)
                }
                self.syncRecoveryAuditState()
                self.archiveRevisionCounter += 1
                self.syncAssessmentIdentity()
                self.refreshNativeSensorSnapshot()
                if revisionHandoff.hasBatches {
                    self.hydrateRevisionEvidenceSnapshot(force: true)
                } else {
                    self.hydrateRevisionEvidenceIfNeeded()
                }
                if let devID = self.activeRevisionDeviceID,
                   (!self.completedIMUClassifierEvidence.rows.isEmpty || !self.completedOpticalBursts.isEmpty) {
                    let cachedFrames = self.retainedDeepFramesDeviceID == devID ? self.retainedDeepFrames : []
                    self.refreshRetainedDeepEvidenceReports(
                        expectedDeviceID: devID,
                        expectedGeneration: self.revisionHydrationGeneration,
                        deepFrames: cachedFrames
                    )
                }
                if retryFailedRevisionHandoff(self) { return }
                releaseWriterSlot(self)
                let outcome: HistoryArchiveMergeOutcome = self.revisionPersistenceFailed ? .failed : .hydrated
                if outcome.didHydrate {
                    self.scheduleMorningMetrics(reason: "archive_hydrated")
                } else {
                    self.historyNeedsHydration = true
                    self.metricsRefreshPending = true
                }
                completion(outcome)
                if outcome.didHydrate && !self.isSavingHistory && self.metricsRefreshPending && self.historyForegroundActive {
                    self.recalculateRetainedMetrics()
                }
            case .failure(let error):
                self.completeRevisionHandoff(revisionHandoff, succeeded: false)
                self.historyNeedsHydration = true
                self.hasUnsavedArchiveRecords = true
                self.syncBlockedRecoveryAudit(error)
                self.lastMessage = "History archive save failed: \(error.localizedDescription)"
                self.historySyncError = "History save failed: \(error.localizedDescription). Saved raw data will be retried."
                if retriesRemaining > 0 {
                    retry(self, delayed: true)
                } else {
                    releaseWriterSlot(self)
                    completion(.failed)
                }
            }
        }
    }
    private var drainFrames = 0
    private var historicalRecordFrames = 0
    private var historyBurstAccounting = HistoryBurstFrameAccounting()
    private var drainAcks = 0
    private var drainStartedAt: Date?
    // A history drain can be armed while subscriptions or ATT writes are pending.
    // Neither phase is evidence that SEND_HISTORICAL_DATA reached the band.
    private var historyRequestQueuedAt: Date?
    private var historyRequestWrittenAt: Date?
    private var historyRequestAcceptedAt: Date?
    private var historyRequestExchange: HistoryCommandExchange?
    private var historyRequestDispatchedAt: Date?
    private var historySawDataAfterDispatch = false
    private var historyRangePreflight: HistoryRangePreflight?
    private var historyRangePages: Int?
    private var historyRangeUsedRecords: Int?
    private var historyAbortExchange: HistoryCommandExchange?
    private var historyAckExchange: HistoryCommandExchange?
    private var historyAckTransferGeneration: Int?
    private var historyAbortReason: String?
    private var historyAbortRequiresFreshLink = false
    private var historyAbortDeadline: DispatchWorkItem?
    private var historyRestartWork: DispatchWorkItem?
    private var clockPreflightExchange: HistoryCommandExchange?
    private var preflightAfterContactOff: UInt64?
    private var preflightContactEpoch: UInt64?
    private var preflightContactScope: ExplicitOffEventFence.Scope?
    private var clockPreflightOpcode: UInt8?
    private var clockPreflightConnectionGeneration: UInt64?
    private var clockPreflightDeadline: DispatchWorkItem?
    @Published private var clockPreflightPendingHistoryStart = false
    private var clockPreflightCompletedGeneration: UInt64?
    private var clockPreflightResponse: Gen5ClockResponse?
    private var clockPreflightContinuing = false
    private(set) var clockPreflightLastOutcomeForTesting: String?
    private struct ContactClockReanchor {
        let id: UUID
        let scope: ExplicitOffEventFence.Scope
        let epoch: UInt64
        let offRevision: UInt64
        let startedUptime: TimeInterval
        var sequence: UInt8? = nil
        var exchange: HistoryCommandExchange? = nil
        var response: Gen5ClockResponse? = nil
    }
    private var pendingContactClockEpoch: UInt64?
    private var contactClockReanchor: ContactClockReanchor?
    private var contactClockReanchorDeadline: DispatchWorkItem?
    private var historyRepairAttempts = 0
    private var historyRepairCooldownUntil: Date?
    /// The old repair plan remains authoritative until its non-trimming abort
    /// confirms. Preserve its pre-existing budget if we then elect this narrow
    /// off-body wait instead of the normal reconnect/retry.
    private struct PendingOffBodyBacklogAbort {
        let identity: ForegroundHistoryIntent.ReceiptIdentity
        let incident: HistoryOffloadIncident
        let priorAttempts: Int
        let priorSilentFailures: Int
        let priorError: String?
        // Exact budget mutated by this original abort, not by another path.
        var appliedBudget: OffBodyBacklogRepairBudget?
        var wakeAuthority: OffBodyBacklogRetryLease.WakeAuthority
    }
    private struct OffBodyBacklogRepairBudget: Equatable {
        let attempts: Int
        let silentFailures: Int
        let cooldown: Date?
        let sequenceParked: Bool
    }

    private var offBodyBacklogRepairBudget: OffBodyBacklogRepairBudget {
        .init(attempts: historyRepairAttempts, silentFailures: historySilentOffloadFailures,
              cooldown: historyRepairCooldownUntil, sequenceParked: historySequenceRetryParked)
    }

    private var pendingOffBodyBacklogAbort: PendingOffBodyBacklogAbort?
    @Published private var offBodyBacklogRetryLease: OffBodyBacklogRetryLease?
    private var offBodyBacklogRetryWork: DispatchWorkItem?
    private var offBodyBacklogRetryWakeID: UUID?
    // Link-local evidence: a complete, distinct, CRC-validated burst was held
    // for sequence continuity. A subsequent END-only retry of that same token
    // does not by itself demonstrate that the notification producer is dead.
    private var historySequenceRecoveryToken: [UInt8]?
    private var historyReceiptLink = UUID()
    private var previousBareHistoryEnd: Data?
    private var historyTestPeer: String?
    #if DEBUG
    var historyTailArchiveEnqueuedForTesting: (() -> Void)?
    // An admission-only probe for simulator tests with no CoreBluetooth peer.
    // It must return before any physical command or history state mutation.
    var historyStartAdmissionProbeForTesting: ((Bool) -> Void)?
    #endif
    private var historyBurstValidationToken: [UInt8]?
    private var historyRecoveredMarker = false
    private var historyRecoveredMarkerSequenceCount = 0
    private var historySequenceRetryParked = false
    // Survives ordinary reconnect and cooldown expiry, but not a new band,
    // explicit idle retry or an integrity-qualified completion.
    private var historySilentOffloadFailures = 0
    private var historyCompletionReceived = false
    @Published private var historyCompletionFlushPending = false
    private var historyCompletionCaptureDurable = false
    private var decodingHistoryBatch = false
    private var hasIncompleteHistory = UserDefaults.standard.bool(forKey: Keys.incompleteHistory)
    private var lastFrameAt: Date?
    private var drainTimer: Timer?
    private var liveHRWatchdog: Timer?
    private var pendingHistoryRRRecords = 0
    private var pendingHistoryRRDeclared = 0
    private var pendingHistoryRRAccepted = 0
    private var pendingHistoryRRRejected = 0
    private var pendingHistoryUndecodableFrames = 0
    private var pendingHistoryVersionCounts: [Int: Int] = [:]
    private var lastHRRecoveryAt: Date?
    private var hrRecoveryAttempts = 0
    private var hrDiscoveryRequestedAt: Date?
    private var hrResubscribePending = false
    private var hrSubscribedBeforeBond = false
    @Published private(set) var hrBondConfirmed = false
    private var hrSubscriptionConfirmedAt: Date?
    private(set) var hrConnectedAt: Date?
    private var reconnectWork: DispatchWorkItem?
    private var reconnectWakeID: UUID?
    private var reconnectAttempt = 0
    private static let restoreIdentifier = "com.strap.band.central.v1"
    private static let firmwareRevisionUUID = CBUUID(string: "2A26")
    private var hrCharacteristic: CBCharacteristic?
    private var hrProfileEnabled = false
    private var hrEnableQueued = false

    private var sex: Sex = .unspecified
    private var maxHR: Double?
    private var needHours: Double = 8

    override convenience init() {
        self.init(restoreIdentifier: Self.restoreIdentifier)
    }

    init(restoreIdentifier: String?, captureDirectory: URL? = nil, archiveURL: URL? = nil) {
        self.customCaptureDirectory = captureDirectory
        self.customArchiveURL = archiveURL
        super.init()
        let savedSnapshot: SavedBandMetrics?
        let diskSnapshot = try? BandMetricsStorage.load(support: historicalArchiveURL.deletingLastPathComponent())
        let legacySnapshot = diskSnapshot == nil
            ? UserDefaults.standard.data(forKey: Keys.metricsSnapshot).flatMap { try? JSONDecoder().decode(SavedBandMetrics.self, from: $0) }
            : nil
        if let saved = diskSnapshot ?? legacySnapshot {
            savedSnapshot = saved
            days = saved.days
            summary = saved.summary
            lastSleepAnalysis = saved.sleepAnalysis
            estimatedSleepPerformance = saved.estimatedSleepPerformance
        } else {
            savedSnapshot = nil
            if let data = UserDefaults.standard.data(forKey: Keys.days),
               let saved = try? JSONDecoder().decode([DayMetrics].self, from: data) {
                days = saved
            }
            if let data = UserDefaults.standard.data(forKey: Keys.summary),
               let saved = try? JSONDecoder().decode(CaptureSummary.self, from: data) {
                summary = saved
            }
            if let data = UserDefaults.standard.data(forKey: Keys.sleepAnalysis),
               let saved = try? JSONDecoder().decode(SleepAnalysis.self, from: data) {
                lastSleepAnalysis = saved
            }
            if let data = UserDefaults.standard.data(forKey: BandMetricsStorage.estimateKey) {
                estimatedSleepPerformance = try? JSONDecoder().decode(Double.self, from: data)
            }
        }
        // A force quit can leave the asynchronous snapshot behind the separately
        // saved manual wake receipt. Reconcile before AppStore subscribes to
        // summary; do not reopen the acknowledged night during startup.
        summary = SavedBandMetrics.restoringManualWake(in: summary, defaults: .standard)
        let migratedDays = days.map { day in
            var migrated = day
            migrated.removeStaleOxygenCandidate()
            return migrated
        }
        if migratedDays != days {
            days = migratedDays
            persistMetricsSnapshot()
        } else if diskSnapshot == nil && (savedSnapshot != nil || !days.isEmpty || summary != nil || lastSleepAnalysis != nil || estimatedSleepPerformance != nil) {
            // Commit the recovered snapshot first; retain original preference
            // bytes until the disk transaction and vault preservation succeed.
            persistMetricsSnapshot()
        }
        let currentStamp = SleepUpgradeReconciliation.BuildStamp.current()
        let previousStamp: SleepUpgradeReconciliation.BuildStamp? = UserDefaults.standard
            .data(forKey: Keys.reconciledBuildStamp)
            .flatMap { try? JSONDecoder().decode(SleepUpgradeReconciliation.BuildStamp.self, from: $0) }
        if case .reconcileNeeded(let reason) = SleepUpgradeReconciliation.evaluateLaunch(
            previousStamp: previousStamp,
            currentStamp: currentStamp,
            savedSummary: summary,
            savedDays: days,
            savedSleepAnalysis: lastSleepAnalysis,
            savedEstimatedPerformance: estimatedSleepPerformance
        ) {
            upgradeReconciliationPending = true
            let withholdScores = SleepUpgradeReconciliation.shouldWithholdScoresDuringReconciliation(reason: reason)
            upgradeWithholdsStaleScores = withholdScores
            validatedCurrentNightGeneration = nil
            lastCanonicalReconciliation = nil
            isHistoricalUpgradeReconciling = withholdScores
            isReconcilingSleepUpgrade = withholdScores
            if withholdScores {
                lastSleepAnalysis = nil
                estimatedSleepPerformance = nil
            }
            immediateRecoveryDay = nil
            lastMorningEvaluatedTailUnix = nil
            historyNeedsHydration = true
            metricsRefreshPending = true
            BLEDiagnosticLog.shared.log(
                "sleepUpgradeReconciliationQueued reason=\(reason) revision=\(currentStamp.buildRevision) " +
                "hadSnapshot=\(savedSnapshot != nil)"
            )
        } else if previousStamp == nil, summary == nil, days.isEmpty {
            // Stamp a genuinely clean installation immediately so recording the
            // first night and restarting never triggers legacy_install_without_stamp.
            if let encoded = try? JSONEncoder().encode(currentStamp) {
                UserDefaults.standard.set(encoded, forKey: Keys.reconciledBuildStamp)
            }
        }
        let legacyLiveRR = LegacyLiveRRInput(preferences: UserDefaults.standard.data(forKey: Keys.liveRRArchive))
        // Only the diagnostic tail is retained by BandLink. The writer still
        // receives the entire original input, including pre-tail history.
        archivedLiveRRSamples = (try? legacyLiveRR.diagnosticTail()) ?? []
        archiveWriter.importLegacyLiveRR(legacyLiveRR) { [weak self] result in
            switch result {
            case .success(let count):
                self?.persistedLiveRRCount = count
                self?.liveRRMigrationComplete = true
                self?.liveRRRetryPending = false
            case .failure(let error):
                self?.historySyncError = "Live R-R archive migration failed; original preferences preserved: " + error.localizedDescription
                self?.scheduleLiveRRStorageRetry()
            }
        }
        lastCapturePath = UserDefaults.standard.string(forKey: Keys.capturePath)
        lastRawCapturePath = UserDefaults.standard.string(forKey: Keys.rawCapturePath)
        rawIMUCaptureFeatureEnabled = UserDefaults.standard.bool(forKey: Keys.rawIMUCaptureFeatureEnabled)
        lastHistorySyncAt = UserDefaults.standard.object(forKey: "strap.history.lastComplete.v1") as? Date
        lastPublishedHistorySyncAt = UserDefaults.standard.object(forKey: Keys.lastPublishedHistorySyncAt) as? Date
        acceptedMetricRevision = UserDefaults.standard.integer(forKey: Keys.publishedMetricRevision)
        // A completed archive receipt can outlive a cancelled canonical worker.
        // Reopen only local hydration for a valid unpublished timestamp. A
        // malformed receipt cannot authorize work or a completion on its own.
        if let syncedAt = lastHistorySyncAt,
           lastPublishedHistorySyncAt != syncedAt,
           HistoryArchiveMergePolicy.publicationElapsedMilliseconds(since: syncedAt) != nil {
            retainCanonicalProjectionPending()
        }
        preferredBandID = UserDefaults.standard.string(forKey: Keys.preferredBandID)
        if summary != nil { noteWakeActionPublication(.restored) }
        if let data = UserDefaults.standard.data(forKey: LastBandBatteryReading.storageKey),
           let saved = try? JSONDecoder().decode(LastBandBatteryReading.self, from: data),
           saved.belongs(to: preferredBandID, at: Date()) {
            lastBandBatteryReading = saved
        }
        if customCaptureDirectory == nil, customArchiveURL == nil,
           let data = UserDefaults.standard.data(forKey: Keys.historyOffloadIncident),
           let incident = try? JSONDecoder().decode(HistoryOffloadIncident.self, from: data),
           incident.belongs(to: preferredBandID) {
            storedHistoryOffloadIncident = incident
        }
        if let id = preferredBandID {
            bondRecoveryPausedAt = UserDefaults.standard.object(forKey: Keys.bondRecoveryPausePrefix + id) as? Date
        }
        preferredBandName = UserDefaults.standard.string(forKey: Keys.preferredBandName)
        firmwareRevision = UserDefaults.standard.string(forKey: Keys.cachedFirmware)
        hardwareRevision = UserDefaults.standard.string(forKey: Keys.cachedHardware)
        serialNumber = UserDefaults.standard.string(forKey: Keys.cachedSerial)
        modelNumber = UserDefaults.standard.string(forKey: Keys.cachedModel)
        isBroadcastingHR = UserDefaults.standard.bool(forKey: Keys.broadcastHREnabled)
        if preferredBandID == nil {
            status = .unpaired
            transportLifecycle = .unpaired
        } else {
            transportLifecycle = .disconnected(nil)
        }
        applySavedSleepBounds()
        if let restoreIdentifier {
            central = CBCentralManager(delegate: self, queue: nil,
                options: [CBCentralManagerOptionRestoreIdentifierKey: restoreIdentifier])
        } else {
            central = CBCentralManager(delegate: self, queue: nil)
        }
        // A CoreBluetooth background restoration must not launch a full raw
        // replay or allocate an entire recent history window.
        refreshRecordedTodaySteps()
        hydratePersistedStressMinutesIfNeeded()
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("UIApplicationDidEnterBackgroundNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleApplicationDidEnterBackground()
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("UIApplicationWillEnterForegroundNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleStressDayOrTimezoneChange()
        }
        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleStressDayOrTimezoneChange()
        }
        timezoneChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleStressDayOrTimezoneChange()
        }
        #if canImport(UIKit)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            BLEDiagnosticLog.shared.log("memoryWarning drainActive=\(self.drainStartedAt != nil) captured=\(self.capturedSamples.count) buffered=\(self.capturedSamples.retainedCount) retained=\(self.retainedHistoricalSamples.count) pendingFlushes=\(self.pendingHistoryFlushes)")
            self.handleHistoryMemoryPressure()
        }
        #endif
        thermalWarningObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.handlePowerOrThermalConstraintChange(reason: "thermalState=\(ProcessInfo.processInfo.thermalState.rawValue)")
        }
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.handlePowerOrThermalConstraintChange(reason: "lowPowerMode=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        }
        if restoreIdentifier != nil {
            backgroundSyncEnabled = true
            updateHistoryResearchAvailability()
            BackgroundSyncScheduler.shared.setSyncHandler(
                isEligible: { [weak self] in
                    guard let self else { return false }
                    return self.preferredBandID != nil && !self.explicitlyDisconnected && !self.isBondRecoveryPauseActive()
                },
                onExpiration: { [weak self] sessionID in
                    DispatchQueue.main.async {
                        guard let self, self.backgroundSyncSession?.id == sessionID else { return }
                        defer {
                            if self.backgroundSyncSession?.id == sessionID {
                                self.backgroundSyncSession = nil
                            }
                        }
                        self.performanceMetrics.backgroundSyncExpirations += 1
                        self.pendingBackgroundSyncReadyTimeout?.cancel()
                        self.pendingBackgroundSyncReadyTimeout = nil
                        // A finished drain can still hold its completion in a
                        // tail-write callback. Expiring that task must not abort
                        // an unrelated new drain or recovery.
                        guard self.backgroundSyncCompletion != nil else { return }
                        if self.historyForegroundActive {
                            self.backgroundSyncCompletion = nil
                            return
                        }
                        if self.historyRecoveryRunning {
                            self.historyRecoveryPending = true
                            self.recoveryCancellation?.cancel()
                        }
                        self.cancelHistoricalBackfill()
                        if self.drainStartedAt != nil {
                            self.sendHistoricalAbortIfConnected()
                            self.finishDrain(reason: "background execution expired", restoreConnectedState: false)
                        } else {
                            if !self.pendingRevisionEntries.isEmpty {
                                self.flushLivePendingRevisionsNow(forceHydrate: false)
                            }
                            _ = self.backgroundSyncCompletion?(false)
                            self.backgroundSyncCompletion = nil
                        }
                    }
                }
            ) { [weak self] session, completion in
                DispatchQueue.main.async {
                    guard session.isActive else { return }
                    guard let self else { _ = completion(false); return }
                    self.performanceMetrics.backgroundSyncAttempts += 1
                    self.pendingBackgroundSyncReadyTimeout?.cancel()
                    self.pendingBackgroundSyncReadyTimeout = nil
                    _ = self.backgroundSyncCompletion?(false)
                    self.backgroundSyncSession = session
                    self.backgroundSyncCompletion = { [weak self] success in
                        let accepted = completion(success)
                        if accepted, self?.backgroundSyncSession?.id == session.id {
                            self?.backgroundSyncSession = nil
                        }
                        return accepted
                    }
                    // Adopt an already-active drain instead of rejecting the task
                    // while historical persistence is legitimately running.
                    if self.drainStartedAt != nil {
                        self.performanceMetrics.backgroundSyncAdoptedActiveDrain += 1
                        BLEDiagnosticLog.shared.log("bgSync adopted active historical drain gen=\(self.historySyncGeneration)")
                        return
                    }
                    if self.status.isReady {
                        self.readHistory()
                        if self.drainStartedAt == nil && !self.clockPreflightPendingHistoryStart {
                            let pending = self.backgroundSyncCompletion
                            self.backgroundSyncCompletion = nil
                            _ = pending?(false)
                        }
                        return
                    }
                    // Wait boundedly when iOS wakes CoreBluetooth in the background while
                    // state restoration / HELLO handshake is actively finishing.
                    guard self.preferredBandID != nil, !self.explicitlyDisconnected else {
                        let pending = self.backgroundSyncCompletion
                        self.backgroundSyncCompletion = nil
                        _ = pending?(false)
                        return
                    }
                    self.performanceMetrics.backgroundSyncDeferredPendingReady += 1
                    if self.central.state == .poweredOn {
                        self.autoConnectIfNeeded()
                    }
                    self.pendingBackgroundSyncReadyTimeout?.cancel()
                    let waitWork = DispatchWorkItem { [weak self] in
                        guard let self, session.isActive, self.backgroundSyncSession?.id == session.id,
                              !self.status.isReady, self.drainStartedAt == nil else { return }
                        let pending = self.backgroundSyncCompletion
                        self.backgroundSyncCompletion = nil
                        _ = pending?(false)
                    }
                    self.pendingBackgroundSyncReadyTimeout = waitWork
                    DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: waitWork)
                }
            }
            let hasPendingWork = hasIncompleteHistory || hasUnsavedArchiveRecords || !pendingRevisionEntries.isEmpty
            let allowOpportunistic = hasPendingWork || refreshPowerBudgetPolicy().allowOpportunisticBackgroundMaintenance
            BackgroundSyncScheduler.shared.scheduleIfPermitted(
                isPaired: preferredBandID != nil && !explicitlyDisconnected && allowOpportunistic
            )
        }
    }

    deinit {
        if let thermalWarningObserver {
            NotificationCenter.default.removeObserver(thermalWarningObserver)
        }
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
        }
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
        if let dayChangeObserver {
            NotificationCenter.default.removeObserver(dayChangeObserver)
        }
        if let timezoneChangeObserver {
            NotificationCenter.default.removeObserver(timezoneChangeObserver)
        }
        restoredConnectingDeadline?.cancel()
        restoredConnectingDeadline = nil
        rawCaptureDeadline?.cancel()
        rawCaptureWriter?.close()
        automaticSyncTimer?.invalidate()
        drainTimer?.invalidate()
        liveHRWatchdog?.invalidate()
        #if DEBUG
        uiStressTimer?.invalidate()
        #endif
        reconnectWork?.cancel()
        scanTimeout?.cancel()
        pickerTimeout?.cancel()
        commandDeadline?.cancel()
        handshakeDeadline?.cancel()
        liveRevisionFlushWork?.cancel()
        historicalBackfillWork?.cancel()
        historicalBackfillCancellation?.cancel()
        memoryPressureRelief?.cancel()
        deepReportCancellation?.cancel()
        revisionHydrationCancellation?.cancel()
        historyAbortDeadline?.cancel()
        historyRestartWork?.cancel()
        offBodyBacklogRetryWork?.cancel()
        clockPreflightDeadline?.cancel()
        contactClockReanchorDeadline?.cancel()
        analysisCancellation?.cancel()
        recoveryCancellation?.cancel()
        captureWriter?.close()
    }

    /// Explicit local owner action, not an automatic inference of historical ownership.
    /// Capture registration is serialized with the archive writer; ordinary bounded
    /// replay performs all actual frame validation, deduplication and persistence.
    func readOwnerLegacyBackfillProgress(
        completion: @escaping (Result<HistoryDatabase.OwnerLegacyBackfillProgress, Error>) -> Void
    ) {
        guard let source = preferredBandID, !source.isEmpty, pendingPairID == nil else {
            completion(.failure(HistoryDatabase.Failure(message: "No confirmed paired band.")))
            return
        }
        archiveWriter.ownerLegacyBackfillProgress(source: source) { [weak self] result in
            guard let self, self.preferredBandID == source, self.pendingPairID == nil else {
                completion(.failure(HistoryDatabase.Failure(message: "Paired band changed. Refresh recovery progress.")))
                return
            }
            completion(result)
        }
    }

    func recoverOwnerConfirmedLegacyCaptures(completion: @escaping (Result<Int, Error>) -> Void) {
        guard historyForegroundActive, let source = preferredBandID,
              pendingPairID == nil, !source.isEmpty,
              !historyRecoveryRunning, !historicalBackfillRunning,
              drainStartedAt == nil, !isSavingHistory, !isAnalyzingHistory,
              !upgradeReconciliationPending, captureWriter == nil, rawCaptureWriter == nil else {
            completion(.failure(HistoryDatabase.Failure(message:
                "Finish sync and analysis before recovering legacy captures.")))
            return
        }
        cancelHistoricalBackfill()
        // Exclude recently created or recently closed captures. Future captures
        // must acquire their own runtime source registration.
        let cutoff = Date().addingTimeInterval(-300)
        archiveWriter.registerOwnerConfirmedLegacyCaptures(
            directory: capturesDirectoryURL, source: source, cutoff: cutoff
        ) { [weak self] result in
            guard let self else { return }
            if case .success(let count) = result, count > 0 {
                self.historyRecoveryPending = true
                self.historicalBackfillPending = true
                self.revisionHydratedDeviceID = nil
                if self.historyForegroundActive, self.drainStartedAt == nil,
                   self.preferredBandID == source {
                    self.recoverSavedCaptures()
                }
            }
            completion(result)
        }
    }

    var stressDeviceID: String? {
        activeRevisionDeviceID
    }

    // Resolve identity at read time as well as at hydration. A pending pair
    // must not see live-derived rows from a previously verified band.
    func stressPresentation(now: Date) -> StressMonitorPresentation {
        let rows = persistedStressDeviceID == stressDeviceID ? persistedStressMinutes
            : persistedStressMinutes.filter { !$0.usesLiveTransport }
        let verified = verifiedV2StressToken != nil && hrBondConfirmed
            && verifiedV2StressToken == LiveRRRecord.stressDeviceToken(stressDeviceID)
        let stamp = Int(now.timeIntervalSince1970)
        let verifiedCoverage = verified
            ? (verifiedV2StressWindows.coverage(at: stamp).map(\.observedSeconds).max() ?? 0) : 0
        let generalCoverage = liveRRSourceWindows.coverage(at: stamp).map(\.observedSeconds).max() ?? 0
        return StressMonitorPresentation(
            v2: stressEngineV2,
            persistedMinutes: rows,
            legacy: stress,
            legacySeries: summary?.stressSeries ?? [],
            now: now,
            provisionalLive: liveStressConnected && verified ? liveStressEstimate : nil,
            metricsPending: isCanonicalMetricsPending,
            lastHistorySyncAt: lastHistorySyncAt,
            lastPublishedAt: lastPublishedHistorySyncAt,
            dataThroughUnix: retainedHistoricalSamples.last?.unix,
            acceptedMetricRevision: acceptedMetricRevision > 0 ? acceptedMetricRevision : nil,
            verifiedLiveCoverageSeconds: verifiedCoverage,
            generalLiveCoverageSeconds: generalCoverage,
            streamDiagnosticReason: rrStreamDiagnostics.reason
        )
    }

    func hydratePersistedStressMinutesIfNeeded(force: Bool = false, now: Date = Date(), calendar: Calendar = .current) {
        let dayKey = JournalStore.dayKey(for: now, calendar: calendar)
        let tzID = calendar.timeZone.identifier
        let deviceSnapshot = stressDeviceID
        if !force, !stressHydrationPending,
           persistedStressDayKey == dayKey,
           persistedStressTimezoneID == tzID,
           persistedStressDeviceID == deviceSnapshot {
            return
        }
        let stamp = Int(now.timeIntervalSince1970)
        if deviceSnapshot != persistedStressDeviceID {
            persistedStressMinutes.removeAll { $0.usesLiveTransport }
        }
        do {
            let db = try HistoryDatabase(url: archiveWriter.databaseURL, readOnly: true)
            let loaded = try db.stressHistoryForDisplay(from: stamp - 86_400, through: stamp,
                                                        deviceID: deviceSnapshot)
            persistedStressMinutes = StressEngineV2.StressMinute.history(
                [loaded, persistedStressMinutes], through: stamp)
            persistedStressDayKey = dayKey
            persistedStressTimezoneID = tzID
            persistedStressDeviceID = deviceSnapshot
            stressHydrationPending = false
        } catch {
            // A locked or not-yet-migrated DB is not a successful empty read.
            // The next foreground activation or accepted analysis retries.
            stressHydrationPending = true
            if !force {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, self.stressHydrationPending else { return }
                    self.hydratePersistedStressMinutesIfNeeded(force: true)
                }
            }
            BLEDiagnosticLog.shared.log("stress hydration deferred: \(error.localizedDescription)")
        }
    }

    /// Called only after the request, sync, device, edit, sleep and tail fences.
    /// Serialize accepted writes without doing SQLite writes on the UI thread.
    private func persistAcceptedStress(_ result: StressEngineV2.Result?, deviceID: String?) {
        guard let result, !result.minutes.isEmpty else {
            hydratePersistedStressMinutesIfNeeded()
            return
        }
        let url = archiveWriter.databaseURL
        stressWriteGeneration += 1
        let generation = stressWriteGeneration
        analysisQueue.async { [weak self] in
            do {
                let db = try HistoryDatabase(url: url)
                let changed = try db.commitStressArchive(result, deviceID: deviceID)
                BLEDiagnosticLog.shared.log("stress persist changed=\(changed) total=\(result.minutes.count)")
            } catch {
                BLEDiagnosticLog.shared.log("stress persist failed: \(error.localizedDescription)")
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stressWriteGeneration == generation,
                      self.stressDeviceID == deviceID else { return }
                self.hydratePersistedStressMinutesIfNeeded(force: true)
            }
        }
    }

    func handleStressDayOrTimezoneChange(now: Date = Date(), calendar: Calendar = .current) {
        let dayKey = JournalStore.dayKey(for: now, calendar: calendar)
        let tzID = calendar.timeZone.identifier
        let deviceSnapshot = stressDeviceID
        let changed = stressHydrationPending || persistedStressDayKey != dayKey
            || persistedStressTimezoneID != tzID
            || persistedStressDeviceID != deviceSnapshot
        if changed {
            hydratePersistedStressMinutesIfNeeded(force: true, now: now, calendar: calendar)
        }
        if let lastLive = liveStressEstimate, lastLive.unix > Int(now.timeIntervalSince1970) {
            liveStressEstimate = nil
        }
    }

    /// Lane 1 (foreground/current-day): recover only recent (<= 72h) raw captures
    /// serialized on `archiveWriter.queue` so current-day Sleep/Recovery is never
    /// blocked behind multi-week historical capture backlogs.
    private func recoverSavedCaptures() {
        guard historyForegroundActive, historyRecoveryPending, !historyRecoveryRunning,
              drainStartedAt == nil, !isAnalyzingHistory else { return }
        historyRecoveryPending = false
        historyRecoveryRunning = true
        consecutiveForegroundRecoverySlices += 1
        updateHistoryResearchAvailability()
        let ownerAtStart = canonicalProjectionOwner
        let connectionAtStart = connectionGeneration
        let syncAtStart = historySyncGeneration
        let cancellation = HistoryAnalysisCancellation()
        recoveryCancellation = cancellation
        let directory = capturesDirectoryURL
        let sliceAttempt = consecutiveForegroundRecoverySlices
        let sliceAdmittedUptime = ProcessInfo.processInfo.systemUptime
        BLEDiagnosticLog.shared.log(
            "history recovery slice outcome=admitted attempt=\(sliceAttempt) cap=\(Self.maxForegroundRecoverySlicesPerCycle) " +
            "uptimeS=\(sliceAdmittedUptime) saving=\(isSavingHistory) canonicalLease=\(canonicalWorkerLease.isActive)"
        )
        archiveWriter.replayCapturesSlice(
            directory: directory,
            budget: .backgroundDefault,
            scope: .recentOnly(maxAgeSeconds: 72 * 3600),
            shouldContinue: { !cancellation.isCancelled }
        ) { [weak self] result in
            guard let self, self.recoveryCancellation === cancellation else { return }
            let sliceCallbackUptime = ProcessInfo.processInfo.systemUptime
            let pendingReasserted = self.historyRecoveryPending
            let cancelledAtCallback = cancellation.isCancelled
            self.historyRecoveryRunning = false
            self.recoveryCancellation = nil
            defer { self.updateHistoryResearchAvailability() }
            var recoveredV18 = false
            var recoveredRevisions = false
            var scheduledFollowUp = false
            var recoveryFailed = false
            switch result {
            case .success(let audit):
                recoveredV18 = audit.recoveredSamples > 0
                recoveredRevisions = audit.newlyInsertedRevisionRecords > 0
                if recoveredV18 {
                    self.historyNeedsHydration = true
                }
                if recoveredRevisions {
                    self.revisionHydratedDeviceID = nil
                }
                recoveryFailed = audit.failedTransactions > 0
                let needsMoreRecent = !audit.completed || recoveryFailed
                self.historyRecoveryPending = self.historyRecoveryPending || needsMoreRecent
                if !needsMoreRecent {
                    self.consecutiveForegroundRecoverySlices = 0
                }
                if !audit.partialCaptureFiles.isEmpty || audit.failedTransactions > 0 {
                    self.hasIncompleteHistory = true
                    UserDefaults.standard.set(true, forKey: Keys.incompleteHistory)
                    if audit.failedTransactions > 0 {
                        self.incompleteHistoryReason = "Saved capture replay had failed SQLite transactions (\(audit.failedTransactions))"
                    }
                }
                if !needsMoreRecent, !self.historyRecoveryPending, !cancellation.isCancelled,
                   self.historyForegroundActive, self.drainStartedAt == nil,
                   !self.hasIncompleteHistory, !self.hasUnsavedArchiveRecords, !self.historyPersistenceStalled,
                   !self.historyNeedsHydration, !self.metricsRefreshPending,
                   self.upgradeReconciliationPending, self.upgradeCanonicalPublicationCurrent,
                   self.canonicalProjectionOwner == ownerAtStart,
                   self.connectionGeneration == connectionAtStart, self.historySyncGeneration == syncAtStart {
                    self.metricsRefreshPending = true
                }
                if self.historyRecoveryPending, !cancellation.isCancelled, audit.failedTransactions == 0,
                   self.historyForegroundActive, self.drainStartedAt == nil,
                   self.consecutiveForegroundRecoverySlices < Self.maxForegroundRecoverySlicesPerCycle {
                    scheduledFollowUp = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        self?.recoverSavedCaptures()
                    }
                }
            case .failure(let error):
                recoveryFailed = !(error is CancellationError && cancellation.isCancelled)
                self.historySyncError = "Saved capture replay paused: " + error.localizedDescription
                self.historyRecoveryPending = true
                if recoveryFailed { self.consecutiveForegroundRecoverySlices = 0 }
            }
            // Diagnostic only: capture this slice's result before any synchronous
            // re-admission changes the shared flags. Never log capture names, source
            // identities, raw data or error text. Scanned bytes are not durable progress.
            let pendingAfterAudit = self.historyRecoveryPending
            let attemptAfterAudit = self.consecutiveForegroundRecoverySlices
            var disposition = "projection"
            defer {
                let auditFields: String
                switch result {
                case .success(let audit):
                    auditFields = "result=success completed=\(audit.completed) filesProcessed=\(audit.filesProcessed) " +
                        "bytesProcessed=\(audit.bytesProcessed) remainingFiles=\(audit.remainingPendingFiles) " +
                        "recoveredV18=\(audit.recoveredSamples) insertedRevisions=\(audit.newlyInsertedRevisionRecords) " +
                        "failedTx=\(audit.failedTransactions) partialFiles=\(audit.partialCaptureFiles.count) " +
                        "untaggedFiles=\(audit.skippedUntaggedRevisionFiles.count) replacedFiles=\(audit.skippedChangedOrReplacedFiles) " +
                        "conflictingSourceFiles=\(audit.skippedConflictingSourceFiles) errorCount=\(audit.errors.count)"
                case .failure:
                    auditFields = "result=\(recoveryFailed ? "failure" : "cancelled")"
                }
                let elapsedMS = max(0, sliceCallbackUptime - sliceAdmittedUptime) * 1000
                BLEDiagnosticLog.shared.log(
                    "history recovery slice outcome=returned attempt=\(sliceAttempt) uptimeS=\(sliceAdmittedUptime) " +
                    "elapsedMs=\(elapsedMS) cancelled=\(cancelledAtCallback) reasserted=\(pendingReasserted) " +
                    "pendingAfterAudit=\(pendingAfterAudit) attemptAfterAudit=\(attemptAfterAudit) " +
                    "disposition=\(disposition) \(auditFields)"
                )
            }
            guard !recoveryFailed else {
                disposition = "deferred_failure"
                // Keep the failed replay pending for a later independent trigger.
                self.metricsRefreshPending = true
                return
            }
            guard self.historyForegroundActive, self.drainStartedAt == nil else {
                disposition = self.historyForegroundActive ? "deferred_drain" : "deferred_background"
                return
            }
            if self.historyRecoveryPending, cancellation.isCancelled {
                if self.consecutiveForegroundRecoverySlices < Self.maxForegroundRecoverySlicesPerCycle {
                    disposition = "retry_cancelled"
                    self.recoverSavedCaptures()
                } else {
                    disposition = "deferred_cap"
                    self.metricsRefreshPending = true
                }
                return
            }
            if scheduledFollowUp {
                disposition = "followup_scheduled"
                if recoveredRevisions { self.hydrateRevisionEvidenceIfNeeded() }
            } else {
                // A previously committed row can survive relaunch with an
                // older full summary and no newly inserted replay records.
                self.refreshCanonicalProjectionAndContinue()
            }
        }
    }

    private func cancelHistoricalBackfill() {
        historicalBackfillWork?.cancel()
        historicalBackfillWork = nil
        if historicalBackfillRunning {
            historicalBackfillPending = true
            historicalBackfillCancellation?.cancel()
        }
    }

    /// Lane 2 (isolated historical backfill > 72h): runs strictly when foregrounded
    /// and completely idle (no BLE drain, no active archive merge, no sleep/recovery
    /// analysis, no IPA upgrade settlement). Never blocks or retriggers current-day
    /// Sleep/Recovery publication.
    private func scheduleHistoricalBackfillIfIdle(delay: TimeInterval = 1.0) {
        guard historyForegroundActive, allowsHistoryResearch, historicalBackfillPending, !historicalBackfillRunning,
              !deepReportRunning, !morningPassRunning,
              drainStartedAt == nil, !isSavingHistory, !isAnalyzingHistory,
              !historyRecoveryRunning, !historyRecoveryPending, !upgradeReconciliationPending else {
            return
        }
        guard historicalBackfillWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.historicalBackfillWork = nil
            self.runHistoricalBackfillSlice()
        }
        historicalBackfillWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.25, delay), execute: work)
    }

    private func runHistoricalBackfillSlice() {
        guard historyForegroundActive, allowsHistoryResearch, historicalBackfillPending, !historicalBackfillRunning,
              !deepReportRunning, !morningPassRunning,
              drainStartedAt == nil, !isSavingHistory, !isAnalyzingHistory,
              !historyRecoveryRunning, !historyRecoveryPending, !upgradeReconciliationPending else {
            return
        }
        historicalBackfillPending = false
        historicalBackfillRunning = true
        let cancellation = HistoryAnalysisCancellation()
        historicalBackfillCancellation = cancellation
        let directory = capturesDirectoryURL
        archiveWriter.replayCapturesSlice(
            directory: directory,
            budget: .backgroundBacklogSlice,
            scope: .olderBacklog(minAgeSeconds: 72 * 3600),
            shouldContinue: { !cancellation.isCancelled }
        ) { [weak self] result in
            guard let self else { return }
            self.historicalBackfillRunning = false
            self.historicalBackfillCancellation = nil
            switch result {
            case .success(let audit):
                let hasMore = !audit.completed && audit.failedTransactions == 0
                self.historicalBackfillPending = self.historicalBackfillPending || hasMore || audit.failedTransactions > 0
                if audit.newlyInsertedRevisionRecords > 0 {
                    self.revisionHydratedDeviceID = nil
                    self.hydrateRevisionEvidenceIfNeeded()
                }
                self.updateHistoryResearchAvailability()
                if hasMore, !cancellation.isCancelled {
                    self.scheduleHistoricalBackfillIfIdle(delay: 1.0)
                }
            case .failure:
                // Pause old backlog until next foreground activation; never disrupt live sync.
                self.historicalBackfillPending = true
            }
        }
    }

    /// Called only by the active UI lifecycle, not BLE background restoration.
    func historyForegroundDidBecomeActive() {
        let now = Date()
        guard foregroundHistoryIntent.activate(at: now) else { return }
        wakeActionPublicationLogGate = .init()
        hydratePersistedStressMinutesIfNeeded(force: persistedStressMinutes.isEmpty, now: now)
        cancelForegroundHistoryMaintenance()
        if !isConnected { autoConnectIfNeeded() }
        _ = sensorLeaseRegistry.setForeground(true)
        // Let the existing authenticated link enter preflight before lower
        // priority startup commands or archive work are queued.
        let foregroundHeld = resumePendingForegroundHistory()
        if (preferredBandID != nil || isConnected), foregroundLeaseToken == nil {
            foregroundLeaseToken = acquireSensorLease(.foregroundDashboard, reason: "foreground_active")
        } else {
            syncSensorStreamPlan(reason: "foreground_active")
        }
        refreshRecordedTodaySteps()
        if historyPersistenceStalled { historyRecoveryPending = true }
        if drainStartedAt != nil {
            metricsRefreshPending = true
            return
        }
        // The existing maintenance item is also the bounded wake-up for this
        // exact clean completion. Do not replace it with a force-morning pass.
        if foregroundHeld { return }
        // With a saved band, give BLE the first opportunity to enter preflight.
        // Cached metrics are already installed. Local work must still run if the
        // band is unavailable, so bound this deferral independently of BLE.
        let delay = preferredBandID.flatMap(UUID.init(uuidString:)) == nil ? 0.0 : 5.0
        scheduleForegroundHistoryMaintenance(after: delay)
    }

    func historySceneDidBecomeInactive() {
        foregroundHistoryIntent.sceneBecameInactive()
    }

    private func cancelForegroundHistoryMaintenance() {
        ordinaryForegroundHoldArmed = false
        foregroundMaintenanceGeneration &+= 1
        foregroundMaintenanceWork?.cancel()
        foregroundMaintenanceWork = nil
    }

    private func scheduleForegroundHistoryMaintenance(after delay: TimeInterval) {
        cancelForegroundHistoryMaintenance()
        let generation = foregroundMaintenanceGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.foregroundMaintenanceGeneration == generation else { return }
            self.runForegroundHistoryMaintenance()
        }
        foregroundMaintenanceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay), execute: work)
    }

    private var currentForegroundReceiptIdentity: ForegroundHistoryIntent.ReceiptIdentity? {
        guard let scope = authenticatedContactScope else { return nil }
        return .init(peer: scope.peer, connectionGeneration: scope.generation,
                     historyGeneration: historySyncGeneration, clockRevision: scope.clockRevision)
    }

    // The shared transfer cleanliness gate is the existing upgrade hold's
    // predicate. Ordinary work must satisfy additional steady-state proofs.
    private var foregroundReceiptIsClean: Bool {
        !hasIncompleteHistory && !hasUnsavedArchiveRecords
            && !historyPersistenceStalled && !revisionPersistenceFailed && pendingRevisionEntries.isEmpty
            && !historyRecoveryPending && !historyRecoveryRunning && !historyNeedsHydration
            && !isSavingHistory && drainStartedAt == nil && urgentFollowUpReason == nil
            && (conditionPagesBehind ?? 0) <= 0 && firmwareBLELease == nil
            && historyAbortReason == nil && historyRestartWork == nil && historyRepairCooldownUntil == nil
            && !historySequenceRetryParked && !clockPreflightPendingHistoryStart
            && clockPreflightCompletedGeneration == connectionGeneration
            && memoryPressureRelief == nil && !morningPassRunning && !morningPassPending
    }

    private func foregroundDeferralDeadline(nowUptime: TimeInterval) -> TimeInterval? {
        let currentWorker = canonicalWorkerLease.owner == metricsRequest && analysisCancellation?.isCancelled == false
        let currentSnapshotPending = canonicalSnapshotRequest == metricsRequest
        // Preserve the original upgrade-only hold and its priority.
        let clean = upgradeReconciliationPending && upgradeWithholdsStaleScores
            && foregroundReceiptIsClean
        return foregroundHistoryIntent.deferralDeadline(
            nowUptime: nowUptime, receipt: cleanForegroundReceipt,
            currentIdentity: currentForegroundReceiptIdentity, clean: clean,
            canonicalWorkPending: currentWorker || currentSnapshotPending)
    }

    private var currentOrdinaryForegroundCanonicalScope: ForegroundHistoryIntent.CanonicalInputScope? {
        guard let receipt = cleanForegroundReceipt,
              receipt.identity == currentForegroundReceiptIdentity,
              let completedAt = lastHistorySyncAt,
              HistoryArchiveMergePolicy.publicationElapsedMilliseconds(since: completedAt) != nil,
              let first = retainedHistoricalSamples.first?.unix,
              let last = retainedHistoricalSamples.last?.unix, last >= first else { return nil }
        return .init(receipt: receipt, completedAt: completedAt, request: metricsRequest,
                     retainedRevision: retainedHistoryRevision, retainedFirstUnix: first, retainedLastUnix: last,
                     sleepGeneration: sleepPublicationGeneration,
                     correctionRevision: sleepCorrectionRevision, wakeRevision: manualWakeRevision)
    }

    private func ordinaryForegroundDeferralDeadline(nowUptime: TimeInterval) -> TimeInterval? {
        // Never suppress first steady hydration after upgrade settlement,
        // workerless dirty work, an unverified snapshot or a real replay need.
        guard !upgradeReconciliationPending, !upgradeWithholdsStaleScores,
              foregroundReceiptIsClean, !isHistoricalUpgradeReconciling,
              !metricsRefreshPending, !stressHydrationPending,
              !canonicalProjectionProbeInFlight, pendingCanonicalProjectionOwner == nil,
              canonicalRetryAfterWorkerExit == nil, !canonicalDeferredForMorning, morningRecoveryWork == nil,
              !revisionHydrationPending, !revisionHydrationInFlight, !liveRRRetryPending,
              historySyncError == nil, !ingestQuarantined,
              pendingArchiveWrites == 0, pendingHistoryFlushes == 0, !historyCompletionFlushPending,
              summary?.latestSleepPublicationPending == false,
              let currentScope = currentOrdinaryForegroundCanonicalScope,
              let completedAt = lastHistorySyncAt else { return nil }
        let canonicalInputCurrent = upgradeCanonicalPublicationCurrent
            && summary?.firstUnix == currentScope.retainedFirstUnix
            && summary?.lastUnix == currentScope.retainedLastUnix
        let savedCurrent = !canonicalWorkerLease.isActive && !isAnalyzingHistory
            && canonicalSnapshotRequest == nil && canonicalInputCurrent
            && canonicalSleepGeneration > 0 && acceptedMetricRevision == canonicalSleepGeneration
            && lastPublishedHistorySyncAt == completedAt
        // The current request's exact input proof (including the transfer's
        // monotonic receipt) must still match. Before saving, the accepted
        // canonical stamp must also cover the current retained input window.
        let currentWorker = isAnalyzingHistory && canonicalWorkerLease.owner == metricsRequest
            && analysisCancellation?.isCancelled == false
        let currentSnapshot = canonicalSnapshotRequest == metricsRequest && canonicalInputCurrent
        let canonicalWorkCurrent = ordinaryForegroundCanonicalScope == currentScope
            && (currentWorker || currentSnapshot)
        return foregroundHistoryIntent.ordinaryDeferralDeadline(
            nowUptime: nowUptime, receipt: cleanForegroundReceipt,
            currentIdentity: currentForegroundReceiptIdentity, clean: true,
            savedCurrent: savedCurrent, canonicalWorkCurrent: canonicalWorkCurrent)
    }

    // Snapshot only boolean/enum causes before a possible drain mutates state.
    // No raw values, identifiers, packet contents or arbitrary reason strings.
    // At most one ordinary denial per five seconds while work owns a worker
    // or snapshot. A single additional workerless observation can follow a
    // scoped background cancellation, within the original receipt deadline.
    // The result is NEVER a scheduling decision.
    private func foregroundHoldDenialDiagnostic(nowUptime: TimeInterval, linkEligible: Bool) -> String? {
        guard foregroundHistoryIntent.pendingAt != nil,
              nowUptime.isFinite, nowUptime >= 0 else { return nil }
        let ownsWork = canonicalWorkerLease.isActive || canonicalSnapshotRequest != nil
        let workerlessBackgroundScope = !ownsWork && linkEligible
            && backgroundCancelledCanonicalRequestForDiagnostic == metricsRequest
            ? ordinaryForegroundCanonicalScope.flatMap { scope in
                scope.canObserveBackgroundCancellation(currentRequest: metricsRequest,
                    refreshPending: metricsRefreshPending, nowUptime: nowUptime) ? scope : nil
            } : nil
        guard ownsWork || workerlessBackgroundScope != nil else { return nil }
        if workerlessBackgroundScope == nil, let last = lastForegroundHoldDeniedUptime,
           nowUptime < last || nowUptime - last < 5 { return nil }
        // This one-shot observation cannot be lost to the active-worker
        // throttle. Consume only the diagnostic marker, not any work intent.
        if workerlessBackgroundScope != nil {
            backgroundCancelledCanonicalRequestForDiagnostic = nil
        }
        lastForegroundHoldDeniedUptime = nowUptime
        var flags: [String] = []
        if let scope = workerlessBackgroundScope {
            flags.append("background_cancelled_workerless")
            flags.append("metrics_refresh_pending")
            if scope != currentOrdinaryForegroundCanonicalScope {
                flags.append("background_input_scope_changed")
            }
            if canonicalRetryAfterWorkerExit != nil { flags.append("internal_retry_pending") }
            if stressHydrationPending { flags.append("stress_hydration_pending") }
            if canonicalProjectionProbeInFlight || pendingCanonicalProjectionOwner != nil {
                flags.append("canonical_projection_pending")
            }
            if canonicalDeferredForMorning || morningRecoveryWork != nil {
                flags.append("morning_retry_pending")
            }
            if revisionHydrationPending || revisionHydrationInFlight { flags.append("revision_hydration_pending") }
            if liveRRRetryPending { flags.append("live_rr_retry_pending") }
            if historySyncError != nil || ingestQuarantined { flags.append("sync_error_or_quarantine") }
            if pendingArchiveWrites != 0 || pendingHistoryFlushes != 0 || historyCompletionFlushPending {
                flags.append("archive_callbacks_pending")
            }
            if summary?.latestSleepPublicationPending != false {
                flags.append("sleep_publication_unknown_or_pending")
            }
            if lastPublishedHistorySyncAt != lastHistorySyncAt { flags.append("publication_receipt_mismatch") }
            if conditionPagesBehind == nil { flags.append("backlog_unknown") }
        }
        if !linkEligible { flags.append("link_not_ready") }
        if !upgradeReconciliationPending || !upgradeWithholdsStaleScores { flags.append("not_upgrade") }
        if hasIncompleteHistory { flags.append("incomplete") }
        if hasUnsavedArchiveRecords { flags.append("unsaved") }
        if historyPersistenceStalled { flags.append("persistence_stalled") }
        if revisionPersistenceFailed || !pendingRevisionEntries.isEmpty { flags.append("revision_pending") }
        if historyRecoveryPending || historyRecoveryRunning { flags.append("recovery") }
        if historyNeedsHydration { flags.append("hydration_pending") }
        if isSavingHistory { flags.append("saving") }
        if drainStartedAt != nil { flags.append("drain_active") }
        if urgentFollowUpReason != nil { flags.append("urgent") }
        if (conditionPagesBehind ?? 0) > 0 { flags.append("backlog_positive") }
        if firmwareBLELease != nil { flags.append("firmware_busy") }
        if historyAbortReason != nil || historyRestartWork != nil || historyRepairCooldownUntil != nil
            || historySequenceRetryParked { flags.append("repair_pending") }
        if clockPreflightPendingHistoryStart || clockPreflightCompletedGeneration != connectionGeneration {
            flags.append("clock_preflight")
        }
        if memoryPressureRelief != nil { flags.append("memory_pressure") }
        if morningPassRunning || morningPassPending { flags.append("morning_pending") }
        let currentWorker = canonicalWorkerLease.owner == metricsRequest && analysisCancellation?.isCancelled == false
        let currentSnapshotPending = canonicalSnapshotRequest == metricsRequest
        if !currentWorker && !currentSnapshotPending { flags.append("work_obsolete_or_cancelled") }
        if let receipt = cleanForegroundReceipt {
            if let identity = currentForegroundReceiptIdentity {
                if receipt.identity != identity { flags.append("receipt_scope_mismatch") }
            } else { flags.append("receipt_scope_unavailable") }
            let deadline = receipt.completedUptime + HistorySyncPolicy.foregroundSeconds
            if !receipt.completedUptime.isFinite || receipt.completedUptime < 0
                || nowUptime < receipt.completedUptime || !deadline.isFinite {
                flags.append("receipt_time_invalid")
            } else if nowUptime >= deadline { flags.append("receipt_expired") }
        } else { flags.append("receipt_missing") }
        if flags.isEmpty { flags.append("other_unclassified") }
        return "foreground canonical hold denied uptimeS=\(nowUptime) flags=\(flags.joined(separator: ","))"
    }

    @discardableResult
    private func resumePendingForegroundHistory() -> Bool {
        // A released off-body probe can outlive a busy writer or a denied
        // automatic admission. Let the ordinary automatic gate own this
        // exact probe; do not fall through to another automatic foreground
        // start if power, quarantine or canonical work prevented admission.
        // The existing foreground intent remains pending until a real drain.
        if offBodyBacklogRetryDecision() == .ready {
            resumeOffBodyBacklogRetryIfReady()
            return false
        }
        guard foregroundHistoryIntent.pendingAt != nil, status.isReady,
              !explicitlyDisconnected, !pickerMode, pendingPairID == nil,
              hrBondConfirmed, let peripheral, peripheral.state == .connected,
              peripheral.identifier.uuidString == preferredBandID, commandCharacteristic != nil else {
            if let diagnostic = foregroundHoldDenialDiagnostic(
                nowUptime: ProcessInfo.processInfo.systemUptime, linkEligible: false) {
                BLEDiagnosticLog.shared.log(diagnostic)
            }
            return false
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let deadline = foregroundDeferralDeadline(nowUptime: now) {
            scheduleForegroundHistoryMaintenance(after: deadline - now)
            BLEDiagnosticLog.shared.log("foreground drain deferred: recent clean canonical work remainingMs=\(Int((deadline - now) * 1000))")
            return true
        }
        if let deadline = ordinaryForegroundDeferralDeadline(nowUptime: now) {
            scheduleForegroundHistoryMaintenance(after: deadline - now)
            ordinaryForegroundHoldArmed = true
            BLEDiagnosticLog.shared.log("foreground drain deferred: recent clean steady history remainingMs=\(Int((deadline - now) * 1000))")
            return true
        }
        let denial = foregroundHoldDenialDiagnostic(nowUptime: now, linkEligible: true)
        startDraining()
        if let denial { BLEDiagnosticLog.shared.log(denial) }
        return false
    }

    private func runForegroundHistoryMaintenance() {
        foregroundMaintenanceWork = nil
        ordinaryForegroundHoldArmed = false
        guard historyForegroundActive, drainStartedAt == nil else { return }
        // Recheck all prerequisites at the fixed receipt deadline, or after an
        // earlier terminal callback. While held, the redundant automatic
        // morning pass must not cancel the canonical worker it is protecting.
        if foregroundHistoryIntent.pendingAt != nil, resumePendingForegroundHistory() { return }
        guard drainStartedAt == nil else { return }
        let cached = latestSleepSession
        let today = JournalStore.dayKey(for: Date())
        let cachedToday = cached.map {
            JournalStore.dayKey(for: Date(timeIntervalSince1970: Double($0.endUnix - 1)),
                                calendar: SleepReliabilityV5.wakeDayCalendar(for: $0)) == today
        } == true
        let needsMorningPublish = upgradeReconciliationPending || !cachedToday ||
            (summary?.latestSleepPublicationPending != false) ||
            (lastSleepAnalysis == nil && estimatedSleepPerformance == nil) ||
            recoveryNight == nil
        scheduleMorningMetrics(reason: "foreground", force: needsMorningPublish)
        if historyRecoveryPending {
            // Preserve existing bounded recovery/migration before freshness.
            recoverSavedCaptures()
            updateHistoryResearchAvailability()
        } else {
            refreshCanonicalProjectionAndContinue()
        }
    }

    private func retainCanonicalProjectionPending() {
        historyNeedsHydration = true
        metricsRefreshPending = true
    }

    /// Check the CURRENT full summary rather than the bounded morning sleep
    /// fields. The latter intentionally preserve unrelated telemetry/metrics.
    private func applyCanonicalProjectionTail(_ result: Result<Int?, Error>) -> Bool {
        switch result {
        case .failure:
            retainCanonicalProjectionPending()
            BLEDiagnosticLog.shared.log("canonicalProjectionFreshness outcome=read_failed; saved metrics retained")
            return false
        case .success(let tail):
            let missingCanonicalDay: Bool
            if let tail, let summary, let session = summary.latestSleepSession,
               session.isComplete, !summary.latestSleepPublicationPending,
               session.endUnix > session.startUnix,
               session.endUnix - 1 <= tail,
               session.startUnix >= tail - SleepUpgradeReconciliation.steadyHydrationWindowSeconds,
               JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(session.endUnix - 1)),
                    calendar: SleepReliabilityV5.wakeDayCalendar(for: session)) == JournalStore.dayKey(for: Date()) {
                missingCanonicalDay = DailyAnalysis.recoveryDay(for: session, in: days) == nil
            } else { missingCanonicalDay = false }
            let storedModel = summary?.stressEngineV2?.diagnostics.modelVersion
            let outdatedStressModel = storedModel.map { $0 != StressEngineV2.modelVersion } ?? false
            switch HistoryArchiveMergePolicy.projectionAdmission(verifiedTail: tail, publishedTail: summary?.lastUnix,
                hasSavedMetrics: summary != nil || !days.isEmpty, missingCanonicalDay: missingCanonicalDay,
                outdatedStressModel: outdatedStressModel) {
            case .current:
                return true // never clear another producer's pending work
            case .refresh:
                if let tail, summary?.lastUnix == tail {
                    let stamp = CanonicalSameTailRepair(tail: tail, sessionID: latestSleepSession?.lifecycleID,
                        correction: sleepCorrectionRevision, wake: manualWakeRevision, oldStressModel: storedModel,
                        preferredSource: preferredBandID)
                    // One hint per exact same-tail identity. If legitimate
                    // metrics remain unavailable, don't repeatedly trigger it.
                    // Independent pending work (including failure retry) stays intact.
                    if lastSameTailRepair == stamp { return true }
                    lastSameTailRepair = stamp
                }
                retainCanonicalProjectionPending()
                BLEDiagnosticLog.shared.log("canonicalProjectionFreshness outcome=refresh_required")
                return true
            case .deferred:
                retainCanonicalProjectionPending()
                BLEDiagnosticLog.shared.log("canonicalProjectionFreshness outcome=unverified_archive; saved metrics retained")
                return false
            }
        }
    }

    private func inspectCanonicalProjectionFreshness(completion: @escaping (Bool) -> Void) {
        guard !canonicalProjectionProbeInFlight, historyForegroundActive, drainStartedAt == nil else { return }
        canonicalProjectionProbeInFlight = true
        let preferred = preferredBandID, pendingPair = pendingPairID, source = activeRevisionDeviceID
        let connection = connectionGeneration, sync = historySyncGeneration, retained = retainedHistoryRevision
        updateHistoryResearchAvailability()
        archiveWriter.inspectCanonicalProjectionTail { [weak self] result in
            guard let self else { return }
            self.canonicalProjectionProbeInFlight = false
            defer { self.updateHistoryResearchAvailability() }
            #if DEBUG
            if self.advanceProjectionProbeGenerationForTesting {
                self.advanceProjectionProbeGenerationForTesting = false
                self.historySyncGeneration &+= 1
            }
            #endif
            guard self.preferredBandID == preferred, self.pendingPairID == pendingPair,
                  self.activeRevisionDeviceID == source, self.connectionGeneration == connection,
                  self.historySyncGeneration == sync, self.retainedHistoryRevision == retained,
                  self.historyForegroundActive, self.drainStartedAt == nil, !self.isSavingHistory else {
                // Old read cannot admit a new owner/connection or overlap a
                // new writer. Existing later triggers may inspect again.
                self.retainCanonicalProjectionPending()
                completion(false)
                return
            }
            completion(self.applyCanonicalProjectionTail(result))
        }
    }

    private func refreshCanonicalProjectionAndContinue() {
        guard historyForegroundActive else { return }
        // A second external request during the first read must not be lost.
        pendingCanonicalProjectionOwner = canonicalProjectionOwner
        resumePendingCanonicalProjectionProbe()
    }

    private func resumePendingCanonicalProjectionProbe() {
        guard let requestedOwner = pendingCanonicalProjectionOwner else { return }
        guard requestedOwner == canonicalProjectionOwner else {
            pendingCanonicalProjectionOwner = nil
            return
        }
        guard !canonicalProjectionProbeInFlight, historyForegroundActive,
              drainStartedAt == nil, !isSavingHistory else { return }
        pendingCanonicalProjectionOwner = nil // consume exactly one external intent
        inspectCanonicalProjectionFreshness { [weak self] admitted in
            guard let self else { return }
            // Retry only a separately queued external request, not this
            // result's failure or stale-generation decision. Writer/drain
            // completion may service it later if the lane is still blocked.
            defer { self.resumePendingCanonicalProjectionProbe() }
            #if DEBUG
            if let observer = self.canonicalProjectionProbeObserverForTesting {
                observer(admitted)
                return
            }
            #endif
            guard admitted else { return }
            if self.historyNeedsHydration || self.metricsRefreshPending ||
                (self.summary == nil && !self.retainedHistoricalSamples.isEmpty) {
                self.recalculateRetainedMetrics()
            }
            // The personal R18 freshness probe cannot authorize a device or
            // optional optical metrics. Preserve the existing source gates.
            self.scheduleHistoricalBackfillIfIdle()
            self.hydrateRevisionEvidenceIfNeeded()
        }
    }

    #if DEBUG
    private var uiStressTimer: Timer?
    /// UI regression replay: 250 published mutations/second, without BLE I/O,
    /// sample persistence or changing a user's stored measurements.
    func startUIStressReplay() {
        uiStressTimer?.invalidate()
        var tick = 0
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            guard let self else { return }
            tick += 1
            self.liveHeartRate = 60 + tick % 20
            self.liveHRNotificationCount = tick
            self.historyRRRecords = tick * 100
            self.pendingHistoryRRRecords = tick * 100
            self.historyVersionCounts[18] = tick
            self.pendingHistoryVersionCounts[18] = tick
            self.drainStats = DrainStats(frames: tick * 100, samples: tick * 100, acks: tick)
        }
        RunLoop.main.add(timer, forMode: .common)
        uiStressTimer = timer
    }
    #endif

    // MARK: - Settings

    private var lastRecalculationSettings: String?

    func configure(sex: Sex, maxHR: Double?, restingHR: Double? = nil, needHours: Double) {
        self.sex = sex
        self.maxHR = maxHR
        if let restingHR = restingHR {
            self.configuredRestingHR = restingHR
        }
        self.needHours = needHours
        // Avoid reprocessing the full BLE archive whenever SwiftUI reconfigures
        // the same BandLink instance with unchanged settings.
        let settingsKey = "\(sex)|\(String(describing: maxHR))|\(String(describing: configuredRestingHR))|\(needHours)"
        guard lastRecalculationSettings != settingsKey else { return }
        lastRecalculationSettings = settingsKey
        // Migrate old results and refresh changed settings off the main thread.
        // The versioned session replaces all legacy quiet-fraction totals together.
        recalculateRetainedMetrics()
    }

    /// Rebuild derived scores from the retained raw archive without requiring
    /// another BLE drain. This also migrates cached values after algorithm fixes.
    var sleepPlanningImports: [String: WhoopImportedDay] = [:]
    var isDetectedActivityDeleted: (ActivitySession) -> Bool = { _ in false }

    private enum CanonicalHistoryCancelReason: String {
        case memoryPressure = "memory_pressure"
        case sleepCorrectionReset = "sleep_correction_reset"
        case sleepCorrectionChanged = "sleep_correction_changed"
        case manualWake = "manual_wake"
        case morningForeground = "morning_foreground"
        case morningDurable = "morning_durable"
        case morningManual = "morning_manual"
        case morningOther = "morning_other"
        case background
        case drain
        case savedSleepRestore = "saved_sleep_restore"

        static func forMorning(_ reason: String) -> Self {
            switch reason {
            case "foreground": return .morningForeground
            case "drain_complete", "durable_chunk", "checkpoint_persisted", "archive_hydrated":
                return .morningDurable
            case "manual_retry", "manual_end", "manual_correction": return .morningManual
            default: return .morningOther
            }
        }
    }

    private func cancelCanonicalHistoryAnalysis(_ reason: CanonicalHistoryCancelReason) {
        guard let cancellation = analysisCancellation else { return }
        let first = !cancellation.isCancelled
        // Set the existing cancellation flag before diagnostic I/O. Repeated
        // requests still call cancel, but only the first one records a reason.
        cancellation.cancel()
        guard first, let request = canonicalWorkerLease.owner else { return }
        if reason == .background, let scope = ordinaryForegroundCanonicalScope,
           scope.request == request, request == metricsRequest,
           scope == currentOrdinaryForegroundCanonicalScope {
            backgroundCancelledCanonicalRequestForDiagnostic = request
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        BLEDiagnosticLog.shared.log("history analysis request=\(request) cancelRequested reason=\(reason.rawValue) uptimeS=\(uptime)")
    }

    private func deferCanonicalRetryUntilWorkerExit(request: Int, action: @escaping () -> Void) {
        guard metricsRequest == request else { return }
        if canonicalWorkerLease.owner == request {
            canonicalRetryAfterWorkerExit = (request, action)
        } else {
            action()
        }
    }

    /// Exactly once after the actual serial analysis closure and its earlier
    /// result callback return. Do not equate cancellation/UI dismissal with
    /// release of the captured sensor window.
    private func canonicalWorkerDidExit(request: Int, submitted: Bool, cancelled: Bool) {
        guard canonicalWorkerLease.release(request: request) else { return }
        let releasedAt = ProcessInfo.processInfo.systemUptime
        let cancelledAtRelease = analysisCancellation?.isCancelled == true
        // Record the real queue fence, not UI dismissal or the worker's defer.
        // Run diagnostic I/O after the existing durable retry and follow-ups.
        defer {
            BLEDiagnosticLog.shared.log("history analysis request=\(request) workerLeaseReleased submitted=\(submitted) cancelledAtReturn=\(cancelled) cancelledAtRelease=\(cancelledAtRelease) uptimeS=\(releasedAt)")
        }
        let retry = canonicalRetryAfterWorkerExit
        canonicalRetryAfterWorkerExit = nil
        analysisCancellation = nil
        if !submitted, metricsRequest == request {
            isAnalyzingHistory = false
            historyProgress = nil
            metricsRefreshPending = true
        }
        defer { updateHistoryResearchAvailability() }
        // This flag is archive work, not an analysis request: never leave
        // unsaved raw data waiting for a second metrics computation.
        if historyForegroundActive, hasUnsavedArchiveRecords, !isSavingHistory, drainStartedAt == nil {
            resumeHistoryProcessing()
        }
        resumePendingForegroundHistory()
        if let retry, retry.request == request, metricsRequest == request {
            retry.action()
        } else if metricsRefreshPending && (submitted || cancelled) {
            recalculateRetainedMetrics()
        }
        // Unexpected non-submission remains visibly pending; do not create
        // an endless immediate retry loop without an external trigger.
        if canPresentSavedHistoryAwaitingSleepEvidence { objectWillChange.send() }
    }

    func recalculateRetainedMetrics() {
        guard historyForegroundActive else {
            metricsRefreshPending = true
            return
        }
        if HistoryResearchAdmission.deferCanonical(morningActive: morningPassRunning,
                                                    pressureActive: memoryPressureRelief != nil) {
            metricsRefreshPending = true
            if morningPassRunning { canonicalDeferredForMorning = true }
            return
        }
        guard !canonicalWorkerLease.isActive, !isAnalyzingHistory else {
            metricsRefreshPending = true
            return
        }
        if historyRecoveryRunning {
            metricsRefreshPending = true
            return
        }
        if historyRecoveryPending, drainStartedAt == nil, !isAnalyzingHistory,
           consecutiveForegroundRecoverySlices < Self.maxForegroundRecoverySlicesPerCycle {
            recoverSavedCaptures()
            return
        }
        if historyNeedsHydration {
            guard drainStartedAt == nil, !isSavingHistory, !withholdsExtendedHydration else {
                metricsRefreshPending = true
                return
            }
            historyNeedsHydration = false
            mergeHistoricalArchive([]) { [weak self] outcome in
                guard let self else { return }
                self.continueAfterHydratedArchive(outcome) { self.recalculateRetainedMetrics() }
            }
            return
        }
        guard drainStartedAt == nil, !isSavingHistory else {
            metricsRefreshPending = true
            if drainStartedAt != nil {
                BLEDiagnosticLog.shared.log("analysis deferred: active historical drain in progress")
            }
            return
        }
        // Repeated settings, recovery and drain callbacks request one follow-up,
        // rather than queueing multiple full-night analyses behind stale work.
        cancelHistoricalBackfill()
        cancelDeepReport()
        metricsRequest += 1
        guard !retainedHistoricalSamples.isEmpty else {
            isAnalyzingHistory = false
            metricsRefreshPending = false
            lastCanonicalReconciliation = SleepUpgradeReconciliation.CanonicalReconciliationStamp(
                sleepPublicationGeneration: sleepPublicationGeneration,
                sleepCorrectionRevision: sleepCorrectionRevision,
                manualWakeRevision: manualWakeRevision,
                retainedHistoryRevision: retainedHistoryRevision,
                analyzedFirstUnix: nil,
                analyzedLastUnix: nil
            )
            refreshUpgradePresentationFlags()
            // Presentation may release independently above. Durable pending
            // state is cleared exclusively by the acknowledged snapshot callback.
            attemptUpgradeSettlementIfReady(samples: [])
            return
        }
        fullRecalcRetryAttempts = SleepPublicationGuard.initialFullRecalcRetryAttempts(
            isInternalRetry: nextFullRecalcIsInternalRetry,
            currentAttempts: fullRecalcRetryAttempts
        )
        nextFullRecalcIsInternalRetry = false
        let request = metricsRequest
        guard canonicalWorkerLease.acquire(request: request) else {
            metricsRefreshPending = true
            return
        }
        let sleepGenerationAtStart = sleepPublicationGeneration
        let correctionRevision = sleepCorrectionRevision
        let wakeRevision = manualWakeRevision
        let historyRevisionAtStart = retainedHistoryRevision
        let syncGeneration = historySyncGeneration
        let syncAtStart = lastHistorySyncAt
        ordinaryForegroundCanonicalScope = currentOrdinaryForegroundCanonicalScope
        let upgradeReconcile = upgradeReconciliationPending
        metricsRefreshPending = false
        isAnalyzingHistory = true
        updateHistoryResearchAvailability()
        let began = Date()
        historyProgress = HistoryProgress(stage: .preparing, completed: 0, total: 0, reused: 0,
                                          startedAt: began, lastStepAt: began)
        let databaseURL = archiveWriter.databaseURL
        let samples = retainedHistoricalSamples
        let sexSnapshot = sex
        let maxSnapshot = maxHR
        let needSnapshot = needHours
        let importedNights = sleepPlanningImports
        let calendar = Calendar.current
        let baselineSnapshot = awakeBaseline
        let isActivityDeleted = isDetectedActivityDeleted
        let daysSnapshot = days
        let sessionsSnapshot = summary?.sleepSessions ?? []
        let wakeAuthorityAtStart = wakeAuthoritySnapshot(calendar: calendar)
        let heldWakeAuthority = wakeAuthorityAtStart?.subject.validated
        let wakeAuthorityKeyAtStart = wakeAuthorityAtStart?.key
        let wakeSourceAtStart = confirmedWakeSourceScope
        let wakeOwnerAtStart = canonicalProjectionOwner
        let wakeConnectionAtStart = connectionGeneration
        let wakeCanonicalGenerationAtStart = canonicalSleepGeneration
        let summarySnapshotV3Reference = summary?.stressEngineV3?.reference
        let stressDeviceSnapshot = stressDeviceID
        let wakeConfirmation = summary?.confirmedWakeSessionID
        // User-confirmed wake is separate from sensor-confirmed wake. Retain the
        // confirmation across analysis passes without inventing sensor evidence.
        let manuallyEndedSleepID = UserDefaults.standard.string(forKey: "strap.manuallyEndedSleepSessionID")
        let manuallyEndedAt = UserDefaults.standard.object(forKey: "strap.manuallyEndedSleepAtUnix") as? Int
        let onsetConfirmation = summary?.confirmedOnsetSessionID
        let previousPendingSleepIDs = summary?.unscoredSleepSessionIDs(calendar: calendar) ?? []
        let priorHeldSummary = summary
        let corrections = UserDefaults.standard.dictionary(forKey: SleepCorrectionStore.defaultsKey)
            as? [String: [Int]] ?? [:]
        let cancellation = HistoryAnalysisCancellation()
        analysisCancellation = cancellation
        let workerQueue = analysisQueue
        workerQueue.async(qos: .utility) { [weak self] in
            var submittedResult = false
            defer {
                let submitted = submittedResult
                let cancelled = cancellation.isCancelled
                let outcome = submitted ? "submitted" : (cancelled ? "cancelled" : "not_submitted")
                let footprint = HistoryProcessResources.read().map { String($0.footprintBytes) } ?? "unavailable"
                let returningAt = ProcessInfo.processInfo.systemUptime
                BLEDiagnosticLog.shared.log("history analysis request=\(request) workerOutcome=\(outcome) footprintBytes=\(footprint) workerReturningUptimeS=\(returningAt)")
                CanonicalHistoryWorkerLease.enqueueReleaseFence(on: workerQueue) { [weak self] in
                    self?.canonicalWorkerDidExit(request: request, submitted: submitted, cancelled: cancelled)
                }
            }
            guard !cancellation.isCancelled else { return }
            let cache: HistoryAnalysisCache?
            var cacheSetupError: String?
            do { cache = try HistoryAnalysisCache(url: databaseURL) }
            catch { cache = nil; cacheSetupError = error.localizedDescription }
            var activePhaseStart: (HistoryProgress.Preparation, UInt64)?
            let observePhase: (HistoryProgress.Preparation, HistoryProgress.PreparationOutcome) -> Void = { phase, outcome in
                let now = DispatchTime.now().uptimeNanoseconds
                if outcome == .started { activePhaseStart = (phase, now) }
                let elapsed: String
                if let start = activePhaseStart, start.0 == phase, now >= start.1 {
                    elapsed = String((now - start.1) / 1_000_000)
                } else {
                    elapsed = "unavailable"
                }
                let footprint = HistoryProcessResources.read().map { String($0.footprintBytes) } ?? "unavailable"
                BLEDiagnosticLog.shared.log("history analysis preparation=\(phase) outcome=\(outcome.rawValue) request=\(request) phaseElapsedMs=\(elapsed) footprintBytes=\(footprint)")
                if outcome != .started { activePhaseStart = nil }
            }
            let showPhase: (HistoryProgress.Preparation) -> Void = { [weak self] phase in
                let snapshot = HistoryProgress(stage: .preparing, completed: 0, total: 0, reused: 0,
                    startedAt: began, lastStepAt: Date(), preparation: phase)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.metricsRequest == request, !cancellation.isCancelled else { return }
                    self.historyProgress = snapshot
                }
            }
            var outerTrace = HistoryProgress.PreparationTrace(observe: observePhase)
            defer { outerTrace.finish(.cancelled) }
            let continuing = { !cancellation.isCancelled }
            var reusedNights = 0
            var heldWakeRestage: SleepSession?
            var heldWakeRestagePending = false
            var rebuilt = CaptureSummary.make(
                samples: samples, sex: sexSnapshot, maxHR: maxSnapshot,
                awakeBaseline: baselineSnapshot, sleepCorrections: corrections,
                analysisCache: cache, preparationProgress: showPhase, preparationTrace: observePhase,
                sleepProgress: { completed, total, reused in
                    if reused { reusedNights += 1 }
                    let snapshot = HistoryProgress(stage: .nights, completed: completed, total: total,
                                                   reused: reusedNights, startedAt: began, lastStepAt: Date())
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.metricsRequest == request, !cancellation.isCancelled else { return }
                        self.historyProgress = snapshot
                    }
                },
                sleepTraceSink: { trace in
                    let gate = trace["gate"] as? String ?? "unknown"
                    let verdict = trace["verdict"] as? String ?? "unknown"
                    let detail = trace.keys.sorted().filter { $0 != "gate" && $0 != "verdict" }
                        .compactMap { key in trace[key].map { "\(key)=\($0)" } }
                        .joined(separator: " ")
                    BLEDiagnosticLog.shared.log("sleepDetect gate=\(gate) verdict=\(verdict)\(detail.isEmpty ? "" : " " + detail)")
                }, reuseStressCalibration: true,
                previousSleepSessions: sessionsSnapshot, sleepCalendar: calendar, classificationCalendar: calendar,
                reconcileConfirmedWake: { detected, rows in
                    let disposition = SleepSession.restagingConfirmedWake(authority: heldWakeAuthority,
                        previous: sessionsSnapshot, fresh: detected, samples: rows, overrides: corrections,
                        classificationCalendar: calendar)
                    switch disposition {
                    case .unchanged: return detected
                    case .insufficientCurrentEvidence:
                        // No new authority or stale stage is published by this
                        // narrow complete-restage path. Legacy insufficient
                        // evidence handling remains unchanged by this candidate.
                        BLEDiagnosticLog.shared.log("sleepWakeRestage lane=canonical outcome=insufficient_current_evidence")
                        return detected
                    case .restaged(let refreshed), .provisional(let refreshed):
                        guard let proposed = CaptureSummary.latestPrimaryOvernight(detected, calendar: calendar),
                              proposed.sourceStartUnix == refreshed.sourceStartUnix,
                              proposed.startUnix == refreshed.startUnix,
                              proposed.endUnix >= refreshed.endUnix else { return detected }
                        let restaged = detected.map {
                            max($0.startUnix, refreshed.startUnix) < min($0.endUnix, refreshed.endUnix)
                                ? refreshed : $0
                        }
                        guard CaptureSummary.latestPrimaryOvernight(restaged, calendar: calendar) == refreshed else { return detected }
                        heldWakeRestage = refreshed
                        if case .provisional = disposition { heldWakeRestagePending = true }
                        return restaged
                    }
                },
                priorDays: daysSnapshot, deferStressV2: true, deferStressWindows: true,
                shouldContinue: { !cancellation.isCancelled }
            )
            guard outerTrace.begin(.retainedSessions, shouldContinue: continuing, progress: showPhase) else { return }
            let currentEvaluationSessions = rebuilt.sleepSessions ?? []
            rebuilt.sleepSessions = SleepSession.retainingUncovered(
                previous: sessionsSnapshot, fresh: rebuilt.sleepSessions ?? [],
                coverageStart: rebuilt.firstUnix, coverageEnd: rebuilt.lastUnix,
                samples: samples, overrides: corrections, cache: cache,
                upgradeReconcile: upgradeReconcile, classificationCalendar: calendar
            )
            // A separate retained session must never overwrite the freshly
            // restaged authoritative period after dependent calculations ran.
            if let held = heldWakeRestage {
                // The generic retention policy deliberately preserves an old
                // complete night against incomplete replay. This approved lane
                // instead publishes the actual current pending evaluation while
                // keeping the complete prior result separately, never as fresh.
                guard let corrected = SleepSession.retainingHeldEvaluation(rebuilt.sleepSessions ?? [],
                    held: held, requiresPending: heldWakeRestagePending) else {
                    BLEDiagnosticLog.shared.log("sleepWakeRestage lane=canonical outcome=retention_conflict")
                    return
                }
                rebuilt.sleepSessions = corrected
            }
            let directlyObservedWake = rebuilt.refreshLatestSleepBoundaryEvidence(
                samples: samples, priorOnset: onsetConfirmation, priorWake: wakeConfirmation, calendar: calendar)
            if let session = rebuilt.latestSleepSession(calendar: calendar),
               session.matchesManualWake(sessionID: manuallyEndedSleepID, confirmedAtUnix: manuallyEndedAt) {
                rebuilt.confirmedWakeSessionID = session.lifecycleID
            }
            rebuilt.retainPendingSleepHistory(from: previousPendingSleepIDs, samples: samples, calendar: calendar)
            rebuilt.sleepStaging = rebuilt.latestSleepSession(calendar: calendar)?.staging
            rebuilt.reconcileHeldWakeEvaluations(previous: priorHeldSummary,
                sourceToken: wakeSourceAtStart?.sourceToken, authority: heldWakeAuthority,
                held: heldWakeRestage, requiresPending: heldWakeRestagePending,
                freshlyEvaluated: currentEvaluationSessions, priorDays: daysSnapshot, samples: samples, calendar: calendar)
            var fresh = rebuilt
            let pendingHeldWakeDays = fresh.provisionalHeldWakeDayKeys(calendar: calendar, classificationCalendar: calendar)
            let pendingHeldWakeSessions = fresh.provisionalHeldWakeBoundSessions(calendar: calendar)
            func masksPendingDay(_ day: DayMetrics) -> Bool {
                ProvisionalHeldWakeEvaluation.masksDay(day, primaryPendingDays: pendingHeldWakeDays,
                    pendingSessions: pendingHeldWakeSessions)
            }
            let excludedSleepIDs = fresh.unscoredSleepSessionIDs(calendar: calendar)
            var scoredSessions = (fresh.sleepSessions ?? []).filter { !excludedSleepIDs.contains($0.lifecycleID) }
            var reusedDays = 0
            var collectedCheckpoints: [HistoryAnalysisCache.DailyIncrementalCheckpoint] = []
            var reusedCheckpoints = 0
            var builtCheckpoints = 0
            guard outerTrace.end(shouldContinue: continuing),
                  outerTrace.begin(.dailyIndex, shouldContinue: continuing, progress: showPhase) else { return }
            let daysBegan = Date()
            var firstDayKey: String?
            var freshDays = DailyAnalysis.metrics(
                from: samples, sex: sexSnapshot, maxHR: maxSnapshot,
                calendar: calendar, classificationCalendar: calendar,
                sleepCorrections: corrections, analyzedSleepSessions: fresh.sleepSessions,
                retainedPendingSleepIDs: excludedSleepIDs, analysisCache: cache, shouldContinue: continuing, diagnostic: { key, stage, elapsed in
                    if stage == "begin", firstDayKey == nil {
                        firstDayKey = key
                        if outerTrace.end(shouldContinue: continuing) {
                            _ = outerTrace.begin(.firstDay, shouldContinue: continuing, progress: showPhase)
                        }
                    }
                    let footprint = firstDayKey == key
                        ? (HistoryProcessResources.read().map { String($0.footprintBytes) } ?? "unavailable")
                        : "not_sampled"
                    BLEDiagnosticLog.shared.log("analysis day=\(key) stage=\(stage) elapsedMs=\(elapsed) request=\(request) footprintBytes=\(footprint)")
                }, progress: { completed, total, reused in
                    if completed == 1 { _ = outerTrace.end(shouldContinue: continuing) }
                    if reused { reusedDays += 1 }
                    let snapshot = HistoryProgress(stage: .days, completed: completed, total: total,
                                                   reused: reusedDays, startedAt: daysBegan, lastStepAt: Date())
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.metricsRequest == request, !cancellation.isCancelled else { return }
                        self.historyProgress = snapshot
                    }
                },
                checkpointObserver: { checkpoint, reusedFromCache in
                    collectedCheckpoints.append(checkpoint)
                    if reusedFromCache {
                        reusedCheckpoints += 1
                    } else {
                        builtCheckpoints += 1
                    }
                }
            )
            guard outerTrace.end(shouldContinue: continuing) else { return }
            let showPostDayPhase: (HistoryProgress.Preparation) -> Void = { [weak self] phase in
                let snapshot = HistoryProgress(stage: .finishing, completed: 0, total: 0, reused: 0,
                    startedAt: began, lastStepAt: Date(), preparation: phase)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.metricsRequest == request, !cancellation.isCancelled else { return }
                    self.historyProgress = snapshot
                }
            }
            // isEdited is a legacy presentation flag, not proof of an explicit
            // user correction. Only a persisted SleepCorrectionStore entry
            // may prevent a later complete-history recalculation replacing a
            // stale early wake boundary.
            func hasSavedCorrection(_ session: SleepSession) -> Bool {
                SleepCorrectionStore.times(for: session.sourcePeriod, overrides: corrections) != nil
            }
            let previousEditedDays = Set(sessionsSnapshot.filter { hasSavedCorrection($0) }.compactMap { session in
                JournalStore.dayKey(for: Date(timeIntervalSince1970: TimeInterval(session.endUnix - 1)), calendar: calendar)
            })
            // Share a single read-only SQLite handle across historical sleep repair,
            // canonical strain reconciliation, and StressEngineV3 calibration.
            let roDB = try? HistoryDatabase(url: databaseURL, readOnly: true)
            var activeCompleteKeys = Set(freshDays.filter {
                $0.sleepDurationReliable == true && $0.sleepHours >= 2.5
            }.map(\.dateKey))
            activeCompleteKeys.formUnion(pendingHeldWakeDays)
            // The current exact complete held window was just restaged. An
            // independent legacy broken-day repair must not replace it (or its
            // same-day canonical metrics) with the rejected expanded period.
            if let held = heldWakeRestage {
                let wake = Date(timeIntervalSince1970: Double(held.endUnix - 1))
                activeCompleteKeys.insert(JournalStore.dayKey(for: wake, calendar: calendar))
            }
            guard outerTrace.begin(.historicalSleepRepair, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            let sleepRepairResult = DailyAnalysis.reconcileHistoricalBrokenSleep(
                daysSnapshot,
                excludingDateKeys: activeCompleteKeys,
                sleepCorrections: corrections,
                sex: sexSnapshot,
                maxHR: maxSnapshot,
                calendar: calendar,
                classificationCalendar: calendar,
                analysisCache: cache
            ) { queryStart, queryEnd in
                guard !cancellation.isCancelled, let roDB else { return [] }
                return (try? roDB.samples(from: queryStart, through: queryEnd)) ?? []
            }
            guard !cancellation.isCancelled else { return }
            // Repair uses the current calendar, but merging also compares
            // each session's recorded wake day. Filter any actual conflicting
            // session and its paired daily repair, not an unrelated date key.
            let protectedHeld = (fresh.sleepSessions ?? []).filter {
                fresh.provisionalHeldWakeSessionIDs.contains($0.lifecycleID) || $0 == heldWakeRestage
            }
            let rejectedHeldRepairKeys = pendingHeldWakeDays.union(sleepRepairResult.sessions.compactMap { candidate in
                let candidateWake = Date(timeIntervalSince1970: Double(candidate.endUnix - 1))
                let candidateDay = JournalStore.dayKey(for: candidateWake,
                    calendar: SleepReliabilityV5.wakeDayCalendar(for: candidate, fallback: calendar))
                guard protectedHeld.contains(where: { held in
                    let heldWakeDay = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(held.endUnix - 1)),
                        calendar: SleepReliabilityV5.wakeDayCalendar(for: held, fallback: calendar))
                    return max(candidate.startUnix, held.startUnix) < min(candidate.endUnix, held.endUnix)
                        || candidateDay == heldWakeDay
                }) else { return nil }
                return JournalStore.dayKey(for: candidateWake, calendar: calendar)
            })
            let repairedOlderDays = sleepRepairResult.days.filter { !rejectedHeldRepairKeys.contains($0.dateKey) }
            let repairedSessions = sleepRepairResult.sessions.filter {
                !rejectedHeldRepairKeys.contains(JournalStore.dayKey(
                    for: Date(timeIntervalSince1970: Double($0.endUnix - 1)), calendar: calendar))
            }
            let repairedOlderSleepKeys = Set(repairedOlderDays.map(\.dateKey))
            if !repairedOlderDays.isEmpty {
                var freshByKey = Dictionary(freshDays.map { ($0.dateKey, $0) }, uniquingKeysWith: { _, last in last })
                for repairedDay in repairedOlderDays {
                    if let existing = freshByKey[repairedDay.dateKey],
                       let existingSteps = existing.steps,
                       existingSteps > (repairedDay.steps ?? 0) {
                        freshByKey[repairedDay.dateKey] = DayMetrics(
                            dateKey: repairedDay.dateKey, state: repairedDay.state,
                            restingHR: repairedDay.restingHR, lnRMSSD: repairedDay.lnRMSSD,
                            hrvWindowSeconds: repairedDay.hrvWindowSeconds, sleepHours: repairedDay.sleepHours,
                            sleepStartUnix: repairedDay.sleepStartUnix, sleepEndUnix: repairedDay.sleepEndUnix,
                            strain: repairedDay.strain, steps: existingSteps,
                            sleepDurationReliable: repairedDay.sleepDurationReliable,
                            respiratoryRate: repairedDay.respiratoryRate, sleepPerformancePct: repairedDay.sleepPerformancePct,
                            zoneSeconds: repairedDay.zoneSeconds, awakeLnRMSSD: repairedDay.awakeLnRMSSD,
                            awakeRestingHR: repairedDay.awakeRestingHR, restingHRWindowSeconds: repairedDay.restingHRWindowSeconds,
                            respiratoryWindows: repairedDay.respiratoryWindows, respiratoryReason: repairedDay.respiratoryReason,
                            skinTemperatureC: repairedDay.skinTemperatureC, skinTemperatureSeconds: repairedDay.skinTemperatureSeconds,
                            skinTemperatureSource: repairedDay.skinTemperatureSource,
                            oxygenCandidatePct: repairedDay.oxygenCandidatePct,
                            oxygenCandidateRecipe: repairedDay.oxygenCandidateRecipe,
                            zoneCoverageStartUnix: repairedDay.zoneCoverageStartUnix,
                            zoneCoverageEndUnix: repairedDay.zoneCoverageEndUnix
                        )
                    } else {
                        freshByKey[repairedDay.dateKey] = repairedDay
                    }
                }
                freshDays = freshByKey.values.sorted { $0.dateKey < $1.dateKey }
            }
            if !repairedSessions.isEmpty {
                var mergedSessions = fresh.sleepSessions ?? []
                for repairedSession in repairedSessions {
                    let repairedDayKey = JournalStore.dayKey(
                        for: Date(timeIntervalSince1970: TimeInterval(repairedSession.endUnix - 1)),
                        calendar: SleepReliabilityV5.wakeDayCalendar(for: repairedSession, fallback: calendar)
                    )
                    guard !previousEditedDays.contains(repairedDayKey) else { continue }
                    mergedSessions.removeAll { existing in
                        guard !existing.isEdited && !hasSavedCorrection(existing) else { return false }
                        let sameWakeDay = JournalStore.dayKey(
                            for: Date(timeIntervalSince1970: TimeInterval(existing.endUnix - 1)),
                            calendar: SleepReliabilityV5.wakeDayCalendar(for: existing, fallback: calendar)
                        ) == repairedDayKey
                        let overlaps = max(existing.startUnix, repairedSession.startUnix) < min(existing.endUnix, repairedSession.endUnix)
                        return (sameWakeDay && existing.classification(in: calendar) == .overnight) || overlaps
                    }
                    if !mergedSessions.contains(where: { max($0.startUnix, repairedSession.startUnix) < min($0.endUnix, repairedSession.endUnix) }) {
                        mergedSessions.append(repairedSession)
                    }
                }
                mergedSessions.sort { $0.endUnix < $1.endUnix }
                fresh.sleepSessions = mergedSessions
                fresh.sleepStaging = fresh.latestHeldWakeEvaluationPending(calendar: calendar) ? nil : fresh.latestSleepSession(calendar: calendar)?.staging
                scoredSessions = mergedSessions.filter { !excludedSleepIDs.contains($0.lifecycleID) }
            }
            if let held = heldWakeRestage,
               SleepSession.retainingHeldEvaluation(fresh.sleepSessions ?? [], held: held, requiresPending: false) == nil {
                BLEDiagnosticLog.shared.log("sleepWakeRestage lane=canonical outcome=historical_repair_conflict")
                return
            }
            guard outerTrace.end(shouldContinue: continuing) else { return }
            guard outerTrace.begin(.canonicalStrainReconciliation, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            let strainResult = DailyAnalysis.reconcileCanonicalStrain(
                freshDays,
                against: daysSnapshot,
                sleepSessions: fresh.sleepSessions ?? [],
                maxHR: maxSnapshot,
                repairedSleepKeys: repairedOlderSleepKeys,
                calendar: calendar,
                analysisCache: cache
            ) { dayStart, dayEnd in
                guard !cancellation.isCancelled, let roDB else { return [] }
                return (try? roDB.samples(from: dayStart, through: dayEnd)) ?? []
            }
            freshDays = strainResult.days.map { day in
                masksPendingDay(day) ? day.awaitingHeldWakeEvaluation() : day
            }
            // An older active projection may have no row in this particular
            // rolling window. Do not leave its previously qualified score active.
            let freshKeys = Set(freshDays.map(\.dateKey))
            freshDays.append(contentsOf: daysSnapshot.filter {
                masksPendingDay($0) && !freshKeys.contains($0.dateKey)
            }.map { $0.awaitingHeldWakeEvaluation() })
            freshDays.sort { $0.dateKey < $1.dateKey }
            let authoritativeStrainKeys = strainResult.authoritativeKeys
            guard outerTrace.end(shouldContinue: continuing) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.metricsRequest == request, !cancellation.isCancelled else { return }
                self.historyProgress = HistoryProgress(stage: .finishing, completed: 0, total: 0, reused: 0,
                                                      startedAt: began, lastStepAt: Date())
            }
            guard outerTrace.begin(.dailyMetricsMerge, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            let editedDays = Set(freshDays.filter { day in
                fresh.sleepSessions?.contains {
                    hasSavedCorrection($0) && $0.startUnix == day.sleepStartUnix
                        && $0.endUnix - 1 == day.sleepEndUnix
                } ?? false
            }.map(\.dateKey))
            var byDay: [String: DayMetrics] = [:]
            for day in daysSnapshot {
                byDay[day.dateKey] = masksPendingDay(day) ? day.awaitingHeldWakeEvaluation() : day
            }
            for day in freshDays {
                if pendingHeldWakeDays.contains(day.dateKey) {
                    byDay[day.dateKey] = day.awaitingHeldWakeEvaluation()
                    continue
                }
                let previousIsEdited = previousEditedDays.contains(day.dateKey)
                if repairedOlderSleepKeys.contains(day.dateKey) && previousIsEdited { continue }
                if let previous = byDay[day.dateKey], previous.sleepStartUnix != nil,
                   !repairedOlderSleepKeys.contains(day.dateKey),
                   !DailyAnalysis.replacesSleep(previous: previous, fresh: day,
                                                coverageStart: fresh.firstUnix, coverageEnd: fresh.lastUnix,
                                                isEdited: editedDays.contains(day.dateKey),
                                                previousIsEdited: previousIsEdited,
                                                upgradeReconcile: upgradeReconcile) {
                    continue
                }
                byDay[day.dateKey] = day
            }
            let allDays = byDay.values.sorted { $0.dateKey < $1.dateKey }
            let dailyAwakeNorm = DailyAnalysis.awakeBaseline(from: allDays, before: JournalStore.dayKey(for: Date(), calendar: calendar))
            let sleepWindows = (fresh.sleepSessions ?? []).map { (start: $0.startUnix, end: $0.endUnix - 1) }
            let workoutWindows = fresh.activities.filter { !isActivityDeleted($0) }.map { (start: $0.startUnix, end: $0.endUnix) }
            guard outerTrace.end(shouldContinue: continuing) else { return }
            guard outerTrace.begin(.stressCalibration, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            let awakeNorm: Baseline?
            if let norm = dailyAwakeNorm, norm.days >= Recovery.minBaselineDays,
               norm.lnRMSSDSD.isFinite, norm.lnRMSSDSD > 0 {
                awakeNorm = norm
            } else {
                awakeNorm = StressWindows.calibration(samples: samples, excluded: sleepWindows + workoutWindows,
                    now: Date(), calendar: calendar) ?? dailyAwakeNorm
            }
            fresh.stressCalibration = awakeNorm
            guard outerTrace.end(shouldContinue: continuing) else { return }
            guard outerTrace.begin(.awakeStressShare, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            fresh.awakeStress = StressWindows.share(samples: samples, baseline: awakeNorm, excluded: sleepWindows)
            guard outerTrace.end(shouldContinue: continuing) else { return }
            guard outerTrace.begin(.outsideWorkoutStressShare, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            fresh.outsideWorkoutStress = StressWindows.outsideWorkouts(
                samples: samples, baseline: awakeNorm, sleep: sleepWindows,
                activities: fresh.activities, isDeleted: isActivityDeleted
            )
            guard outerTrace.end(shouldContinue: continuing) else { return }
            guard outerTrace.begin(.stressSeries, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            let stressPoints = StressWindows.series(samples: samples, baseline: awakeNorm, excluded: sleepWindows)
            fresh.stressSeries = stressPoints.isEmpty ? nil : stressPoints
            guard outerTrace.end(shouldContinue: continuing) else { return }
            let priorV3Reference = summarySnapshotV3Reference
            let nowUnix = Int(Date().timeIntervalSince1970)
            // Build V2 once with reconciled calibration days, canonical sleep exclusions,
            // and bounded retained live RR records (when V18 lags or lacks beats).
            guard outerTrace.begin(.retainedLiveRR, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            var retainedLiveRecords: [LiveRRRecord] = []
            if let roDB, stressDeviceSnapshot != nil {
                let liveStart = max((samples.first?.unix ?? (nowUnix - 86_400)) - 180, nowUnix - 14 * 86_400)
                retainedLiveRecords = (try? StressEngineV2.retainedLiveRRForAnalysis(
                    database: roDB, samples: samples, from: liveStart, through: nowUnix,
                    deviceID: stressDeviceSnapshot, shouldContinue: { !cancellation.isCancelled })) ?? []
            }
            guard outerTrace.end(shouldContinue: continuing) else { return }
            guard outerTrace.begin(.stressV2, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            fresh.stressEngineV2 = StressEngineV2.buildPersonalArchive(
                samples: samples, liveRecords: retainedLiveRecords, sleepWindows: sleepWindows,
                workoutWindows: workoutWindows, priorDays: allDays,
                nowUnix: nowUnix, calendar: calendar, liveEvidenceDeviceID: stressDeviceSnapshot,
                deferCalibrationWrite: true)
            guard outerTrace.end(shouldContinue: continuing) else { return }
            let workoutSpans = fresh.activities.map { (start: $0.startUnix, end: $0.endUnix) }
            // V3 research uses the retained, corrected sleep sessions plus a cached 14-day
            // calibration reference so bounded 72h rolling windows still unlock V3 scoring.
            guard outerTrace.begin(.stressV3Reference, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            var resolvedV3Ref = StressEngineV3.isValidCachedReference(priorV3Reference, nowUnix: nowUnix)
                ? priorV3Reference : nil
            if resolvedV3Ref == nil,
               let firstSample = samples.first?.unix,
               nowUnix - firstSample < 4 * StressEngineV3.horizon,
               let roDB {
                let allSleepWindows = sleepWindows + allDays.compactMap { day -> (start: Int, end: Int)? in
                    guard let s = day.sleepStartUnix, let e = day.sleepEndUnix, e >= s else { return nil }
                    return (start: s, end: e)
                }
                resolvedV3Ref = StressEngineV3.buildBoundedCalibrationReference(
                    nowUnix: nowUnix, sleep: allSleepWindows, workouts: workoutSpans,
                    calendar: calendar
                ) { dayStart, dayEnd in
                    guard !cancellation.isCancelled else { return [] }
                    return (try? roDB.samples(from: dayStart, through: dayEnd)) ?? []
                }
            }
            guard outerTrace.end(shouldContinue: continuing) else { return }
            guard outerTrace.begin(.stressV3, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            fresh.stressEngineV3 = StressEngineV3.build(
                samples: samples, sleep: sleepWindows,
                workouts: workoutSpans,
                nowUnix: nowUnix, calendar: calendar,
                cachedReference: resolvedV3Ref
            )
            guard outerTrace.end(shouldContinue: continuing) else { return }
            // Use the newly analyzed nights for sleep consistency. The
            // previously persisted day can still describe the pre-edit bounds.
            guard outerTrace.begin(.incrementalSummary, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            let nights = Array(allDays.map { day in
                freshDays.first(where: { $0.dateKey == day.dateKey }) ?? day
            }.suffix(14)).compactMap(\.night)
            let sleepBaseline = DailyAnalysis.baseline(
                from: Array(allDays.filter { $0.state == "sleep" }.suffix(DailyAnalysis.rollingBaselineDays))
            )
            let rollingSeries = DailyAnalysis.rollingAwakeBaselines(from: allDays)
            let archiveSummary = DailyAnalysis.summarizeIncrementalCheckpoints(
                collectedCheckpoints,
                reusedCount: reusedCheckpoints,
                builtCount: builtCheckpoints
            )
            fresh.incrementalHydrationSummary = archiveSummary
            if let cacheStats = cache?.telemetrySnapshot() {
                BLEDiagnosticLog.shared.log(
                    "incrementalHydration days=\(allDays.count) checkpointsReused=\(reusedCheckpoints) checkpointsBuilt=\(builtCheckpoints) rollingAwake=\(rollingSeries.count) pooledBeats=\(archiveSummary.totalSleepBeats) l1=\(cacheStats.l1Hits) l2=\(cacheStats.l2Hits) miss=\(cacheStats.misses) store=\(cacheStats.stores) fingerprintedRows=\(cacheStats.fingerprintedSampleCount)"
                )
            }
            guard outerTrace.end(shouldContinue: continuing) else { return }
            func target(for session: SleepSession) -> SleepNeedBreakdown {
                SleepCoach.scoredNightNeed(baseNeedHours: needSnapshot, days: allDays,
                    sessions: scoredSessions, imported: importedNights, corrections: corrections,
                    session: session, calendar: calendar, classificationCalendar: calendar)
            }
            guard outerTrace.begin(.latestSleepReport, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            let report = (fresh.latestSleepPublicationPending(calendar: calendar) ? nil : fresh.latestSleepSession(calendar: calendar)).flatMap { session -> SleepAnalysis? in
                let need = target(for: session)
                guard !cancellation.isCancelled else { return nil }
                return SleepReport.analyze(samples: samples, session: session, needHours: need.totalHours,
                    nights: nights, sleepBaseline: sleepBaseline, sleepNeedBreakdown: need,
                    nocturnalStressV2: fresh.stressEngineV2?.sleepSplit, calendar: calendar)
            }
            guard !cancellation.isCancelled else { return }
            let estimatedPerformance = (fresh.latestSleepPublicationPending(calendar: calendar) ? nil : fresh.latestSleepSession(calendar: calendar))
                .flatMap { session -> Double? in
                    guard report == nil, session.nearCompleteAsleepHours != nil else { return nil }
                    let need = target(for: session)
                    guard !cancellation.isCancelled else { return nil }
                    return SleepReport.analyze(samples: samples, session: session, needHours: need.totalHours,
                        nights: nights, sleepBaseline: sleepBaseline, allowNearCompleteEstimate: true,
                        calendar: calendar)?.performancePct
                }
            guard outerTrace.end(shouldContinue: continuing) else { return }
            guard outerTrace.begin(.restDiagnostics, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            let diagnosticPeriods = fresh.sleepPeriods
            let restReason = (diagnosticPeriods.isEmpty ? "Sleep session not detected; " : "")
                + Hrv.restingQualityReason(samples, inPeriods: diagnosticPeriods.isEmpty ? nil : diagnosticPeriods.map { ($0.startUnix, $0.endUnix) })
            guard outerTrace.end(shouldContinue: continuing) else { return }
            // Persist the same night-bound report used by Sleep Analysis, so
            // weekly Recovery charts never substitute a different sleep score.
            guard outerTrace.begin(.dailySleepReports, shouldContinue: continuing, progress: showPostDayPhase) else { return }
            let oxygenArchive = try? HistoryDatabase(url: databaseURL, readOnly: true)
            var daysWithCompleteOxygenCoverage = Set<String>()
            for index in freshDays.indices {
                guard !cancellation.isCancelled else { return }
                let day = freshDays[index]
                guard let session = fresh.sleepSessions?.first(where: {
                    $0.startUnix == day.sleepStartUnix && $0.endUnix - 1 == day.sleepEndUnix
                }) else { continue }
                let reportSamples: [V18Sample]
                if repairedOlderSleepKeys.contains(day.dateKey), let roDB {
                    reportSamples = (try? roDB.samples(from: session.startUnix - 3600, through: session.endUnix)) ?? samples
                } else {
                    reportSamples = samples
                }
                guard !cancellation.isCancelled else { return }
                let segment = reportSamples.filter { session.startUnix <= $0.unix && $0.unix < session.endUnix }
                guard !cancellation.isCancelled else { return }
                if session.isComplete, let night = day.night, let oxygenArchive {
                    let analyzedSeconds = Set(segment.map(\.unix)).count
                    guard !cancellation.isCancelled else { return }
                    if (try? oxygenArchive.hasCompleteOxygenCoverage(in: night, analyzedSeconds: analyzedSeconds)) == true {
                        daysWithCompleteOxygenCoverage.insert(day.dateKey)
                    }
                }
                // The exact-night respiratory group is already checkpointed by DailyAnalysis.metrics.
                guard !cancellation.isCancelled else { return }
                let datedNights = Array(allDays.map { existing in
                    freshDays.first(where: { $0.dateKey == existing.dateKey }) ?? existing
                }.filter { $0.dateKey <= day.dateKey }.suffix(14)).compactMap(\.night)
                let need = target(for: session)
                guard !cancellation.isCancelled else { return }
                let datedReport = SleepReport.analyze(samples: reportSamples, session: session,
                    needHours: need.totalHours, nights: datedNights, sleepBaseline: sleepBaseline, sleepNeedBreakdown: need,
                    nocturnalStressV2: fresh.stressEngineV2?.sleepSplit, calendar: calendar)
                guard !cancellation.isCancelled else { return }
                if let datedReport {
                    freshDays[index].sleepPerformancePct = datedReport.performancePct
                } else if !repairedOlderSleepKeys.contains(day.dateKey) {
                    freshDays[index].sleepPerformancePct = nil
                }
            }
            guard outerTrace.end(shouldContinue: continuing) else { return }
            let scoredDays = freshDays
            let verifiedOxygenDays = daysWithCompleteOxygenCoverage
            let finalFresh = fresh
            let checkpointError = cacheSetupError ?? cache?.lastError
            submittedResult = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.metricsRequest == request else {
                    BLEDiagnosticLog.shared.log("history analysis request=\(request) resultOutcome=obsolete_request")
                    return
                }
                defer { self.updateHistoryResearchAvailability() }
                guard !cancellation.isCancelled, self.sleepCorrectionRevision == correctionRevision,
                      self.manualWakeRevision == wakeRevision,
                      self.historySyncGeneration == syncGeneration, self.drainStartedAt == nil,
                      self.stressDeviceID == stressDeviceSnapshot,
                      (heldWakeRestage == nil || wakeSourceAtStart != nil),
                      ((heldWakeRestage == nil && finalFresh.provisionalHeldWakeSessionIDs.isEmpty) ||
                       (self.confirmedWakeSourceScope == wakeSourceAtStart &&
                        self.canonicalProjectionOwner == wakeOwnerAtStart && self.connectionGeneration == wakeConnectionAtStart &&
                        self.canonicalSleepGeneration == wakeCanonicalGenerationAtStart)) else {
                    BLEDiagnosticLog.shared.log("history analysis request=\(request) resultOutcome=cancelled_or_superseded")
                    // Never publish/persist a calculation begun before a new edit.
                    self.isAnalyzingHistory = false
                    self.historyProgress = nil
                    self.metricsRefreshPending = false
                    self.recalculateRetainedMetrics()
                    return
                }
                let resultTail = finalFresh.lastUnix ?? (samples.last?.unix ?? Int.min)
                let retainedTail = self.retainedHistoricalSamples.last?.unix ?? Int.min
                let shownTail = self.summary?.lastUnix
                let morningTail = self.lastMorningEvaluatedTailUnix
                // A tail comparison cannot see a same-tail morning publication. The
                // generation counter detects it, while retainedTailCanResolveStaleResult
                // avoids doomed reruns when retained history has not caught up yet.
                let tailStale = SleepReliabilityV5.isStaleRecalculation(
                    resultTail: resultTail,
                    shownTail: shownTail,
                    morningTail: morningTail
                )
                let retainedAdvanced = SleepPublicationGuard.retainedTailCanResolveStaleResult(
                    resultTail: resultTail,
                    retainedTail: retainedTail,
                    shownTail: shownTail,
                    morningTail: morningTail
                )
                let historyRevisionChanged = self.retainedHistoryRevision != historyRevisionAtStart
                let currentWakeAuthority = self.wakeAuthoritySnapshot(calendar: calendar)
                let changedWakeAuthority = Self.wakeAuthorityRequiresReevaluation(
                    captured: wakeAuthorityKeyAtStart, current: currentWakeAuthority?.key,
                    heldResult: heldWakeRestage != nil || !finalFresh.provisionalHeldWakeSessionIDs.isEmpty, evaluated: finalFresh.sleepSessions ?? [],
                    evaluatedBeforeRetention: currentEvaluationSessions)
                if changedWakeAuthority {
                    BLEDiagnosticLog.shared.log("history analysis request=\(request) wakeAuthorityOutcome=stale_effective_bound")
                }
                // Day bucketing, date-dependent pending masks, repair and
                // scoring were built in the captured calendar. A location or
                // calendar change is a stale input even at an identical tail.
                let calendarChanged = SleepPublicationGuard.calendarChanged(captured: calendar, current: .current)
                if calendarChanged { BLEDiagnosticLog.shared.log("history analysis request=\(request) calendarScope=changed") }
                let decision = SleepPublicationGuard.fullResultDecision(
                    sleepGenerationChanged: (self.sleepPublicationGeneration != sleepGenerationAtStart)
                        || historyRevisionChanged || changedWakeAuthority || calendarChanged,
                    tailStale: tailStale,
                    retainedAdvanced: retainedAdvanced,
                    retryAttempts: self.fullRecalcRetryAttempts
                )
                if decision != .publish {
                    BLEDiagnosticLog.shared.log("history analysis request=\(request) resultOutcome=deferred decision=\(decision)")
                    self.isAnalyzingHistory = false
                    self.historyProgress = nil
                    self.deferCanonicalRetryUntilWorkerExit(request: request) { [weak self] in
                        guard let self, self.metricsRequest == request else { return }
                        switch decision {
                        case .retryFromFreshSnapshot:
                            self.fullRecalcRetryAttempts += 1
                            self.nextFullRecalcIsInternalRetry = true
                            self.metricsRefreshPending = false
                            self.recalculateRetainedMetrics()
                            if self.nextFullRecalcIsInternalRetry {
                                // Returned before starting; clear retry state so it cannot leak.
                                self.nextFullRecalcIsInternalRetry = false
                                self.fullRecalcRetryAttempts = 0
                            }
                        case .deferToNextTrigger:
                            // Bounded: hydrate newer SQLite rows before the next episode runs.
                            if tailStale && !retainedAdvanced
                                && self.fullRecalcRetryAttempts < SleepPublicationGuard.maxFullRecalcRetries
                                && self.historyForegroundActive
                                && self.drainStartedAt == nil
                                && !self.isSavingHistory {
                                self.fullRecalcRetryAttempts += 1
                                self.historyNeedsHydration = false
                                self.metricsRefreshPending = false
                                self.mergeHistoricalArchive([]) { [weak self] outcome in
                                    guard let self else { return }
                                    self.continueAfterHydratedArchive(outcome) {
                                        self.nextFullRecalcIsInternalRetry = true
                                        self.recalculateRetainedMetrics()
                                        if self.nextFullRecalcIsInternalRetry {
                                            self.nextFullRecalcIsInternalRetry = false
                                            self.fullRecalcRetryAttempts = 0
                                        }
                                    }
                                }
                            } else {
                                self.fullRecalcRetryAttempts = 0
                                self.historyNeedsHydration = true
                                self.metricsRefreshPending = true
                            }
                        case .publish:
                            self.fullRecalcRetryAttempts = 0
                            self.metricsRefreshPending = true
                        }
                    }
                    return
                }
                self.fullRecalcRetryAttempts = 0
                self.historicalRestQualityReason = restReason
                self.merge(scoredDays, coverageStart: finalFresh.firstUnix, coverageEnd: finalFresh.lastUnix,
                           editedDays: editedDays, upgradeReconcile: upgradeReconcile,
                           repairedHistoricalSleepDays: repairedOlderSleepKeys,
                           canonicalStrainDays: authoritativeStrainKeys,
                           daysWithCompleteOxygenCoverage: verifiedOxygenDays,
                           provisionalHeldWakeDays: pendingHeldWakeDays,
                           provisionalHeldWakeSessions: pendingHeldWakeSessions, calendar: calendar)
                var accepted = finalFresh
                if var stress = accepted.stressEngineV2 {
                    StressEngineV2.acceptPersonalCalibration(&stress)
                    accepted.stressEngineV2 = stress
                }
                // Keep the previous qualified window even when a partial
                // build finishes before its predecessor's SQLite write.
                if let previous = self.stressEngineV2 {
                    let sameDevice = self.persistedStressDeviceID == stressDeviceSnapshot
                    let prior = sameDevice ? previous.minutes : previous.minutes.filter { !$0.usesLiveTransport }
                    let retained = StressEngineV2.StressMinute.history(
                        [self.persistedStressMinutes, prior], through: nowUnix)
                    if retained != self.persistedStressMinutes { self.persistedStressMinutes = retained }
                }
                self.summary = accepted
                self.noteWakeActionPublication(.canonical, calendar: calendar)
                if let result = finalFresh.stressEngineV2, let reference = result.reference {
                    self.personalStressReferenceSnapshot = (reference, result.diagnostics.modelVersion)
                } else {
                    self.personalStressReferenceSnapshot = nil
                }
                // Newly reconciled calibration can unlock the existing connection-local RR window.
                if self.liveStressConnected {
                    self.lastLiveStressAttemptUnix = nil
                    self.refreshLiveStressIfNeeded(unix: Int(Date().timeIntervalSince1970))
                }
                if !finalFresh.latestSleepPublicationPending(calendar: calendar) {
                    self.lastMorningEvaluatedTailUnix = max(self.lastMorningEvaluatedTailUnix ?? Int.min, resultTail)
                }
                self.canonicalSleepGeneration += 1
                let acceptedWakeEvaluation = accepted.latestSleepSession(calendar: calendar).flatMap {
                    currentEvaluationSessions.contains($0) ? $0 : nil
                }
                self.advanceMeasuredWakeLineage(from: currentWakeAuthority?.measured,
                    evaluated: acceptedWakeEvaluation, canonical: wakeCanonicalGenerationAtStart + 1,
                    sleep: sleepGenerationAtStart, calendar: calendar)
                self.archiveRevisionCounter += 1
                self.syncAssessmentIdentity()
                self.immediateSleepRequest += 1
                self.immediateRecoveryDay = nil
                self.lastSleepAnalysis = report
                self.estimatedSleepPerformance = estimatedPerformance
                self.isAnalyzingHistory = false
                self.historyProgress = nil
                self.lastCanonicalReconciliation = SleepUpgradeReconciliation.CanonicalReconciliationStamp(
                    sleepPublicationGeneration: self.sleepPublicationGeneration,
                    sleepCorrectionRevision: self.sleepCorrectionRevision,
                    manualWakeRevision: self.manualWakeRevision,
                    retainedHistoryRevision: historyRevisionAtStart,
                    analyzedFirstUnix: samples.first?.unix,
                    analyzedLastUnix: samples.last?.unix
                )
                self.recordValidatedCurrentNightIfEligible(calendar: calendar)
                let settledSyncAt: Date?
                if !self.hasIncompleteHistory, !self.hasUnsavedArchiveRecords,
                   self.lastHistorySyncAt == syncAtStart {
                    settledSyncAt = syncAtStart
                } else {
                    settledSyncAt = nil
                    if self.lastHistorySyncAt != syncAtStart {
                        self.metricsRefreshPending = true
                    }
                }
                BLEDiagnosticLog.shared.log("history analysis request=\(request) resultOutcome=accepted_in_memory canonicalGeneration=\(self.canonicalSleepGeneration)")
                let directWakeCandidate: DirectWakeAcceptanceCandidate?
                if !finalFresh.latestHeldWakeEvaluationPending(calendar: calendar), let observed = directlyObservedWake,
                   SleepSession.validConfirmedWakeBounds(observed), observed.isComplete,
                   let source = wakeSourceAtStart, self.confirmedWakeSourceScope == source,
                   finalFresh.latestSleepSession(calendar: calendar) == observed,
                   finalFresh.confirmedWakeSessionID == observed.lifecycleID,
                   self.canonicalSleepGeneration == wakeCanonicalGenerationAtStart + 1 {
                    directWakeCandidate = DirectWakeAcceptanceCandidate(
                        key: WakeAuthorityKey(source: source, session: observed), observed: observed,
                        canonicalGeneration: self.canonicalSleepGeneration,
                        sleepGeneration: self.sleepPublicationGeneration,
                        correctionRevision: correctionRevision, wakeRevision: wakeRevision,
                        retainedRevision: historyRevisionAtStart, syncGeneration: syncGeneration)
                } else {
                    directWakeCandidate = nil
                }
                self.persistSnapshotAndAttemptUpgradeSettlement(
                    samples: samples, expectedSyncAt: settledSyncAt, canonicalRequest: request,
                    directWakeCandidate: directWakeCandidate)
                self.syncRecoveryAuditState()
                if let activeID = self.activeRevisionDeviceID, !self.retainedHistoricalSamples.isEmpty {
                    let cachedFrames = self.retainedDeepFramesDeviceID == activeID ? self.retainedDeepFrames : []
                    self.refreshRetainedDeepEvidenceReports(expectedDeviceID: activeID, deepFrames: cachedFrames)
                }
                if let checkpointError {
                    self.historySyncError = "Results updated, but analysis checkpoints could not be saved: \(checkpointError)"
                }
                self.consecutiveForegroundRecoverySlices = 0
                self.persistAcceptedStress(accepted.stressEngineV2, deviceID: stressDeviceSnapshot)
                if self.metricsRefreshPending {
                    self.metricsRefreshPending = false
                    self.recalculateRetainedMetrics()
                }
                if self.historyRecoveryPending, self.historyForegroundActive, self.drainStartedAt == nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        self?.recoverSavedCaptures()
                    }
                }
            }
        }
        #if DEBUG
        let lifecycleObserver = canonicalWorkerEnqueuedForLifecycleTesting
        canonicalWorkerEnqueuedForLifecycleTesting = nil
        lifecycleObserver?(request)
        #endif
    }

    // MARK: - Derived values

    var isConnected: Bool { peripheral?.state == .connected }
    var isBandPickerActive: Bool { pickerMode || pendingPairID != nil }
    var newestDurableUnixForContract: Int? { newestInsertedThisPass }
    var isDrainActiveForContract: Bool { drainStartedAt != nil }
    var isValidatingHistoryBurstForContract: Bool { pendingHistoryFlushes > 0 }
    var hasIncompleteHistoryForContract: Bool { hasIncompleteHistory }
    var latestRetainedSampleUnixForContract: Int? { retainedHistoricalSamples.last?.unix }
    var corruptFrameCountForContract: Int { corruptFrameCount }
    var unknownRecordCountForContract: Int { unknownRecordCount }
    var historyPersistenceStalledForContract: Bool { historyPersistenceStalled }
    var isClockInvalidForContract: Bool {
        peripheral.map { !historyClock.permitsHistory(on: $0.identifier) } ?? false
    }

    var bluetoothAvailability: BandBluetoothAvailability {
        guard let state = central?.state else { return .initializing }
        switch state {
        case .poweredOn: return .available
        case .poweredOff: return .poweredOff
        case .unauthorized: return .permissionDenied
        case .unsupported: return .unsupported
        default: return .initializing
        }
    }

    var baseline: Baseline? {
        recoveryAssessment(for: latestSleepSession).baseline
    }

    /// Count the qualified prior rows even before two observations support variance.
    var recoveryBaselineDayCount: Int {
        recoveryAssessment(for: latestSleepSession).baselineDays.count
    }

    /// Stress uses verified awake-quiet windows; overnight HRV is a separate baseline.
    var awakeBaseline: Baseline? {
        DailyAnalysis.awakeBaseline(from: days, before: JournalStore.dayKey(for: Date()))
    }

    var sleepBaseline: Baseline? {
        DailyAnalysis.baseline(from: Array(days.filter { $0.state == "sleep" }.suffix(DailyAnalysis.rollingBaselineDays)))
    }

    var recentNights: [NightSpan] {
        days.suffix(14).compactMap { $0.night }
    }

    var stress: StressResult {
        let norm = summary?.stressCalibration ?? awakeBaseline
        guard let baseline = norm, baseline.days >= Recovery.minBaselineDays else {
            return Recovery.stressIndex(lnRMSSD: nil, baseline: norm)
        }
        guard let point = summary?.stressSeries?.last else {
            let diag = StressDiagnostics(
                baselineMean: baseline.lnRMSSDMean,
                baselineSD: baseline.lnRMSSDSD,
                baselineDays: baseline.days,
                eligibleRRWindows: 0,
                rejectedRRWindows: nil,
                unclampedScore: nil,
                finalScore: nil,
                lastUpdateUnix: nil,
                unavailableReason: "Needs recorded awake R-R windows"
            )
            return StressResult(index: nil, reason: "Needs recorded awake R-R windows", diagnostics: diag)
        }
        // Historical stress windows are chartable but must not masquerade as live stress.
        let age = Date().timeIntervalSince1970 - Double(point.unix)
        guard age >= 0, age <= 10 * 60 else {
            let diag = StressDiagnostics(
                baselineMean: baseline.lnRMSSDMean,
                baselineSD: baseline.lnRMSSDSD,
                baselineDays: baseline.days,
                eligibleRRWindows: summary?.stressSeries?.count ?? 0,
                rejectedRRWindows: nil,
                unclampedScore: nil,
                finalScore: nil,
                lastUpdateUnix: point.unix,
                unavailableReason: "No recent awake R-R stress window; historical values remain in the chart"
            )
            return StressResult(index: nil, reason: "No recent awake R-R stress window; historical values remain in the chart", diagnostics: diag)
        }
        let diag = StressDiagnostics(
            baselineMean: baseline.lnRMSSDMean,
            baselineSD: baseline.lnRMSSDSD,
            baselineDays: baseline.days,
            eligibleRRWindows: summary?.stressSeries?.count ?? 0,
            rejectedRRWindows: nil,
            // Older persisted points have no raw deviation.
            unclampedScore: point.unclampedScore,
            finalScore: point.index,
            lastUpdateUnix: point.unix,
            unavailableReason: nil
        )
        return StressResult(index: point.index, reason: nil, diagnostics: diag)
    }

    /// Stress Engine V2 result from the latest analysis pass.
    /// Hybrid HRV + HR estimator with confidence tiers, motion gating,
    /// and EMA smoothing. Runs alongside the protected StressWindows path.
    var stressEngineV2: StressEngineV2.Result? {
        guard let result = summary?.stressEngineV2,
              result.diagnostics.modelVersion == StressEngineV2.modelVersion else { return nil }
        // Mixed summaries cannot safely replay another device's live evidence.
        // Device-independent R18 remains available from personal SQLite history.
        if let token = result.liveEvidenceToken {
            guard token == LiveRRRecord.stressDeviceToken(stressDeviceID) else { return nil }
        } else if result.minutes.contains(where: { $0.usesLiveTransport }) {
            return nil
        }
        return result
    }

    /// Corrected bounds select the sensor samples used for nightly metrics;
    /// neither the heart rates nor R-R measurements are modified.
    var lastNightHours: Double? { summary?.latestHeldWakeEvaluationPending == true ? nil : latestSleepSession?.asleepHours }

    var lastValidatedHeldWakeEvaluation: ProvisionalHeldWakeEvaluation? {
        guard let token = manualWakeActionSourceToken else { return nil }
        return summary?.latestValidatedHeldWakeEvaluation(sourceToken: token)
    }

    var sleepCorrectionSourcePeriods: [SleepPeriod] {
        (summary?.sleepPeriods ?? []) + (summary?.sleepSessions ?? []).map(\.sourcePeriod)
    }

    /// Load the redetection context before removing the correction so a
    /// failed read can be retried with the original edit still intact.
    func resetLatestSleepCorrection(expectedSessionID: String) {
        guard !isAnalyzingHistory, !hasIncompleteHistory, let session = latestSleepSession,
              session.lifecycleID == expectedSessionID else { return }
        let previousSummary = summary
        let previousSession = latestSleepSession
        let previousCorrectionRevision = sleepCorrectionRevision
        defer {
            if summary != previousSummary || latestSleepSession != previousSession {
                if sleepCorrectionRevision == previousCorrectionRevision {
                    sleepPublicationGeneration += 1
                }
            }
        }
        let overrides = UserDefaults.standard.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]] ?? [:]
        let source = session.sourcePeriod
        let updated = SleepCorrectionStore.removing(for: source, overrides: overrides,
                                                    competingPeriods: sleepCorrectionSourcePeriods)
        guard session.isEdited || updated != overrides else { return }
        let revision = sleepCorrectionRevision
        let from = max(1, source.startUnix - 90 * 60)
        let through = max(source.endUnix, session.endUnix - 1,
                          min(Int(Date().timeIntervalSince1970), source.startUnix + 12 * 3600 - 1))
        archiveWriter.samples(from: from, through: through) { [weak self] result in
            guard let self, self.sleepCorrectionRevision == revision, !self.hasIncompleteHistory,
                  self.latestSleepSession == session, var saved = self.summary, var sessions = saved.sleepSessions,
                  let index = sessions.firstIndex(of: session) else { return }
            switch result {
            case .success(let rows) where SleepCorrectionStore.coversSourceWindow(source, with: rows):
                self.sleepCorrectionRevision += 1
                self.sleepPublicationGeneration += 1
                self.immediateSleepRequest += 1
                self.immediateRecoveryDay = nil
                self.cancelCanonicalHistoryAnalysis(.sleepCorrectionReset)
                self.mergeSleepReplayRows(rows)
                UserDefaults.standard.set(updated, forKey: SleepCorrectionStore.defaultsKey)
                sessions[index] = session.resettingCorrection()
                saved.sleepSessions = sessions
                saved.sleepStaging = saved.latestHeldWakeEvaluationPending ? nil : saved.latestSleepSession?.staging
                // Restore the independent user wake receipt only if it still
                // qualifies against the now-automatic session. This does not
                // apply correction bounds or provide onset/staging evidence.
                self.summary = SavedBandMetrics.restoringManualWake(in: saved, defaults: .standard)
                self.noteWakeActionPublication(.correction)
                self.lastSleepAnalysis = nil
                self.estimatedSleepPerformance = nil
                self.refreshUpgradePresentationFlags()
                self.persistMetricsSnapshot()
                self.recalculateRetainedMetrics()
            case .success:
                self.historySyncError = "Saved sleep times preserved; retained history does not cover the original sleep window."
            case .failure(let error):
                self.historySyncError = "Saved sleep times preserved; sensor history could not be read: \(error.localizedDescription)"
            }
        }
    }

    func notifySleepCorrectionChanged() {
        sleepCorrectionRevision += 1
        sleepPublicationGeneration += 1
        immediateSleepRequest += 1
        immediateRecoveryDay = nil
        cancelCanonicalHistoryAnalysis(.sleepCorrectionChanged)
        applySavedSleepBounds()
        refreshUpgradePresentationFlags()
        guard let session = latestSleepSession else { recalculateRetainedMetrics(); return }
        let revision = sleepCorrectionRevision
        // Load the edited night's own durable samples, including edits
        // outside the active 72-hour analysis window.
        archiveWriter.samples(from: session.startUnix, through: session.endUnix - 1) { [weak self] result in
            guard let self, self.sleepCorrectionRevision == revision else { return }
            switch result {
            case .success(let rows):
                self.mergeSleepReplayRows(rows)
                self.scheduleMorningMetrics(reason: "manual_correction", force: true)
            case .failure(let error):
                self.historySyncError = "Saved sleep times preserved; sensor history could not be read: \(error.localizedDescription)"
            }
            self.recalculateRetainedMetrics()
        }
    }

    private func mergeSleepReplayRows(_ rows: [V18Sample]) {
        let previousCount = retainedHistoricalSamples.count
        let previousFirst = retainedHistoricalSamples.first?.unix
        let previousLast = retainedHistoricalSamples.last?.unix
        retainedHistoricalSamples = HistoricalCaptureRecovery.merged(retainedHistoricalSamples + rows)
            .values.sorted { $0.unix < $1.unix }
        if retainedHistoricalSamples.count != previousCount
            || retainedHistoricalSamples.first?.unix != previousFirst
            || retainedHistoricalSamples.last?.unix != previousLast {
            retainedHistoryRevision &+= 1
        }
    }

    private func applySavedSleepBounds() {
        guard var saved = summary, let sessions = saved.sleepSessions else { return }
        let overrides = UserDefaults.standard.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]] ?? [:]
        let updated = sessions.map { $0.applyingSavedBounds(overrides) }
        guard updated != sessions else { return }
        saved.sleepSessions = updated
        saved.sleepStaging = saved.latestHeldWakeEvaluationPending ? nil : saved.latestSleepSession?.staging
        summary = saved
        noteWakeActionPublication(.correction)
        lastSleepAnalysis = nil
        estimatedSleepPerformance = nil
        persistMetricsSnapshot()
    }

    func noteSleepActionFeedback(_ message: String) {
        lastMessage = message
    }

    /// Returning from the lock screen must use the data already received,
    /// rather than relying on startup recovery after a force-quit.
    /// Single user-action predicate for Home, Sleep Details and the sleep
    /// planner. Do not mutate the displayed summary or its scoring gates.
    func shouldOfferManualSleepEnd(for session: SleepSession?) -> Bool {
        guard let session, let latest = summary?.latestSleepSession,
              session.lifecycleID == latest.lifecycleID else { return false }
        let defaults = UserDefaults.standard
        return HomeSleepPresentation.shouldOfferEndSleep(session: latest,
            wakePending: summary?.latestSleepWakePending == true,
            manualWakeSessionID: defaults.string(forKey: "strap.manuallyEndedSleepSessionID"),
            manualWakeAtUnix: defaults.object(forKey: "strap.manuallyEndedSleepAtUnix") as? Int)
    }

    // A presentation receipt belongs to the saved association, not an
    // unverified pairing candidate. No raw device identifier is persisted.
    private var manualWakeActionSourceToken: String? {
        guard pendingPairID == nil, let preferredBandID,
              activeRevisionDeviceID == preferredBandID else { return nil }
        return LiveRRRecord.stressDeviceToken(preferredBandID)
    }

    // For the new pending-archive presentation override only: the current
    // assessment must belong to the saved, non-candidate band association.
    // Ordinary offline/nonpending publications keep their existing behavior.
    var verifiedPendingArchivePresentationSource: String? {
        guard manualWakeActionSourceToken != nil, let source = activeRevisionDeviceID,
              !source.isEmpty, assessmentIdentity.deviceID == source else { return nil }
        return source
    }

    /// Read-only Daily Coach admission. Unlike the ordinary presentation,
    /// a new daily recommendation must not use a restored or foreign saved
    /// summary solely because its date matches today. Require the existing
    /// exact authenticated current-process transfer/input and saved metric
    /// receipt. A later sync, correction, owner or archive change withholds
    /// descriptive estimates until the next independently qualified snapshot.
    /// This proves the publication association, not ownership of history rows.
    var dailyCoachCanonicalReceiptCurrent: Bool {
        guard let source = verifiedPendingArchivePresentationSource,
              foregroundReceiptIsClean, historySyncError == nil, !isCanonicalMetricsPending,
              !recoveryIncomplete, !upgradeReconciliationPending,
              !isHistoricalUpgradeReconciling, !upgradeWithholdsStaleScores,
              !canonicalWorkerLease.isActive, canonicalSnapshotRequest == nil,
              !canonicalDeferredForMorning, canonicalRetryAfterWorkerExit == nil,
              pendingCanonicalProjectionOwner == nil,
              !upgradeSettlementLocalWorkPending,
              !revisionHydrationPending, !revisionHydrationInFlight,
              !hasUnsavedArchiveRecords, !hasIncompleteHistory,
              let scope = currentOrdinaryForegroundCanonicalScope,
              ordinaryForegroundCanonicalScope == scope, scope.receipt.identity.peer.uuidString == source,
              canonicalSleepGeneration > 0, acceptedMetricRevision == canonicalSleepGeneration,
              upgradeCanonicalPublicationCurrent,
              let summary, summary.firstUnix == scope.retainedFirstUnix,
              summary.lastUnix == scope.retainedLastUnix,
              let completedAt = lastHistorySyncAt, lastPublishedHistorySyncAt == completedAt else {
            return false
        }
        return true
    }

    /// Existing revision-evidence epoch used only for quality presentation.
    /// Source resets and rehydration can invalidate a same-ID saved view.
    var dataQualityRevisionHydrationGeneration: Int { revisionHydrationGeneration }

    /// Snapshot of the actual current live receipt, not a cached HR displayed
    /// on a fast reconnect. No new acquisition, command or recovery action.
    var dataQualityLiveHeartRateEvidence: DataQualityLiveHeartRateEvidence {
        .init(bpm: liveHeartRate, receivedAt: lastLiveHRAt, connected: isConnected,
              authenticatedAssociation: authenticatedContactScope != nil
                && verifiedPendingArchivePresentationSource != nil,
              linkStartedAt: hrConnectedAt, notificationCount: liveHRNotificationCount)
    }

    private func manualWakeActionDecision(forLatest latest: SleepSession?,
                                          includeReceiptDiagnostic: Bool = false,
                                          calendar: Calendar = .current) -> HomeSleepPresentation.ManualWakeActionDecision {
        let defaults = UserDefaults.standard
        typealias Receipt = HomeSleepPresentation.ManualWakeActionReceipt
        let loaded = includeReceiptDiagnostic
            ? Receipt.loadForDiagnostic(from: defaults)
            : (receipt: Receipt.load(from: defaults), reason: nil)
        return HomeSleepPresentation.manualWakeActionDecision(session: latest,
            wakePending: summary?.latestSleepWakePending(calendar: calendar) == true,
            manualWakeSessionID: defaults.string(forKey: "strap.manuallyEndedSleepSessionID"),
            manualWakeAtUnix: defaults.object(forKey: "strap.manuallyEndedSleepAtUnix") as? Int,
            actionReceipt: loaded.receipt,
            sourceToken: manualWakeActionSourceToken,
            receiptUnavailableReason: loaded.reason ?? .receiptUnavailable)
    }

    func manualWakeActionState(for session: SleepSession?) -> HomeSleepPresentation.ManualWakeActionState {
        guard let session, let latest = summary?.latestSleepSession,
              session.lifecycleID == latest.lifecycleID else { return .unavailable }
        return manualWakeActionDecision(forLatest: latest).state
    }

    /// Only after an actual published or restored summary. Never called by
    /// a render getter; the signature contains fixed categories/booleans only.
    private func noteWakeActionPublication(_ lane: HomeSleepPresentation.WakeActionPublicationLane,
                                           calendar: Calendar = .current) {
        let decision = manualWakeActionDecision(forLatest: summary?.latestSleepSession(calendar: calendar),
            includeReceiptDiagnostic: true, calendar: calendar)
        let signature = HomeSleepPresentation.WakeActionPublicationSignature(decision: decision,
            wakePending: summary?.latestSleepWakePending(calendar: calendar) == true,
            onsetPending: summary?.latestSleepOnsetPending(calendar: calendar) == true)
        switch wakeActionPublicationLogGate.observe(signature) {
        case .suppress: break
        case .transition:
            BLEDiagnosticLog.shared.log(
                "sleepWakeAction publication=\(lane.rawValue) state=\(decision.state.rawValue) " +
                "reason=\(decision.reason.rawValue) primaryEligible=\(decision.primaryActionEligible) " +
                "explicitEligible=\(decision.explicitActionEligible) wakePending=\(signature.wakePending) " +
                "onsetPending=\(signature.onsetPending)"
            )
        case .capReached:
            BLEDiagnosticLog.shared.log("sleepWakeAction publication=\(lane.rawValue) outcome=transition_cap")
        }
    }

    /// A user's explicit END SLEEP confirms the wake for publication, not
    /// the sensor-derived sleep boundary. Re-analysis may refine the latter.
    @discardableResult
    func confirmManualSleepEnd(sessionID: String) -> Bool {
        guard var fresh = summary, let session = fresh.latestSleepSession else {
            noteSleepActionFeedback("No active sleep session yet. Sync band history and retry End Sleep.")
            return false
        }
        guard !session.isEdited else {
            noteSleepActionFeedback("Sleep times were edited manually. Adjust or reset them in Sleep Analysis.")
            return false
        }
        guard session.matchesSameLogicalNight(expectedSessionID: sessionID) else {
            noteSleepActionFeedback("Sleep window updated while confirming. Review the updated card and retry End Sleep.")
            return false
        }
        let defaults = UserDefaults.standard
        let previousID = defaults.string(forKey: "strap.manuallyEndedSleepSessionID")
        let previousTap = defaults.object(forKey: "strap.manuallyEndedSleepAtUnix") as? Int
        // Repeated acknowledgements cannot extend the original tap boundary.
        let alreadyAcknowledged = session.matchesManualWake(sessionID: previousID, confirmedAtUnix: previousTap)
        if alreadyAcknowledged, !fresh.latestSleepWakePending {
            let needsPublication = (lastSleepAnalysis == nil && estimatedSleepPerformance == nil)
                || recoveryNight == nil
                || isReconcilingSleepUpgrade
            scheduleMorningMetrics(reason: "manual_retry", force: needsPublication)
            if needsPublication && !retainedHistoricalSamples.isEmpty {
                recalculateRetainedMetrics()
            }
            return true
        }
        if !alreadyAcknowledged {
            let confirmedAtUnix = Int(Date().timeIntervalSince1970)
            defaults.set(session.lifecycleID, forKey: "strap.manuallyEndedSleepSessionID")
            defaults.set(confirmedAtUnix, forKey: "strap.manuallyEndedSleepAtUnix")
            HomeSleepPresentation.ManualWakeActionReceipt.record(session: session,
                confirmedAtUnix: confirmedAtUnix, sourceToken: manualWakeActionSourceToken,
                defaults: defaults)
        }
        manualWakeRevision += 1
        sleepPublicationGeneration += 1
        cancelCanonicalHistoryAnalysis(.manualWake)
        if fresh.latestSleepWakePending {
            fresh.confirmedWakeSessionID = session.lifecycleID
            lastSleepAnalysis = nil
            estimatedSleepPerformance = nil
            immediateRecoveryDay = nil
            summary = fresh
            noteWakeActionPublication(.manualWake)
            persistMetricsSnapshot()
        }
        BLEDiagnosticLog.shared.log("sleepPublication manualWakeConfirmed session=\(session.lifecycleID)")
        if drainStartedAt != nil || hasUnsavedArchiveRecords ||
            retainedHistoricalSamples.isEmpty || fresh.latestSleepOnsetPending {
            resumeHistoryProcessing()
        }
        scheduleMorningMetrics(reason: "manual_end", force: true)
        // Run the existing durable latest-night calculation immediately.
        // If the retained tail is stale, request the ordinary authenticated
        // drain alongside it. Do not wait for the periodic 15-minute timer,
        // force a wake boundary, or repeat a pull on repeated End Sleep taps.
        if historyForegroundActive, status.isReady,
           let peripheral, peripheral.state == .connected,
           hrBondConfirmed, commandCharacteristic != nil,
           drainStartedAt == nil, !hasUnsavedArchiveRecords, !isSavingHistory,
           !historyRecoveryRunning, historyClock.permitsHistory(on: peripheral.identifier),
           HistorySyncPolicy.shouldRefreshForManualSleepEnd(
               now: Date(), latestRetainedUnix: retainedHistoricalSamples.last?.unix,
               lastAttempt: lastSyncAttempt, alreadyAcknowledged: alreadyAcknowledged
           ) {
            readHistory()
        }
        recalculateRetainedMetrics()
        return true
    }

    /// Independent single-flight latest-night lane. Only durable SQLite rows
    /// enter this lane. No BLE ACK or archive-writer queue is blocked by scoring.
    /// Cancels any pending recovery timer and invalidates its token so an already-
    /// queued callback cannot fire after a fresh external trigger or accepted publication.
    private func cancelMorningRecovery(resetEpisodes: Bool) {
        morningRecoveryToken &+= 1
        morningRecoveryWork?.cancel()
        morningRecoveryWork = nil
        if resetEpisodes {
            morningRecoveryEpisodes = 0
        }
    }

    /// Preserves pending morning work when the app is backgrounded so foreground
    /// resume executes it without losing manual priority or external eligibility.
    private func preservePendingMorningWork(reason: String, isExternal: Bool) {
        morningPassPending = true
        pendingMorningReason = SleepReliabilityV5.prioritizedMorningReason(
            existing: pendingMorningReason, incoming: reason
        )
        if isExternal && reason != SleepPublicationGuard.recoveryReason {
            pendingMorningIsExternal = true
        }
    }

    /// Schedules one bounded recovery pass after the retry budget is exhausted. Each
    /// armed episode costs one SQLite read pass, delays grow per episode, and the episode
    /// count resets only on an external trigger or an accepted publication.
    private func armMorningRecovery() {
        guard historyForegroundActive else {
            preservePendingMorningWork(reason: SleepPublicationGuard.recoveryReason, isExternal: false)
            return
        }
        guard SleepPublicationGuard.recoveryAllowed(episodes: morningRecoveryEpisodes) else {
            BLEDiagnosticLog.shared.log("morningMetrics outcome=recovery_exhausted episodes=\(self.morningRecoveryEpisodes)")
            return
        }
        let delay = SleepPublicationGuard.recoveryDelaySeconds(episode: morningRecoveryEpisodes)
        morningRecoveryEpisodes += 1
        morningRecoveryToken &+= 1
        let token = morningRecoveryToken
        morningRecoveryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.morningRecoveryToken == token else { return }
            self.morningRecoveryWork = nil
            self.scheduleMorningMetrics(reason: SleepPublicationGuard.recoveryReason, force: true)
        }
        morningRecoveryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Records an invalidated or coalesced morning request. The deferred block in
    /// scheduleMorningMetrics consumes it exactly once after the running pass ends.
    private func requestMorningRetry(reason: String) {
        guard morningPassRunning else {
            // Defensive: no deferred block exists to consume a flag set while idle.
            switch SleepPublicationGuard.deferredMorningAction(
                foregroundActive: historyForegroundActive,
                pendingReason: reason,
                pendingIsExternal: false,
                currentAttempts: morningRetryAttempts
            ) {
            case .preserveForForeground:
                preservePendingMorningWork(reason: reason, isExternal: false)
            case .startFreshExternal(let freshReason):
                scheduleMorningMetrics(reason: freshReason, force: true, retryAttempt: 0)
            case .rerun(let retryReason, let nextAttempt):
                scheduleMorningMetrics(reason: retryReason, force: true, retryAttempt: nextAttempt)
            case .capAndRecover(let cappedReason):
                BLEDiagnosticLog.shared.log("morningMetrics reason=\(cappedReason) outcome=retry_capped attempts=\(self.morningRetryAttempts)")
                armMorningRecovery()
            }
            return
        }
        morningPassPending = true
        pendingMorningReason = SleepReliabilityV5.prioritizedMorningReason(
            existing: pendingMorningReason, incoming: reason
        )
    }

    private func scheduleMorningMetrics(reason incomingReason: String, force incomingForce: Bool = false, retryAttempt incomingRetryAttempt: Int = 0) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.scheduleMorningMetrics(reason: incomingReason, force: incomingForce, retryAttempt: incomingRetryAttempt)
            }
            return
        }
        guard historyForegroundActive else {
            if SleepPublicationGuard.shouldPreserveWhenBackgrounded(
                reason: incomingReason, force: incomingForce, retryAttempt: incomingRetryAttempt
            ) {
                preservePendingMorningWork(
                    reason: incomingReason,
                    isExternal: SleepPublicationGuard.isExternalTrigger(reason: incomingReason, retryAttempt: incomingRetryAttempt)
                )
            }
            return
        }
        let hasPendingPreserved = !morningPassRunning && morningPassPending
        let prioritizedPreserved: String? = hasPendingPreserved
            ? SleepReliabilityV5.prioritizedMorningReason(existing: pendingMorningReason, incoming: incomingReason)
            : nil
        let effective = SleepPublicationGuard.mergePreservedMorningTrigger(
            hasPendingPreserved: hasPendingPreserved,
            prioritizedPreservedReason: prioritizedPreserved,
            preservedIsExternal: pendingMorningIsExternal,
            incomingReason: incomingReason,
            incomingForce: incomingForce,
            incomingRetryAttempt: incomingRetryAttempt
        )
        let reason = effective.reason
        let force = effective.force
        let retryAttempt = effective.retryAttempt
        let now = Date()
        let calendar = Calendar.current
        let today = JournalStore.dayKey(for: now, calendar: calendar)
        let cached = latestSleepSession(calendar: calendar)
        let cachedToday = cached.map {
            JournalStore.dayKey(for: Date(timeIntervalSince1970: Double($0.endUnix - 1)),
                               calendar: SleepReliabilityV5.wakeDayCalendar(for: $0, fallback: calendar)) == today
        } == true
        let publicationPending = summary?.latestSleepPublicationPending(calendar: calendar) ?? true
        let needed = SleepPublicationGuard.morningPassStillNeeded(
            cachedToday: cachedToday, publicationPending: publicationPending,
            hasSleepAnalysis: lastSleepAnalysis != nil || estimatedSleepPerformance != nil,
            hasRecoveryNight: recoveryNight(calendar: calendar) != nil
        )
        let cooldownOpen = SleepReliabilityV5.shouldRunBoundedMorningPass(
            reason: reason, force: force, now: now, lastPassAt: lastMorningPassAt,
            cachedToday: cachedToday, publicationPending: publicationPending,
            hasSleepAnalysis: lastSleepAnalysis != nil || estimatedSleepPerformance != nil,
            hasRecoveryNight: recoveryNight(calendar: calendar) != nil
        )
        switch SleepPublicationGuard.morningTriggerAction(
            running: morningPassRunning, force: force, needed: needed, cooldownOpen: cooldownOpen
        ) {
        case .drop:
            return
        case .coalesce:
            // A durable commit or manual confirmation arriving mid-query becomes one
            // coalesced rerun. External triggers start a fresh eligible episode instead
            // of inheriting the running pass's retry or recovery budget.
            if effective.isExternal {
                pendingMorningIsExternal = true
            }
            requestMorningRetry(reason: reason)
            if SleepPublicationGuard.isManualReason(reason) {
                immediateSleepRequest += 1
            }
            return
        case .start:
            break
        }
        cancelHistoricalBackfill()
        lastMorningPassAt = now
        morningPassRunning = true
        // Preserve the independent immediate-wake lane. A full pass yields at
        // its existing cancellation checkpoints and is re-requested afterward.
        if isAnalyzingHistory {
            canonicalDeferredForMorning = true
            metricsRefreshPending = true
            cancelCanonicalHistoryAnalysis(.forMorning(reason))
        }
        updateHistoryResearchAvailability()
        morningPassPending = false
        pendingMorningReason = nil
        pendingMorningIsExternal = false
        morningRetryAttempts = retryAttempt
        if effective.isExternal {
            // An external trigger starts a fresh episode and supersedes a scheduled recovery.
            cancelMorningRecovery(resetEpisodes: true)
        }
        immediateSleepRequest += 1
        let request = immediateSleepRequest
        let revision = sleepCorrectionRevision
        let wakeRevision = manualWakeRevision
        let canonicalGeneration = canonicalSleepGeneration
        let upgradeReconcile = upgradeReconciliationPending
        let evaluatedTailUnix = (force || upgradeReconcile) ? nil : lastMorningEvaluatedTailUnix
        let databaseURL = archiveWriter.databaseURL
        let currentSession = cachedToday ? cached : nil
        let previousSummary = summary
        let wakeAuthorityAtStart = wakeAuthoritySnapshot(calendar: calendar)
        let heldWakeAuthority = wakeAuthorityAtStart?.subject.validated
        let wakeAuthorityKeyAtStart = wakeAuthorityAtStart?.key
        let wakeSourceAtStart = confirmedWakeSourceScope
        let wakeOwnerAtStart = canonicalProjectionOwner
        let wakeConnectionAtStart = connectionGeneration
        let syncGenerationAtStart = historySyncGeneration
        let retainedRevisionAtStart = retainedHistoryRevision
        let priorDays = days
        let sexSnapshot = sex
        let maxSnapshot = maxHR
        let needSnapshot = needHours
        let imported = sleepPlanningImports
        let defaults = UserDefaults.standard
        let wakeID = defaults.string(forKey: "strap.manuallyEndedSleepSessionID")
        let wakeTap = defaults.object(forKey: "strap.manuallyEndedSleepAtUnix") as? Int
        let corrections = defaults.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]] ?? [:]
        let nowUnix = Int(now.timeIntervalSince1970)
        let began = Date()
        morningMetricsQueue.async { [weak self] in
            defer {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.morningPassRunning = false
                    defer {
                        if !self.morningPassRunning, self.canonicalDeferredForMorning {
                            self.canonicalDeferredForMorning = false
                            self.recalculateRetainedMetrics()
                        }
                        self.updateHistoryResearchAvailability()
                    }
                    let staleCanonicalDay = self.upgradeReconciliationPending &&
                        SleepUpgradeReconciliation.hasStaleCanonicalSleepDay(summary: self.summary, days: self.days)
                    switch SleepUpgradeReconciliation.postMorningUpgradeAction(
                        upgradePending: self.upgradeReconciliationPending,
                        morningPassPending: self.morningPassPending,
                        analyzingHistory: self.isAnalyzingHistory,
                        staleCanonicalSleepDay: staleCanonicalDay,
                        canonicalPublicationCurrent: self.upgradeCanonicalPublicationCurrent
                    ) {
                    case .none:
                        break
                    case .reconcileCanonicalHistory:
                        // Bounded publication does not update canonical daily history.
                        // Reconcile it on the existing full-history queue; never settle
                        // the upgrade against a transient bounded result or stale bounds.
                        BLEDiagnosticLog.shared.log(
                            "sleepUpgradeReconciliation outcome=canonical_required staleDay=\(staleCanonicalDay)"
                        )
                        // This handoff also serves the deferred request from
                        // the morning pass. Do not enqueue the same pass twice.
                        // A newly blocked recalculation can re-arm its own intent.
                        self.canonicalDeferredForMorning = false
                        self.recalculateRetainedMetrics()
                    case .attemptSettlement:
                        self.attemptUpgradeSettlementIfReady(samples: self.retainedHistoricalSamples)
                    }
                    guard self.morningPassPending else { return }
                    let coalescedReason = self.pendingMorningReason ?? "coalesced"
                    switch SleepPublicationGuard.deferredMorningAction(
                        foregroundActive: self.historyForegroundActive,
                        pendingReason: coalescedReason,
                        pendingIsExternal: self.pendingMorningIsExternal,
                        currentAttempts: self.morningRetryAttempts
                    ) {
                    case .preserveForForeground:
                        // Retain pending flags until foreground resumes.
                        break
                    case .startFreshExternal(let freshReason):
                        self.morningPassPending = false
                        self.pendingMorningReason = nil
                        self.pendingMorningIsExternal = false
                        self.scheduleMorningMetrics(reason: freshReason, force: true, retryAttempt: 0)
                    case .rerun(let retryReason, let nextAttempt):
                        self.morningPassPending = false
                        self.pendingMorningReason = nil
                        self.pendingMorningIsExternal = false
                        self.scheduleMorningMetrics(reason: retryReason, force: true,
                                                    retryAttempt: nextAttempt)
                    case .capAndRecover(let cappedReason):
                        self.morningPassPending = false
                        self.pendingMorningReason = nil
                        self.pendingMorningIsExternal = false
                        // End Sleep confirmation is persisted in UserDefaults and re-read by
                        // the next pass, so capping publication retries does not discard it.
                        // Bounded recovery or the next external/foreground trigger recovers it.
                        BLEDiagnosticLog.shared.log("morningMetrics reason=\(cappedReason) outcome=retry_capped attempts=\(self.morningRetryAttempts)")
                        self.armMorningRecovery()
                    }
                }
            }
            do {
                let db = try HistoryDatabase(url: databaseURL, readOnly: true)
                // Cold start, upgrade reconciliation, and daytime resumes read enough
                // overnight + preceding active context so earlier onsets are never clipped.
                let lower = SleepUpgradeReconciliation.morningSQLiteQueryLowerUnix(
                    currentSession: currentSession,
                    nowUnix: nowUnix
                )
                let upper = nowUnix
                let rows = try db.samples(from: lower, through: upper)
                let fetchMS = Int(Date().timeIntervalSince(began) * 1000)
                guard !rows.isEmpty else { return }
                let rowTailUnix = rows.last?.unix
                if !upgradeReconcile,
                   let evaluatedTailUnix, let rowTailUnix, rowTailUnix <= evaluatedTailUnix,
                   let currentSession, currentSession.isComplete, previousSummary?.latestSleepPublicationPending(calendar: calendar) == false {
                    return
                }
                let currentHasSavedCorrection = currentSession.map {
                    SleepCorrectionStore.times(for: $0.sourcePeriod, overrides: corrections) != nil
                }
                let detected: SleepSession?
                let detectedSessions: [SleepSession]
                let didRedetect: Bool
                if let currentSession,
                   !SleepReliabilityV5.shouldReDetectMorningSession(
                        cached: currentSession, rows: rows, nowUnix: nowUnix,
                        lastEvaluatedTailUnix: evaluatedTailUnix,
                        upgradeReconciling: upgradeReconcile,
                        hasSavedCorrection: currentHasSavedCorrection,
                        publicationPending: previousSummary?.latestSleepPublicationPending(calendar: calendar) ?? false
                   ) {
                    detected = currentSession
                    detectedSessions = [currentSession]
                    didRedetect = false
                } else {
                    let periods = SleepDetect.detect(rows, calendar: calendar)
                    let candidates = SleepSession.makeAll(samples: rows, periods: periods, overrides: corrections,
                        previous: previousSummary?.sleepSessions ?? [], calendar: calendar, classificationCalendar: calendar)
                        .filter {
                            $0.classification(in: calendar) == .overnight &&
                            JournalStore.dayKey(
                                for: Date(timeIntervalSince1970: Double($0.endUnix - 1)),
                                calendar: SleepReliabilityV5.wakeDayCalendar(for: $0, fallback: calendar)
                            ) == today
                        }
                    detectedSessions = candidates
                    detected = DailyAnalysis.primaryNight(candidates, classificationCalendar: calendar)
                    didRedetect = true
                }
                guard let proposed = detected, SleepReliabilityV5.canPublishMorningWindow(proposed) else { return }
                let session: SleepSession
                let restagedHeldWake: Bool
                let heldEvaluationPending: Bool
                let heldDisposition = SleepSession.restagingConfirmedWake(
                    authority: wakeAuthorityAtStart?.subject.current == currentSession ? heldWakeAuthority : nil,
                    previous: previousSummary?.sleepSessions ?? [], fresh: detectedSessions,
                    samples: rows, overrides: corrections, classificationCalendar: calendar)
                switch heldDisposition {
                case .restaged(let refreshed), .provisional(let refreshed):
                    if refreshed.startUnix == proposed.startUnix && refreshed.sourceStartUnix == proposed.sourceStartUnix
                        && refreshed.endUnix <= proposed.endUnix {
                        session = refreshed
                        restagedHeldWake = true
                        if case .provisional = heldDisposition { heldEvaluationPending = true }
                        else { heldEvaluationPending = false }
                    } else {
                        session = proposed
                        restagedHeldWake = false
                        heldEvaluationPending = false
                    }
                case .insufficientCurrentEvidence:
                    BLEDiagnosticLog.shared.log("sleepWakeRestage lane=morning outcome=insufficient_current_evidence")
                    session = proposed
                    restagedHeldWake = false
                    heldEvaluationPending = false
                default:
                    session = proposed
                    restagedHeldWake = false
                    heldEvaluationPending = false
                }
                guard SleepReliabilityV5.canPublishMorningWindow(session) else { return }
                let onset = session.isEdited || session.bandSleepConfirmed == true ||
                    SleepDetect.hasObservedSleepOnset(at: session.startUnix, samples: rows) ||
                    (session.matchesPreviouslyObservedOnset(previousSummary?.confirmedOnsetSessionID) &&
                        (rows.first?.unix ?? 0) > session.startUnix)
                let wake = session.isEdited || session.matchesManualWake(sessionID: wakeID, confirmedAtUnix: wakeTap) ||
                    (previousSummary?.confirmedWakeSessionID == session.lifecycleID) ||
                    SleepDetect.hasObservedFinalWake(after: session.endUnix, samples: rows)

                var sessions = (previousSummary?.sleepSessions ?? []).filter {
                    $0.endUnix <= session.startUnix || $0.startUnix >= session.endUnix
                }
                sessions.append(session)
                let completedSessions = sessions.sorted { $0.endUnix < $1.endUnix }
                var morningEvaluation = previousSummary ?? .empty
                morningEvaluation.sleepSessions = completedSessions
                morningEvaluation.sleepStaging = session.staging
                morningEvaluation.confirmedOnsetSessionID = onset ? session.lifecycleID : nil
                morningEvaluation.confirmedWakeSessionID = wake ? session.lifecycleID : nil
                morningEvaluation.reconcileHeldWakeEvaluations(previous: previousSummary,
                    sourceToken: wakeSourceAtStart?.sourceToken, authority: heldWakeAuthority,
                    held: restagedHeldWake ? session : nil, requiresPending: heldEvaluationPending,
                    freshlyEvaluated: didRedetect || restagedHeldWake ? [session] : [], priorDays: priorDays, samples: rows, calendar: calendar)
                let pendingMorningEvaluation = morningEvaluation.latestHeldWakeEvaluationPending(calendar: calendar)
                let morningRecords = morningEvaluation.provisionalHeldWakeEvaluations
                let morningPendingDays = morningEvaluation.provisionalHeldWakeDayKeys(calendar: calendar, classificationCalendar: calendar)
                let morningPendingSessions = morningEvaluation.provisionalHeldWakeBoundSessions(calendar: calendar)
                func masksMorningDay(_ day: DayMetrics) -> Bool {
                    ProvisionalHeldWakeEvaluation.masksDay(day, primaryPendingDays: morningPendingDays,
                        pendingSessions: morningPendingSessions)
                }

                // If boundaries are still pending (e.g. cold launch / active drain),
                // publish the provisional session cleanly so duration & End Sleep
                // appear immediately without fabricating scores or wake confirmation.
                guard onset && wake && !pendingMorningEvaluation else {
                    BLEDiagnosticLog.shared.log("morningMetrics reason=\(reason) outcome=provisional_published onset=\(onset) wake=\(wake) fetchMs=\(fetchMS)")
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        guard self.historyForegroundActive else {
                            self.preservePendingMorningWork(
                                reason: reason,
                                isExternal: SleepPublicationGuard.isExternalTrigger(reason: reason, retryAttempt: retryAttempt)
                            )
                            return
                        }
                        guard !SleepPublicationGuard.calendarChanged(captured: calendar, current: .current) else {
                            self.requestMorningRetry(reason: reason)
                            return
                        }
                        if (restagedHeldWake && wakeSourceAtStart == nil) ||
                           ((restagedHeldWake || !morningPendingSessions.isEmpty) &&
                            (self.confirmedWakeSourceScope != wakeSourceAtStart ||
                             self.canonicalProjectionOwner != wakeOwnerAtStart || self.connectionGeneration != wakeConnectionAtStart ||
                             self.historySyncGeneration != syncGenerationAtStart ||
                             self.retainedHistoryRevision != retainedRevisionAtStart)) {
                            self.requestMorningRetry(reason: reason)
                            return
                        }
                        if !SleepUpgradeReconciliation.shouldCommitMorningPass(
                            capturedCanonicalGeneration: canonicalGeneration,
                            currentCanonicalGeneration: self.canonicalSleepGeneration,
                            capturedCorrectionRevision: revision,
                            currentCorrectionRevision: self.sleepCorrectionRevision,
                            capturedWakeRevision: wakeRevision,
                            currentWakeRevision: self.manualWakeRevision,
                            capturedUpgradePending: upgradeReconcile,
                            currentUpgradePending: self.upgradeReconciliationPending
                        ) {
                            if force || SleepPublicationGuard.isExternalTrigger(reason: reason, retryAttempt: retryAttempt) ||
                               (rowTailUnix ?? Int.min) > (self.summary?.lastUnix ?? Int.min) ||
                               self.summary?.latestSleepPublicationPending(calendar: calendar) == true {
                                self.requestMorningRetry(reason: reason)
                            }
                            return
                        }
                        guard self.immediateSleepRequest == request,
                              self.sleepCorrectionRevision == revision,
                              self.manualWakeRevision == wakeRevision,
                              self.latestSleepSession(calendar: calendar)?.lifecycleID == cached?.lifecycleID else {
                            // Invalidated mid-query: request a rerun instead of dropping silently.
                            self.requestMorningRetry(reason: reason)
                            return
                        }
                        guard SleepReliabilityV5.morningSnapshotMatches(captured: previousSummary, current: self.summary) else {
                            self.requestMorningRetry(reason: reason)
                            return
                        }
                        let currentWakeAuthority = self.wakeAuthoritySnapshot(calendar: calendar)
                        if Self.wakeAuthorityRequiresReevaluation(captured: wakeAuthorityKeyAtStart,
                            current: currentWakeAuthority?.key, heldResult: restagedHeldWake || !morningPendingSessions.isEmpty,
                            evaluated: [session]) {
                            BLEDiagnosticLog.shared.log("morningMetrics outcome=stale_wake_authority")
                            self.requestMorningRetry(reason: reason)
                            return
                        }
                        var fresh = self.summary ?? .empty
                        fresh.sleepSessions = completedSessions
                        fresh.sleepStaging = pendingMorningEvaluation ? nil : session.staging
                        fresh.provisionalHeldWakeEvaluations = morningRecords
                        fresh.confirmedOnsetSessionID = onset ? session.lifecycleID : nil
                        fresh.confirmedWakeSessionID = wake ? session.lifecycleID : nil
                        guard fresh.latestSleepSession(calendar: calendar) == session else {
                            if SleepPublicationGuard.morningFailureAction(for: .sessionProtectionRejected) == .requestRetry {
                                self.requestMorningRetry(reason: reason)
                            } else {
                                BLEDiagnosticLog.shared.log("morningMetrics reason=\(reason) outcome=session_protection_rejected")
                            }
                            return
                        }
                        let previousSummarySnapshot = self.summary
                        let maskedDays = ProvisionalHeldWakeEvaluation.maskingDays(self.days,
                            primaryPendingDays: morningPendingDays, pendingSessions: morningPendingSessions)
                        let pendingDayChanged = maskedDays != self.days
                        let clearedScoreOrRecovery = (self.latestSleepSession(calendar: calendar) != session || pendingMorningEvaluation) && (
                            self.lastSleepAnalysis != nil ||
                            self.estimatedSleepPerformance != nil ||
                            self.immediateRecoveryDay != nil
                        )
                        let changedProjection = pendingDayChanged || clearedScoreOrRecovery
                        defer {
                            if SleepPublicationGuard.shouldAdvanceSleepGeneration(
                                summaryChanged: self.summary != previousSummarySnapshot,
                                scoreOrRecoveryChanged: changedProjection
                            ) {
                                self.sleepPublicationGeneration += 1
                            }
                            self.advanceMeasuredWakeLineage(from: currentWakeAuthority?.measured,
                                evaluated: session, canonical: canonicalGeneration,
                                sleep: self.sleepPublicationGeneration, calendar: calendar)
                            self.refreshUpgradePresentationFlags()
                            self.cancelMorningRecovery(resetEpisodes: true)
                        }
                        self.lastMorningEvaluatedTailUnix = rowTailUnix
                        if self.latestSleepSession(calendar: calendar) != session || pendingMorningEvaluation {
                            self.lastSleepAnalysis = nil
                            self.estimatedSleepPerformance = nil
                            self.immediateRecoveryDay = nil
                        }
                        if pendingDayChanged { self.days = maskedDays }
                        let summaryChanged = self.summary != fresh
                        if summaryChanged {
                            self.summary = fresh
                            self.noteWakeActionPublication(.morningProvisional, calendar: calendar)
                        }
                        // A previously persisted projection can be stale while
                        // the summary is byte-identical. Store the actual
                        // masked days/cleared results in that case as well.
                        if ProvisionalHeldWakeEvaluation.shouldPersistMorningProjection(summaryChanged: summaryChanged,
                            hasPendingSessions: !morningPendingSessions.isEmpty, projectionChanged: changedProjection) {
                            self.persistMetricsSnapshot()
                        }
                    }
                    return
                }
                let nightRows = Array(DailyAnalysis.rows(in: rows, from: session.startUnix, through: session.endUnix - 1))
                guard !nightRows.isEmpty else { return }
                let wakeCal = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
                let wakeKey = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(session.endUnix - 1)), calendar: wakeCal)
                let eligible = completedSessions.filter {
                    $0.lifecycleID == session.lifecycleID || !(previousSummary?.unscoredSleepSessionIDs(calendar: calendar).contains($0.lifecycleID) ?? false)
                }
                let sameDay = eligible.filter {
                    JournalStore.dayKey(
                        for: Date(timeIntervalSince1970: Double($0.endUnix - 1)),
                        calendar: SleepReliabilityV5.wakeDayCalendar(for: $0, fallback: calendar)
                    ) == wakeKey
                }
                let validWornSeconds = Set(nightRows.lazy.filter {
                    $0.wearing && (35...220).contains($0.heartRate)
                }.map(\.unix)).count
                var nightlyDay = SleepReliabilityV5.canPublishBoundedDayMetrics(
                    session: session, sameDaySessionCount: sameDay.count, validNightWornSeconds: validWornSeconds
                )
                    ? DailyAnalysis.recoveryDay(for: session, in: DailyAnalysis.metrics(from: nightRows,
                        sex: sexSnapshot, maxHR: maxSnapshot, calendar: wakeCal,
                        classificationCalendar: calendar, analyzedSleepSessions: [session]), calendar: wakeCal)
                    : nil
                // Bounded and full analysis share the exact-night respiratory calculation.
                // A stale row for this day must not supply another window's
                // nightly HRV, consistency, or sleep duration.
                var combinedDays = priorDays.filter {
                    $0.dateKey < wakeKey ||
                    ($0.dateKey == wakeKey && $0.sleepStartUnix == session.startUnix &&
                        $0.sleepEndUnix == session.endUnix - 1)
                }.map { masksMorningDay($0) ? $0.awaitingHeldWakeEvaluation() : $0 }
                if let nightlyDay {
                    combinedDays.removeAll { $0.dateKey == wakeKey }
                    combinedDays.append(nightlyDay)
                    combinedDays.sort { $0.dateKey < $1.dateKey }
                }
                let nights = Array(combinedDays.suffix(14)).compactMap(\.night)
                let baseline = DailyAnalysis.baseline(from: Array(combinedDays.filter { $0.state == "sleep" }.suffix(DailyAnalysis.rollingBaselineDays)))
                let need = SleepCoach.scoredNightNeed(baseNeedHours: needSnapshot, days: combinedDays,
                    sessions: eligible, imported: imported, corrections: corrections,
                    session: session, calendar: wakeCal, classificationCalendar: calendar)
                // Bounded scoring is transient until canonical history merges.
                // Do not substitute an unrelated night's sleep-stress report.
                let report = SleepReport.analyze(samples: nightRows, session: session, needHours: need.totalHours,
                    nights: nights, sleepBaseline: baseline, sleepNeedBreakdown: need,
                    allowNearCompleteEstimate: true, calendar: wakeCal)
                // Never feed an estimated near-complete sleep score into
                // production DayMetrics or Recovery.
                nightlyDay?.sleepPerformancePct = session.isComplete ? report?.performancePct : nil
                let completedDay = nightlyDay
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard self.historyForegroundActive else {
                        self.preservePendingMorningWork(
                            reason: reason,
                            isExternal: SleepPublicationGuard.isExternalTrigger(reason: reason, retryAttempt: retryAttempt)
                        )
                        return
                    }
                    guard !SleepPublicationGuard.calendarChanged(captured: calendar, current: .current) else {
                        self.requestMorningRetry(reason: reason)
                        return
                    }
                    if (restagedHeldWake && wakeSourceAtStart == nil) ||
                       ((restagedHeldWake || !morningPendingSessions.isEmpty) &&
                        (self.confirmedWakeSourceScope != wakeSourceAtStart ||
                         self.canonicalProjectionOwner != wakeOwnerAtStart || self.connectionGeneration != wakeConnectionAtStart ||
                         self.historySyncGeneration != syncGenerationAtStart ||
                         self.retainedHistoryRevision != retainedRevisionAtStart)) {
                        self.requestMorningRetry(reason: reason)
                        return
                    }
                    if !SleepUpgradeReconciliation.shouldCommitMorningPass(
                        capturedCanonicalGeneration: canonicalGeneration,
                        currentCanonicalGeneration: self.canonicalSleepGeneration,
                        capturedCorrectionRevision: revision,
                        currentCorrectionRevision: self.sleepCorrectionRevision,
                        capturedWakeRevision: wakeRevision,
                        currentWakeRevision: self.manualWakeRevision,
                        capturedUpgradePending: upgradeReconcile,
                        currentUpgradePending: self.upgradeReconciliationPending
                    ) {
                        if force || SleepPublicationGuard.isExternalTrigger(reason: reason, retryAttempt: retryAttempt) ||
                           (rowTailUnix ?? Int.min) > (self.summary?.lastUnix ?? Int.min) ||
                           self.summary?.latestSleepPublicationPending(calendar: calendar) == true {
                            self.requestMorningRetry(reason: reason)
                        }
                        return
                    }
                    guard self.immediateSleepRequest == request,
                          self.sleepCorrectionRevision == revision,
                          self.manualWakeRevision == wakeRevision,
                          (cached == nil || self.latestSleepSession(calendar: calendar)?.lifecycleID == cached?.lifecycleID ||
                              self.latestSleepSession(calendar: calendar)?.matchesSameLogicalNight(expectedSessionID: cached?.lifecycleID) == true) else {
                        self.requestMorningRetry(reason: reason)
                        return
                    }
                    guard SleepReliabilityV5.morningSnapshotMatches(captured: previousSummary, current: self.summary) else {
                        self.requestMorningRetry(reason: reason)
                        return
                    }
                    let currentWakeAuthority = self.wakeAuthoritySnapshot(calendar: calendar)
                    if Self.wakeAuthorityRequiresReevaluation(captured: wakeAuthorityKeyAtStart,
                        current: currentWakeAuthority?.key, heldResult: restagedHeldWake || !morningPendingSessions.isEmpty,
                        evaluated: [session]) {
                        BLEDiagnosticLog.shared.log("morningMetrics outcome=stale_wake_authority")
                        self.requestMorningRetry(reason: reason)
                        return
                    }
                    var fresh = self.summary ?? .empty
                    // Publish only the bounded night, never replace a newer
                    // session or the complete archive's unrelated metrics.
                    fresh.sleepSessions = completedSessions
                    fresh.sleepStaging = session.staging
                    fresh.provisionalHeldWakeEvaluations = morningRecords
                    fresh.confirmedOnsetSessionID = session.lifecycleID
                    fresh.confirmedWakeSessionID = session.lifecycleID
                    guard fresh.latestSleepSession(calendar: calendar) == session else {
                        if SleepPublicationGuard.morningFailureAction(for: .sessionProtectionRejected) == .requestRetry {
                            self.requestMorningRetry(reason: reason)
                        } else {
                            BLEDiagnosticLog.shared.log("morningMetrics reason=\(reason) outcome=session_protection_rejected")
                        }
                        return
                    }
                    let previousSummarySnapshot = self.summary
                    let previousSession = self.latestSleepSession(calendar: calendar)
                    let previousAnalysis = self.lastSleepAnalysis
                    let previousEstimatedPerformance = self.estimatedSleepPerformance
                    let previousImmediateRecovery = self.immediateRecoveryDay
                    let maskedDays = ProvisionalHeldWakeEvaluation.maskingDays(self.days,
                        primaryPendingDays: morningPendingDays, pendingSessions: morningPendingSessions)
                    let pendingDayChanged = maskedDays != self.days
                    defer {
                        let summaryChanged = self.summary != previousSummarySnapshot ||
                            self.latestSleepSession(calendar: calendar) != previousSession
                        let scoreOrRecoveryChanged =
                            self.lastSleepAnalysis != previousAnalysis ||
                            self.estimatedSleepPerformance != previousEstimatedPerformance ||
                            self.immediateRecoveryDay != previousImmediateRecovery || pendingDayChanged
                        if SleepPublicationGuard.shouldAdvanceSleepGeneration(
                            summaryChanged: summaryChanged,
                            scoreOrRecoveryChanged: scoreOrRecoveryChanged
                        ) {
                            self.sleepPublicationGeneration += 1
                        }
                        self.advanceMeasuredWakeLineage(from: currentWakeAuthority?.measured,
                            evaluated: session, canonical: canonicalGeneration,
                            sleep: self.sleepPublicationGeneration, calendar: calendar)
                        self.recordValidatedCurrentNightIfEligible(calendar: calendar)
                        self.cancelMorningRecovery(resetEpisodes: true)
                    }
                    self.lastMorningEvaluatedTailUnix = rowTailUnix
                    if self.latestSleepSession(calendar: calendar) != session {
                        self.lastSleepAnalysis = nil
                        self.estimatedSleepPerformance = nil
                        self.immediateRecoveryDay = nil
                    }
                    if pendingDayChanged { self.days = maskedDays }
                    if self.summary != fresh {
                        self.summary = fresh
                        self.noteWakeActionPublication(.morningFinal, calendar: calendar)
                    }
                    if let report, report.hours >= 0, (session.asleepHours != nil) {
                        self.lastSleepAnalysis = report
                        self.estimatedSleepPerformance = nil
                    } else if self.lastSleepAnalysis == nil, let score = report?.performancePct, score.isFinite {
                        self.estimatedSleepPerformance = score
                    }
                    let canonicalDay = DailyAnalysis.recoveryDay(for: session, in: self.days, calendar: wakeCal)
                    if canonicalDay == nil || (canonicalDay?.qualifiedRespiratoryRate == nil &&
                                               completedDay?.qualifiedRespiratoryRate != nil) {
                        self.immediateRecoveryDay = completedDay
                    }
                    // Persist the bounded summary and its matching score together.
                    // The transient immediateRecoveryDay is intentionally not canonical history.
                    // Bounded rows never settle an upgrade: the pass-completion handler
                    // hands off to canonical full-history reconciliation instead.
                    self.persistMetricsSnapshot()
                    BLEDiagnosticLog.shared.log("morningMetrics reason=\(reason) outcome=published fetchMs=\(fetchMS) totalMs=\(Int(Date().timeIntervalSince(began) * 1000)) score=\(report != nil)")
                }
            } catch {
                BLEDiagnosticLog.shared.log("morningMetrics reason=\(reason) outcome=read_failed error=\(error.localizedDescription)")
            }
        }
    }

    func resumeHistoryProcessing() {
        if drainStartedAt != nil {
            tickDrain(forceCheckpoint: true)
        } else if hasUnsavedArchiveRecords && !isSavingHistory {
            mergeHistoricalArchive([]) { [weak self] outcome in
                guard let self else { return }
                self.continueAfterHydratedArchive(outcome) { self.recalculateRetainedMetrics() }
            }
        } else if status.isReady, isConnected,
                  HistorySyncPolicy.shouldResumeIncompleteForeground(
                    hasIncompleteHistory: hasIncompleteHistory,
                    now: Date(), lastAttempt: lastSyncAttempt, foreground: true) {
            // A timed-out drain can leave a persisted, incomplete night. Do not
            // let the normal foreground cooldown suppress its recovery attempt.
            // readHistory() still enforces pairing and active-drain guards.
            readHistory()
        }
    }

    var recovery: RecoveryResult {
        // Like Sleep Performance, withhold the current score until the
        // upgrade's canonical night and persisted metrics have settled.
        if isReconcilingSleepUpgrade {
            return RecoveryResult(score: nil, reason: "Updating the saved sleep window",
                                  hrvComponent: nil, rhrComponent: nil, sleepComponent: nil)
        }
        if summary?.latestSleepPublicationPending == true {
            return RecoveryResult(score: nil, reason: summary?.latestHeldWakeEvaluationPending == true
                ? "Waiting for qualifying evidence for the current sleep evaluation" : "Waiting for band history to confirm sleep",
                                  hrvComponent: nil, rhrComponent: nil, sleepComponent: nil)
        }
        return recoveryAssessment(for: latestSleepSession).result
    }

    var recoveryNight: DayMetrics? { recoveryNight(calendar: .current) }

    private func recoveryNight(calendar: Calendar) -> DayMetrics? {
        guard summary?.latestSleepPublicationPending(calendar: calendar) != true,
              let session = latestSleepSession(calendar: calendar) else { return nil }
        return DailyAnalysis.recoveryDay(for: session, in: days, calendar: calendar)
            ?? DailyAnalysis.recoveryDay(for: session, in: immediateRecoveryDay.map { [$0] } ?? [], calendar: calendar)
    }

    private func recoveryAssessment(for session: SleepSession?, date: Date = Date(),
                                    calendar: Calendar = .current) -> DatedRecovery {
        DailyAnalysis.recoveryAssessment(for: session, in: days, immediateDay: immediateRecoveryDay,
                                        sleepNeedHours: needHours, date: date, calendar: calendar)
    }

    func exportRecoveryDiagnostics(upcomingSleepPlan: SleepRecommendation? = nil) async throws -> URL {
        guard !isAnalyzingHistory, let session = latestSleepSession else { throw SleepDiagnostics.ExportError.noNight }
        let calendar = Calendar.current
        let assessment = recoveryAssessment(for: session, calendar: calendar)
        let oldDay = days.first {
            $0.dateKey == assessment.dateKey && $0.sleepStartUnix == session.startUnix
                && $0.sleepEndUnix == session.endUnix - 1
        }
        let legacy = DatedRecovery.replayLegacyHome(day: oldDay, priorDays: days,
            dateKey: assessment.dateKey, sleepNeedHours: needHours)
        let sleepAnalysis = lastSleepAnalysis
        let sync = lastHistorySyncAt
        let revision = Bundle.main.object(forInfoDictionaryKey: "StrapBuildRevision") as? String
        let opticalEvidence = nativeDeepTelemetry.respiratoryEvidence
        let archived = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[V18Sample], Error>) in
            archiveWriter.samples(from: session.startUnix, through: session.endUnix - 1) {
                continuation.resume(with: $0)
            }
        }
        let samples = HistoricalCaptureRecovery.merged(archived).values.sorted { $0.unix < $1.unix }
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recovery-exports", isDirectory: true)
        return try await Task.detached(priority: .utility) {
            let deep = session.staging.segments.filter { $0.stage == .deep && $0.endUnix > $0.startUnix }
                .map { $0.startUnix...($0.endUnix - 1) }
            let lateBounds: Range<Int>? = session.isComplete && session.endUnix > session.startUnix
                ? (session.startUnix..<session.endUnix) : nil
            let hrv = Hrv.windowedSleepHRV(samples, deepEpochs: deep, windowSeconds: 300,
                                           lateWeightingBounds: lateBounds)
            var stageEvidence: [SleepStager.StageDecisionEvidence] = []
            _ = SleepStager.stage(samples: samples, period: SleepPeriod(
                startUnix: session.startUnix, endUnix: session.endUnix - 1,
                quietFraction: 0, meanHR: 0, wakeEvents: 0),
                decisionSink: { stageEvidence = $0 })
            let assessmentBreakdown = RecoveryDiagnostics.Breakdown(assessment: assessment)
            let legacyBreakdown = RecoveryDiagnostics.Breakdown(assessment: legacy)
            let hrvEvidence = RecoveryDiagnostics.hrvWindowEvidence(samples: samples, session: session)
            let report = RecoveryDiagnostics.Report(
                buildRevision: revision, timezone: calendar.timeZone.identifier,
                lastCompletedHistorySync: sync, assessment: assessment,
                breakdown: assessmentBreakdown, legacyHomeReplay: legacy,
                legacyHomeBreakdown: legacyBreakdown, session: session,
                archiveFirstUnix: samples.first?.unix, archiveLastUnix: samples.last?.unix,
                archiveFirstRecordIndex: samples.first?.header.recordIndex,
                archiveLastRecordIndex: samples.last?.header.recordIndex,
                archiveSampleCount: samples.count, recomputedHRV: hrv.result,
                recomputedHRVWindowSeconds: hrv.windowSeconds, recomputedHRVUsedDeepSleep: hrv.usedSWSFallback,
                quietWindows: Hrv.restingWindowDiagnostics(samples, minWindowS: 300),
                deepQuietWindows: Hrv.restingWindowDiagnostics(
                    samples.filter { sample in deep.contains { $0.contains(sample.unix) } }, minWindowS: 300),
                recomputedRHR: Hrv.restingHeartRate(samples, windowS: 300),
                shadowHrvCandidates: Hrv.shadowCandidateSummaries(samples: samples, deepEpochs: deep,
                    sleepBounds: session.isComplete ? session.startUnix..<session.endUnix : nil),
                hrvWindowEvidence: hrvEvidence,
                sleepAnalysis: sleepAnalysis,
                upcomingSleepPlan: upcomingSleepPlan,
                respiratoryRate: assessment.day?.respiratoryRate,
                respiratoryBaseline: assessmentBreakdown?.respiratoryBaseline,
                sleepPerformancePct: assessment.day?.sleepPerformancePct,
                skinTemperatureC: assessment.day?.skinTemperatureC,
                oxygenCandidatePct: assessment.day?.oxygenCandidatePct,
                sensorCalibrationEvidence: SensorCalibrationResearch.nightEvidence(
                    samples: samples, startUnix: session.startUnix, endUnix: session.endUnix),
                temperatureFunnel: NightTemperature.funnel(archived, session: session),
                oxygenCandidateSummary: Recovery.spo2Summary(samples),
                stageDecisionEvidence: stageEvidence,
                shadowSpectralRespiration: OpenStrapAdoptionResearch.respiratoryReport(
                    samples: samples, startUnix: session.startUnix, endUnix: session.endUnix),
                vitalAccuracyV3: VitalAccuracyV3.evaluate(samples: samples, session: session,
                    optical: opticalEvidence, hrvWindows: hrvEvidence))
            return try RecoveryDiagnostics.write(report, to: directory)
        }.value
    }

    /// Import dated WHOOP recovery inputs without overwriting band-captured
    /// values. The imported days are persisted and can contribute to baselines.
    @discardableResult
    func importWhoopHistory(_ rows: [WhoopCSVImport.Row]) -> Int {
        var byDate = Dictionary(uniqueKeysWithValues: days.map { ($0.dateKey, $0) })
        var inserted = 0
        for row in rows {
            if let old = byDate[row.dateKey] {
                // Prefer locally measured values when present; fill only gaps.
                guard old.lnRMSSD == nil || old.restingHR == nil else { continue }
                byDate[row.dateKey] = DayMetrics(
                    dateKey: old.dateKey, state: old.state,
                    restingHR: old.restingHR ?? row.restingHR,
                    lnRMSSD: old.lnRMSSD ?? log(row.hrvMS),
                    hrvWindowSeconds: old.hrvWindowSeconds,
                    sleepHours: old.sleepHours, sleepStartUnix: old.sleepStartUnix,
                    sleepEndUnix: old.sleepEndUnix, strain: old.strain, steps: old.steps,
                    sleepDurationReliable: old.sleepDurationReliable,
                    respiratoryRate: old.respiratoryRate,
                    sleepPerformancePct: old.sleepPerformancePct,
                    zoneSeconds: old.zoneSeconds,
                    awakeLnRMSSD: old.awakeLnRMSSD,
                    awakeRestingHR: old.awakeRestingHR,
                    restingHRWindowSeconds: old.restingHRWindowSeconds,
                    respiratoryWindows: old.respiratoryWindows,
                    respiratoryReason: old.respiratoryReason,
                    skinTemperatureC: old.skinTemperatureC,
                    skinTemperatureSeconds: old.skinTemperatureSeconds,
                    skinTemperatureSource: old.skinTemperatureSource,
                    oxygenCandidatePct: old.qualifiedOxygenCandidate,
                    oxygenCandidateRecipe: old.qualifiedOxygenCandidate == nil ? nil : old.oxygenCandidateRecipe,
                    zoneCoverageStartUnix: old.zoneCoverageStartUnix,
                    zoneCoverageEndUnix: old.zoneCoverageEndUnix
                )
            } else {
                byDate[row.dateKey] = DayMetrics(
                    dateKey: row.dateKey, state: "imported",
                    restingHR: row.restingHR, lnRMSSD: log(row.hrvMS),
                    hrvWindowSeconds: 0, sleepHours: 0,
                    sleepStartUnix: nil, sleepEndUnix: nil, strain: nil, steps: nil
                )
            }
            inserted += 1
        }
        if inserted > 0 {
            days = byDate.values.sorted { $0.dateKey < $1.dateKey }
            persistMetricsSnapshot()
        }
        return inserted
    }

    // MARK: - Connection

    func connect(sex: Sex, maxHR: Double?, restingHR: Double? = nil, needHours: Double) {
        guard pendingPairID == nil else { return }
        explicitlyDisconnected = false
        reconnectNotBefore = nil
        bondRecoveryPausedAt = nil
        handshakeFailures = 0
        staleHRReconnects = 0
        hrRecoveryAttempts = 0
        configure(sex: sex, maxHR: maxHR, restingHR: restingHR, needHours: needHours)
        stopPicker()
        wantsConnection = true
        if let peripheral, peripheral.state == .connected {
            maybeBeginHandshake()
            return
        }
        // A saved CoreBluetooth peripheral can remain in .connecting forever
        // without didConnect/didFailToConnect (e.g. the band stopped advertising).
        // A deliberate Connect tap must recover instead of silently returning.
        if let peripheral, peripheral.state == .connecting {
            lastMessage = "Retrying saved strap connection and discovery…"
            central.cancelPeripheralConnection(peripheral)
            self.peripheral = nil
            cancelReconnectWake()
            if central.state == .poweredOn { beginScan() }
            return
        }
        if central.state == .poweredOn {
            reconnectSavedPeripheralOrScan()
        } else {
            lastMessage = status.title
        }
    }

    /// Open a discovery pass for the picker. Nothing connects until the user
    /// taps a row, so two straps on the same desk cannot race for the link.
    func findBands() {
        guard central.state == .poweredOn else {
            lastMessage = status.title
            return
        }
        stopPicker()
        pickerMode = true
        isFindingBands = true
        wantsConnection = true
        if !isConnected { transportLifecycle = .searching }
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isFindingBands else { return }
            self.isFindingBands = false
            self.pickerMode = false
            self.central.stopScan()
            if self.discoveredBands.isEmpty {
                self.lastMessage = "No straps found. Bring the band close, and forget it in iPhone Settings → Bluetooth if it is paired there."
            }
        }
        pickerTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }

    /// Connect to a strap the picker found and remember it for next launch.
    func connect(to band: DiscoveredBand) {
        pairingFailure = nil
        guard pendingPairID == nil, central.state == .poweredOn else {
            lastMessage = status.title
            pairingFailure = lastMessage
            return
        }
        explicitlyDisconnected = false
        reconnectNotBefore = nil
        bondRecoveryPausedAt = nil
        handshakeFailures = 0
        if band.id != preferredBandID,
           drainStartedAt != nil || isSavingHistory || isAnalyzingHistory {
            lastMessage = "History sync is finishing. Select the other band again after it completes."
            pairingFailure = lastMessage
            return
        }
        let target = discoveredPeripherals[band.id]
            ?? central.retrievePeripherals(withIdentifiers: [band.uuid]).first
        guard let target else {
            lastMessage = "That strap is out of range now — search again."
            pairingFailure = lastMessage
            return
        }
        pickerTimeout?.cancel()
        pickerTimeout = nil
        scanTimeout?.cancel()
        scanTimeout = nil
        isFindingBands = false
        pickerMode = false
        central.stopScan()

        wantsConnection = true

        // Keep the existing verified association until the selected candidate
        // completes its own matching CLIENT_HELLO exchange.
        if let current = peripheral, current.identifier == target.identifier,
           current.state == .connected, hrBondConfirmed {
            return
        }
        pendingPairID = band.id
        refreshRecordedTodaySteps()
        if let current = peripheral, current.identifier == target.identifier,
           current.state == .connected || current.state == .connecting {
            armPendingPairDeadline()
            return
        }

        if let current = peripheral, current.state != .disconnected,
           current.identifier != target.identifier {
            central.cancelPeripheralConnection(current)
        }
        cancelReconnectWake()
        reconnectAttempt = 0
        resetLink()
        if preferredBandID != band.id {
            serialNumber = nil
            firmwareRevision = nil
            hardwareRevision = nil
            modelNumber = nil
            batteryPercent = nil
        }
        bandName = band.name
        target.delegate = self
        peripheral = target
        discoveredBands = []
        discoveredPeripherals = [:]
        status = .connecting(band.name)
        requestConnection(target)
        armPendingPairDeadline()
    }

    private func requestConnection(_ target: CBPeripheral) {
        if singleFlightConnectTargetID == target.identifier,
           (target.state == .connecting || target.state == .connected),
           peripheral === target {
            return
        }
        if connectAttemptStartedAt == nil {
            connectAttemptStartedAt = Date()
        }
        singleFlightConnectTargetID = target.identifier
        lastConnectionRequestAt = Date()
        if let activation = foregroundHistoryIntent.pendingAt {
            BLEDiagnosticLog.shared.log("historyForeground connectionRequested activationMs=\(Int(Date().timeIntervalSince(activation) * 1000))")
        }
        transportLifecycle = .connecting(attempt: max(1, reconnectAttempt + 1))
        central.connect(target, options: nil)
    }

    private func armPendingPairDeadline() {
        pendingPairDeadline?.cancel()
        let candidate = pendingPairID
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingPairID == candidate, candidate != nil,
                  self.peripheral?.state != .connected else { return }
            self.abortPendingPair("Connection timed out. Put the band in pairing mode and search again.")
        }
        pendingPairDeadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    private func abortPendingPair(_ message: String, restorePrevious: Bool = true) {
        guard pendingPairID != nil else { return }
        pendingPairDeadline?.cancel()
        pendingPairDeadline = nil
        pendingPairID = nil
        refreshRecordedTodaySteps()
        bondRecoveryPausedAt = nil
        let failed = peripheral
        peripheral = nil
        wantsConnection = false
        resetLink()
        if let failed { central.cancelPeripheralConnection(failed) }
        firmwareRevision = UserDefaults.standard.string(forKey: Keys.cachedFirmware)
        hardwareRevision = UserDefaults.standard.string(forKey: Keys.cachedHardware)
        serialNumber = UserDefaults.standard.string(forKey: Keys.cachedSerial)
        modelNumber = UserDefaults.standard.string(forKey: Keys.cachedModel)
        bandName = preferredBandName
        batteryPercent = nil
        status = .failed(message)
        transportLifecycle = .failed(.connectFailed(code: nil))
        lastMessage = message
        pairingFailure = message
        if restorePrevious, preferredBandID != nil, !explicitlyDisconnected {
            // The old association was never overwritten. Re-arm it now, not
            // only when the user closes the picker.
            stopPicker()
            wantsConnection = true
            lastConnectionRepair = "Restoring previous saved band after failed selection"
            reconnectSavedPeripheralOrScan()
            lastMessage = message
        }
    }

    /// Drop the saved choice without touching the current link; the next
    /// Connect picks whichever strap answers first.
    func forgetPreferredBand() {
        let forgottenID = preferredBandID
        UserDefaults.standard.removeObject(forKey: HomeSleepPresentation.ManualWakeActionReceipt.defaultsKey)
        clearHistoryOffloadIncident()
        preferredBandID = nil
        refreshRecordedTodaySteps()
        if let forgottenID {
            persistRecoveryPause(nil, for: forgottenID)
        }
        lastBandBatteryReading = nil
        UserDefaults.standard.removeObject(forKey: LastBandBatteryReading.storageKey)
        preferredBandName = nil
        firmwareRevision = nil
        hardwareRevision = nil
        serialNumber = nil
        modelNumber = nil
        resetPublishedRevisionTelemetry(incrementGeneration: true)
        liveStressEstimate = nil
        lastLiveStressAttemptUnix = nil
        hydratePersistedStressMinutesIfNeeded(force: true)
        UserDefaults.standard.removeObject(forKey: Keys.preferredBandID)
        UserDefaults.standard.removeObject(forKey: Keys.preferredBandName)
        UserDefaults.standard.removeObject(forKey: Keys.cachedFirmware)
        UserDefaults.standard.removeObject(forKey: Keys.cachedHardware)
        UserDefaults.standard.removeObject(forKey: Keys.cachedSerial)
        UserDefaults.standard.removeObject(forKey: Keys.cachedModel)
    }

    /// Set verified Broadcast Heart Rate (Command 14 / 0x0E).
    func setBroadcastHeartRate(enabled: Bool) {
        guard firmwareBLELease == nil else { return }
        isBroadcastingHR = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.broadcastHREnabled)
        guard isConnected, commandCharacteristic != nil else { return }
        enqueue(BandCommand.setGenericHRProfile.rawValue, body: [enabled ? 0x01 : 0x00])
    }

    /// Safely sends REBOOT_STRAP (Command 29 / 0x1D) to restart the WHOOP strap.
    /// Non-destructive: circular flash history buffers in SPI NOR flash survive warm MCU reset.
    func rebootBand() {
        guard firmwareBLELease == nil else { return }
        guard isConnected, commandCharacteristic != nil else {
            rebootMessage = "WHOOP is not connected"
            return
        }
        isRebooting = true
        rebootMessage = "Sending reboot command to WHOOP..."
        enqueue(BandCommand.rebootStrap.rawValue, body: [], response: true, onWrite: { [weak self] in
            self?.rebootExpectedDisconnect = true
            self?.rebootMessage = "Reboot command sent. Awaiting band restart..."
        })
    }

    /// Explicit unpair clears the saved association, terminates any active connection,
    /// and completely disables automatic reconnection until a new device is paired.
    func unpair() {
        explicitlyDisconnected = true
        restorationCoordinator.clear()
        restoredConnectingDeadline?.cancel()
        restoredConnectingDeadline = nil
        lastDisconnectionReason = .unpaired
        reconnectNotBefore = nil
        abortPendingPair("Pairing cancelled.", restorePrevious: false)
        bondRecoveryPausedAt = nil
        wantsConnection = false
        forgetPreferredBand()
        cancelReconnectWake()
        reconnectAttempt = 0
        if let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        resetLink()
        stopPicker()
        status = .unpaired
        transportLifecycle = .unpaired
        lastMessage = "Band unpaired. Double-tap your WHOOP to enter pairing mode when ready to pair."
        refreshRecordedTodaySteps()
    }

    /// Automatically restore and maintain connection to the saved WHOOP band without manual taps.
    func autoConnectIfNeeded() {
        guard !explicitlyDisconnected, !pickerMode, pendingPairID == nil else { return }
        let now = Date()
        if deferReconnectUntilEligible(now: now) { return }
        guard let id = preferredBandID, !id.isEmpty else {
            if peripheral == nil && status != .scanning {
                status = .unpaired
            }
            return
        }
        guard !isBondRecoveryPauseActive(at: now) else { return }

        // 1. If already connected, refresh telemetry, ensure streams, or advance
        // an unauthenticated link instead of silently consuming the recovery probe.
        if let peripheral, peripheral.state == .connected {
            guard hrBondConfirmed else {
                if !handshakeStarted {
                    guard beginBoundedRecoveryProbeIfPaused(now: now, for: id) else { return }
                    wantsConnection = true
                    advanceInitialNotificationRegistration()
                    maybeBeginHandshake()
                }
                return
            }
            wantsConnection = true
            refreshBattery()
            ensureHeartRateStream()
            if status != .draining && status != .authenticating {
                if let bpm = liveHeartRate {
                    status = .streaming(bpm: bpm)
                } else {
                    status = .connected(bandName ?? preferredBandName ?? "WHOOP MG")
                }
            }
            return
        }

        // 2. If already in flight, reuse existing connection attempt
        if central.isScanning || singleFlightConnectTargetID != nil || peripheral?.state == .connecting {
            return
        }
        if let pending = restorationCoordinator.pendingRestored,
           restorationCoordinator.awaitingPowerOn {
            BLEDiagnosticLog.shared.log("autoConnect deferred: restoration awaiting poweredOn id=\(pending.identifier.uuidString)")
            return
        }

        // 3. Central check before consuming an expired recovery cooldown
        guard central.state == .poweredOn else {
            if central.state == .poweredOff { status = .poweredOff }
            return
        }

        // 4. Consume expired recovery pause atomically now that a probe can run
        guard beginBoundedRecoveryProbeIfPaused(now: now, for: id) else { return }
        wantsConnection = true

        // 5. Reset retry counter and attempt immediate reconnect
        cancelReconnectWake()
        reconnectAttempt = 0
        reconnectSavedPeripheralOrScan()
    }

    /// Dedicated WHOOP pairing scan triggered by "Pair a Device" flow.
    func startPairingScan() {
        guard central.state == .poweredOn else {
            lastMessage = status.title
            return
        }
        guard pendingPairID == nil else { return }
        pairingFailure = nil
        stopPicker()
        cancelReconnectWake()
        scanTimeout?.cancel()
        scanTimeout = nil
        if let current = peripheral, current.state == .connecting {
            peripheral = nil
            central.cancelPeripheralConnection(current)
        }
        pickerMode = true
        isFindingBands = true
        discoveredBands = []
        discoveredPeripherals = [:]
        lastMessage = nil
        if !isConnected {
            status = .scanning
            transportLifecycle = .searching
        }
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isFindingBands else { return }
            self.isFindingBands = false
            // Keep selection mode active until the user selects or closes.
            self.central.stopScan()
            if self.discoveredBands.isEmpty {
                self.lastMessage = "No WHOOP bands found. Tap until the side LED blinks blue, then search again."
            }
        }
        pickerTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    func stopPairingScan() {
        let wasSelecting = pickerMode || pendingPairID != nil
        abortPendingPair("Pairing cancelled.")
        stopPicker()
        if !isConnected && preferredBandID == nil {
            status = .unpaired
        } else if wasSelecting, !isConnected, preferredBandID != nil, !explicitlyDisconnected {
            autoConnectIfNeeded()
        }
    }

    private func stopPicker() {
        pickerTimeout?.cancel()
        pickerTimeout = nil
        isFindingBands = false
        pickerMode = false
        discoveredBands = []
        discoveredPeripherals = [:]
        if central.state == .poweredOn { central.stopScan() }
    }

    func disconnect() {
        explicitlyDisconnected = true
        restorationCoordinator.clear()
        restoredConnectingDeadline?.cancel()
        restoredConnectingDeadline = nil
        lastDisconnectionReason = .explicitDisconnect
        reconnectNotBefore = nil
        bondRecoveryPausedAt = nil
        abortPendingPair("Pairing cancelled.", restorePrevious: false)
        wantsConnection = false
        cancelReconnectWake()
        reconnectAttempt = 0
        if drainStartedAt != nil {
            sendHistoricalAbortIfConnected()
            finishDrain(restoreConnectedState: false)
        }
        scanTimeout?.cancel()
        scanTimeout = nil
        stopPicker()
        if let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        resetLink()
        isLiveSession = false
        sessionStartedUnix = nil
        liveSamples = []
        status = .idle
        transportLifecycle = preferredBandID == nil ? .unpaired : .disconnected(.explicitDisconnect)
    }

    func refreshBattery() {
        guard let peripheral, let batteryCharacteristic else { return }
        peripheral.readValue(for: batteryCharacteristic)
    }

    // Preserve actual beat intervals outside manual live sessions. Keep one
    // timestamped record per second and bound disk use to the latest hour.
    // Gaps must not be treated as consecutive beats for RMSSD.
    private func archiveLiveRR(
        unix: Int,
        heartRate: Int,
        intervals: [Int],
        source: String,
        receivedAt: Date = Date(),
        rrDeclaredCount: Int? = nil,
        rrInvalidSlotMask: Int? = nil,
        provenance: LiveRRRecord.PacketProvenance? = nil
    ) {
        guard !intervals.isEmpty else { return }
        let hasDiscontinuity = (rrInvalidSlotMask ?? 0) != 0
        let entry = LiveSample(
            unix: unix,
            heartRate: heartRate,
            rrIntervalsMS: intervals,
            rrDeclaredCount: hasDiscontinuity ? rrDeclaredCount : nil,
            rrInvalidSlotMask: hasDiscontinuity ? rrInvalidSlotMask : nil
        )
        let stressEligible = wristState == .onWrist && !isCharging && !workoutStepRecordingRequested
        let stressToken = stressEligible && peripheral != nil && hrBondConfirmed
            ? LiveRRRecord.stressDeviceToken(stressDeviceID) : nil
        let resolvedProvenance = provenance ?? LiveRRRecord.PacketProvenance(
            deviceID: stressDeviceID,
            connectionGeneration: connectionGeneration,
            clockSynchronized: peripheral.map { historyClock.permitsHistory(on: $0.identifier) } ?? false,
            measurementUnix: receivedAt.timeIntervalSince1970,
            rrDeclaredCount: rrDeclaredCount,
            rrInvalidSlotMask: rrInvalidSlotMask,
            packetIdentityKey: LiveRRRecord.packetIdentityKey(
                source: source,
                deviceID: stressDeviceID,
                connectionGeneration: connectionGeneration,
                strapUnix: nil,
                strapSubsecQ15: nil,
                receivedAtUnix: receivedAt.timeIntervalSince1970,
                sample: entry
            )
        )
        if !resolvedProvenance.staleBufferedAtReceipt {
            recordValidRRPacketArrival(source: source, at: receivedAt)
        }
        let received = LiveRRRecord.received(
            entry,
            source: source,
            at: receivedAt,
            stressEligibleDeviceToken: stressToken,
            provenance: resolvedProvenance
        )
        pendingLiveRRRecords.append(received)
        if stressEligible {
            if resolvedProvenance.staleBufferedAtReceipt {
                pendingPipelineDiagnostics.recordRejected("type40_stale_buffered")
            } else {
                liveRRSourceWindows.ingest(received)
                if verifiedV2StressToken != stressToken {
                    verifiedV2StressWindows = LiveRRSourceWindows()
                    liveStressEstimate = nil
                    lastLiveStressAttemptUnix = nil
                    verifiedV2StressToken = stressToken
                }
                if stressToken != nil { verifiedV2StressWindows.ingest(received) }
            }
            if let stressToken {
                _ = shadowMeasurementWindows.ingest(
                    received,
                    requiredDeviceToken: stressToken,
                    currentGeneration: connectionGeneration
                )
            }
            updateLiveClockDiagnostics(at: unix)
            refreshLiveStressIfNeeded(unix: unix)
        } else {
            resetLiveStressInput()
            liveStressEstimate = nil
            liveStressV3Estimate = nil
        }
        if liveRRFlushWork == nil {
            let work = DispatchWorkItem { [weak self] in self?.persistLiveRRArchive(force: true) }
            liveRRFlushWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
        }
        if archivedLiveRRSamples.last?.unix == unix {
            if Hrv.preferRetransmittedRR(
                entry.rrWithInvalidBoundaries,
                over: archivedLiveRRSamples[archivedLiveRRSamples.count - 1].rrWithInvalidBoundaries
            ) {
                archivedLiveRRSamples[archivedLiveRRSamples.count - 1] = entry
                hasDirtyLiveRRUserDefaults = true
            }
        } else {
            archivedLiveRRSamples.append(entry)
            hasDirtyLiveRRUserDefaults = true
        }
        // The diagnostic tail is not the durable archive. Keep the same
        // 3600 samples, avoiding a full suffix assignment on every packet.
        if archivedLiveRRSamples.count > LegacyLiveRRInput.diagnosticLimit {
            let excess = archivedLiveRRSamples.count - LegacyLiveRRInput.diagnosticLimit
            archivedLiveRRSamples.removeFirst(excess)
        }
        persistLiveRRArchive()
    }
    private func resetLiveStressInput() {
        liveRRSourceWindows = LiveRRSourceWindows()
        verifiedV2StressWindows = LiveRRSourceWindows()
        verifiedV2StressToken = nil
        shadowMeasurementWindows.resetForReconnectOrDeviceSwitch(deviceToken: nil, generation: connectionGeneration)
        lastMaxVerifiedBandTimeByGeneration = nil
        liveClockDiagnostics = LiveClockDiagnostics()
    }

    private func updateLiveClockDiagnostics(at nowUnix: Int) {
        let stats = shadowMeasurementWindows.stats
        let shadowCoverage = shadowMeasurementWindows.coverage(at: nowUnix)
        let shadowType40 = shadowCoverage.first(where: { $0.source == "WHOOP Type-40" })?.observedSeconds ?? 0
        let shadow2A37 = shadowCoverage.first(where: { $0.source == "Bluetooth 2A37" })?.observedSeconds ?? 0
        let reference: StressEngineV2.QuietAwakeReference?
        if hrBondConfirmed, let peerID = peripheral?.identifier.uuidString,
           let personal = personalStressReferenceSnapshot?.reference {
            reference = StressEngineV2.personalArchiveReferenceForVerifiedLive(
                personalReference: personal,
                personalModelVersion: personalStressReferenceSnapshot?.modelVersion,
                nowUnix: nowUnix,
                verifiedDeviceID: peerID
            )
        } else {
            reference = nil
        }
        let shadowWindows = shadowMeasurementWindows.asLiveRRSourceWindows(at: nowUnix)
        let shadowEstimate = reference.flatMap {
            StressEngineV2.estimateLive(
                windows: shadowWindows,
                reference: $0,
                nowUnix: nowUnix,
                onWrist: wristState == .onWrist,
                workoutActive: workoutStepRecordingRequested
            )
        }
        liveClockDiagnostics = LiveClockDiagnostics(
            sameReceiptSecondDistinctPackets: stats.sameReceiptSecondDistinctCount,
            exactDuplicatePackets: stats.exactDuplicatesIgnored,
            conflictingDuplicatePackets: stats.conflictingDuplicatesReplaced,
            staleBufferedPackets: stats.staleBufferedRejected,
            invalidClockPackets: stats.invalidClockRejected,
            futureClockPackets: stats.futureClockRejected,
            clockResetCount: stats.clockResetFences,
            outOfOrderPackets: stats.outOfOrderAcceptedCount,
            shadowType40CoverageSeconds: shadowType40,
            shadow2A37CoverageSeconds: shadow2A37,
            shadowStressEstimate: shadowEstimate
        )
    }

    private func refreshLiveStressIfNeeded(unix: Int) {
        guard liveStressConnected else { return }
        if let last = lastLiveStressAttemptUnix, unix >= last, unix - last < 15 { return }
        lastLiveStressAttemptUnix = unix
        let reference: StressEngineV2.QuietAwakeReference?
        if hrBondConfirmed, let peerID = peripheral?.identifier.uuidString,
           peerID == stressDeviceID, let token = LiveRRRecord.stressDeviceToken(peerID),
           token == verifiedV2StressToken {
            reference = StressEngineV2.personalArchiveReferenceForVerifiedLive(
                personalReference: personalStressReferenceSnapshot?.reference,
                personalModelVersion: personalStressReferenceSnapshot?.modelVersion,
                nowUnix: unix, verifiedDeviceID: peerID)
        } else {
            reference = nil
        }
        liveStressEstimate = reference.flatMap {
            StressEngineV2.estimateLive(windows: verifiedV2StressWindows,
                reference: $0, nowUnix: unix, onWrist: true, workoutActive: false)
        }
        liveStressV3Estimate = summary?.stressEngineV3?.reference.flatMap {
            StressEngineV3.live(windows: liveRRSourceWindows, reference: $0,
                nowUnix: unix, onWrist: true, workoutActive: false)
        }
    }

    var liveStressConnected: Bool {
        isConnected && wristState == .onWrist && !isCharging && !workoutStepRecordingRequested
    }

    private func scheduleLiveRRStorageRetry() {
        liveRRRetryPending = true
        guard liveRRFlushWork == nil else { return }
        let retry = DispatchWorkItem { [weak self] in
            self?.persistLiveRRArchive(force: true)
        }
        liveRRFlushWork = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: retry)
    }

    func persistLiveRRArchive(force: Bool = false, completion: (() -> Void)? = nil) {
        // A background/backup caller may need a barrier for earlier queued
        // writes even if the in-memory notification buffer is now empty.
        guard !archivedLiveRRSamples.isEmpty || !pendingLiveRRRecords.isEmpty || liveRRRetryPending else {
            if let completion { archiveWriter.waitForLiveRRWrites(completion: completion) }
            return
        }
        let needsSQLiteWrite = !pendingLiveRRRecords.isEmpty
        let needsDefaultsWrite = liveRRMigrationComplete && hasDirtyLiveRRUserDefaults
        guard needsSQLiteWrite || needsDefaultsWrite || !liveRRMigrationComplete || liveRRRetryPending else {
            if let completion { archiveWriter.waitForLiveRRWrites(completion: completion) }
            return
        }
        let interval = refreshPowerBudgetPolicy().rrArchiveFlushIntervalSeconds
        guard completion != nil || force || Date().timeIntervalSince(lastLiveRRSaveAt) >= interval else { return }
        lastLiveRRSaveAt = Date()
        liveRRArchiveWriteCountForTesting += 1
        liveRRFlushWork?.cancel(); liveRRFlushWork = nil
        let records = pendingLiveRRRecords
        pendingLiveRRRecords = []
        let recentCache = needsDefaultsWrite ? archivedLiveRRSamples : nil
        if recentCache != nil { hasDirtyLiveRRUserDefaults = false }
        archiveWriter.persistLiveRR(records) { [weak self] result in
            defer { completion?() }
            switch result {
            case .success(let count):
                self?.persistedLiveRRCount = count
                self?.liveRRMigrationComplete = true
                self?.liveRRRetryPending = false
                if let recentCache { self?.preferencesWriter.write(recentCache, forKey: Keys.liveRRArchive) }
            case .failure(let error):
                if recentCache != nil { self?.hasDirtyLiveRRUserDefaults = true }
                self?.syncBlockedRecoveryAudit(error)
                self?.historySyncError = "Live R-R save failed; pending records retained for retry: " + error.localizedDescription
                // Retry even after migration, with no new packet or UI tail.
                self?.scheduleLiveRRStorageRetry()
            }
        }

    }

    // Always collect a bounded, timestamped live HR graph, including outside
    // manually started sessions. One point per second; latest 30 minutes.
    private func recordLiveHR(_ bpm: Int) {
        let now = Int(Date().timeIntervalSince1970)
        let entry = LiveSample(unix: now, heartRate: bpm, rrIntervalsMS: [])
        if recentLiveHR.last?.unix == now {
            recentLiveHR[recentLiveHR.count - 1] = entry
        } else {
            recentLiveHR.append(entry)
        }
        recentLiveHR.removeAll { $0.unix < now - 1800 }
        accumulateLiveStrain(bpm: bpm, unix: now)
    }

    private func effectiveRestingHR(for dayKey: String) -> Double? {
        if let configured = configuredRestingHR, configured.isFinite, configured > 0 {
            return configured
        }
        if let day = days.first(where: { $0.dateKey == dayKey }) {
            if let rhr = day.restingHR, rhr.isFinite, rhr > 0 { return rhr }
            if let awake = day.awakeRestingHR, awake.isFinite, awake > 0 { return awake }
        }
        if let rhr = summary?.restingHeartRate, rhr.isFinite, rhr > 0 {
            return rhr
        }
        return days.lazy.filter { $0.state == "sleep" && $0.restingHR != nil }.last?.restingHR
    }

    private func accumulateLiveStrain(bpm: Int, unix: Int) {
        guard wristState == .onWrist, (35...220).contains(bpm) else { return }
        let currentDayKey = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(unix)))

        if currentDayKey != liveDayStrainKey {
            liveDayStrainKey = currentDayKey
            lastLiveStrainSampleUnix = nil
            if let todayBatchStrain = days.first(where: { $0.dateKey == currentDayKey })?.strain,
               let baseRaw = WhoopDerivedStrain.raw(forScore: todayBatchStrain) {
                liveDayRawStrain = baseRaw
                liveDayStrain = todayBatchStrain
            } else {
                liveDayRawStrain = 0.0
                liveDayStrain = nil
            }
        }

        let effectiveMax = maxHR ?? Karvonen.effectiveMaxHR(configuredMaxHR: nil, age: nil)
        let effectiveResting = effectiveRestingHR(for: currentDayKey) ?? Karvonen.effectiveRestingHR(measuredRestingHR: nil)
        guard effectiveMax > effectiveResting else { return }

        let delta: Double
        if let lastUnix = lastLiveStrainSampleUnix {
            if unix <= lastUnix { return }
            delta = Double(unix - lastUnix)
        } else {
            delta = 1.0
        }
        lastLiveStrainSampleUnix = unix

        liveDayRawStrain = WhoopDerivedStrain.accumulateStep(
            currentRaw: liveDayRawStrain,
            hr: Double(bpm),
            deltaSeconds: delta,
            restingHR: effectiveResting,
            maxHR: effectiveMax
        )

        if let score = WhoopDerivedStrain.display(raw: liveDayRawStrain) {
            let batch = days.first(where: { $0.dateKey == currentDayKey })?.strain ?? 0.0
            liveDayStrain = max(batch, score)
        }
    }

    // MARK: - Live session

    /// Live HR comes from the standard 0x2A37 profile, so this works while the
    /// strap streams whether or not a history drain is running.
    func startLiveSession() {
        guard firmwareBLELease == nil else { return }
        guard isConnected else {
            lastMessage = "Connect the strap first."
            return
        }
        liveSamples = []
        liveRRIntervalsMS = []
        if liveSessionLeaseToken == nil {
            liveSessionLeaseToken = acquireSensorLease(.activeWorkout, reason: "manual_live_session")
        }
        isLiveSession = true
        syncSensorStreamPlan(reason: "live_session_start")
        sessionStartedUnix = Int(Date().timeIntervalSince1970)
    }

    @discardableResult
    func endLiveSession() -> LiveSessionSummary? {
        guard isLiveSession else { return nil }
        isLiveSession = false
        if let token = liveSessionLeaseToken {
            liveSessionLeaseToken = nil
            releaseSensorLease(token)
        } else {
            syncSensorStreamPlan(reason: "live_session_end")
        }
        let started = sessionStartedUnix ?? Int(Date().timeIntervalSince1970)
        let ended = Int(Date().timeIntervalSince1970)
        let rr = liveSamples.flatMap { sample in sample.rrIntervalsMS.map { Double($0) } }
        let result = LiveSessionSummary(
            startedUnix: started,
            endedUnix: ended,
            seconds: max(0, ended - started),
            meanHR: liveSamples.isEmpty
                ? nil
                : Stats.mean(liveSamples.map { Double($0.heartRate) }),
            maxHeartRate: liveSamples.map { $0.heartRate }.max(),
            beats: rr.count,
            hrv: Hrv.fromLiveSamples(liveSamples)
        )
        lastLiveSession = result
        sessionStartedUnix = nil
        liveSamples = []
        return result
    }

    var currentLiveHRV: HrvResult {
        Hrv.fromLiveSamples(liveSamples)
    }

    // MARK: - Scan and connect

    private func beginScan() {
        guard central.state == .poweredOn, !pickerMode, pendingPairID == nil else { return }
        switch status {
        case .ready, .connected, .streaming, .draining, .authenticating: return
        default: break
        }
        if let peripheral, peripheral.state == .connected || peripheral.state == .connecting {
            return
        }
        status = .scanning
        transportLifecycle = .searching
        lastMessage = nil
        // Hardware-filtered scan: passing WHOOP Gen5 service and HR service allows
        // the iOS Bluetooth controller to filter packets in hardware and wake the app
        // reliably during background execution without scanning unrelated devices.
        central.scanForPeripherals(
            withServices: [BandUUID.service, CBUUID(string: "FD4B"), BandUUID.heartRateService],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        scanTimeout?.cancel()
        let generation = connectionGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.generationGate.accept(callbackGeneration: generation) else {
                self.staleCallbackRejections = self.generationGate.staleCallbackRejections
                return
            }
            guard self.status == .scanning else { return }
            self.central.stopScan()
            // NOOP-style persistent desired connection: an iOS background
            // scan timeout must not silently abandon the remembered band.
            if self.wantsConnection, let id = self.preferredBandID,
               let uuid = UUID(uuidString: id),
               let saved = self.central.retrievePeripherals(withIdentifiers: [uuid]).first {
                saved.delegate = self
                self.peripheral = saved
                self.status = .connecting(self.preferredBandName ?? saved.name ?? "Saved WHOOP")
                self.requestConnection(saved)
            } else if self.wantsConnection && self.preferredBandID != nil {
                self.scheduleReconnect()
            } else {
                self.lastDisconnectionReason = .connectFailed(code: nil)
                self.transportLifecycle = .failed(.connectFailed(code: nil))
                self.status = .failed("No WHOOP band found. Keep Bluetooth enabled and use Pair a Device if needed.")
            }
        }
        scanTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }

    /// 3-tier reconnection architecture derived from WHOOP 5.80.2 runtime forensics:
    /// Tier 1: Check connected peripherals via retrieveConnectedPeripherals(withServices:)
    /// Tier 2: Check known peripherals by identifier via retrievePeripherals(withIdentifiers:)
    /// Tier 3: Hardware-filtered BLE scan matching WHOOP transport service UUIDs.
    private func reconnectSavedPeripheralOrScan() {
        guard wantsConnection, !explicitlyDisconnected, central.state == .poweredOn, !pickerMode, pendingPairID == nil else { return }
        guard !restorationCoordinator.awaitingPowerOn else { return }
        if let peripheral, peripheral.state == .connected || peripheral.state == .connecting {
            return
        }
        if deferReconnectUntilEligible() { return }

        // Tier 1: Instant reconnect if iOS already maintains an active BLE link
        let connected = central.retrieveConnectedPeripherals(withServices: [BandUUID.service])
        if let id = preferredBandID, let uuid = UUID(uuidString: id),
           let matched = connected.first(where: { $0.identifier == uuid }) {
            matched.delegate = self
            peripheral = matched
            status = .connecting(preferredBandName ?? matched.name ?? "Saved WHOOP")
            requestConnection(matched)
            return
        }

        // Tier 2: Retrieve known peripheral by saved identifier
        if let id = preferredBandID, let uuid = UUID(uuidString: id),
           let saved = central.retrievePeripherals(withIdentifiers: [uuid]).first {
            saved.delegate = self
            peripheral = saved
            status = .connecting(preferredBandName ?? saved.name ?? "Saved WHOOP")
            requestConnection(saved)
            return
        }

        // Tier 3: Scan for matching WHOOP peripherals
        beginScan()
    }

    private func cancelReconnectWake() {
        reconnectWork?.cancel()
        reconnectWork = nil
        reconnectWakeID = nil
    }

    /// Preserve the original retry floor when Bluetooth temporarily disappears.
    /// Every automatic path uses the same deadline; power-on can restore the
    /// one cancelled wake without charging another attempt or connecting early.
    private func deferReconnectUntilEligible(now: Date = Date()) -> Bool {
        let eligible = wantsConnection && !explicitlyDisconnected && central.state == .poweredOn
            && !pickerMode && pendingPairID == nil && preferredBandID?.isEmpty == false
            && !restorationCoordinator.awaitingPowerOn && !isBondRecoveryPauseActive(at: now)
            && peripheral?.state != .connecting && peripheral?.state != .connected
        switch ReconnectBackoffPolicy.cooldownWakeAction(
            notBefore: reconnectNotBefore, now: now,
            wakeArmed: reconnectWork != nil, eligible: eligible
        ) {
        case .noActiveFloor:
            // Due or explicitly cleared. The caller still owns connection eligibility. Retire a pending work item before the
            // caller proceeds so a second wake cannot initiate another request.
            reconnectNotBefore = nil
            cancelReconnectWake()
            return false
        case .hold:
            cancelReconnectWake()
            return true
        case .keepExisting:
            return true
        case .arm(let delay):
            guard let deadline = reconnectNotBefore, let peer = preferredBandID else { return true }
            let generation = connectionGeneration
            let wakeID = UUID()
            reconnectWakeID = wakeID
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard self.generationGate.accept(callbackGeneration: generation) else {
                    self.staleCallbackRejections = self.generationGate.staleCallbackRejections
                    return
                }
                guard ReconnectBackoffPolicy.matchesCooldownWake(
                    deadline: deadline, peer: peer, wakeID: wakeID,
                    currentDeadline: self.reconnectNotBefore, currentPeer: self.preferredBandID,
                    currentWakeID: self.reconnectWakeID
                ) else { return }
                self.reconnectWork = nil
                self.reconnectWakeID = nil
                // The central can go OFF or enter another unavailable state
                // before this fires. Do not consume the floor or connect.
                guard self.wantsConnection, !self.explicitlyDisconnected,
                      self.central.state == .poweredOn, !self.pickerMode,
                      self.pendingPairID == nil, !self.isBondRecoveryPauseActive() else { return }
                // Reevaluate against current time (including backward clock
                // movement), instead of clearing the preserved deadline early.
                self.reconnectSavedPeripheralOrScan()
            }
            reconnectWork = work
            let attempt = max(1, reconnectAttempt)
            let reason = lastDisconnectionReason ?? .peripheralDisconnected(code: nil, domain: nil)
            status = .reconnecting(attempt: attempt)
            transportLifecycle = .reconnecting(attempt: attempt, reason: reason)
            lastConnectionRepair = "Fast failure cooldown"
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.001, delay), execute: work)
            return true
        }
    }

    private func scheduleReconnect(wasAuthenticated: Bool = false, fastFailure: Bool = false) {
        guard wantsConnection, central.state == .poweredOn, !pickerMode,
              pendingPairID == nil, preferredBandID != nil else { return }
        cancelReconnectWake()
        reconnectAttempt = min(reconnectAttempt + 1, ReconnectBackoffPolicy.maximumAttempts)
        status = .reconnecting(attempt: reconnectAttempt)
        let reason = lastDisconnectionReason ?? .peripheralDisconnected(code: nil, domain: nil)
        transportLifecycle = .reconnecting(attempt: reconnectAttempt, reason: reason)
        let delay = ReconnectBackoffPolicy.reconnectDelay(
            wasAuthenticated: wasAuthenticated, fastFailure: fastFailure, attempt: reconnectAttempt)
        if delay == 0 {
            reconnectNotBefore = nil
            lastConnectionRepair = "Waiting for saved band via CoreBluetooth"
            // CoreBluetooth keeps the request pending even when iOS suspends us.
            reconnectSavedPeripheralOrScan()
            return
        }
        let now = Date()
        reconnectNotBefore = now.addingTimeInterval(delay)
        _ = deferReconnectUntilEligible(now: now)
    }

    func setWorkoutIMUStreamRequestedForTesting(_ enabled: Bool) {
        guard liveWorkoutStepSession != nil, workoutStepRecordingRequested else {
            workoutIMURequested = false
            return
        }
        workoutIMURequested = enabled
    }

    @discardableResult
    func ingestLiveWorkoutIMU(_ block: Gen5IMUBuffer, at date: Date = Date()) -> LiveWorkoutStepReading? {
        guard let sessionID = liveWorkoutStepSession,
              workoutIMURequested,
              wristState != .offWrist,
              finalizedWorkoutStepSession != sessionID else { return nil }
        let updated = liveWorkoutStepAccumulator.ingest(block, at: date)
        if let updated {
            liveWorkoutSteps = updated
        }
        return updated
    }

    /// Compute the save payload without consuming the live accumulator. A failed
    /// workout archive write can be retried or resumed with the same step state.
    func workoutStepSaveSnapshot(for sessionID: UUID, at date: Date) -> LiveWorkoutStepReading? {
        guard liveWorkoutStepSession == sessionID else { return nil }
        var snapshot = liveWorkoutStepAccumulator
        return snapshot.finalize(at: date)
    }

    @discardableResult
    func finalizeWorkoutSteps(for sessionID: UUID, save: Bool, at date: Date = Date()) -> LiveWorkoutStepReading? {
        if let cached = finalizedWorkoutStepsBySession[sessionID] {
            if !save {
                finalizedWorkoutStepsBySession.removeValue(forKey: sessionID)
                if liveWorkoutStepSession == sessionID {
                    liveWorkoutStepAccumulator = LiveWorkoutStepAccumulator()
                    liveWorkoutStepSession = nil
                    liveWorkoutSteps = nil
                }
            }
            return save ? cached : nil
        }
        guard liveWorkoutStepSession == sessionID else { return nil }
        let flushed = liveWorkoutStepAccumulator.finalize(at: date)
        finalizedWorkoutStepSession = sessionID
        if save {
            finalizedWorkoutStepsBySession = [sessionID: flushed]
            liveWorkoutSteps = flushed
        } else {
            liveWorkoutStepAccumulator = LiveWorkoutStepAccumulator()
            liveWorkoutStepSession = nil
            liveWorkoutSteps = nil
        }
        workoutIMURequested = false
        reconcileIMUProducer()
        return save ? flushed : nil
    }

    func reconcileWorkoutStepStream(sessionID: UUID?, recording: Bool) {
        if workoutStepRecordingRequested != recording {
            resetLiveStressInput()
            lastLiveStressAttemptUnix = nil
            liveStressEstimate = nil
            liveStressV3Estimate = nil
        }
        workoutStepRecordingRequested = recording
        if liveWorkoutStepSession != sessionID {
            if let prev = liveWorkoutStepSession, finalizedWorkoutStepSession != prev {
                _ = liveWorkoutStepAccumulator.finalize(at: Date())
                finalizedWorkoutStepSession = prev
            }
            liveWorkoutStepSession = sessionID
            if let sessionID {
                finalizedWorkoutStepSession = nil
                finalizedWorkoutStepsBySession.removeValue(forKey: sessionID)
                liveWorkoutStepAccumulator = LiveWorkoutStepAccumulator()
                liveWorkoutSteps = nil
            } else {
                liveWorkoutStepAccumulator = LiveWorkoutStepAccumulator()
                liveWorkoutSteps = nil
                finalizedWorkoutStepSession = nil
            }
        }
        let enabled = sessionID != nil && recording && isConnected
            && hrBondConfirmed && commandCharacteristic != nil
            && wristState != .offWrist && !isCharging
        let retry = workoutIMURejectedState == enabled
        guard workoutIMURequested != enabled || retry else { return }
        if retry, let retryAfter = workoutIMURetryAfter, Date() < retryAfter { return }
        workoutIMURejectedState = nil
        workoutIMURetryAfter = nil
        workoutIMURequested = enabled
        if !enabled {
            if let sessionID, finalizedWorkoutStepSession != sessionID {
                let flushed = liveWorkoutStepAccumulator.finalize(at: Date())
                if !recording {
                    if flushed.count > 0 || liveWorkoutSteps != nil {
                        liveWorkoutSteps = flushed
                    }
                } else if wristState == .offWrist {
                    liveWorkoutSteps = nil
                }
            } else if sessionID == nil {
                liveWorkoutStepAccumulator.interrupt()
                liveWorkoutSteps = nil
            }
        }
        reconcileIMUProducer()
    }

    /// Feature flag for experimental WHOOP 5/MG raw IMU research capture (default OFF).
    /// Turning it OFF immediately stops any active bounded capture session.
    func setRawIMUCaptureFeatureEnabled(_ enabled: Bool) {
        rawIMUCaptureFeatureEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.rawIMUCaptureFeatureEnabled)
        if !enabled {
            stopBoundedRawIMUCapture(reason: "feature_disabled")
        }
    }

    /// Explicit, bounded WHOOP 5/MG raw-IMU research capture session.
    /// Does not modify sleep/HRV/Recovery scoring or routine history sync.
    @discardableResult
    func startBoundedRawIMUCapture(
        durationSeconds: TimeInterval = RawIMUCommandSequence.defaultDurationSeconds,
        label: String = "rest"
    ) -> Bool {
        guard firmwareBLELease == nil else { return false }
        guard rawIMUCaptureFeatureEnabled else {
            rawIMUCaptureStatus = "Enable experimental raw IMU capture first."
            return false
        }
        guard isConnected, hrBondConfirmed, commandCharacteristic != nil else {
            rawIMUCaptureStatus = "Connect and complete WHOOP handshake before starting raw IMU capture."
            return false
        }
        guard wristState != .offWrist, !isCharging else {
            rawIMUCaptureStatus = "Strap must be worn and off charger for bounded raw IMU capture."
            return false
        }
        let clamped = RawIMUCommandSequence.clampDuration(durationSeconds)
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "rest" : label
        stopBoundedRawIMUCapture(reason: "restarted")

        guard let writer = CaptureWriter(directory: customCaptureDirectory, prefix: "raw-imu"), writer.acceptsWrites else {
            rawIMUCaptureStatus = "Cannot open raw capture storage. Research capture was not started."
            return false
        }
        writer.marker("raw_imu_start", metadata: [
            "label": cleanLabel,
            "duration_s": Int(clamped),
            "firmware": firmwareRevision ?? "unknown",
            "model": currentBandModel ?? modelNumber ?? "unknown",
        ])

        guard writer.acceptsWrites else {
            writer.close()
            rawIMUCaptureStatus = "Cannot queue raw capture metadata. Research capture was not started."
            return false
        }
        passiveLiveWireCapture.close()
        rawCaptureWriter = writer
        rawCaptureSource = activeRevisionDeviceID
        if let source = rawCaptureSource {
            let filename = writer.url.lastPathComponent
            CaptureSourceRegistry.register(filename: filename, source: source)
            archiveWriter.registerCaptureSource(filename: filename, source: source)
        }
        lastRawCapturePath = writer.url.path
        UserDefaults.standard.set(writer.url.path, forKey: Keys.rawCapturePath)
        rawIMUCaptureLabel = cleanLabel
        rawIMUCaptureActive = true
        if rawIMUCaptureLeaseToken == nil {
            rawIMUCaptureLeaseToken = acquireSensorLease(.rawIMUCapture, reason: "raw_imu_\(cleanLabel)", ttlSeconds: clamped)
        }
        pendingPipelineDiagnostics.recordIMUStartRequested()
        publishPipelineDiagnostics(force: true)
        rawIMUCaptureStatus = "Armed raw IMU (\(cleanLabel), \(Int(clamped))s limit). Waiting for band frames..."

        let deadline = DispatchWorkItem { [weak self, weak writer] in
            guard let self, let writer, self.rawCaptureWriter === writer else { return }
            self.stopBoundedRawIMUCapture(reason: "duration_elapsed")
        }
        rawCaptureDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + clamped, execute: deadline)

        reconcileIMUProducer()
        return true
    }

    func markBoundedRawIMUCapture(_ label: String) {
        guard rawIMUCaptureActive else { return }
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        rawIMUCaptureLabel = clean
        rawCaptureWriter?.marker("activity_label", metadata: [
            "label": clean,
            "firmware": firmwareRevision ?? "unknown",
        ])
    }

    func stopBoundedRawIMUCapture(reason: String = "user_stopped") {
        restoredConnectingDeadline?.cancel()
        restoredConnectingDeadline = nil
        rawCaptureDeadline?.cancel()
        rawCaptureDeadline = nil
        let wasActive = rawIMUCaptureActive
        if let writer = rawCaptureWriter {
            writer.marker("raw_imu_stop", metadata: [
                "reason": reason,
                "label": rawIMUCaptureLabel,
                "missing_stage": pendingPipelineDiagnostics.diagnoseRawIMUPipeline().rawValue,
            ])
            let sourceForCheckpoint = rawCaptureSource
            writer.close { [weak self] url, size, modified in
                guard let self, let sourceForCheckpoint else { return }
                self.archiveWriter.checkpointCaptureFileMetadata(
                    url: url,
                    source: sourceForCheckpoint,
                    fileSize: size,
                    modifiedUnix: modified,
                    status: "raw_imu_retained"
                )
            }
            rawCaptureWriter = nil
            rawCaptureSource = nil
        }
        rawIMUCaptureActive = false
        if let token = rawIMUCaptureLeaseToken {
            rawIMUCaptureLeaseToken = nil
            releaseSensorLease(token)
        }
        if wasActive {
            let stage = pendingPipelineDiagnostics.diagnoseRawIMUPipeline().rawValue
            rawIMUCaptureStatus = "Stopped (\(reason)) · stage: \(stage)"
            publishPipelineDiagnostics(force: true)
        }
        reconcileIMUProducer()
    }

    func handleApplicationDidEnterBackground() {
        foregroundHistoryIntent.deactivate()
        cancelForegroundHistoryMaintenance()
        if let session = firmwareBLELease { retireFirmwareBLE(session) }
        updateHistoryResearchAvailability()
        _ = sensorLeaseRegistry.setForeground(false)
        if let token = foregroundLeaseToken {
            foregroundLeaseToken = nil
            _ = sensorLeaseRegistry.releaseLease(token)
        }
        if historyRecoveryRunning {
            historyRecoveryPending = true
            recoveryCancellation?.cancel()
        }
        cancelHistoricalBackfill()
        if isAnalyzingHistory {
            metricsRefreshPending = true
            cancelCanonicalHistoryAnalysis(.background)
        }
        if rawIMUCaptureActive {
            stopBoundedRawIMUCapture(reason: "app_backgrounded")
        }
        syncSensorStreamPlan(reason: "app_backgrounded")

        let group = DispatchGroup()
        #if canImport(UIKit)
        final class BackgroundTaskLease: @unchecked Sendable {
            private let lock = NSLock()
            private var id: UIBackgroundTaskIdentifier = .invalid

            func begin(name: String) {
                let started = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                    self?.end()
                }
                lock.lock()
                id = started
                lock.unlock()
            }

            func end() {
                lock.lock()
                let current = id
                id = .invalid
                lock.unlock()
                if current != .invalid {
                    DispatchQueue.main.async {
                        UIApplication.shared.endBackgroundTask(current)
                    }
                }
            }
        }
        let lease = BackgroundTaskLease()
        lease.begin(name: "strap.background.flush")
        #endif

        if drainStartedAt == nil, !pendingRevisionEntries.isEmpty {
            group.enter()
            flushLivePendingRevisionsNow(forceHydrate: false) {
                group.leave()
            }
        }
        if let writer = captureWriter {
            group.enter()
            writer.flushToDisk { _ in group.leave() }
        }
        if let rawWriter = rawCaptureWriter {
            group.enter()
            rawWriter.flushToDisk { _ in group.leave() }
        }
        if passiveLiveWireCapture.hasOpenWriter {
            group.enter()
            let generation = connectionGeneration
            passiveLiveWireCapture.flushToDisk { [weak self] saved in
                if let self, !saved, self.connectionGeneration == generation {
                    self.pendingPipelineDiagnostics.recordPassiveWireFlushFailure()
                    self.publishPipelineDiagnostics(force: true)
                }
                group.leave()
            }
        }
        group.enter()
        persistLiveRRArchive(force: true) { group.leave() }
        group.enter()
        preferencesWriter.flush { group.leave() }

        #if canImport(UIKit)
        group.notify(queue: .main) {
            lease.end()
        }
        #endif
    }

    private func reconcileIMUProducer() {
        let wantProducer = (workoutIMURequested || rawIMUCaptureActive)
            && isConnected && hrBondConfirmed && commandCharacteristic != nil
            && wristState != .offWrist && !isCharging
        guard wantProducer != imuProducerActive else { return }
        imuProducerActive = wantProducer
        guard isConnected, commandCharacteristic != nil else { return }
        // Hardware-verified WHOOP 5/MG raw IMU sequence:
        // Start: START_RAW_DATA (0x51) [0x01], then TOGGLE_IMU_MODE (0x6A) [0x01, 0x01].
        // Stop:  STOP_RAW_DATA  (0x52) [0x01], then TOGGLE_IMU_MODE (0x6A) [0x01, 0x00].
        if wantProducer, let peerID = stressDeviceID ?? peripheral?.identifier.uuidString {
            UserDefaults.standard.set(peerID, forKey: Keys.pendingIMUStopDevice)
        }
        let sequence = wantProducer ? RawIMUCommandSequence.startIMU : RawIMUCommandSequence.stopIMU
        for spec in sequence {
            enqueue(spec.opcode, body: spec.body)
        }
    }

    private func sendBoundedPendingRawIMUStopIfNeeded() {
        guard isConnected, hrBondConfirmed, commandCharacteristic != nil,
              !rawIMUCaptureActive, !workoutIMURequested,
              let peerID = stressDeviceID ?? peripheral?.identifier.uuidString,
              UserDefaults.standard.string(forKey: Keys.pendingIMUStopDevice) == peerID else { return }
        BLEDiagnosticLog.shared.log("rawIMU cleanup sending bounded stop on reconnect peer=\(peerID)")
        for spec in RawIMUCommandSequence.stopIMU {
            enqueue(spec.opcode, body: spec.body)
        }
    }

    private func resetLink() {
        pendingOffBodyBacklogAbort = nil
        clearOffBodyBacklogRetryLease()
        priorPositiveHistoryCompletion = nil
        warmEmptyDrainScope = nil
        warmPriorEmptyDrainFrontier = nil
        warmEmptyDrainRecheck = nil
        acknowledgedNewZeroCheckpoint = false
        emptyRangeObservationFence = EmptyRangeObservationFence()
        historyZeroRangeReceipt = nil
        firmwareBLELease?.finish(nil)
        firmwareBLELease = nil
        firmwareIdentityReads.removeAll()
        restoredRearmPeer = nil
        restoredCCCDRearm.reset()
        passiveLiveWireCapture.close()
        linkGeneration = UUID()
        generationGate.advance()
        connectionGeneration = generationGate.generation
        lastMaxVerifiedBandTimeByGeneration = nil
        shadowMeasurementWindows.resetForReconnectOrDeviceSwitch(deviceToken: nil, generation: connectionGeneration)
        cancelReconnectWake()
        singleFlightConnectTargetID = nil
        restoredConnectingDeadline?.cancel()
        restoredConnectingDeadline = nil
        discoveryGate.reset()
        initialRegistrationWake?.cancel()
        initialRegistrationWake = nil
        initialNotificationRegistration = BandInitialNotificationRegistration()
        rejectedDataCallbackLogged = false
        stopBoundedRawIMUCapture(reason: "link_reset")
        imuProducerActive = false
        rawIMUStartLastSentSeq = nil
        rawIMUStopLastSentSeq = nil
        lastHardwareEventTimestamps.removeAll()
        liveContactFence = ExplicitOffEventFence()
        pendingContactClockEpoch = nil
        contactClockReanchorDeadline?.cancel()
        contactClockReanchorDeadline = nil
        contactClockReanchor = nil
        #if DEBUG
        contactClockFixtureScope = nil
        contactClockFixtureUptime = nil
        #endif
        bandDataLocked = nil
        alarmWritePending = false
        alarmConfirmationDeadline?.cancel()
        alarmConfirmationDeadline = nil
        alarmAwaitingConfirmation = nil
        alarmCommandExchange = nil
        currentAlarmAcknowledgement = nil
        bandAlarmMessage = "Connect your band to sync the wake alarm. Live readback is unavailable."
        lastRealtimeHRCommandedState = nil
        preparingHistoryAfterHello = false
        deferredStartupRealtimeHR = false
        deferredPostConnectAlarm = false
        if let token = postConnectProbeToken {
            postConnectProbeToken = nil
            _ = sensorLeaseRegistry.releaseLease(token)
        }
        batteryVoltageMV = nil
        conditionPagesBehind = nil
        conditionWristStateRaw = nil
        lastConditionBacklogSyncAt = nil
        resetLiveStressInput()
        lastLiveStressAttemptUnix = nil
        liveStressEstimate = nil
        liveStressV3Estimate = nil
        liveIMUTelemetry = nil
        workoutIMURequested = false
        workoutIMULastSent = nil
        workoutIMURejectedState = nil
        workoutIMURetryAfter = nil
        if liveWorkoutStepSession != nil && finalizedWorkoutStepSession != liveWorkoutStepSession {
            let flushed = liveWorkoutStepAccumulator.finalize(at: Date())
            liveWorkoutStepAccumulator.reconnect()
            if flushed.count > 0 || liveWorkoutSteps != nil {
                liveWorkoutSteps = flushed
            }
        } else {
            liveWorkoutStepAccumulator.reconnect()
            liveWorkoutSteps = nil
        }
        liveIMURhythm = IMURhythmWindow()
        liveR20PulseVerifier = V20MultiChannelPulseEvidence()
        dedicatedIMURaw = nil
        gen5R10Candidate = nil
        passiveECG = nil
        pendingNativeRoutes = RemainingNativeRoutes()
        remainingNativeRoutes = pendingNativeRoutes
        nativeRoutesPublishedAt = nil
        rawPipelineSessionCounter += 1
        pendingPipelineDiagnostics = RawPipelineDiagnostics(
            sessionTag: "session-\(rawPipelineSessionCounter)",
            firmwareRevision: firmwareRevision,
            hardwareRevision: hardwareRevision,
            modelNumber: modelNumber
        )
        rawPipelineDiagnostics = pendingPipelineDiagnostics
        pipelineDiagnosticsPublishedAt = nil
        currentBandModel = nil
        commandDeadline?.cancel()
        commandDeadline = nil
        currentWriteID = nil
        commandWriteTimedOut = false
        lastType40HRAt = nil
        type40HRPackets = 0
        standardHRPackets = 0
        persistLiveRRArchive(force: true)
        // Status can already be .failed after a rejected BLE command.
        // The drain clock, not the presentation status, owns its lifecycle.
        if drainStartedAt != nil { finishDrain(reason: "Bluetooth link interrupted", restoreConnectedState: false) }
        drainTimer?.invalidate()
        drainTimer = nil
        automaticSyncTimer?.invalidate()
        automaticSyncTimer = nil
        #if DEBUG
        uiStressTimer?.invalidate()
        uiStressTimer = nil
        #endif
        liveHRWatchdog?.invalidate()
        liveHRWatchdog = nil
        liveRRFlushWork?.cancel()
        liveRRFlushWork = nil
        dataRangeFallbackDater = DataRangeFallbackDater()
        fallbackDatingActive = false
        pickerTimeout?.cancel()
        pickerTimeout = nil
        lastHRRecoveryAt = nil
        hrRecoveryAttempts = 0
        hrDiscoveryRequestedAt = nil
        hrResubscribePending = false
        hrSubscribedBeforeBond = false
        hrBondConfirmed = false
        hrSubscriptionConfirmedAt = nil
        hrConnectedAt = nil
        lastType40HRAt = nil
        lastValidRRAt = nil
        rrConsumerActivatedAt = nil
        rrRearmAttempts = 0
        lastRRRearmAt = nil
        recentType40RRTimestamps.removeAll()
        recentStandard2A37RRTimestamps.removeAll()
        rrStreamDiagnostics = RRStreamDiagnostics()
        hrConnectedAt = nil
        lastBatteryConflictAt = nil
        batteryPercent = nil
        batteryObservedAt = nil
        batterySource = nil
        chargingObservedAt = nil
        firmwareChangeNotice = nil
        handshakeFailureCountedOnLink = false
        wristOffDebounceTask?.cancel()
        wristOffDebounceTask = nil
        wristState = .unknown
        isWearing = false
        explicitOffBody = false
        hrStabilizationUntil = nil
        isCharging = false
        batteryPackAttached = nil
        lastStatusPacket = nil
        lastStatusObservedAt = nil
        _ = backgroundSyncCompletion?(false)
        backgroundSyncCompletion = nil
        lastWristStateChangeAt = nil
        refreshNativeSensorSnapshot()
        isBonded = false
        lastDoubleTapAt = nil
        lastPairingModeEventAt = nil
        recentLiveHR.removeAll(keepingCapacity: true)
        liveRRIntervalsMS = []
        liveHRNotificationCount = 0
        hrCharacteristic = nil
        hrProfileEnabled = false
        hrEnableQueued = false
        drainStartedAt = nil
        historyRequestQueuedAt = nil
        historyRequestWrittenAt = nil
        historyRequestAcceptedAt = nil
        historyRequestExchange = nil
        historyRequestDispatchedAt = nil
        historyRangePreflight = nil
        historyRangePages = nil
        historyRangeUsedRecords = nil
        historyAbortExchange = nil
        historyAckExchange = nil
        historyAckTransferGeneration = nil
        historyAbortReason = nil
        historyAbortRequiresFreshLink = false
        historySequenceRecoveryToken = nil
        historyReceiptLink = UUID()
        previousBareHistoryEnd = nil
        historyAbortDeadline?.cancel()
        historyAbortDeadline = nil
        historyRestartWork?.cancel()
        historyRestartWork = nil
        clockPreflightDeadline?.cancel()
        clockPreflightDeadline = nil
        clockPreflightExchange = nil
        clockPreflightOpcode = nil
        clockPreflightConnectionGeneration = nil
        preflightAfterContactOff = nil
        preflightContactEpoch = nil
        preflightContactScope = nil
        clockPreflightPendingHistoryStart = false
        clockPreflightCompletedGeneration = nil
        clockPreflightResponse = nil
        clockPreflightContinuing = false
        lastFrameAt = nil
        peripheral = nil
        commandCharacteristic = nil
        batteryCharacteristic = nil
        notifyCharacteristics = []
        reassemblers = [:]
        subscribed = []
        helloExchange = nil
        helloBondProbe = false
        helloBondProbeAttempted = false
        handshakeDeadline?.cancel()
        handshakeDeadline = nil
        handshakeStarted = false
        deviceSetupPhase = nil
        helloAttempts = 0
        commandQueue.forEach { $0.onFailure?("Band disconnected. Reconnect and try again.") }
        commandQueue = []
        commandInFlight = false
        alarmWritePending = false
        testingBuzz = false
        nextBandAlarm = nil
        syncedAlarmMinutes = nil
        syncedAlarmEpoch = nil
        alarmWasDisabled = false
        lastAlarmAttempt = nil
        commandSeq = 1
        closeHistoryCaptureForArchive()
        captureWriter = nil
        activeCaptureSource = nil
        activeStepEvidenceSource = nil
        historyDecoder = nil
    }

    // MARK: - Handshake

    /// Serialize initial vendor subscriptions before normal HELLO. Standard
    /// HR/battery subscriptions retain their existing behavior. Restored CCCDs
    /// are recognized without toggling them. Delayed work cannot cross links.
    private func advanceInitialNotificationRegistration() {
        guard !hrBondConfirmed, !handshakeStarted, !helloBondProbe,
              discoveryGate.hasEssentialCharacteristics,
              let peripheral, peripheral.state == .connected else { return }
        let available = Set(notifyCharacteristics.map(\.uuid))
        let active = Set(notifyCharacteristics.filter {
            $0.isNotifying && subscribed.contains($0.uuid)
        }.map(\.uuid))
        switch initialNotificationRegistration.next(available: available, active: active, now: Date()) {
        case .idle:
            return
        case .wait(let interval):
            guard initialRegistrationWake == nil else { return }
            let generation = connectionGeneration
            let link = linkGeneration
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.connectionGeneration == generation,
                      self.linkGeneration == link else { return }
                self.initialRegistrationWake = nil
                self.advanceInitialNotificationRegistration()
            }
            initialRegistrationWake = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.001, interval), execute: work)
        case .subscribe(let uuid):
            guard let characteristic = notifyCharacteristics.first(where: { $0.uuid == uuid }) else { return }
            BLEDiagnosticLog.shared.log("initial vendor subscribe uuid=\(uuid.uuidString) gen=\(linkGeneration)")
            if restoredCCCDRearm.actionOnDiscovery(uuid: uuid, isNotifying: characteristic.isNotifying) == .cycleOffThenOn {
                BLEDiagnosticLog.shared.log("restored CCCD off->on re-arm uuid=\(uuid.uuidString) gen=\(linkGeneration)")
                peripheral.setNotifyValue(false, for: characteristic)
            } else {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        case .ready:
            BLEDiagnosticLog.shared.log("initial vendor registration settled gen=\(linkGeneration)")
            maybeBeginHandshake()
        }
    }

    private func maybeBeginHandshake(bondProbe: Bool = false) {
        guard !handshakeStarted, commandCharacteristic != nil,
              peripheral?.state == .connected else { return }
        if bondProbe {
            guard !helloBondProbeAttempted else { return }
            helloBondProbeAttempted = true
        } else {
            guard initialNotificationRegistration.ready,
                  discoveryGate.canBeginHello(bondProbe: false),
                  subscribed.contains(BandUUID.commandFrom) else { return }
        }
        helloBondProbe = bondProbe
        handshakeStarted = true
        if deviceSetupPhase != .awaitingSystemPairing {
            deviceSetupPhase = .authenticating
            transportLifecycle = .authenticating
        } else {
            transportLifecycle = .awaitingSystemPairing
        }
        status = .authenticating
        BLEDiagnosticLog.shared.log("CLIENT_HELLO enqueue gen=\(linkGeneration) connGen=\(connectionGeneration) bondProbe=\(bondProbe)")
        enqueue(BandCommand.clientHello.rawValue, body: [0x01], priority: .handshake)
    }

    private func armHandshakeDeadline(seconds: TimeInterval) {
        handshakeDeadline?.cancel()
        let generation = linkGeneration
        let connGen = connectionGeneration
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.generationGate.accept(callbackGeneration: connGen),
                  self.linkGeneration == generation, !self.hrBondConfirmed,
                  let peripheral = self.peripheral else {
                if self.linkGeneration != generation {
                    self.staleCallbackRejections = self.generationGate.staleCallbackRejections
                }
                return
            }
            self.noteHandshakeFailure()
            let code = self.helloExchange?.lastNonSuccessResult
            self.lastDisconnectionReason = .helloTimedOut(statusCode: code)
            let message: String
            if let code {
                message = String(format: "WHOOP CLIENT_HELLO returned status 0x%02X without a successful acknowledgement.", code)
            } else {
                message = "WHOOP handshake timed out waiting for notification readiness or CLIENT_HELLO acknowledgement."
            }
            self.historySyncError = message
            self.lastMessage = message
            self.central.cancelPeripheralConnection(peripheral)
        }
        handshakeDeadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timeout)
    }

    private func confirmHelloIfReady() {
        guard !helloBondProbe, !hrBondConfirmed, helloExchange?.isConfirmed == true,
              discoveryGate.isSubscriptionReadyForHelloConfirmation,
              subscribed.contains(BandUUID.commandFrom),
              subscribed.contains(BandUUID.data), let peripheral,
              peripheral.state == .connected else { return }
        let decodedHello = helloExchange?.helloInfo
        if let hello = decodedHello { observeFirmwareChange(hello.firmwareVersion, peer: peripheral.identifier) }
        handshakeDeadline?.cancel()
        handshakeDeadline = nil
        helloExchange = nil
        restoredCCCDRearm.reset()
        hrBondConfirmed = true
        deviceSetupPhase = nil
        handshakeFailureCountedOnLink = false
        handshakeFailures = 0
        bondRecoveryPausedAt = nil
        reconnectNotBefore = nil
        pendingPairDeadline?.cancel()
        pendingPairDeadline = nil
        let previousPreferred = preferredBandID
        if pendingPairID == peripheral.identifier.uuidString || preferredBandID == nil {
            preferredBandID = peripheral.identifier.uuidString
            preferredBandName = bandName ?? peripheral.name ?? "WHOOP"
            UserDefaults.standard.set(preferredBandID, forKey: Keys.preferredBandID)
            UserDefaults.standard.set(preferredBandName, forKey: Keys.preferredBandName)
            pendingPairID = nil
            // Remove any metadata belonging to the old association.
            UserDefaults.standard.set(firmwareRevision, forKey: Keys.cachedFirmware)
            UserDefaults.standard.set(hardwareRevision, forKey: Keys.cachedHardware)
            UserDefaults.standard.set(serialNumber, forKey: Keys.cachedSerial)
            UserDefaults.standard.set(modelNumber, forKey: Keys.cachedModel)
            if previousPreferred != preferredBandID {
                firmwareProvenanceSessionID = UUID().uuidString
                UserDefaults.standard.removeObject(forKey: HomeSleepPresentation.ManualWakeActionReceipt.defaultsKey)
                clearHistoryOffloadIncident()
                historyRepairAttempts = 0
                historyRepairCooldownUntil = nil
                historySequenceRecoveryToken = nil
                historySequenceRetryParked = false
                historySilentOffloadFailures = 0
                resetPublishedRevisionTelemetry(incrementGeneration: true)
                hydrateRevisionEvidenceIfNeeded()
                refreshRecordedTodaySteps()
            }
        }
        if let hello = decodedHello {
            gen5HelloInfo = hello
            if !hello.serial.isEmpty { serialNumber = hello.serial }
            firmwareRevision = hello.firmwareVersion
            let scope = firmwareProvenanceDeviceScope(for: peripheral.identifier)
            firmwareProvenanceStore.observe(
                deviceScope: scope,
                sessionID: firmwareProvenanceSessionID,
                observedUnix: Date().timeIntervalSince1970,
                firmwareVersion: hello.firmwareVersion,
                sigprocVersion: hello.sigprocVersion.isEmpty ? nil : hello.sigprocVersion,
                source: .clientHello
            )
            if hello.isMaverick {
                currentBandModel = "WHOOP MG"
            } else if hello.isWhoop5 {
                currentBandModel = "WHOOP 5.0"
            }
            if let pct = hello.batteryPercent { recordBattery(pct, source: .hello) }
            applyChargingState(hello.isCharging, source: "CLIENT_HELLO 0x91")
            bandDataLocked = hello.isDataLocked
            if wristState == .unknown {
                switch hello.wristOn {
                case .some(true):
                    applyWearingStateTransition(.onWrist, source: "CLIENT_HELLO 0x91", explicit: true)
                case .some(false):
                    applyWearingStateTransition(.offWrist, source: "CLIENT_HELLO 0x91", explicit: true)
                case nil:
                    break
                }
            }
            WakeAlarm.clearBandConfirmationIfDeviceChanged(currentDeviceID: stressDeviceID ?? peripheral.identifier.uuidString)
            sendBoundedPendingRawIMUStopIfNeeded()
            if hello.tsSeconds >= 1_700_000_000 {
                let obs = clockDriftDetector.observe(
                    phoneUnix: Int(Date().timeIntervalSince1970),
                    strapUnix: Int(hello.tsSeconds),
                    isOffloadActive: false
                )
                lastClockDriftObservation = obs
                liveContactFence.noteClock(scope: authenticatedContactScope, unix: hello.tsSeconds,
                                           uptime: ProcessInfo.processInfo.systemUptime, plausible: obs.isCrystalDriftPlausible)
                if obs.isCrystalDriftPlausible {
                    dataRangeFallbackDater.noteRtcSynchronized()
                } else {
                    _ = dataRangeFallbackDater.noteRtcFailure()
                    BLEDiagnosticLog.shared.log("CLIENT_HELLO anomalous clock drift=\(obs.driftSeconds)s")
                }
                fallbackDatingActive = dataRangeFallbackDater.isFallbackDatingEnabled
            }
            BLEDiagnosticLog.shared.log(
                "CLIENT_HELLO decoded fw=\(hello.firmwareVersion) disc=\(hello.opticalDiscriminator) mg=\(hello.isMaverick)"
            )
        }
        UserDefaults.standard.set(firmwareRevision, forKey: Keys.cachedFirmware)
        UserDefaults.standard.set(serialNumber, forKey: Keys.cachedSerial)
        publishBattery(at: Date())
        BLEDiagnosticLog.shared.log("CLIENT_HELLO confirmed gen=\(linkGeneration)")
        // Renew a standard HR subscription that was opened before pairing.
        if hrSubscribedBeforeBond, let hr = hrCharacteristic, hr.isNotifying {
            hrResubscribePending = true
            peripheral.setNotifyValue(false, for: hr)
        }
        hrSubscribedBeforeBond = false
        let readyAt = Date()
        if let didConnectAt {
            performanceMetrics.authenticatedReadinessLatencySeconds = readyAt.timeIntervalSince(didConnectAt)
        }
        pendingBackgroundSyncReadyTimeout?.cancel()
        pendingBackgroundSyncReadyTimeout = nil
        status = .connected(bandName ?? "WHOOP MG")
        transportLifecycle = .ready
        lastDisconnectionReason = nil
        isRebooting = false
        rebootMessage = nil
        preparingHistoryAfterHello = true
        postConnectProbeToken = acquireSensorLease(.postConnectHealthProbe, reason: "hello_ready", ttlSeconds: 15)
        if historyForegroundActive && foregroundLeaseToken == nil {
            foregroundLeaseToken = acquireSensorLease(.foregroundDashboard, reason: "hello_foreground")
        }
        syncSensorStreamPlan(reason: "hello_ready")
        armAutomaticSync()
        BLEDiagnosticLog.shared.log(performanceMetrics.summaryLogLine)
        if isSavingHistory, foregroundHistoryIntent.pendingAt == nil {
            scheduleHistoryRestart(connection: connectionGeneration, generation: historySyncGeneration)
        } else {
            startDraining()
        }
        preparingHistoryAfterHello = false
        syncWakeAlarm(force: true, automatic: true)
        resumeDeferredHistoryStartupControls()
        refreshBattery()
    }

    /// One bounded, read-only clock preflight per authenticated connection.
    /// All history entry points share the gate in startDraining. A timeout or
    /// unsupported response permits the existing history clock policy to decide;
    /// neither is evidence that the RTC is synchronized.
    private func beginClockPreflightAndDrain(continuing: Bool, timeoutSeconds: TimeInterval = 2.5) {
        guard firmwareBLELease == nil else { return }
        guard hrBondConfirmed, let peripheral, peripheral.state == .connected,
              !clockPreflightPendingHistoryStart else { return }
        guard commandCharacteristic != nil else {
            clockPreflightCompletedGeneration = connectionGeneration
            clockPreflightLastOutcomeForTesting = "no_command_characteristic"
            startDraining(continuing: continuing)
            return
        }
        clockPreflightDeadline?.cancel()
        clockPreflightExchange = nil
        clockPreflightResponse = nil
        clockPreflightOpcode = BandCommand.getClock.rawValue
        clockPreflightConnectionGeneration = connectionGeneration
        // Snapshot at request initiation, never at response delivery: a delayed
        // reply to a pre-OFF request cannot establish post-OFF ordering.
        preflightAfterContactOff = liveContactFence.currentOffRevision
        preflightContactEpoch = liveContactFence.epoch
        preflightContactScope = contactOrderingScope
        // A normal post-reset preflight already serves as the bounded read.
        if preflightContactScope != nil, preflightAfterContactOff != nil,
           pendingContactClockEpoch == preflightContactEpoch {
            pendingContactClockEpoch = nil
        }
        clockPreflightContinuing = continuing
        clockPreflightPendingHistoryStart = true
        clockPreflightLastOutcomeForTesting = nil
        armClockPreflightDeadline(timeoutSeconds: timeoutSeconds)
        let connGen = connectionGeneration
        let generation = linkGeneration
        enqueue(BandCommand.getClock.rawValue, body: [0x00], priority: .high) { [weak self] in
            guard let self, self.clockPreflightPendingHistoryStart,
                  self.clockPreflightConnectionGeneration == connGen,
                  self.linkGeneration == generation else { return }
            self.clockPreflightExchange?.noteWrite()
            self.completeClockPreflightIfReady()
        }
    }

    private func armClockPreflightDeadline(timeoutSeconds: TimeInterval) {
        let connGen = connectionGeneration
        let generation = linkGeneration
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.clockPreflightPendingHistoryStart,
                  self.clockPreflightConnectionGeneration == connGen,
                  self.linkGeneration == generation else { return }
            self.completeClockPreflightAndStartDrain(outcome: "clock_preflight_timeout")
        }
        clockPreflightDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, timeoutSeconds), execute: deadline)
    }

    private func completeClockPreflightIfReady() {
        guard clockPreflightPendingHistoryStart, let exchange = clockPreflightExchange,
              exchange.written, let response = exchange.response else { return }
        guard response == .accepted else {
            completeClockPreflightAndStartDrain(outcome: "clock_preflight_unsupported_or_rejected")
            return
        }
        guard let clock = clockPreflightResponse else {
            completeClockPreflightAndStartDrain(outcome: "clock_preflight_invalid_payload")
            return
        }
        // Publish only after both the correlated response and the actual ATT
        // completion. A stale/early-only response must not change clock state.
        let obs = clockDriftDetector.observe(
            phoneUnix: Int(Date().timeIntervalSince1970),
            strapUnix: Int(clock.strapUnix),
            isOffloadActive: drainStartedAt != nil
        )
        lastClockDriftObservation = obs
        // A correlated preflight begun before a qualified reset must not
        // restore the old era's contact anchor. Keep history policy unchanged.
        if preflightContactEpoch == liveContactFence.epoch,
           preflightContactScope == contactOrderingScope {
            liveContactFence.noteClock(scope: contactOrderingScope, unix: clock.strapUnix, subsecQ15: clock.subsecQ15,
                                       uptime: contactOrderingUptime,
                                       plausible: obs.isCrystalDriftPlausible && clock.evidenceSource == .physicalCapture0x0B
                                           && (clock.subsecQ15.map { $0 < 32768 } ?? true),
                                       requestedAfterOff: preflightAfterContactOff)
        }
        if obs.isCrystalDriftPlausible {
            dataRangeFallbackDater.noteRtcSynchronized()
        } else {
            _ = dataRangeFallbackDater.noteRtcFailure()
            BLEDiagnosticLog.shared.log("GET_CLOCK anomalous drift=\(obs.driftSeconds)s")
        }
        fallbackDatingActive = dataRangeFallbackDater.isFallbackDatingEnabled
        completeClockPreflightAndStartDrain(outcome: obs.isCrystalDriftPlausible
            ? "clock_preflight_confirmed" : "clock_preflight_anomalous")
    }

    private func completeClockPreflightAndStartDrain(outcome: String) {
        clockPreflightDeadline?.cancel()
        clockPreflightDeadline = nil
        // On a queue-time timeout, discard only the unsent preflight. Never
        // retire an in-flight ATT slot; its existing timeout owns reconnect.
        if let opcode = clockPreflightOpcode {
            let firstUnsent = commandInFlight ? 1 : 0
            if firstUnsent < commandQueue.count {
                let retained = commandQueue[firstUnsent...].filter {
                    $0.contactClockReanchorID != nil || $0.opcode != opcode || $0.generation != connectionGeneration
                }
                commandQueue.replaceSubrange(firstUnsent..., with: retained)
            }
        }
        let continuing = clockPreflightContinuing
        clockPreflightExchange = nil
        clockPreflightResponse = nil
        clockPreflightOpcode = nil
        clockPreflightConnectionGeneration = nil
        preflightAfterContactOff = nil
        preflightContactEpoch = nil
        preflightContactScope = nil
        clockPreflightPendingHistoryStart = false
        clockPreflightContinuing = false
        clockPreflightCompletedGeneration = connectionGeneration
        clockPreflightLastOutcomeForTesting = outcome
        BLEDiagnosticLog.shared.log("GET_CLOCK preflight outcome=\(outcome) gen=\(connectionGeneration)")
        defer { startPendingContactClockReanchorIfReady() }
        guard hrBondConfirmed, peripheral?.state == .connected else { return }
        if isSavingHistory {
            if foregroundHistoryIntent.pendingAt == nil, historyRestartWork == nil {
                scheduleHistoryRestart(connection: connectionGeneration, generation: historySyncGeneration)
            }
        } else {
            startDraining(continuing: continuing)
        }
    }

    /// Deterministic response/write seam. No simulated peripheral is treated as
    /// a successful real history transfer.
    var isClockPreflightPendingForTesting: Bool { clockPreflightPendingHistoryStart }

    @discardableResult
    func beginClockPreflightForTesting(timeoutSeconds: TimeInterval = 2.5) -> UInt8 {
        clockPreflightDeadline?.cancel()
        let sequence = commandSeq
        clockPreflightExchange = HistoryCommandExchange(sequence: sequence)
        clockPreflightResponse = nil
        clockPreflightOpcode = BandCommand.getClock.rawValue
        clockPreflightConnectionGeneration = connectionGeneration
        preflightAfterContactOff = liveContactFence.currentOffRevision
        preflightContactEpoch = liveContactFence.epoch
        preflightContactScope = contactOrderingScope
        clockPreflightPendingHistoryStart = true
        clockPreflightContinuing = false
        clockPreflightLastOutcomeForTesting = nil
        commandSeq &+= 1
        armClockPreflightDeadline(timeoutSeconds: timeoutSeconds)
        return sequence
    }

    func feedClockCommandResponseForTesting(_ inner: [UInt8], uuid: CBUUID = BandUUID.commandFrom) {
        handleFrame(inner, uuid: uuid, captureNotificationTime: nil, rawNotificationTime: nil)
    }

    func completeClockPreflightWriteForTesting() {
        clockPreflightExchange?.noteWrite()
        completeClockPreflightIfReady()
    }

    // Contact-only GET_CLOCK uses the verified opcode and the same
    // correlated ATT write + final response requirements as preflight.
    // Never start history, change history dating, or claim wearing here.
    private var contactClockRecoveryIdle: Bool {
        firmwareBLELease == nil && status.isReady && !explicitlyDisconnected &&
            !pickerMode && pendingPairID == nil && hrBondConfirmed &&
            foregroundHistoryIntent.pendingAt == nil && backgroundSyncCompletion == nil &&
            !preparingHistoryAfterHello && !clockPreflightPendingHistoryStart && drainStartedAt == nil && historyAbortReason == nil &&
            historyRestartWork == nil && !isSavingHistory && !isAnalyzingHistory &&
            !historyRecoveryRunning && pendingHistoryFlushes == 0 &&
            captureWriter == nil && rawCaptureWriter == nil && !rawIMUCaptureActive
    }

    private func startPendingContactClockReanchorIfReady() {
        guard let epoch = pendingContactClockEpoch else { return }
        guard epoch == liveContactFence.epoch, explicitOffBody,
              let offRevision = liveContactFence.currentOffRevision else {
            pendingContactClockEpoch = nil
            return
        }
        let uptime = contactOrderingUptime
        guard contactClockReanchor == nil, contactClockRecoveryIdle, uptime.isFinite,
              let scope = contactOrderingScope, clockPreflightCompletedGeneration == connectionGeneration,
              !commandInFlight, commandQueue.isEmpty, currentWriteID == nil, !commandWriteTimedOut else { return }
        #if DEBUG
        let fixture = peripheral == nil && contactClockFixtureScope != nil
        #else
        let fixture = false
        #endif
        guard fixture || commandCharacteristic != nil else { return }
        // One attempt for the accepted reset era. Failure leaves OFF in
        // place, with no retry loop or unsolicited drain.
        pendingContactClockEpoch = nil
        let id = UUID()
        contactClockReanchor = ContactClockReanchor(id: id, scope: scope, epoch: epoch,
                                                     offRevision: offRevision, startedUptime: uptime)
        let deadline = DispatchWorkItem { [weak self] in self?.retireContactClockReanchor(id: id) }
        contactClockReanchorDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: deadline)
        #if DEBUG
        if fixture {
            let seq = commandSeq
            commandSeq &+= 1
            noteContactClockReanchorDispatch(id: id, sequence: seq)
            return
        }
        #endif
        enqueuePendingCommand(PendingCommand(
            opcode: BandCommand.getClock.rawValue, body: [0x00], expectResponse: true,
            priority: .high, generation: connectionGeneration,
            onWrite: { [weak self] in self?.noteContactClockReanchorWrite(id: id) },
            contactClockReanchorID: id
        ))
    }

    private func noteContactClockReanchorDispatch(id: UUID, sequence: UInt8) {
        guard var request = contactClockReanchor, request.id == id,
              request.exchange == nil else { return }
        request.sequence = sequence
        request.exchange = HistoryCommandExchange(sequence: sequence)
        contactClockReanchor = request
    }

    private func noteContactClockReanchorWrite(id: UUID) {
        guard var request = contactClockReanchor, request.id == id,
              request.exchange != nil else { return }
        request.exchange?.noteWrite()
        contactClockReanchor = request
        completeContactClockReanchorIfReady()
    }

    private func noteContactClockReanchorResponse(_ result: BandCommandResult, inner: [UInt8]) {
        guard hrBondConfirmed,
              result.commandOpcode == BandCommand.getClock.rawValue, !result.isPending,
              var request = contactClockReanchor,
              request.scope == contactOrderingScope,
              request.exchange?.receive(sequence: result.originSequence, success: result.isSuccess) == true else { return }
        request.response = result.isSuccess ? Gen5ClockResponse.decodeFromCommandResponse(inner) : nil
        contactClockReanchor = request
        completeContactClockReanchorIfReady()
    }

    private func completeContactClockReanchorIfReady() {
        guard let request = contactClockReanchor, let exchange = request.exchange,
              exchange.written, let response = exchange.response else { return }
        retireContactClockReanchor(id: request.id)
        let uptime = contactOrderingUptime
        guard contactClockRecoveryIdle, uptime.isFinite, uptime >= request.startedUptime,
              uptime - request.startedUptime <= 2.5,
              response == .accepted, let clock = request.response,
              request.scope == contactOrderingScope, request.epoch == liveContactFence.epoch,
              request.offRevision == liveContactFence.currentOffRevision, explicitOffBody,
              clock.evidenceSource == .physicalCapture0x0B,
              clock.subsecQ15.map({ $0 < 32768 }) ?? true else { return }
        // Reuse the plausibility bound on a value copy: no history
        // drift/fallback state changes from contact-only evidence.
        var detector = clockDriftDetector
        let observation = detector.observe(phoneUnix: Int(Date().timeIntervalSince1970),
                                           strapUnix: Int(clock.strapUnix), isOffloadActive: drainStartedAt != nil)
        guard observation.isCrystalDriftPlausible else { return }
        liveContactFence.noteClock(scope: request.scope, unix: clock.strapUnix,
                                   subsecQ15: clock.subsecQ15, uptime: uptime,
                                   plausible: true, requestedAfterOff: request.offRevision)
    }

    private func retireContactClockReanchor(id: UUID) {
        guard contactClockReanchor?.id == id else { return }
        contactClockReanchorDeadline?.cancel()
        contactClockReanchorDeadline = nil
        contactClockReanchor = nil
        // Remove only this unissued read, never active ATT ownership,
        // history or ACK commands. The normal write deadline owns ATT.
        let firstUnsent = commandInFlight ? 1 : 0
        if firstUnsent < commandQueue.count {
            let retained = commandQueue[firstUnsent...].filter { $0.contactClockReanchorID != id }
            commandQueue.replaceSubrange(firstUnsent..., with: retained)
        }
    }

    #if DEBUG
    func configureContactClockFixtureForTesting(peer: UUID, uptime: TimeInterval) {
        precondition(peripheral == nil)
        setAuthenticatedForTesting(true)
        contactClockFixtureScope = .init(peer: peer, generation: connectionGeneration,
                                        clockRevision: historyClock.revision)
        contactClockFixtureUptime = uptime
    }
    func setContactClockFixtureUptimeForTesting(_ uptime: TimeInterval) {
        precondition(peripheral == nil && contactClockFixtureScope != nil)
        contactClockFixtureUptime = uptime
    }
    func setContactClockFixtureSavingForTesting(_ saving: Bool) {
        precondition(peripheral == nil && contactClockFixtureScope != nil)
        isSavingHistory = saving
    }
    func setContactClockFixtureForegroundIntentForTesting(_ pending: Bool) {
        precondition(peripheral == nil && contactClockFixtureScope != nil)
        if pending { _ = foregroundHistoryIntent.activate(at: Date()) }
        else { foregroundHistoryIntent.deactivate() }
    }
    func servicePendingContactClockFixtureForTesting(simulateAutomaticHistoryDue: Bool = false) {
        precondition(peripheral == nil && contactClockFixtureScope != nil)
        // Substitute only a synthetic history admission for the real radio.
        // Production and fixture share the same history-first sequencing.
        serviceHistoryAdmissionThenContact {
            if simulateAutomaticHistoryDue { isSavingHistory = true }
        }
    }
    var contactClockReanchorSequenceForTesting: UInt8? { contactClockReanchor?.sequence }
    func completeContactClockReanchorWriteForTesting() {
        if let id = contactClockReanchor?.id { noteContactClockReanchorWrite(id: id) }
    }
    #endif

    private var probingHistoryStart: Bool {
        #if DEBUG
        return historyStartAdmissionProbeForTesting != nil
        #else
        return false
        #endif
    }

    /// Pull stored history again on an already-authenticated link. Used for a
    /// second read while the strap stays connected.
    func readHistory() {
        guard firmwareBLELease == nil else { return }
        guard probingHistoryStart || (peripheral?.state == .connected && commandCharacteristic != nil) else {
            connect(sex: sex, maxHR: maxHR, needHours: needHours)
            return
        }
        guard drainStartedAt == nil else {
            lastMessage = "History transfer already in progress."
            return
        }
        guard hrBondConfirmed else {
            historySyncError = "WHOOP handshake is still pending. History sync cannot start until the band acknowledges pairing."
            lastMessage = historySyncError ?? "WHOOP handshake pending"
            return
        }
        startDraining()
    }

    enum UrgentSyncTrigger: String {
        case endSleep = "end_sleep"
        case manualSleepEdit = "manual_sleep_edit"
        case pullToRefresh = "pull_to_refresh"
        case workoutCompleted = "workout_completed"
        case explicitUserSync = "explicit_user_sync"
    }

    /// Coalesces high-intent user/sleep/workout sync requests without
    /// interrupting an unsafe in-flight persistence or ACK boundary.
    func requestUrgentSync(reason: UrgentSyncTrigger) {
        // The initial off-body request is permitted. Only a proven deferred
        // failure (or its outstanding abort) coalesces subsequent urgent taps.
        if pendingOffBodyBacklogAbort?.identity == currentForegroundReceiptIdentity,
           pendingOffBodyBacklogAbort != nil { return }
        if offBodyBacklogRetryDecision() == .waiting { return }
        BLEDiagnosticLog.shared.log("urgentSync requested reason=\(reason.rawValue) drainActive=\(drainStartedAt != nil) saving=\(isSavingHistory)")
        if drainStartedAt != nil || isSavingHistory {
            urgentFollowUpReason = reason.rawValue
            return
        }
        guard status.isReady, hrBondConfirmed else {
            connect(sex: sex, maxHR: maxHR, restingHR: configuredRestingHR, needHours: needHours)
            return
        }
        urgentFollowUpReason = nil
        readHistory()
    }

    func retryHistorySync() {
        if pendingOffBodyBacklogAbort?.identity == currentForegroundReceiptIdentity,
           pendingOffBodyBacklogAbort != nil { return }
        switch offBodyBacklogRetryDecision() {
        case .waiting:
            return
        case .ready:
            // The exact typed wait expired or was released by verified ON.
            // Do not reset a separate marker/repair budget on repeated taps.
            requestUrgentSync(reason: .explicitUserSync)
            return
        case .invalid:
            clearOffBodyBacklogRetryLease()
        }
        prepareHistoryRetry()
        requestUrgentSync(reason: .explicitUserSync)
    }

    private func prepareHistoryRetry() {
        if historyRepairCooldownUntil != nil {
            historyRestartWork?.cancel()
            historyRestartWork = nil
        }
        historyRepairCooldownUntil = nil
        if drainStartedAt == nil && historyAbortReason == nil && historyRestartWork == nil {
            historyRepairAttempts = 0
            // Reset the retry budget, not same-link recovery evidence. A bare
            // END still needs the exact marker, durable capture and every gap.
            historySequenceRetryParked = false
            historySilentOffloadFailures = 0
        }
    }

    /// Request recent band history for a walk/run or when the app resumes,
    /// using the authenticated normal drain on the current BLE connection.
    /// Keep the 90-second minimum and empty-response backoff to avoid
    /// competing transfers, repeated empty reads or unnecessary battery use.
    func refreshWorkoutStepHistoryIfNeeded(now: Date = Date()) {
        guard status.isReady, let peripheral, peripheral.state == .connected,
              hrBondConfirmed, commandCharacteristic != nil, drainStartedAt == nil,
              !isSavingHistory, !isAnalyzingHistory,
              historyClock.permitsHistory(on: peripheral.identifier) else { return }
        let backoff = min(4.0, pow(2, Double(max(0, min(emptySyncStreak - 2, 2)))))
        let interval = HistorySyncPolicy.foregroundSeconds * backoff
        if let lastSyncAttempt, now.timeIntervalSince(lastSyncAttempt) < interval { return }
        if let observed = capturedTodayStepAt, now.timeIntervalSince(observed) < interval { return }
        readHistory()
    }

    /// Refresh recent history while the stress screen is visible using the
    /// authenticated drain and the same backoff as foreground workout history.
    func refreshStressHistoryIfNeeded(now: Date = Date()) {
        guard historyForegroundActive, foregroundHistoryIntent.pendingAt == nil,
              status.isReady, isConnected, hrBondConfirmed,
              drainStartedAt == nil, !isSavingHistory, !isAnalyzingHistory else { return }
        let backoff = min(4.0, pow(2, Double(max(0, min(emptySyncStreak - 2, 2)))))
        let interval = HistorySyncPolicy.foregroundSeconds * backoff
        if let lastSyncAttempt, now.timeIntervalSince(lastSyncAttempt) < interval { return }
        if let point = summary?.stressSeries?.last,
           now.timeIntervalSince1970 - Double(point.unix) < Double(StressWindows.windowSeconds) { return }
        readHistory()
    }

    private func serviceHistoryAdmissionThenContact(_ admitHistory: () -> Void) {
        // Preserve original history admission priority. The optional read
        // observes the resulting actual idle/pending state, not a stale one.
        admitHistory()
        startPendingContactClockReanchorIfReady()
    }

    private func refreshAutomaticHistoryIfDue() {
        let powerPolicy = refreshPowerBudgetPolicy()
        guard !powerPolicy.deferNonUrgentHistoryPolling, !ingestQuarantined else { return }
        serviceHistoryAdmissionThenContact {
            guard status.isReady, let peripheral, peripheral.state == .connected,
                  hrBondConfirmed, commandCharacteristic != nil, drainStartedAt == nil,
                  !isSavingHistory, !isAnalyzingHistory,
                  historyClock.permitsHistory(on: peripheral.identifier),
                  hasIncompleteHistory || HistorySyncPolicy.shouldSync(
                      now: Date(),
                      lastAttempt: lastSyncAttempt,
                      emptyStreak: emptySyncStreak
                  ) else { return }
            readHistory()
        }
    }

    private func armAutomaticSync() {
        guard automaticSyncTimer == nil else { return }
        let timer = Timer(timeInterval: HistorySyncPolicy.periodicSeconds, repeats: true) { [weak self] _ in
            self?.refreshAutomaticHistoryIfDue()
        }
        automaticSyncTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func recordCompletedHistorySync(positiveCheckpointSequence: UInt64? = nil) {
        let now = Date()
        hasIncompleteHistory = false
        UserDefaults.standard.removeObject(forKey: Keys.incompleteHistory)
        historyRepairAttempts = 0
        historyRepairCooldownUntil = nil
        historySequenceRecoveryToken = nil
        historySequenceRetryParked = false
        previousBareHistoryEnd = nil
        historySilentOffloadFailures = 0
        lastHistorySyncAt = now
        cleanForegroundReceipt = currentForegroundReceiptIdentity.map {
            ForegroundHistoryIntent.CleanReceipt(
                identity: $0, completedUptime: ProcessInfo.processInfo.systemUptime)
        }
        // A successful empty transfer does not manufacture a new positive
        // checkpoint. Only an actual completed nonempty pass can mint this scope.
        if let receipt = cleanForegroundReceipt, let sequence = positiveCheckpointSequence, sequence > 0 {
            priorPositiveHistoryCompletion = .init(receipt: receipt, checkpointSequence: sequence)
        } else {
            priorPositiveHistoryCompletion = nil
        }
        UserDefaults.standard.set(now, forKey: "strap.history.lastComplete.v1")
        metricsRefreshPending = true
        historySyncError = nil
        if let activation = foregroundDrainActivationAt {
            BLEDiagnosticLog.shared.log("historyForeground durableCompletion activationMs=\(Int(now.timeIntervalSince(activation) * 1000))")
        }
    }

    private func startDraining(continuing: Bool = false) {
        guard firmwareBLELease == nil else { return }
        guard hrBondConfirmed, drainStartedAt == nil, historyAbortReason == nil,
              !historySequenceRetryParked, historyRestartWork == nil, !isSavingHistory, !clockPreflightPendingHistoryStart,
              probingHistoryStart || peripheral?.state == .connected else { return }
        // Wear/contact validity gates live physiological samples, not access
        // to already-stored history. Off-wrist alone is not a transfer failure.
        // Only an exact, previously confirmed auxiliary-only failure may pause
        // another attempt, and its deadline is not moved by new requests.
        switch offBodyBacklogRetryDecision() {
        case .waiting: return
        case .invalid: clearOffBodyBacklogRetryLease()
        case .ready:
            // Consume only after all original admission gates and pending writes.
            guard pendingArchiveWrites == 0, pendingHistoryFlushes == 0,
                  !historyCompletionFlushPending else { return }
        }
        #if DEBUG
        if let probe = historyStartAdmissionProbeForTesting {
            probe(continuing)
            return
        }
        #endif
        guard let peripheral, peripheral.state == .connected else { return }
        #if canImport(UIKit)
        if !BackgroundHistoryBudgetPolicy.canStartHistoryDrain(
            isForeground: historyForegroundActive,
            hasActiveBGProcessingTask: hasActiveBackgroundSyncBudget,
            backgroundTimeRemaining: UIApplication.shared.backgroundTimeRemaining
        ) {
            BLEDiagnosticLog.shared.log("history drain deferred: insufficient background execution budget")
            BackgroundSyncScheduler.shared.scheduleIfPermitted(isPaired: preferredBandID != nil && !explicitlyDisconnected)
            return
        }
        #endif
        if let cooldown = historyRepairCooldownUntil {
            let remaining = cooldown.timeIntervalSinceNow
            if remaining > 0 {
                scheduleHistoryRestart(connection: connectionGeneration, generation: historySyncGeneration, delay: remaining)
                return
            }
            historyRepairCooldownUntil = nil
            historyRepairAttempts = 0
            // Expiring a budget must not erase a pending same-link receipt.
        }
        guard historyClock.permitsHistory(on: peripheral.identifier) else {
            historySyncError = "The band reported that its clock is out of sync. Waiting for a clock synchronization event."
            return
        }
        if clockPreflightCompletedGeneration != connectionGeneration {
            beginClockPreflightAndDrain(continuing: continuing)
            return
        }
        // Real history keeps its existing admission priority. Retire only
        // the optional contact evidence, never a dispatched ATT slot.
        if let id = contactClockReanchor?.id { retireContactClockReanchor(id: id) }
        // Evaluate the preceding raw-clean completion before startCaptureFile
        // advances the generation and this new drain marks history incomplete.
        // Derived hydration alone is not an unsaved raw record.
        let rawCleanForWarmFrontier = !continuing && !hasIncompleteHistory
            && !hasUnsavedArchiveRecords && historySyncError == nil && !historyPersistenceStalled
            && !revisionPersistenceFailed && pendingRevisionEntries.isEmpty
            && pendingArchiveWrites == 0 && pendingHistoryFlushes == 0 && !historyCompletionFlushPending
            && !historyRecoveryPending && !historyRecoveryRunning
            && historyRepairCooldownUntil == nil && !historySequenceRetryParked
        let warmScope = WarmEmptyDrainScope.next(prior: priorPositiveHistoryCompletion,
            cleanReceipt: cleanForegroundReceipt, beforeDrain: currentForegroundReceiptIdentity,
            rawClean: rawCleanForWarmFrontier, nowUptime: ProcessInfo.processInfo.systemUptime)
        // An admitted transfer, not a tap or preflight, consumes this probe.
        clearOffBodyBacklogRetryLease()
        foregroundDrainActivationAt = foregroundHistoryIntent.beginDrain()
        foregroundProtocolReadyAt = nil
        if foregroundDrainActivationAt != nil { metricsRefreshPending = true }
        cancelForegroundHistoryMaintenance()
        cancelCanonicalHistoryAnalysis(.drain)
        if historyRecoveryRunning {
            historyRecoveryPending = true
            recoveryCancellation?.cancel()
        }
        cancelHistoricalBackfill()
        hasIncompleteHistory = true
        UserDefaults.standard.set(true, forKey: Keys.incompleteHistory)
        historyCompletionReceived = false
        if !continuing {
            continuationAttempts = 0
            continuationFrontier = retainedHistoricalSamples.last?.unix
            stuckDetector.reset()
            isStrapStuck = false
        }
        resubscribeNotifyCharacteristics()
        startCaptureFile(warmScope: warmScope)
        lastSyncAttempt = Date()
        // Retrying is not success. Preserve the previous sync failure until
        // recordCompletedHistorySync confirms an integrity-clean transfer.
        // Only enable realtime vendor/GATT HR when an active foreground/workout/stress
        // consumer holds a lease (WHOOP RealtimeStreamServices separation). Background
        // historical drains run without turning on continuous live optical streams.
        status = .draining
        drainStartedAt = Date()
        updateHistoryResearchAvailability()
        lastFrameAt = drainStartedAt
        syncSensorStreamPlan(reason: "drain_start")
        enqueueInitialHistoryRequestIfReady()
        drainTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.tickDrain()
        }
        drainTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// A retry may start while the existing link is re-subscribing. Wait for
    /// the same command/data notification readiness required by HELLO before
    /// asking the band to begin an offload. The drain timer bounds this wait.
    private func enqueueInitialHistoryRequestIfReady(now: Date = Date()) {
        guard drainStartedAt != nil, historyAbortReason == nil, historyRequestQueuedAt == nil,
              captureWriter?.acceptsWrites == true,
              hrBondConfirmed, let peripheral, peripheral.state == .connected,
              commandCharacteristic != nil,
              historyClock.permitsHistory(on: peripheral.identifier) else { return }
        #if canImport(UIKit)
        guard !BackgroundHistoryBudgetPolicy.shouldAbortActiveDrain(
            isForeground: historyForegroundActive,
            hasActiveBGProcessingTask: hasActiveBackgroundSyncBudget,
            backgroundTimeRemaining: UIApplication.shared.backgroundTimeRemaining
        ) else { return }
        #endif
        guard historyNotificationsReady else { return }

        let generation = historySyncGeneration
        let connGen = connectionGeneration
        if historyRangePreflight == nil {
            historyRangePreflight = HistoryRangePreflight(queuedAt: now)
            BLEDiagnosticLog.shared.log("history startup notification readiness confirmed gen=\(generation); queue range preflight 0x22")
            enqueue(BandCommand.getDataRange.rawValue, priority: .high, onWrite: { [weak self] in
                guard let self, self.drainStartedAt != nil, self.historyAbortReason == nil,
                      self.historySyncGeneration == generation,
                      self.connectionGeneration == connGen else { return }
                self.historyRangePreflight?.noteWrite(at: Date())
                self.scheduleConfirmedHistoryStart()
            })
            return
        }
        // Confirmed replies wake this gate immediately after command spacing.
        // The timer remains the bounded fallback for missing replies/readiness.
        // Do not send 0x16 merely because 0x22 entered the command queue.
        guard let preflight = historyRangePreflight, preflight.maySendHistory(now: now) else { return }
        historyRequestQueuedAt = now
        if WarmEmptyDrainScope.explicitZeroRange(confirmed: preflight.isConfirmed,
            pages: historyRangePages, usedRecords: historyRangeUsedRecords),
           let scope = warmEmptyDrainScope, scope.matches(currentForegroundReceiptIdentity),
           emptyRangeObservationFence.accepts(historyZeroRangeReceipt, identity: currentForegroundReceiptIdentity) {
            // Queue the read before SEND; subsequent burst commits use this
            // same serial archive queue. Do not wait for it before BLE.
            archiveWriter.readPriorEmptyDrainFrontier(deviceID: scope.current.peer.uuidString,
                checkpointSequence: scope.prior.checkpointSequence) { [weak self] proof in
                guard let self, self.drainStartedAt != nil,
                      self.warmEmptyDrainScope == scope,
                      scope.matches(self.currentForegroundReceiptIdentity),
                      self.emptyRangeObservationFence.accepts(self.historyZeroRangeReceipt,
                           identity: self.currentForegroundReceiptIdentity) else { return }
                self.warmPriorEmptyDrainFrontier = proof
            }
        }
        if foregroundProtocolReadyAt == nil { foregroundProtocolReadyAt = now }
        if let activation = foregroundDrainActivationAt, let ready = foregroundProtocolReadyAt {
            BLEDiagnosticLog.shared.log("historyForeground scheduled activationMs=\(Int(now.timeIntervalSince(activation) * 1000)) readyMs=\(Int(now.timeIntervalSince(ready) * 1000))")
        }
        BLEDiagnosticLog.shared.log("history startup range preflight gen=\(generation) response=\(preflight.receivedResponse) pages=\(historyRangePages.map(String.init) ?? "unknown"); queue 0x16")
        enqueue(BandCommand.sendHistoricalData.rawValue, priority: .high, onWrite: { [weak self] in
            guard let self, self.drainStartedAt != nil,
                  self.historySyncGeneration == generation,
                  self.connectionGeneration == connGen,
                  self.historyRequestWrittenAt == nil else { return }
            self.historyRequestExchange?.noteWrite()
            self.historyRequestWrittenAt = Date()
            BLEDiagnosticLog.shared.log("history startup SEND_HISTORICAL_DATA ATT write completed gen=\(generation)")
            self.finishCompletedDrainIfReady()
        })
    }

    /// Avoid waiting for the next one-second drain tick after both correlated
    /// GET_DATA_RANGE callbacks. Retain ATT pacing, all readiness/clock/budget
    /// gates, and the original missing-response fallback. A retired connection
    /// or drain cannot launch another request through a queued wakeup.
    private func scheduleConfirmedHistoryStart() {
        guard historyAbortReason == nil, drainStartedAt != nil,
              historyRequestQueuedAt == nil,
              let preflight = historyRangePreflight, preflight.isConfirmed,
              let sequence = preflight.sequence else { return }
        if foregroundProtocolReadyAt == nil, historyNotificationsReady {
            foregroundProtocolReadyAt = Date()
        }
        let generation = historySyncGeneration
        let connection = connectionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.commandSpacing) { [weak self] in
            guard let self, self.historySyncGeneration == generation,
                  self.connectionGeneration == connection,
                  self.historyRangePreflight?.sequence == sequence,
                  self.historyRangePreflight?.isConfirmed == true else { return }
            self.enqueueInitialHistoryRequestIfReady()
        }
    }

    private var historyNotificationsReady: Bool {
        [BandUUID.commandFrom, BandUUID.data].allSatisfy { uuid in
            subscribed.contains(uuid) && notifyCharacteristics.contains {
                $0.uuid == uuid && $0.isNotifying
            }
        }
    }

    /// Persist one bounded diagnostic receipt before abort/reconnect resets the
    /// transfer state. No command or firmware write is issued here.
    @discardableResult
    private func recordHistoryOffloadIncident(_ stage: HistoryOffloadIncident.Stage) -> HistoryOffloadIncident? {
        guard let peer = peripheral?.identifier.uuidString, peer == preferredBandID,
              pendingPairID == nil else { return nil }
        let incident = HistoryOffloadIncident(
            peerID: peer, observedAt: Date(), firmware: firmwareRevision, stage: stage,
            requestWritten: historyRequestWrittenAt != nil,
            requestAccepted: historyRequestAcceptedAt != nil,
            reportedPages: historyRangePages, dataBytesDuringPass: transferBytes,
            dataBytesAfterAcceptance: historyBytesAfterAcceptance,
            rejectedDataCallbacks: historyRejectedDataCallbacks,
            historicalFrames: historicalRecordFrames,
            dataRouteEvidence: historyOffloadDataEvidence,
            unverifiedSequenceGaps: sequenceGapCount > 0 ? sequenceGapCount : nil,
            confirmedScopedFrameCount: confirmedScopedFrameCount
        )
        storedHistoryOffloadIncident = incident
        if stage == .backlogWithoutRecords {
            backlogCaptureGeneration = incident.shouldOfferBacklogCapture && activeCaptureSource == peer
                ? historySyncGeneration : nil
            backlogHistoryCapture = nil // never offer an older file as this incident
        }
        if stage == .sequenceContinuity, historicalRecordFrames > 0, activeCaptureSource == peer {
            // Keep the nonempty failure rather than a later END-only retry.
            historyFailureCaptureGeneration = historySyncGeneration
        }
        if customCaptureDirectory == nil, customArchiveURL == nil,
           let encoded = try? JSONEncoder().encode(incident) {
            UserDefaults.standard.set(encoded, forKey: Keys.historyOffloadIncident)
        }
        BLEDiagnosticLog.shared.log("history offload incident stage=\(stage.rawValue) \(incident.evidence)")
        return incident
    }

    private func clearHistoryOffloadIncident() {
        storedHistoryOffloadIncident = nil
        backlogCaptureGeneration = nil
        backlogHistoryCapture = nil
        if customCaptureDirectory == nil, customArchiveURL == nil {
            UserDefaults.standard.removeObject(forKey: Keys.historyOffloadIncident)
        }
    }

    private var offBodyBacklogEvidenceStillClean: Bool {
        pendingHistoryFlushes == 0 && !historyCompletionFlushPending && !decodingHistoryBatch
            && historyDecoder?.hasPendingNotifications != true
            && historyDecoder?.hasTrailingBufferBytes != true
            && captureWriter?.acceptsWrites == true
            && historyRequestExchange?.isConfirmed == true
            && historyRangePreflight?.isConfirmed == true && historicalRecordFrames == 0
            && !historyRecoveredMarker && pendingHistoryUndecodableFrames == 0
            && corruptFrameCount == 0 && unknownRecordCount == 0
            && missingPacketCount == 0 && sequenceGapCount == 0
            && !transferIntegrityTracker.hasUnrecoverableMissing
            && !transferIntegrityTracker.hasUnacknowledgedTokens && !historyBurstAccounting.hasUnsealedEvidence
            && incompleteHistoryReason == nil && !hasUnsavedArchiveRecords
            && pendingArchiveWrites == 0 && !revisionPersistenceFailed && pendingRevisionEntries.isEmpty
    }

    private func offBodyRetryClockObservation(nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime)
        -> OffBodyBacklogRetryLease.WakeTick? {
        guard let observation = liveContactFence.retryWakeClockObservation(
            scope: authenticatedContactScope, uptime: nowUptime) else { return nil }
        return .init(anchorID: observation.anchorID, tick: observation.tick)
    }

    private func offBodyBacklogRetryDecision(nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime)
        -> OffBodyBacklogRetryLease.Decision {
        guard let lease = offBodyBacklogRetryLease else { return .invalid }
        return lease.decision(identity: currentForegroundReceiptIdentity, nowUptime: nowUptime,
            currentClock: offBodyRetryClockObservation(nowUptime: nowUptime),
            stillIncompleteForSameReason: hasIncompleteHistory
                && historySyncError == OffBodyBacklogRetryLease.failureMessage
                && incompleteHistoryReason == nil && !hasUnsavedArchiveRecords
                && !revisionPersistenceFailed && missingPacketCount == 0 && sequenceGapCount == 0
                && corruptFrameCount == 0 && unknownRecordCount == 0)
    }

    private func clearOffBodyBacklogRetryLease() {
        offBodyBacklogRetryWork?.cancel()
        offBodyBacklogRetryWork = nil
        offBodyBacklogRetryWakeID = nil
        if offBodyBacklogRetryLease != nil { offBodyBacklogRetryLease = nil }
    }

    @discardableResult
    private func resumeOffBodyBacklogRetryIfReady() -> Bool {
        guard offBodyBacklogRetryLease != nil, historyForegroundActive,
              status.isReady, isConnected, drainStartedAt == nil, !isSavingHistory,
              historyAbortReason == nil, !clockPreflightPendingHistoryStart else { return false }
        switch offBodyBacklogRetryDecision() {
        case .invalid:
            clearOffBodyBacklogRetryLease()
            return false
        case .waiting:
            return false
        case .ready:
            // A verified ON releases only the retry deadline. Both wake and
            // deadline probes still obey the ordinary automatic power,
            // quarantine, worker, authenticated link and background rules.
            refreshAutomaticHistoryIfDue()
            return drainStartedAt != nil || clockPreflightPendingHistoryStart
        }
    }

    private func scheduleOffBodyBacklogProbe() {
        offBodyBacklogRetryWork?.cancel()
        guard let lease = offBodyBacklogRetryLease else {
            offBodyBacklogRetryWork = nil
            offBodyBacklogRetryWakeID = nil
            return
        }
        let wakeID = UUID()
        offBodyBacklogRetryWakeID = wakeID
        let now = ProcessInfo.processInfo.systemUptime
        let delay = offBodyBacklogRetryDecision(nowUptime: now) == .ready
            ? 0 : max(0, lease.deadlineUptime - now)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.offBodyBacklogRetryWakeID == wakeID,
                  self.offBodyBacklogRetryLease == lease else { return }
            self.offBodyBacklogRetryWork = nil
            self.offBodyBacklogRetryWakeID = nil
            switch self.offBodyBacklogRetryDecision() {
            case .invalid:
                self.clearOffBodyBacklogRetryLease()
                return
            case .waiting:
                // An early timer wake or a new explicit OFF never moves
                // the fixed deadline.
                self.scheduleOffBodyBacklogProbe()
                return
            case .ready:
                break
            }
            // Expiry is a single admission opportunity, not another retry loop.
            // If busy, existing writer/worker/foreground and periodic entry
            // points can consume the same released lease when eligible.
            self.resumeOffBodyBacklogRetryIfReady()
        }
        offBodyBacklogRetryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Called only by the accepted live contact paths below, never from old
    /// historical events or inferred HR. If an abort is outstanding, wait for
    /// its normal correlation before admitting the resume.
    private func noteVerifiedOnForOffBodyBacklog(measuredTick: UInt64) {
        guard let identity = currentForegroundReceiptIdentity, wristState == .onWrist, !explicitOffBody,
              let current = offBodyRetryClockObservation() else { return }
        let measured = OffBodyBacklogRetryLease.WakeTick(anchorID: current.anchorID, tick: measuredTick)
        if var pending = pendingOffBodyBacklogAbort, pending.identity == identity,
           pending.wakeAuthority.noteVerifiedOn(measured: measured, current: current) {
            pendingOffBodyBacklogAbort = pending
        }
        if var lease = offBodyBacklogRetryLease,
           lease.noteVerifiedOn(identity: identity, measured: measured, current: current) {
            offBodyBacklogRetryLease = lease
            scheduleOffBodyBacklogProbe()
        }
    }

    /// This is scheduling evidence only. Existing explicit OFF handling and
    /// biometric/contact publication are unchanged. Revoke an earlier early
    /// release for the same still-current retry, without sliding its deadline.
    private func noteExplicitOffForOffBodyBacklog() {
        guard let identity = currentForegroundReceiptIdentity, wristState == .offWrist, explicitOffBody else { return }
        let current = offBodyRetryClockObservation()
        if var pending = pendingOffBodyBacklogAbort, pending.identity == identity,
           pending.wakeAuthority.noteExplicitOff(current: current) {
            pendingOffBodyBacklogAbort = pending
        }
        if var lease = offBodyBacklogRetryLease, lease.noteExplicitOff(identity: identity, current: current) {
            offBodyBacklogRetryLease = lease
            scheduleOffBodyBacklogProbe()
        }
    }

    /// Retry budget limits new attempts, not cleanup of an outstanding request.
    static func historyRecoveryDisposition(
        attempts: Int, requiresAbort: Bool, hasRequest: Bool, reconnectAfterAbort: Bool,
        retainLinkAfterConfirmedAbort: Bool = false
    ) -> (exhausted: Bool, shouldAbort: Bool, reconnect: Bool) {
        let exhausted = attempts >= 2
        let shouldAbort = requiresAbort && hasRequest
        // An exhausted validation retry is different from a silent transport.
        // Only a correlated, successful abort permits retaining a proven link.
        let retainLink = shouldAbort && retainLinkAfterConfirmedAbort
        return (exhausted, shouldAbort, reconnectAfterAbort || (exhausted && !retainLink))
    }

    static func bareHistoryEndIdentity(
        end: [UInt8], transport: HistoryBurstFrameAccounting.Evidence,
        hadUndecodable: Bool, hadCorrupt: Bool
    ) -> Data? {
        guard transport.isBareEnd, !hadUndecodable, !hadCorrupt,
              let count = HistoryBurstReceipt.frameCount(in: Data(end)), count > 0 else { return nil }
        // Used for retry disposition only. Clock and packet sequence vary
        // independently of the declared count and opaque END token.
        return Data(end[9..<21])
    }

    static func isSequenceRecoveryMarkerRetry(
        priorToken: [UInt8]?, token: [UInt8], declaredExpectedFrames: UInt32,
        transport: HistoryBurstFrameAccounting.Evidence,
        hadUndecodable: Bool, hadCorruptBytes: Bool
    ) -> Bool {
        guard let priorToken, priorToken == token, declaredExpectedFrames > 0 else { return false }
        return transport.isBareEnd && !hadUndecodable && !hadCorruptBytes
    }

    /// Retire the old transfer before authorizing another request on this link.
    /// Keep capturing late bytes while abort is outstanding, with trim ACKs blocked.
    private func recoverHistoryTransfer(reason: String, requiresAbort: Bool = true,
                                        reconnectAfterAbort: Bool = false,
                                        retainLinkAfterConfirmedAbort: Bool = false) {
        guard historyAbortReason == nil, let peripheral else { return }
        removeQueuedHistoryCommands()
        historyPersistenceStalled = true
        if reconnectAfterAbort {
            historySilentOffloadFailures = min(1_000, historySilentOffloadFailures + 1)
        }
        BLEDiagnosticLog.shared.log("history recovery gen=\(historySyncGeneration) attempt=\(historyRepairAttempts) silentFailures=\(historySilentOffloadFailures) rangePages=\(historyRangePages.map(String.init) ?? "unknown") dataBytes=\(transferBytes) records=\(historicalRecordFrames) reason=\(reason)")
        let disposition = Self.historyRecoveryDisposition(
            attempts: historyRepairAttempts, requiresAbort: requiresAbort,
            hasRequest: historyRequestExchange != nil, reconnectAfterAbort: reconnectAfterAbort,
            retainLinkAfterConfirmedAbort: retainLinkAfterConfirmedAbort
        )
        var finalReason = reason
        if disposition.exhausted {
            historySequenceRetryParked = retainLinkAfterConfirmedAbort && !disposition.reconnect
            let cooldown = HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: historySilentOffloadFailures)
            historyRepairCooldownUntil = Date().addingTimeInterval(cooldown)
            finalReason = historySilentOffloadFailures >= 3
                ? "\(reason); \(historySilentOffloadFailures) history attempts without confirmed sensor-history progress; automatic retry cooldown \(Int(cooldown))s"
                : reason
            BLEDiagnosticLog.shared.log("history repair budget exhausted silentFailures=\(historySilentOffloadFailures) cooldown=\(Int(cooldown))s; abortRequired=\(disposition.shouldAbort) reconnectAfterAbort=\(disposition.reconnect)")
        } else {
            historyRepairAttempts += 1
        }
        if var pending = pendingOffBodyBacklogAbort, pending.identity == currentForegroundReceiptIdentity {
            pending.appliedBudget = offBodyBacklogRepairBudget
            pendingOffBodyBacklogAbort = pending
        }
        // Exhausting the retry budget prevents another immediate request; it
        // must not skip cleanup of the already dispatched firmware transfer.
        // Use the same bounded, non-trimming abort exchange as an ordinary repair.
        guard disposition.shouldAbort else {
            finishDrain(reason: finalReason, restoreConnectedState: false)
            central.cancelPeripheralConnection(peripheral)
            return
        }

        historyAbortReason = finalReason
        historyAbortRequiresFreshLink = disposition.reconnect
        let generation = historySyncGeneration
        let connection = connectionGeneration
        let timeout = DispatchWorkItem { [weak self, weak peripheral] in
            guard let self, let peripheral, self.historySyncGeneration == generation,
                  self.connectionGeneration == connection, self.historyAbortReason != nil else { return }
            self.finishDrain(reason: "history abort response timed out", restoreConnectedState: false)
            self.central.cancelPeripheralConnection(peripheral)
        }
        historyAbortDeadline = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
        enqueue(BandCommand.abortHistoricalTransmits.rawValue, priority: .criticalAck) { [weak self] in
            guard let self, self.historySyncGeneration == generation,
                  self.connectionGeneration == connection else { return }
            self.historyAbortExchange?.noteWrite()
            self.finishHistoryAbortIfConfirmed()
        }
    }

    private func removeQueuedHistoryCommands() {
        let firstUnsent = commandInFlight ? 1 : 0
        guard firstUnsent < commandQueue.count else { return }
        let historyOpcodes = [BandCommand.getDataRange.rawValue, BandCommand.sendHistoricalData.rawValue,
                              BandCommand.historicalDataResult.rawValue]
        let retained = commandQueue[firstUnsent...].filter { !historyOpcodes.contains($0.opcode) }
        commandQueue.replaceSubrange(firstUnsent..., with: retained)
    }

    private func finishHistoryAbortIfConfirmed() {
        guard let reason = historyAbortReason, historyAbortExchange?.isConfirmed == true else { return }
        historyAbortDeadline?.cancel()
        historyAbortDeadline = nil
        let requiresFreshLink = historyAbortRequiresFreshLink
        let deferredOffBody = pendingOffBodyBacklogAbort
        pendingOffBodyBacklogAbort = nil
        historyAbortReason = nil
        historyAbortRequiresFreshLink = false
        historyAbortExchange = nil
        reassemblers[BandUUID.data] = nil
        // Only the existing correlated abort may park this episode. Recheck
        // same scope, accepted current contact and unchanged auxiliary proof;
        // any new uncertainty takes the original failure/reconnect route.
        if let deferredOffBody, deferredOffBody.identity == currentForegroundReceiptIdentity,
           // The original qualified OFF belongs to this completed request.
           // A later unqualified contact update must not shorten its pause.
           offBodyBacklogEvidenceStillClean,
           deferredOffBody.appliedBudget == offBodyBacklogRepairBudget,
           historySyncError == deferredOffBody.priorError,
           historySequenceRecoveryToken == nil, previousBareHistoryEnd == nil,
           historyRangePages == deferredOffBody.incident.reportedPages,
           historyOffloadDataEvidence == deferredOffBody.incident.dataRouteEvidence,
           confirmedScopedFrameCount == deferredOffBody.incident.confirmedScopedFrameCount,
           historyRejectedDataCallbacks == deferredOffBody.incident.rejectedDataCallbacks,
           let lease = OffBodyBacklogRetryLease(identity: deferredOffBody.identity,
               nowUptime: ProcessInfo.processInfo.systemUptime, silentFailures: historySilentOffloadFailures,
               wakeAuthority: deferredOffBody.wakeAuthority) {
            // These generic counter mutations belonged solely to this abort.
            // Its admission required neither an existing cooldown nor a
            // sequence park. Retain all pre-existing retry evidence/budget.
            historyRepairAttempts = deferredOffBody.priorAttempts
            historySilentOffloadFailures = deferredOffBody.priorSilentFailures
            historyRepairCooldownUntil = nil
            historySequenceRetryParked = false
            offBodyBacklogRetryLease = lease
            BLEDiagnosticLog.shared.log("history off-body backlog retry deferred; sensor history remains unverified")
            finishDrain(reason: OffBodyBacklogRetryLease.failureReason)
            scheduleOffBodyBacklogProbe()
            return
        }
        if requiresFreshLink, let peripheral {
            // A firmware ACK is not proof that its notification producer works.
            // Retire the GATT session before retrying; the repair budget/cooldown
            // survives resetLink. HELLO and CCCD discovery run on the saved band.
            BLEDiagnosticLog.shared.log("history silent offload: confirmed non-trimming abort; reconnect before next request")
            finishDrain(reason: reason, restoreConnectedState: false)
            central.cancelPeripheralConnection(peripheral)
            return
        }
        let connection = connectionGeneration
        let generation = historySyncGeneration
        let cooldown = historyRepairCooldownUntil.map { max(0, $0.timeIntervalSinceNow) }
        if let cooldown, cooldown > 0 {
            BLEDiagnosticLog.shared.log("history validation: confirmed non-trimming abort; keeping authenticated link during cooldown")
        }
        if !historySequenceRetryParked {
            scheduleHistoryRestart(connection: connection, generation: generation, delay: cooldown)
        }
        finishDrain(reason: reason)
    }

    private func scheduleHistoryRestart(
        connection: UInt64, generation: Int, waitsRemaining: Int = 12, delay: TimeInterval? = nil
    ) {
        let retry = DispatchWorkItem { [weak self] in
            guard let self, self.connectionGeneration == connection,
                  self.historySyncGeneration == generation else { return }
            self.historyRestartWork = nil
            guard self.isConnected, self.status.isReady else { return }
            if self.isSavingHistory {
                if waitsRemaining > 0 {
                    self.scheduleHistoryRestart(connection: connection, generation: generation, waitsRemaining: waitsRemaining - 1)
                }
                return
            }
            self.startDraining(continuing: true)
        }
        historyRestartWork = retry
        let interval = delay ?? Double(max(1, historyRepairAttempts))
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: retry)
    }

    private func completeHistoryAcknowledgementIfReady() {
        guard historyAckTransferGeneration == historySyncGeneration,
              historyAckExchange?.isConfirmed == true,
              commandQueue.first?.opcode == BandCommand.historicalDataResult.rawValue else { return }
        let committed = commandQueue.first?.onWrite
        historyAckExchange = nil
        historyAckTransferGeneration = nil
        completeCommandSent()
        committed?()
    }

    private func noteHistoryCommandResponse(_ response: BandCommandResult) {
        // PENDING is provisional, not rejection and not firmware confirmation.
        guard !response.isPending else { return }
        if response.commandOpcode == BandCommand.historicalDataResult.rawValue,
           historyAckTransferGeneration == historySyncGeneration,
           historyAckExchange?.receive(sequence: response.originSequence, success: response.isSuccess) == true {
            if response.isSuccess {
                completeHistoryAcknowledgementIfReady()
            } else if let peripheral {
                historyPersistenceStalled = true
                historySyncError = "The band rejected the history acknowledgement. Saved records are available for replay."
                central.cancelPeripheralConnection(peripheral)
            }
        } else if response.commandOpcode == BandCommand.sendHistoricalData.rawValue,
           historyAbortReason == nil,
           historyRequestExchange?.receive(sequence: response.originSequence, success: response.isSuccess) == true {
            if response.isSuccess {
                historyRequestAcceptedAt = Date()
                finishCompletedDrainIfReady()
            } else {
                recoverHistoryTransfer(reason: "firmware rejected history request")
            }
        } else if response.commandOpcode == BandCommand.abortHistoricalTransmits.rawValue,
                  historyAbortReason != nil,
                  historyAbortExchange?.receive(sequence: response.originSequence, success: response.isSuccess) == true {
            if response.isSuccess {
                finishHistoryAbortIfConfirmed()
            } else if let peripheral {
                finishDrain(reason: "firmware rejected history abort", restoreConnectedState: false)
                central.cancelPeripheralConnection(peripheral)
            }
        }
    }

    private func resubscribeNotifyCharacteristics() {
        guard let peripheral else { return }
        if !hrBondConfirmed && (!handshakeStarted || helloBondProbe) {
            // Initial registration is owned by the serialized planner, not
            // a second concurrent batch of CCCD writes. A completed bond
            // probe resumes the planner below in didWriteValueFor.
            advanceInitialNotificationRegistration()
        } else {
            for characteristic in notifyCharacteristics where !characteristic.isNotifying {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
        if let hrCharacteristic, !hrCharacteristic.isNotifying {
            peripheral.setNotifyValue(true, for: hrCharacteristic)
        }
    }

    /// Re-arm both parts of the live path: the standard GATT subscription and
    /// the band's generic HR output mode. Do not flood the command queue on each
    /// watchdog tick, and never interfere with a pending CLIENT_HELLO.
    private func ensureHeartRateStream() {
        guard let peripheral, peripheral.state == .connected else { return }
        if let hrCharacteristic, !hrCharacteristic.isNotifying, !hrResubscribePending {
            peripheral.setNotifyValue(true, for: hrCharacteristic)
        }
        guard hrBondConfirmed, commandCharacteristic != nil,
              isBroadcastingHR, !hrProfileEnabled, !hrEnableQueued else { return }
        hrEnableQueued = true
        enqueue(BandCommand.setGenericHRProfile.rawValue, body: [0x01])
    }

    private func startHRWatchdog() {
        liveHRWatchdog?.invalidate()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, self.isConnected, self.firmwareBLELease == nil else { return }
            self.resumeDeferredHistoryStartupControls()
            self.syncWakeAlarm(automatic: true)
            let now = Date()
            self.publishBattery(at: now)
            self.publishNativeRoutes(at: now, force: true)
            let streamPlan = self.currentSensorStreamPlan(now: now)
            _ = self.refreshPowerBudgetPolicy(now: now)
            let liveConsumerActive = streamPlan.enableRealtimeHRStream || self.isLiveSession || self.isBroadcastingHR
            let linkBusy = self.drainStartedAt != nil || self.isSavingHistory
                || self.isAnalyzingHistory || self.commandInFlight
            if self.hrBondConfirmed, !linkBusy, !self.pickerMode,
               self.historyForegroundActive, streamPlan.enableRealtimeHRStream,
               ReconnectBackoffPolicy.permitsSignalRead(now: now, lastRequest: self.lastRSSIRequestAt) {
                self.lastRSSIRequestAt = now
                self.peripheral?.readRSSI()
            }
            _ = self.evaluateRRStreamHealth(now: now, generation: self.connectionGeneration)
            if let last = self.lastLiveHRAt, now.timeIntervalSince(last) < 10 { return }
            // Never present an old sample as today's live pulse.
            self.liveHeartRate = nil
            // Off-body/charging silence or background idle without a consumer lease is expected.
            guard liveConsumerActive, ReconnectBackoffPolicy.permitsStreamHealing(
                authenticated: self.hrBondConfirmed, explicitlyOffBody: self.explicitOffBody,
                charging: self.isCharging, linkBusy: linkBusy || self.pickerMode
                    || self.status == .authenticating) else { return }
            if self.wristState == .onWrist && self.wristOffDebounceTask == nil {
                self.wristState = .uncertain
                self.lastWristStateChangeAt = Date()
                BLEDiagnosticLog.shared.log("wristState -> uncertain; waiting debounce before confirming offWrist")
                self.wristOffDebounceTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(Self.wristOffDebounceInterval * 1_000_000_000))
                    guard let self, !Task.isCancelled else { return }
                    if self.liveHeartRate == nil && self.wristState == .uncertain {
                        self.applyWearingStateTransition(.unknown, source: "debounced after \(Self.wristOffDebounceInterval)s without valid HR")
                    }
                }
            }
            // Defer watchdog rearm writes as well as reconnects while
            // history or the pairing handshake owns the link. A rejected
            // vendor HR write could otherwise abort a healthy history drain.
            let historyInProgress = self.drainStartedAt != nil || self.isSavingHistory || self.isAnalyzingHistory
            let action = LiveHeartRateState.recovery(now: now, connectedAt: self.hrConnectedAt,
                receivedAt: self.lastLiveHRAt, lastAttempt: self.lastHRRecoveryAt,
                attempts: self.hrRecoveryAttempts, reconnects: self.staleHRReconnects,
                protectsHistoryLink: historyInProgress || self.status == .authenticating)
            if action == .reconnect, let peripheral = self.peripheral {
                self.staleHRReconnects += 1
                self.lastConnectionRepair = "Reconnecting after bounded live-stream recovery"
                self.lastMessage = "HR stream stayed silent after re-arming; reconnecting the strap."
                self.central.cancelPeripheralConnection(peripheral)
                return
            }
            if action == .unavailable {
                self.lastMessage = "Live HR unavailable after bounded recovery. Check wrist contact and reconnect."
                return
            }
            guard action == .rearm else { return }
            self.lastHRRecoveryAt = now
            self.hrRecoveryAttempts += 1
            self.lastConnectionRepair = "Re-arming live notifications (attempt \(self.hrRecoveryAttempts))"
            self.resubscribeNotifyCharacteristics()
            self.hrResubscribePending = false // A missing CCCD callback cannot lock recovery forever.

            if let hr = self.hrCharacteristic {
                // The CCCD can remain enabled even when 0x2A37 stops sending.
                // Re-enable through the notification-state callback.
                if hr.isNotifying && !self.hrResubscribePending {
                    self.hrResubscribePending = true
                    self.peripheral?.setNotifyValue(false, for: hr)
                } else if !hr.isNotifying && !self.hrResubscribePending {
                    self.peripheral?.setNotifyValue(true, for: hr)
                }
            } else if self.hrDiscoveryRequestedAt.map({
                now.timeIntervalSince($0) >= 20
            }) ?? true {
                // Some firmware exposes 180D after output mode is enabled.
                self.hrDiscoveryRequestedAt = now
                self.peripheral?.discoverServices([BandUUID.heartRateService])
            }
            // An ATT write ack is not evidence of ongoing notifications.
            self.hrProfileEnabled = false
            self.ensureHeartRateStream()
            // WHOOP Gen5's vendor Type-40 stream is controlled independently
            // of the standard 2A37 CCCD. Re-arm both paths on silence.
            if self.commandCharacteristic != nil, self.hrBondConfirmed {
                self.enqueue(BandCommand.realtimeHROn.rawValue, body: [0x01])
            }
            self.lastMessage = "No fresh HR packets · recovery attempt \(self.hrRecoveryAttempts). Check live packet count."
        }
        liveHRWatchdog = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Request the strap to stop streaming historical bursts cleanly using verified
    /// `ABORT_HISTORICAL_TRANSMITS` (0x14) when terminating an active drain early.
    private func sendHistoricalAbortIfConnected() {
        guard drainStartedAt != nil,
              hrBondConfirmed,
              let peripheral,
              peripheral.state == .connected,
              commandCharacteristic != nil else { return }
        enqueue(BandCommand.abortHistoricalTransmits.rawValue, priority: .criticalAck)
    }

    private func enqueue(_ opcode: UInt8, body: [UInt8] = [], response: Bool = true,
                         priority: BandCommandPriority? = nil, onWrite: (() -> Void)? = nil) {
        let resolvedPriority = priority ?? BandCommandPriority.default(for: opcode)
        enqueuePendingCommand(PendingCommand(
            opcode: opcode,
            body: body,
            expectResponse: response,
            priority: resolvedPriority,
            generation: connectionGeneration,
            onWrite: onWrite
        ))
    }

    private func enqueuePendingCommand(_ command: PendingCommand) {
        guard firmwareBLELease == nil else {
            command.onFailure?("Firmware transport owns the link.")
            return
        }
        commandEmissionLogForTesting.append((opcode: command.opcode, body: command.body, generation: command.generation))
        if commandEmissionLogForTesting.count > 128 {
            commandEmissionLogForTesting.removeFirst(commandEmissionLogForTesting.count - 128)
        }
        let index = BandCommandQueueScheduler.insertionIndex(
            in: commandQueue,
            inFlight: commandInFlight,
            priority: command.priority,
            consecutiveHighDispatches: consecutiveHighPriorityDispatches,
            priorityOf: \.priority
        )
        commandQueue.insert(command, at: index)
        pump()
    }

    private func pump() {
        guard firmwareBLELease == nil, !commandInFlight else { return }
        while let head = commandQueue.first, head.generation != connectionGeneration {
            commandQueue.removeFirst()
            staleCallbackRejections = generationGate.staleCallbackRejections + 1
            generationGate.rejectStalePeripheral()
            head.onFailure?("Command belonged to an expired connection generation.")
        }
        guard let next = commandQueue.first, let peripheral, peripheral.state == .connected,
              let characteristic = commandCharacteristic else { return }
        if next.priority <= .normal {
            consecutiveHighPriorityDispatches = 0
        } else {
            consecutiveHighPriorityDispatches += 1
        }
        commandInFlight = true
        let writeID = UUID()
        let writeGeneration = connectionGeneration
        currentWriteID = writeID
        let inner: [UInt8] = [BandPacket.command, commandSeq, next.opcode] + next.body
        if next.opcode == BandCommand.startRawData.rawValue {
            rawIMUStartLastSentSeq = commandSeq
        }
        if next.opcode == BandCommand.stopRawData.rawValue ||
            (next.opcode == BandCommand.setIMUStream.rawValue && next.body == [0x01, 0x00]) {
            rawIMUStopLastSentSeq = commandSeq
        }
        if next.opcode == BandHaptics.alarmOpcode || next.opcode == BandHaptics.disableOpcode {
            alarmCommandExchange = HistoryCommandExchange(sequence: commandSeq)
        }
        if next.opcode == BandCommand.setIMUStream.rawValue, next.body.count == 2, next.body[0] == 0x01 {
            workoutIMULastSent = (commandSeq, next.body[1] == 0x01)
        }
        if next.opcode == BandCommand.clientHello.rawValue {
            helloExchange = BandHelloExchange(sequence: commandSeq)
        }
        if drainStartedAt != nil, next.opcode == BandCommand.sendHistoricalData.rawValue {
            historyRequestExchange = HistoryCommandExchange(sequence: commandSeq)
            historyRequestDispatchedAt = Date()
            historySawDataAfterDispatch = false
        }
        if drainStartedAt != nil, next.opcode == BandCommand.getDataRange.rawValue {
            historyZeroRangeReceipt = nil
            historyRangePages = nil
            historyRangeUsedRecords = nil
            historyRangePreflight?.noteDispatch(sequence: commandSeq)
        }
        if let id = next.contactClockReanchorID {
            noteContactClockReanchorDispatch(id: id, sequence: commandSeq)
        }
        if next.contactClockReanchorID == nil, clockPreflightPendingHistoryStart,
           clockPreflightConnectionGeneration == connectionGeneration,
           next.opcode == clockPreflightOpcode {
            clockPreflightExchange = HistoryCommandExchange(sequence: commandSeq)
        }
        if historyAbortReason != nil, next.opcode == BandCommand.abortHistoricalTransmits.rawValue {
            historyAbortExchange = HistoryCommandExchange(sequence: commandSeq)
        }
        if next.opcode == BandCommand.historicalDataResult.rawValue {
            historyAckExchange = HistoryCommandExchange(sequence: commandSeq)
            historyAckTransferGeneration = historySyncGeneration
        }
        commandSeq &+= 1
        let frame = Gen5Frame.build(inner)
        if next.expectResponse {
            let isHistoryAck = next.opcode == BandCommand.historicalDataResult.rawValue
            let timeout = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard self.generationGate.accept(callbackGeneration: writeGeneration),
                      self.currentWriteID == writeID, self.commandInFlight,
                      let peripheral = self.peripheral else {
                    self.staleCallbackRejections = self.generationGate.staleCallbackRejections
                    return
                }
                self.commandWriteTimedOut = true
                if next.opcode == BandCommand.clientHello.rawValue {
                    self.noteHandshakeFailure()
                    self.handshakeDeadline?.cancel()
                    self.lastDisconnectionReason = .helloTimedOut(statusCode: self.helloExchange?.lastNonSuccessResult)
                } else if isHistoryAck {
                    // An expired write still owns any late CoreBluetooth callback.
                    // Reconnect and replay the durable chunk on a fresh ATT session.
                    self.lastDisconnectionReason = .historyAckExhausted
                    self.historyPersistenceStalled = true
                    self.hasIncompleteHistory = true
                    UserDefaults.standard.set(true, forKey: Keys.incompleteHistory)
                    let phase = self.historyAckExchange?.written == true ? "firmware confirmation" : "ATT write"
                    BLEDiagnosticLog.shared.log("history ACK \(phase) timed out; resetting connection cleanly")
                    self.liveHeartRate = nil
                    let message = "History confirmation timed out; saved data is safe. Reconnecting to verify sync."
                    self.lastMessage = message
                    self.historySyncError = message
                    self.central.cancelPeripheralConnection(peripheral)
                    return
                } else {
                    self.lastDisconnectionReason = .commandWriteTimedOut(opcode: next.opcode)
                }
                self.liveHeartRate = nil
                let message = "WHOOP command write timed out. Reconnecting; saved history is safe."
                self.lastMessage = message
                self.historySyncError = message
                // Do not advance a timed-out ATT queue: a late write callback
                // could otherwise acknowledge the wrong subsequent command.
                self.central.cancelPeripheralConnection(peripheral)
            }
            commandDeadline?.cancel()
            commandDeadline = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + (next.opcode == BandCommand.clientHello.rawValue ? 30 : 10), execute: timeout)
            peripheral.writeValue(Data(frame), for: characteristic, type: .withResponse)
        } else {
            peripheral.writeValue(Data(frame), for: characteristic, type: .withoutResponse)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.commandSpacing) { [weak self] in
                guard let self else { return }
                guard self.generationGate.accept(callbackGeneration: writeGeneration),
                      self.currentWriteID == writeID else {
                    self.staleCallbackRejections = self.generationGate.staleCallbackRejections
                    return
                }
                self.completeCommandSent()
            }
        }
    }

    private func completeCommandSent() {
        commandDeadline?.cancel()
        commandDeadline = nil
        currentWriteID = nil
        guard !commandQueue.isEmpty else {
            commandInFlight = false
            return
        }
        commandQueue.removeFirst()
        commandInFlight = false
        let generation = linkGeneration
        let connGen = connectionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.commandSpacing) { [weak self] in
            guard let self else { return }
            guard self.generationGate.accept(callbackGeneration: connGen),
                  self.linkGeneration == generation else {
                self.staleCallbackRejections = self.generationGate.staleCallbackRejections
                return
            }
            self.pump()
            self.startPendingContactClockReanchorIfReady()
        }
    }

    private func isPairingInformationLost(_ error: Error) -> Bool {
        let message = (error as NSError).localizedDescription.lowercased()
        return message.contains("removed pairing information")
            || message.contains("peer removed pairing")
    }

    static func isTransientRegistrationAuthentication(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == CBATTErrorDomain &&
            (ns.code == CBATTError.insufficientAuthentication.rawValue ||
             ns.code == CBATTError.insufficientEncryption.rawValue)
    }

    private func isAuthenticationError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == CBATTErrorDomain {
            return ns.code == CBATTError.insufficientAuthentication.rawValue
                || ns.code == CBATTError.insufficientEncryption.rawValue
        }
        // CBError has no stable encryption constant across SDKs; the message is
        // the dependable signal for a dropped bond.
        let text = ns.localizedDescription.lowercased()
        return text.contains("encrypt") || text.contains("authenticat") || text.contains("pair")
    }

    // MARK: - Drain lifecycle

    private func startCaptureFile(warmScope: WarmEmptyDrainScope? = nil) {
        historySyncGeneration += 1
        warmEmptyDrainScope = warmScope.flatMap { $0.matches(currentForegroundReceiptIdentity) ? $0 : nil }
        warmPriorEmptyDrainFrontier = nil
        warmEmptyDrainRecheck = nil
        acknowledgedNewZeroCheckpoint = false
        historyZeroRangeReceipt = nil
        historyCompletionFlushPending = false
        historyCompletionCaptureDurable = false
        historyRequestQueuedAt = nil
        historyRequestWrittenAt = nil
        // Clear any pending historicalDataResult ACKs from previous drain generation.
        // Retain the in-flight slot until its ATT callback settles.
        removeQueuedHistoryCommands()
        historyRequestAcceptedAt = nil
        historyRequestExchange = nil
        historyRequestDispatchedAt = nil
        historyRangePreflight = nil
        historyRangePages = nil
        historyRangeUsedRecords = nil
        // Reset per-pass dedup/integrity state while preserving boot epoch across passes
        // so firmware recordIndex resets or rollovers never drop valid new history.
        recordDedupTracker.beginNewPass(deviceIdentifier: preferredBandID, preserveEpoch: true)
        offloadStepDiagnostics = OffloadStepDiagnostics()
        durablePrefixTracker.reset()
        // A new independently validated pass must not inherit stale token/ACK state.
        transferIntegrityTracker.reset()
        historyBurstAccounting = HistoryBurstFrameAccounting()
        historyBurstValidationToken = nil
        historyRecoveredMarker = false
        historyRecoveredMarkerSequenceCount = 0
        historicalRecordFrames = 0
        burstUniqueValidatedCount = 0
        burstCorruptBytes = false
        lastBurstUndecodableCount = 0
        corruptFrameCount = 0
        unknownRecordCount = 0
        capturedSamples = HistoryDrainBuffer()
        drainCoverage = HistoryCoverage.Accumulator()
        drainDiagnosticSamples = []
        drainDiagnosticsTruncated = false
        pendingHistoryFlushes = 0
        historyPersistenceStalled = false
        lastChunkCount = 0
        newestInsertedThisPass = nil
        lastCheckpointCount = 0
        durableChunkPrefix = 0
        transferBytes = 0
        historyBytesAfterAcceptance = 0
        historyRejectedDataCallbacks = 0
        historyOffloadDataEvidence = HistoryOffloadDataEvidence()
        confirmedScopedFrameCount = 0
        transferStartedAt = Date()
        transferResourcesAtStart = HistoryProcessResources.read()
        performanceMetrics.peakSampledProcessBytes = transferResourcesAtStart?.footprintBytes ?? 0
        performanceMetrics.historyProcessCPUSeconds = nil
        performanceMetrics.firstHistoryRecordLatencySeconds = nil
        performanceMetrics.historyAckLatencySeconds = nil
        performanceMetrics.peakHistoryBufferRecords = 0
        performanceMetrics.sqliteTransactionDurationSeconds = 0
        historyTransferBytesPerSecond = 0
        historyDurableRecords = 0
        missingPacketCount = 0
        sequenceGapCount = 0
        packetGapCount = 0
        richerRetransmissionCount = 0
        incompleteHistoryReason = nil
        performanceMetrics.receivedRecords = 0
        performanceMetrics.durableRecords = 0
        performanceMetrics.missingPacketCount = 0
        performanceMetrics.recoveredPacketCount = 0
        performanceMetrics.sequenceGapCount = 0
        performanceMetrics.duplicatePacketCount = 0
        performanceMetrics.richerRetransmissionCount = 0
        performanceMetrics.historyThroughputBytesPerSecond = 0
        performanceMetrics.historyThroughputRecordsPerSecond = 0
        lastCheckpointAt = Date()
        drainFrames = 0
        drainAcks = 0
        drainStats = DrainStats()
        historyRRRecords = 0
        historyRRDeclared = 0
        historyRRAccepted = 0
        historyRRRejected = 0
        historyUndecodableFrames = 0
        historyVersionCounts = [:]
        pendingHistoryRRRecords = 0
        pendingHistoryRRDeclared = 0
        pendingHistoryRRAccepted = 0
        pendingHistoryRRRejected = 0
        pendingHistoryUndecodableFrames = 0
        pendingHistoryVersionCounts = [:]
        pendingNativeDeepTelemetry = NativeDeepTelemetry()
        pendingIMUClassifierEvidence = NativeIMUClassifierEvidence()
        passiveLiveWireCapture.close()
        if let previousWriter = captureWriter {
            let previousSource = activeCaptureSource
            previousWriter.close { [weak self] url, size, modified in
                guard let self, let previousSource else { return }
                self.archiveWriter.checkpointCaptureFileMetadata(
                    url: url,
                    source: previousSource,
                    fileSize: size,
                    modifiedUnix: modified,
                    status: "pending"
                )
            }
        }
        captureWriter = CaptureWriter(directory: customCaptureDirectory, format: .compact)
        activeCaptureSource = activeRevisionDeviceID
        activeStepEvidenceSource = authenticatedContactScope?.peer.uuidString
        historyDecoder = HistoryNotificationDecoder()
        lastCapturePath = captureWriter?.url.path
        if let path = lastCapturePath {
            UserDefaults.standard.set(path, forKey: Keys.capturePath)
            if let source = activeCaptureSource {
                let filename = URL(fileURLWithPath: path).lastPathComponent
                CaptureSourceRegistry.register(
                    filename: filename,
                    source: source
                )
                archiveWriter.registerCaptureSource(
                    filename: filename,
                    source: source
                )
            }
        }
    }

    private func tickDrain(forceCheckpoint: Bool = false) {
        guard let started = drainStartedAt else { return }
        let now = Date()
        sampleHistoryProcessFootprint()
        let idle = now.timeIntervalSince(lastFrameAt ?? started)
        let elapsed = now.timeIntervalSince(started)
        guard historyAbortReason == nil else { return }
        #if canImport(UIKit)
        if BackgroundHistoryBudgetPolicy.shouldAbortActiveDrain(
            isForeground: historyForegroundActive,
            hasActiveBGProcessingTask: hasActiveBackgroundSyncBudget,
            backgroundTimeRemaining: UIApplication.shared.backgroundTimeRemaining
        ) {
            // Retire the firmware transfer through the existing correlated,
            // non-trimming recovery; keep raw capture until abort settles.
            recoverHistoryTransfer(reason: "background execution budget low")
            return
        }
        #endif
        enqueueInitialHistoryRequestIfReady(now: now)
        resumeDeferredHistoryStartupControls()
        if captureWriter?.acceptsWrites != true {
            recoverHistoryTransfer(reason: "raw capture storage unavailable or overloaded")
            return
        }
        drainStats = DrainStats(
            frames: drainFrames, samples: capturedSamples.count, acks: drainAcks
        )
        historyDurableRecords = durableChunkPrefix
        if let began = transferStartedAt {
            historyTransferBytesPerSecond = Double(transferBytes) / max(1, now.timeIntervalSince(began))
        }
        if let strapNewest = strapReportedNewestUnix {
            let frontier = newestInsertedThisPass ?? continuationFrontier ?? retainedHistoricalSamples.last?.unix
            let stuck = stuckDetector.observe(strapNewestTs: strapNewest, ourFrontierTs: frontier, now: now.timeIntervalSince1970)
            if stuck && !isStrapStuck {
                isStrapStuck = true
                BLEDiagnosticLog.shared.log("stuckStrapDetector triggered: strapNewest=\(strapNewest) frontier=\(frontier ?? 0)")
            } else if !stuck && isStrapStuck {
                isStrapStuck = false
            }
        }
        // Throttle high-frequency drain diagnostic counters to 1 Hz to prevent
        // flooding SwiftUI with hundreds of objectWillChange notifications per second.
        if historyRRRecords != pendingHistoryRRRecords || historyUndecodableFrames != pendingHistoryUndecodableFrames {
            historyRRRecords = pendingHistoryRRRecords
            historyRRDeclared = pendingHistoryRRDeclared
            historyRRAccepted = pendingHistoryRRAccepted
            historyRRRejected = pendingHistoryRRRejected
            historyUndecodableFrames = pendingHistoryUndecodableFrames
            historyVersionCounts = pendingHistoryVersionCounts
        }
        if nativeDeepTelemetry != pendingNativeDeepTelemetry {
            nativeDeepTelemetry = pendingNativeDeepTelemetry
        }
        // A band can keep sending metadata without completing its offload.
        // Analyze durable checkpoints while it is still connected; reopening
        // the app must not be required to discover the night's saved records.
        // Do not enqueue a full 72-hour reload ahead of an ACK transaction.
        // Normal sealed chunks are already durable. Only an unsealed tail
        // needs a periodic checkpoint; explicit foreground requests may reload.
        let checkpointPrefix = max(lastCheckpointCount, durableChunkPrefix)
        if pendingHistoryFlushes == 0,
           (capturedSamples.count > checkpointPrefix || (forceCheckpoint && capturedSamples.count > lastCheckpointCount)),
           (forceCheckpoint || now.timeIntervalSince(lastCheckpointAt) >= 60),
           !isAnalyzingHistory, !isSavingHistory {
            let incoming = capturedSamples.suffix(from: checkpointPrefix)
            lastCheckpointCount = capturedSamples.count
            lastCheckpointAt = now
            mergeHistoricalArchive(incoming, historyGeneration: historySyncGeneration,
                stepEvidenceSource: activeStepEvidenceSource) { _ in }
        }
        if historyDecoder?.hasPendingNotifications == true { return }
        if historicalRecordFrames == 0, let timeout = HistorySyncPolicy.initialDrainTimeout(
            now: now, startedAt: started, queuedAt: historyRequestQueuedAt,
            writtenAt: historyRequestWrittenAt, firstFrameSeconds: Self.drainEmptySeconds,
            acceptedAt: historyRequestAcceptedAt, rangePreflight: historyRangePreflight
        ) {
            switch timeout {
            case .notificationReadiness:
                recordHistoryOffloadIncident(.notificationReadiness)
                recoverHistoryTransfer(reason: "history notifications not ready", requiresAbort: false)
            case .rangeWrite:
                recordHistoryOffloadIncident(.rangeWrite)
                recoverHistoryTransfer(reason: "history range query write not confirmed", requiresAbort: false)
            case .commandWrite:
                recordHistoryOffloadIncident(.commandWrite)
                recoverHistoryTransfer(reason: "history request write not confirmed")
            case .firmwareResponse:
                recordHistoryOffloadIncident(.firmwareResponse)
                recoverHistoryTransfer(reason: "history request has no firmware response",
                                       reconnectAfterAbort: timeout.reconnectAfterConfirmedAbort)
            case .firstFrame:
                recordHistoryOffloadIncident(.firstFrame)
                recoverHistoryTransfer(reason: "firmware accepted request but no history records arrived",
                                       reconnectAfterAbort: timeout.reconnectAfterConfirmedAbort)
            }
        } else if historicalRecordFrames > 0 && pendingHistoryFlushes == 0 && idle >= Self.drainIdleSeconds {
            if historyPersistenceStalled || historyBurstAccounting.hasUnsealedEvidence ||
                transferIntegrityTracker.hasUnacknowledgedTokens || drainAcks == 0 {
                recoverHistoryTransfer(reason: "history stopped before a durable burst completed")
            } else {
                finishDrain(reason: "idle timeout after \(Int(idle))s")
            }
        } else if elapsed >= Self.drainMaxSeconds {
            recoverHistoryTransfer(reason: "maximum sync duration")
        }
    }

    private func finishCompletedDrainIfReady() {
        guard historyAbortReason == nil, historyCompletionReceived, pendingHistoryFlushes == 0,
              !historyCompletionFlushPending, !decodingHistoryBatch,
              historyDecoder?.hasPendingNotifications != true,
              peripheral == nil || historyRequestExchange?.isConfirmed == true else { return }
        if let decoder = historyDecoder, decoder.hasTrailingBufferBytes, let writer = captureWriter {
            let generation = historySyncGeneration
            let link = connectionGeneration
            let charID = BandUUID.data.uuidString.lowercased()
            decoder.flushTruncated { [weak self, weak decoder, weak writer] result in
                guard let self, let decoder, let writer, self.historyDecoder === decoder,
                      self.captureWriter === writer, self.historySyncGeneration == generation,
                      self.connectionGeneration == link else { return }
                self.recordReassembly(result, channel: BandUUID.data, characteristicID: charID)
                self.decodingHistoryBatch = true
                for frame in result.frames {
                    guard self.historyDecoder === decoder else { break }
                    self.handleFrame(frame.bytes, uuid: BandUUID.data, captureNotificationTime: nil,
                                     rawNotificationTime: nil, decodedHistory: frame)
                }
                self.decodingHistoryBatch = false
                self.publishPipelineDiagnostics()
                self.finishCompletedDrainIfReady()
            }
            return
        }
        if peripheral != nil {
            if historyPersistenceStalled || transferIntegrityTracker.hasUnrecoverableMissing ||
                transferIntegrityTracker.hasUnacknowledgedTokens ||
                historyBurstAccounting.hasUnsealedEvidence || sequenceGapCount > 0 {
                recoverHistoryTransfer(reason: "completion arrived with incomplete or unacknowledged history")
                return
            }
            if let incident = HistorySyncPolicy.emptyCompletionIncident(
                historicalFrames: historyRecoveredMarker ? max(1, historicalRecordFrames) : historicalRecordFrames, reportedPages: historyRangePages,
                recoveringSilentOffload: historySilentOffloadFailures > 0
            ) {
                let receipt = recordHistoryOffloadIncident(incident)
                // Do not change the original recovery/abort exchange. A
                // separately scoped pause is eligible only after its confirm.
                if let receipt, let identity = currentForegroundReceiptIdentity,
                   historyRepairCooldownUntil == nil, !historySequenceRetryParked,
                   historySequenceRecoveryToken == nil, previousBareHistoryEnd == nil,
                   historySyncError == nil || historySyncError?.hasPrefix(
                       "History sync stopped (\(OffBodyBacklogRetryLease.failureReason)") == true,
                   OffBodyBacklogRetryLease.qualifies(incident: receipt, identity: identity,
                       rangeConfirmed: historyRangePreflight?.isConfirmed == true,
                       explicitlyOffBody: explicitOffBody && wristState == .offWrist,
                       otherwiseClean: !historyPersistenceStalled && offBodyBacklogEvidenceStillClean) {
                    pendingOffBodyBacklogAbort = .init(identity: identity, incident: receipt,
                        priorAttempts: historyRepairAttempts, priorSilentFailures: historySilentOffloadFailures,
                        priorError: historySyncError,
                        wakeAuthority: .init(floor: offBodyRetryClockObservation()))
                }
                let reason = incident == .backlogWithoutRecords
                    ? "completion arrived without sensor history after a reported backlog"
                    : "recovery completed without records or a confirmed history range"
                // Bytes from realtime/console/control traffic alone cannot
                // establish history coverage. They do establish a responsive
                // decoded route, allowing exactly one bounded retry after a
                // confirmed non-trimming abort, before the existing fresh-link fallback.
                let retrySameLink = receipt.map {
                    HistorySyncPolicy.shouldRetryResponsiveEmptyCompletion(
                        incident: $0, repairAttempts: historyRepairAttempts,
                        silentFailures: historySilentOffloadFailures)
                } ?? false
                if retrySameLink {
                    historySilentOffloadFailures = min(1_000, historySilentOffloadFailures + 1)
                    BLEDiagnosticLog.shared.log("history empty completion with responsive data route; trying one confirmed-abort same-link recovery")
                }
                recoverHistoryTransfer(reason: reason, reconnectAfterAbort: !retrySameLink)
                return
            }
        }
        guard !historyCompletionCaptureDurable, let writer = captureWriter else {
            finishDrain(reason: "explicit completion")
            return
        }
        // Even a verified empty pass must make its raw completion receipt durable.
        // Keep this drain open until the capture queue confirms its final flush.
        historyCompletionFlushPending = true
        let generation = historySyncGeneration
        let connection = connectionGeneration
        writer.flushToDisk { [weak self, weak writer] saved in
            guard let self, let writer, self.captureWriter === writer,
                  self.historySyncGeneration == generation, self.connectionGeneration == connection else { return }
            self.historyCompletionFlushPending = false
            if saved {
                self.historyCompletionCaptureDurable = true
                self.finishCompletedDrainIfReady()
            } else {
                self.historyPersistenceStalled = true
                self.recordHistoryOffloadIncident(.persistence)
                if self.peripheral == nil {
                    self.finishDrain(reason: "raw completion receipt could not be saved")
                } else {
                    self.recoverHistoryTransfer(reason: "raw completion receipt could not be saved")
                }
            }
        }
    }

    private func completeBackgroundSyncIfNeeded(_ completion: ((Bool) -> Bool)?, success: Bool) {
        let sizes = HistoryDatabase.databaseFileSizes(at: archiveWriter.databaseURL)
        performanceMetrics.databaseBytes = sizes.databaseBytes
        performanceMetrics.walBytes = sizes.walBytes
        // Ignore a captured completion that already lost its exact scheduler
        // lease, including expiry while a durable tail write was finishing.
        guard let completion, completion(success) else { return }
        if success {
            performanceMetrics.backgroundSyncSuccesses += 1
        }
        BLEDiagnosticLog.shared.log("bgSyncFinish success=\(success) \(performanceMetrics.summaryLogLine)")
        if backgroundSyncEnabled {
            let hasPendingWork = hasIncompleteHistory || hasUnsavedArchiveRecords || !pendingRevisionEntries.isEmpty
            let allowOpportunistic = hasPendingWork || refreshPowerBudgetPolicy().allowOpportunisticBackgroundMaintenance
            BackgroundSyncScheduler.shared.scheduleIfPermitted(
                isPaired: preferredBandID != nil && !explicitlyDisconnected && allowOpportunistic
            )
        }
    }

    private func sampleHistoryProcessFootprint(finishing: Bool = false) {
        guard let sample = HistoryProcessResources.read() else { return }
        if sample.footprintBytes > performanceMetrics.peakSampledProcessBytes {
            performanceMetrics.peakSampledProcessBytes = sample.footprintBytes
        }
        if finishing, let initial = transferResourcesAtStart {
            performanceMetrics.historyProcessCPUSeconds = max(0, sample.cpuSeconds - initial.cpuSeconds)
        }
    }

    private func closeHistoryCaptureForArchive() {
        let source = activeCaptureSource
        let generation = historySyncGeneration
        let offerBacklogCapture = backlogCaptureGeneration == generation
        let offerFailedCapture = historyFailureCaptureGeneration == generation
        historyFailureCaptureGeneration = nil
        captureWriter?.close { [weak self] url, size, modified in
            guard let self, let source else { return }
            if offerFailedCapture {
                let candidate = FailedHistoryCapture.selectAfterClose(
                    self.failedHistoryCapture, url: url, size: size, peerID: source,
                    generation: generation, preferredPeerID: self.preferredBandID,
                    pairing: self.pendingPairID != nil)
                if candidate != self.failedHistoryCapture { self.failedHistoryCapture = candidate }
            }
            if offerBacklogCapture, self.backlogCaptureGeneration == generation {
                self.backlogHistoryCapture = FailedHistoryCapture.selectAfterClose(
                    self.backlogHistoryCapture, url: url, size: size, peerID: source,
                    generation: generation, preferredPeerID: self.preferredBandID,
                    pairing: self.pendingPairID != nil)
            }
            self.archiveWriter.checkpointCaptureFileMetadata(
                url: url, source: source, fileSize: size, modifiedUnix: modified, status: "pending"
            )
        }
    }

    private func finishDrain(reason: String = "interrupted", restoreConnectedState: Bool = true) {
        guard drainStartedAt != nil else { return }
        pendingOffBodyBacklogAbort = nil
        let generation = historySyncGeneration
        let connection = connectionGeneration
        let clockRevision = historyClock.revision
        let completedCheckpointSequence = checkpointSequence
        let reportedRangePages = historyRangePages
        let reportedRangeUsedRecords = historyRangeUsedRecords
        let reportedStrapNewest = strapReportedNewestUnix
        let rangePreflightConfirmed = historyRangePreflight?.isConfirmed == true
        let completedRecordFrames = historicalRecordFrames
        let stepEvidenceSource = activeStepEvidenceSource
        let rawCompletionDurable = historyCompletionCaptureDurable
        let completedDeviceID = peripheral?.identifier.uuidString
        let preferredBandAtFinish = preferredBandID
        let emptyDrainDeviceID = completedDeviceID == preferredBandID && pendingPairID == nil
            ? completedDeviceID : nil
        let explicitZeroRange = WarmEmptyDrainScope.explicitZeroRange(confirmed: rangePreflightConfirmed,
            pages: reportedRangePages, usedRecords: reportedRangeUsedRecords)
        let zeroRangeReceipt = historyZeroRangeReceipt
        let rangeStillCurrent = emptyRangeObservationFence.accepts(zeroRangeReceipt,
            identity: currentForegroundReceiptIdentity)
        let emptyFrontierRecheck: HistoricalArchiveWriter.WarmEmptyDrainRecheck?
        if explicitZeroRange, rangeStillCurrent, let scope = warmEmptyDrainScope,
           scope.matches(currentForegroundReceiptIdentity),
           let recheck = warmEmptyDrainRecheck,
           recheck.prior.frontier.deviceID == emptyDrainDeviceID,
           recheck.localEmptyCheckpointSequence == completedCheckpointSequence {
            emptyFrontierRecheck = recheck
        } else {
            emptyFrontierRecheck = nil
        }
        let mayQueryFinalFrontier = (!explicitZeroRange || rangeStillCurrent) && WarmEmptyDrainScope.mayQueryFinalFrontier(
            acknowledgedNewZeroCheckpoint: acknowledgedNewZeroCheckpoint,
            hasWarmRecheck: emptyFrontierRecheck != nil)
        warmEmptyDrainScope = nil
        warmPriorEmptyDrainFrontier = nil
        warmEmptyDrainRecheck = nil
        acknowledgedNewZeroCheckpoint = false
        historyZeroRangeReceipt = nil
        let finishedAt = Date()
        sampleHistoryProcessFootprint(finishing: true)
        transferResourcesAtStart = nil
        let elapsedSeconds = max(0.001, finishedAt.timeIntervalSince(transferStartedAt ?? finishedAt))
        historyCompletionReceived = false
        historyCompletionFlushPending = false
        drainTimer?.invalidate()
        drainTimer = nil
        drainStartedAt = nil
        historyRequestQueuedAt = nil
        historyRequestWrittenAt = nil
        historyRequestAcceptedAt = nil
        historyRequestExchange = nil
        historyRequestDispatchedAt = nil
        historyRangePreflight = nil
        historyRangePages = nil
        historyRangeUsedRecords = nil
        if captureWriter?.acceptsWrites != true { historyPersistenceStalled = true }
        if let captureWriter, let historyDecoder {
            BLEDiagnosticLog.shared.log("history pipeline peakCaptureBytes=\(captureWriter.pressure.peakBytes) peakDecodeBytes=\(historyDecoder.peakPendingBytes)")
        }
        closeHistoryCaptureForArchive()
        captureWriter = nil
        activeCaptureSource = nil
        activeStepEvidenceSource = nil
        historyDecoder = nil
        defer { resumePendingForegroundHistory() }

        // Ordering belongs to the archive worker. Release the completed drain
        // buffer instead of holding a second raw-history copy until the next sync.
        let totalSamples = capturedSamples.count
        let samples = drainDiagnosticSamples
        let diagnosticsTruncated = drainDiagnosticsTruncated
        let historyQuality = drainCoverage.snapshot.summary
        // Commit only the tail not already confirmed durable by SQLite.
        // Absolute offsets remain valid after the durable prefix is released.
        let remaining = capturedSamples.suffix(from: durableChunkPrefix)
        historyDurableRecords = durableChunkPrefix
        historyTransferBytesPerSecond = Double(transferBytes) / elapsedSeconds
        performanceMetrics.historyThroughputBytesPerSecond = historyTransferBytesPerSecond
        performanceMetrics.historyThroughputRecordsPerSecond = Double(totalSamples) / elapsedSeconds
        performanceMetrics.receivedRecords = totalSamples
        performanceMetrics.durableRecords = durableChunkPrefix
        capturedSamples = HistoryDrainBuffer()
        drainDiagnosticSamples = []
        drainCoverage = HistoryCoverage.Accumulator()
        drainStats = DrainStats(frames: drainFrames, samples: totalSamples, acks: drainAcks)
        defer { updateHistoryResearchAvailability() }

        // CRITICAL: Never invoke backgroundSyncCompletion synchronously before
        // trailing archive persistence settles in SQLite. Capture and defer it
        // until the async SQLite merge + flush finishes.
        let pendingBgCompletion = backgroundSyncCompletion
        backgroundSyncCompletion = nil
        historyRRRecords = pendingHistoryRRRecords
        historyRRDeclared = pendingHistoryRRDeclared
        historyRRAccepted = pendingHistoryRRAccepted
        historyRRRejected = pendingHistoryRRRejected
        historyUndecodableFrames = pendingHistoryUndecodableFrames
        historyVersionCounts = pendingHistoryVersionCounts
        if pendingNativeDeepTelemetry.hasAnyRecords {
            nativeDeepTelemetry = pendingNativeDeepTelemetry
        }
        completedIMUClassifierEvidence.merge(pendingIMUClassifierEvidence)
        mergeCompletedOpticalBursts(pendingNativeDeepTelemetry.respiratoryEvidence.acceptedBursts)
        // These research diagnostics require the whole pass. Do not pass a
        // truncated subset off as complete evidence; raw capture remains intact.
        if !samples.isEmpty || diagnosticsTruncated {
            // The idle analysis lane recomputes derived evidence from the durable window.
            // Do not scan the drain buffer on the BLE delegate queue.
            deepReportPending = true
        }
        if diagnosticsTruncated {
            BLEDiagnosticLog.shared.log("history whole-pass research diagnostics unavailable: bounded sample budget exceeded")
        }
        // Diagnostic only: never infer missing R-R from a zero count and
        // never silently treat a partial history offload as a full night.
        if UserDefaults.standard.bool(forKey: "strap.spo2ResearchEnabled"), diagnosticsTruncated {
            UserDefaults.standard.set("Research only · whole-pass sample budget exceeded; raw archive retained for replay. Not calibrated SpO₂.", forKey: "strap.spo2ResearchReport")
        } else if UserDefaults.standard.bool(forKey: "strap.spo2ResearchEnabled") {
            var candidateCount = 0
            var candidateSum = 0
            var sentinelCount = 0
            var diagnosticCount = 0
            for sample in samples {
                if let value = sample.spo2CandidatePct {
                    candidateCount += 1
                    candidateSum += value
                }
                if sample.spo2CandidateKind == .saturated { sentinelCount += 1 }
                if sample.spo2CandidateKind == .diagnostic { diagnosticCount += 1 }
            }
            let average = candidateCount == 0 ? "none" :
                String(format: "%.1f", Double(candidateSum) / Double(candidateCount))
            let report = "Research only · \(samples.count) v18 records · \(candidateCount) candidate readings · mean \(average) · \(sentinelCount) sentinels · \(diagnosticCount) diagnostic codes. Not calibrated SpO₂."
            UserDefaults.standard.set(report, forKey: "strap.spo2ResearchReport")
        }
        let unsettledTokens = transferIntegrityTracker.hasUnacknowledgedTokens
        let unsealedEvidence = historyBurstAccounting.hasUnsealedEvidence
        let integrityClean = !transferIntegrityTracker.hasUnrecoverableMissing
            && !unsettledTokens && !unsealedEvidence
            && missingPacketCount == 0
            && sequenceGapCount == 0
        let completed = reason == "explicit completion" && !historyPersistenceStalled
            && historyUndecodableFrames == 0 && lastChunkCount == totalSamples
            && integrityClean
        let timedOut = reason.hasPrefix("idle timeout")
        let sealedAndAcknowledged = !historyPersistenceStalled && pendingHistoryFlushes == 0
            && historyUndecodableFrames == 0 && lastChunkCount == totalSamples
            && integrityClean && drainAcks > 0
        if !integrityClean {
            hasIncompleteHistory = true
            UserDefaults.standard.set(true, forKey: Keys.incompleteHistory)
            if incompleteHistoryReason == nil {
                incompleteHistoryReason = transferIntegrityTracker.incompleteReason
                    ?? (unsettledTokens || unsealedEvidence
                        ? "History has an unsealed burst or an unconfirmed firmware acknowledgement"
                        : "Missing packets (\(missingPacketCount)) or gaps (\(sequenceGapCount)) remain unrecovered")
            }
        }
        emptySyncStreak = totalSamples == 0 ? min(10, emptySyncStreak + 1) : 0
        ingestQuarantineLedger.notePassCompleted(validRecordCount: totalSamples)
        ingestQuarantined = ingestQuarantineLedger.shouldRefuseBackfill
        if !completed {
            historySyncError = incompleteHistoryReason
                ?? "History sync stopped (\(reason)). Saved data is safe; retry to fetch the remaining records."
        }
        BLEDiagnosticLog.shared.log(performanceMetrics.summaryLogLine)
        BLEDiagnosticLog.shared.log("[SYNC] Gen5 counter evidence: \(offloadStepDiagnostics.summary)")
        offloadStepDiagnostics = OffloadStepDiagnostics()
        if restoreConnectedState {
            if let bpm = liveHeartRate {
                status = .streaming(bpm: bpm)
            } else {
                status = .ready
            }
            syncSensorStreamPlan(reason: "drain_finish")
            resumeDeferredHistoryStartupControls()
            armAutomaticSync()
        }

        guard totalSamples > 0 else {
            // The strap may already have trimmed ACKed raw records. An empty
            // retry still needs to persist pending records from that earlier drain.
            let hasPendingRevisionWork = !pendingRevisionEntries.isEmpty || revisionPersistenceFailed
            if hasUnsavedArchiveRecords || hasPendingRevisionWork || (completed && completedRecordFrames == 0) {
                let frontierDeviceID = completed && completedRecordFrames == 0 && rawCompletionDurable
                    && mayQueryFinalFrontier ? emptyDrainDeviceID : nil
                mergeHistoricalArchive([], persistOnly: true, emptyDrainDeviceID: frontierDeviceID,
                    emptyDrainRecheck: emptyFrontierRecheck) { [weak self] outcome in
                    guard let self else {
                        _ = pendingBgCompletion?(false)
                        return
                    }
                    UserDefaults.standard.set(self.lastHistoryRecordCount, forKey: Keys.retainedHistoryCount)
                    let durableFrontier = outcome.verifiedEmptyDrainFrontierUnix
                    let persistClean = outcome.durablyClean && !self.hasUnsavedArchiveRecords
                        && !self.historyPersistenceStalled
                        && !self.revisionPersistenceFailed
                        && self.pendingRevisionEntries.isEmpty
                        && integrityClean
                    let currentPass = self.historySyncGeneration == generation
                        && self.connectionGeneration == connection
                        && self.historyClock.revision == clockRevision
                    let sameAuthenticatedDevice = frontierDeviceID != nil
                        && self.peripheral?.identifier.uuidString == frontierDeviceID
                        && self.preferredBandID == frontierDeviceID && self.pendingPairID == nil
                        && self.isConnected && self.hrBondConfirmed
                    // The final serial database read can outlive a new status
                    // observation; do not certify a contradicted zero range.
                    let zeroRangeStillCurrent = self.emptyRangeObservationFence.accepts(zeroRangeReceipt,
                        identity: self.currentForegroundReceiptIdentity)
                    let emptyConfirmed = HistorySyncPolicy.canConfirmEmptyDrainAsUpToDate(
                        now: Date(),
                        completed: completed && completedRecordFrames == 0 && rawCompletionDurable,
                        persistClean: persistClean,
                        integrityClean: integrityClean,
                        generationMatches: self.historySyncGeneration == generation,
                        connectionMatches: self.connectionGeneration == connection,
                        clockRevisionMatches: self.historyClock.revision == clockRevision,
                        authenticated: sameAuthenticatedDevice,
                        rangePreflightConfirmed: rangePreflightConfirmed && zeroRangeStillCurrent,
                        reportedPages: reportedRangePages,
                        reportedUsedRecords: reportedRangeUsedRecords ?? -1,
                        strapReportedNewestUnix: reportedStrapNewest,
                        durableFrontierUnix: durableFrontier
                    )
                    if emptyConfirmed {
                        self.recordCompletedHistorySync()
                        self.lastMessage = "History sync completed. No new stored sensor records; durable archive verified current."
                    } else if completed && completedRecordFrames == 0 && currentPass {
                        BLEDiagnosticLog.shared.log(
                            "history empty-drain NOT confirmed current: rangeConfirmed=\(rangePreflightConfirmed) frontier=\(durableFrontier ?? 0) pages=\(reportedRangePages ?? -1) strapNewest=\(reportedStrapNewest ?? 0)"
                        )
                        if persistClean {
                            let newerPositiveBacklog = zeroRangeReceipt.map {
                                $0.positiveOrdinal != self.emptyRangeObservationFence.positiveOrdinal
                            } ?? false
                            self.historySyncError = explicitZeroRange
                                ? (newerPositiveBacklog ? HistorySyncWarningPresentation.unverifiedChangedZeroRange
                                    : HistorySyncWarningPresentation.unverifiedZeroRange)
                                : "Empty history transfer; archive freshness could not be verified. Saved records are retained."
                            self.lastMessage = self.historySyncError ?? self.lastMessage
                        }
                    }
                    self.updateHistoryResearchAvailability()
                    self.completeBackgroundSyncIfNeeded(pendingBgCompletion, success: completed && persistClean && currentPass && (completedRecordFrames > 0 || emptyConfirmed))
                    self.resumePendingForegroundHistory()
                    if currentPass && persistClean { self.refreshCanonicalProjectionAndContinue() }
                }
            } else {
                // Even a failed/no-record foreground drain can leave durable
                // local history newer than its saved projection. No BLE retry
                // or ACK evidence is derived from this local probe.
                refreshCanonicalProjectionAndContinue()
                completeBackgroundSyncIfNeeded(
                    pendingBgCompletion,
                    success: completed
                        && !hasUnsavedArchiveRecords
                        && !historyPersistenceStalled
                        && !revisionPersistenceFailed
                        && pendingRevisionEntries.isEmpty
                        && integrityClean
                )
            }
            if isStrapStuck {
                lastMessage = "Strap transfer stopped: band reported records (\(lastDataRangeResponse?.pagesBehind ?? 0) pages behind) but offload was stuck. Re-initiating historical drain."
            } else if historicalRecordFrames == 0 && liveHRNotificationCount == 0 && firmwareRevision?.hasPrefix("50.43.") == true {
                lastMessage = "Connected, but no history records or live HR arrived. Firmware 50.43.x has reported data-access restrictions; this is not proof of a token issue. Check firmware and retry after verifying band access."
            } else if completed && historicalRecordFrames == 0 {
                if liveHRNotificationCount > 0 {
                    BLEDiagnosticLog.shared.log("history evidence: live HR present, zero new history frames; recording not established by this transfer")
                }
                lastMessage = "History transfer ended without new stored sensor records; verifying durable archive freshness."
            } else if historicalRecordFrames > 0 {
                let versionSummary = historyVersionCounts
                    .sorted { $0.key < $1.key }
                    .map { "v\($0.key)=\($0.value)" }
                    .joined(separator: ", ")
                lastMessage = "Received \(historicalRecordFrames) history frames (\(versionSummary.isEmpty ? "unknown" : versionSummary)) with no 1 Hz V18 biometric records; raw capture preserved."
            } else {
                lastMessage = "No historical records arrived (\(drainFrames) history/metadata frames, \(drainAcks) ACKs). Check sync, clock, firmware access and retry."
            }
            return
        }
        mergeHistoricalArchive(remaining, historyGeneration: generation, stepEvidenceSource: stepEvidenceSource,
            persistOnly: true) { [weak self] outcome in
            guard let self else {
                _ = pendingBgCompletion?(false)
                return
            }
            // The serial writer must finish preserving the old pass, but its
            // callback cannot publish status or consume retry intent for a new
            // link, clock mapping or selected device. resetLink advances only
            // the connection generation until a new drain actually starts.
            guard self.historySyncGeneration == generation,
                  self.connectionGeneration == connection,
                  self.historyClock.revision == clockRevision,
                  self.peripheral?.identifier.uuidString == completedDeviceID,
                  self.preferredBandID == preferredBandAtFinish else {
                self.completeBackgroundSyncIfNeeded(pendingBgCompletion, success: false)
                return
            }
            let tailDurable = outcome.durablyClean && !self.hasUnsavedArchiveRecords
                && !self.historyPersistenceStalled
                && !self.revisionPersistenceFailed
                && self.pendingRevisionEntries.isEmpty
            if tailDurable && !remaining.isEmpty {
                self.historyDurableRecords = max(self.historyDurableRecords, totalSamples)
                self.performanceMetrics.durableRecords = self.historyDurableRecords
            }
            UserDefaults.standard.set(self.lastHistoryRecordCount, forKey: Keys.retainedHistoryCount)
            if completed, tailDurable, integrityClean {
                self.recordCompletedHistorySync(positiveCheckpointSequence: completedRecordFrames > 0
                    ? completedCheckpointSequence : nil)
            }
            let bgSuccess = tailDurable && completed && integrityClean
            self.completeBackgroundSyncIfNeeded(pendingBgCompletion, success: bgSuccess)
            self.updateHistoryResearchAvailability()
            self.scheduleMorningMetrics(reason: "drain_complete", force: true)
            if timedOut, self.historySyncGeneration == generation, self.historyClock.revision == clockRevision,
               self.status.isReady, self.isConnected, self.drainStartedAt == nil,
               HistorySyncPolicy.shouldContinue(timedOut: timedOut, sealedAndAcknowledged: sealedAndAcknowledged,
                   newestInserted: self.newestInsertedThisPass,
                   previous: self.continuationFrontier, attempts: self.continuationAttempts, now: Date()) {
                self.continuationAttempts += 1
                self.continuationFrontier = self.newestInsertedThisPass
                self.startDraining(continuing: true)
            } else {
                self.resumePendingForegroundHistory()
            }
            if let followUp = self.urgentFollowUpReason,
               self.status.isReady, self.isConnected, self.drainStartedAt == nil {
                self.urgentFollowUpReason = nil
                BLEDiagnosticLog.shared.log("urgentSync executing coalesced follow-up reason=\(followUp)")
                self.startDraining()
            }
        }
        #if DEBUG
        // Main-queue writer callbacks cannot publish before this seam returns.
        let historyTailHook = historyTailArchiveEnqueuedForTesting
        historyTailArchiveEnqueuedForTesting = nil
        historyTailHook?()
        #endif
        lastMessage = "History sync: \(reason). Captured \(totalSamples) records, \(drainAcks) ACKs. \(historyQuality). \(completed ? "" : "History may be incomplete; retry sync.")"
    }

    private func noteInsertedHistory(_ progress: HistoryDatabase.CommitProgress) {
        guard let newest = progress.newestInserted else { return }
        newestInsertedThisPass = max(newestInsertedThisPass ?? newest, newest)
    }

    private func handleHistoryClockLoss() {
        _ = dataRangeFallbackDater.noteRtcFailure()
        fallbackDatingActive = dataRangeFallbackDater.isFallbackDatingEnabled
        guard let peer = peripheral?.identifier else { return }
        historyClock.noteLoss(on: peer)
        // A corrected clock cannot make an earlier transfer eligible for replay.
        historySequenceRecoveryToken = nil
        historyReceiptLink = UUID()
        // Preserve an ATT write already sent. Remove queued, unsent offload writes.
        let firstUnsent = commandInFlight ? 1 : 0
        if firstUnsent < commandQueue.count {
            let keep = commandQueue[firstUnsent...].filter {
                $0.opcode != BandCommand.historicalDataResult.rawValue
                    && $0.opcode != BandCommand.sendHistoricalData.rawValue
            }
            commandQueue.replaceSubrange(firstUnsent..., with: keep)
        }
        if drainStartedAt != nil {
            historyPersistenceStalled = true
            finishDrain(reason: "band clock lost")
        }
    }

    /// Freeze *all* later ACKs after a failed commit. Otherwise a later empty
    /// END could free strap history past the failed chunk. Writer identity also
    /// prevents an old connection's completion from ACKing a new connection.
    /// CoreBluetooth notifications cannot be losslessly backpressured by
    /// dropping bytes. Stop the drain instead; no ACK for the overflow chunk.
    private func stopHistoryAtCapacity(_ budget: String) {
        guard drainStartedAt != nil else { return }
        historyPersistenceStalled = true
        BLEDiagnosticLog.shared.log("bounded history drain stopped: " + budget)
        let active = peripheral
        finishDrain(reason: "bounded history capacity: " + budget, restoreConnectedState: false)
        status = .failed("History capacity reached. Saved data is retained; reconnect to retry unacknowledged history.")
        if let active { central.cancelPeripheralConnection(active) }
    }

    private func persistHistoryChunk(
        token: [UInt8], writer: CaptureWriter, allowHardwareAck: Bool = false,
        burst: HistoricalArchiveWriter.BurstInput? = nil
    ) {
        let tokenHex = token.map { String(format: "%02x", $0) }.joined()
        BLEDiagnosticLog.shared.log("historyChunk start token=\(tokenHex) allowAck=\(allowHardwareAck) gen=\(linkGeneration)")
        guard !historyPersistenceStalled || !allowHardwareAck else { return }
        guard pendingHistoryFlushes < Self.historyPendingFlushLimit else {
            stopHistoryAtCapacity("pending flush budget")
            return
        }
        let generation = historySyncGeneration
        let stepEvidenceSource = activeStepEvidenceSource
        let chunkStart = lastChunkCount
        let chunkEnd = capturedSamples.count
        let incoming = capturedSamples.suffix(from: chunkStart)
        lastChunkCount = chunkEnd
        let checkpointToken: String? = allowHardwareAck ? tokenHex : nil
        checkpointSequence &+= 1
        var oldest: Int?
        var newest: Int?
        for sample in incoming {
            oldest = min(oldest ?? sample.unix, sample.unix)
            newest = max(newest ?? sample.unix, sample.unix)
        }
        let syncCheckpoint = HistoryDatabase.SyncCheckpoint(
            lastToken: checkpointToken,
            checkpointSequence: checkpointSequence,
            deviceIdentifier: preferredBandID,
            firmwareRevision: firmwareRevision,
            receivedRecords: performanceMetrics.receivedRecords,
            durableRecords: chunkEnd,
            acknowledgedRecords: performanceMetrics.acknowledgedRecords,
            recordEpoch: recordDedupTracker.currentEpoch,
            lastRecordIndex: recordDedupTracker.highestRecordIndexInEpoch,
            newestUnix: newest,
            oldestUnix: oldest,
            contiguousDurableUnix: newest,
            missingPackets: missingPacketCount,
            recoveredRecords: performanceMetrics.recoveredPacketCount,
            sequenceGaps: sequenceGapCount,
            corruptFrames: corruptFrameCount,
            unknownRecords: unknownRecordCount,
            missingRangesSummary: recordDedupTracker.openGapSummary,
            incompleteReason: incompleteHistoryReason,
            updatedUnix: Int(Date().timeIntervalSince1970)
        )
        pendingHistoryFlushes += 1
        writer.flushToDisk { [weak self] saved in
            guard let self, self.historySyncGeneration == generation, self.captureWriter === writer else { return }
            guard saved else {
                self.pendingHistoryFlushes -= 1
                self.historyPersistenceStalled = true
                self.recordHistoryOffloadIncident(.persistence)
                self.transferIntegrityTracker.markTokenPersistenceOrAckFailed(token, reason: "Raw capture write failed before ACK")
                self.historySyncError = "Raw history could not be saved. Band history has not been acknowledged. Retry sync."
                self.finishCompletedDrainIfReady()
                return
            }
            let revisionHandoff = self.snapshotPendingRevisionBatchesForArchiveEnqueue()
            let completion: (Result<HistoryDatabase.CommitProgress, Error>) -> Void = { [weak self] result in
                self?.handlePersistChunkResult(
                    result, incoming: incoming, token: token, chunkStart: chunkStart, chunkEnd: chunkEnd,
                    generation: generation, checkpointSequence: syncCheckpoint.checkpointSequence,
                    writer: writer, burst: burst, revisionHandoff: revisionHandoff
                )
            }
            if let burst, let tokenStr = checkpointToken {
                self.archiveWriter.persistBurst(
                    incoming, token: tokenStr, checkpoint: syncCheckpoint,
                    revisionBatches: revisionHandoff.batches, stepEvidenceSource: stepEvidenceSource,
                    input: burst, completion: completion
                )
            } else {
                self.archiveWriter.persistRecordsReportingProgress(
                    incoming, checkpoint: syncCheckpoint, revisionBatches: revisionHandoff.batches,
                    stepEvidenceSource: stepEvidenceSource, completion: completion
                )
            }
        }
    }

    private func handlePersistChunkResult(
        _ result: Result<HistoryDatabase.CommitProgress, Error>,
        incoming: [V18Sample],
        token: [UInt8],
        chunkStart: Int,
        chunkEnd: Int,
        generation: Int,
        checkpointSequence: UInt64,
        writer: CaptureWriter,
        burst: HistoricalArchiveWriter.BurstInput?,
        revisionHandoff: RevisionHandoff
    ) {
        switch result {
        case .success:
            self.completeRevisionHandoff(revisionHandoff, succeeded: true)
        case .failure:
            self.completeRevisionHandoff(revisionHandoff, succeeded: false)
        }
        guard self.historySyncGeneration == generation, self.captureWriter === writer else { return }
        if burst != nil { historyBurstValidationToken = nil }
        switch result {
        case .success(let progress):
            if case .validated(let receipt, _) = burst {
                for index in progress.reconciledSequenceIndices {
                    let key = HistoryRecordDedupTracker.GapKey(epoch: receipt.epoch, recordIndex: index)
                    if recordDedupTracker.gapWindows[key] == receipt.gaps[index] {
                        recordDedupTracker.resolveGap(key)
                    }
                }
                publishHistorySequenceProgress(recordIndex: recordDedupTracker.highestRecordIndexInEpoch)
            } else if case .marker = burst, let remaining = progress.remainingBurstSequenceGaps {
                sequenceGapCount = remaining
                packetGapCount = missingPacketCount + remaining
                performanceMetrics.sequenceGapCount = remaining
                historyRecoveredMarkerSequenceCount = progress.reconciledSequenceIndices.count
                performanceMetrics.recoveredPacketCount = historyRecoveredPacketCount
            }
            self.syncRecoveryAuditState()
            if progress.changed > 0 || revisionHandoff.hasBatches {
                self.archiveRevisionCounter += 1
                self.syncAssessmentIdentity()
            }
            self.hasUnsavedArchiveRecords = self.revisionPersistenceFailed
            self.performanceMetrics.sqliteTransactionDurationSeconds = progress.transactionDurationSeconds
            self.noteInsertedHistory(progress)
            let advancedPrefix = self.durablePrefixTracker.markCommitted(start: chunkStart, end: chunkEnd)
            if advancedPrefix > self.durableChunkPrefix {
                self.durableChunkPrefix = advancedPrefix
                self.capturedSamples.evictDurablePrefix(through: advancedPrefix)
            }
            self.historyDurableRecords = max(self.historyDurableRecords, self.durableChunkPrefix)
            self.performanceMetrics.durableRecords = self.historyDurableRecords
            // All publication still uses committed samples. Queue the next
            // hardware ACK before derived work when the burst is eligible.
            // Ineligible bursts publish locally but never send a trim ACK.
            func publishDurableChunk() {
                if progress.newestInserted != nil { self.scheduleMorningMetrics(reason: "durable_chunk") }
                if revisionHandoff.hasBatches {
                    self.hydrateRevisionEvidenceSnapshot(force: true)
                }
            }

            guard burst != nil, progress.burstCanAcknowledge, !self.revisionPersistenceFailed,
                  sequenceGapCount == 0, !transferIntegrityTracker.hasUnrecoverableMissing else {
                // Critical invariant: incomplete or unvalidated bursts persist locally
                // WITHOUT issuing destructive hardware trim ACK (0x17).
                // If an otherwise eligible ACK is suppressed, retire its in-flight
                // token explicitly. A later tail save is not a firmware ACK.
                if burst != nil, self.revisionPersistenceFailed {
                    self.historyPersistenceStalled = true
                    self.transferIntegrityTracker.markTokenPersistenceOrAckFailed(
                        token, reason: "Revision persistence failed before ACK")
                }
                publishDurableChunk()
                self.pendingHistoryFlushes -= 1
                if burst != nil, peripheral != nil, !historyPersistenceStalled {
                    let stage: HistoryOffloadIncident.Stage
                    if sequenceGapCount > 0 {
                        stage = .sequenceContinuity
                    } else if case .marker = burst {
                        stage = .markerVerification
                    } else {
                        stage = .burstVerification
                    }
                    // Replace the old incident with this pass's actual failure.
                    // A CRC-valid marker is not evidence of durable records.
                    recordHistoryOffloadIncident(stage)
                    let reason = sequenceGapCount > 0
                        ? "Unresolved historical sequence gaps"
                        : "Could not verify persisted history burst"
                    transferIntegrityTracker.markTokenPersistenceOrAckFailed(token, reason: reason)
                    if incompleteHistoryReason == nil {
                        incompleteHistoryReason = historySequenceGapReason ?? reason
                    }
                    historySequenceRecoveryToken = token
                    recoverHistoryTransfer(reason: reason, retainLinkAfterConfirmedAbort: !revisionPersistenceFailed)
                } else {
                    self.finishCompletedDrainIfReady()
                }
                return
            }
            guard !self.historyPersistenceStalled, writer.acceptsWrites else {
                publishDurableChunk()
                self.historyPersistenceStalled = true
                self.pendingHistoryFlushes -= 1
                self.transferIntegrityTracker.markTokenPersistenceOrAckFailed(token, reason: "Capture writer stalled before ACK")
                self.finishCompletedDrainIfReady()
                return
            }
            historySequenceRecoveryToken = nil
            if case .marker = burst {
                historyRecoveredMarker = true
                if incompleteHistoryReason == transferIntegrityTracker.incompleteReason
                    || incompleteHistoryReason?.hasPrefix("Unresolved sequence gap(s): ") == true {
                    incompleteHistoryReason = nil
                }
            }
            // A marker retry is not a newly captured scoped payload. Retain only
            // the count, not the receipt's digest array, in the firmware-ACK closure.
            let scopedFrames: Int
            if case .validated(let receipt, _) = burst {
                scopedFrames = receipt.frameDigests.count
            } else {
                scopedFrames = 0
            }
            let acknowledgedDelta = incoming.count
            let ackQueuedAt = Date()
            self.enqueue(BandCommand.historicalDataResult.rawValue, body: [0x01] + token, priority: .criticalAck) { [weak self] in
                guard let self, self.historySyncGeneration == generation, self.captureWriter === writer else { return }
                self.pendingHistoryFlushes -= 1
                self.drainAcks += 1
                self.confirmedScopedFrameCount += scopedFrames
                self.performanceMetrics.historyAckLatencySeconds = Date().timeIntervalSince(ackQueuedAt)
                self.transferIntegrityTracker.markTokenAcknowledged(token)
                self.performanceMetrics.acknowledgedRecords += acknowledgedDelta
                // A no-data freshness receipt is optional, and is acquired
                // only AFTER the existing correlated firmware ACK succeeds.
                // It does not affect the ACK or trim admission above.
                if case .validated = burst, scopedFrames == 0, chunkStart == 0, chunkEnd == 0,
                   WarmEmptyDrainScope.explicitZeroRange(confirmed: self.historyRangePreflight?.isConfirmed == true,
                    pages: self.historyRangePages, usedRecords: self.historyRangeUsedRecords) {
                    self.acknowledgedNewZeroCheckpoint = true
                    if let scope = self.warmEmptyDrainScope, scope.matches(self.currentForegroundReceiptIdentity),
                       self.emptyRangeObservationFence.accepts(self.historyZeroRangeReceipt,
                            identity: self.currentForegroundReceiptIdentity),
                       let prior = self.warmPriorEmptyDrainFrontier,
                       prior.localCheckpointSequence == scope.prior.checkpointSequence,
                       prior.frontier.deviceID == scope.current.peer.uuidString,
                       checkpointSequence > prior.localCheckpointSequence {
                        self.warmEmptyDrainRecheck = .init(prior: prior, localEmptyCheckpointSequence: checkpointSequence,
                            acknowledgedToken: token.map { String(format: "%02x", $0) }.joined())
                    }
                }
                self.lastFrameAt = Date()
                if !self.historyPersistenceStalled {
                    self.capturedSamples.evictDurablePrefix(through: self.durableChunkPrefix)
                }
                self.finishCompletedDrainIfReady()
            }
            publishDurableChunk()
        case .failure(let error):
            self.pendingHistoryFlushes -= 1
            self.historyPersistenceStalled = true
            self.hasUnsavedArchiveRecords = true
            self.recordHistoryOffloadIncident(.persistence)
            self.transferIntegrityTracker.markTokenPersistenceOrAckFailed(token, reason: error.localizedDescription)
            self.syncBlockedRecoveryAudit(error)
            self.historySyncError = "History database save failed: \(error.localizedDescription). Band history is preserved for retry."
            self.finishCompletedDrainIfReady()
        }
    }

    func flushPersistedCaches() async throws -> BackupCaptureVerification {
        // Do not certify an open runtime capture whose writer may still append
        // after its last durable prefix. Ordinary sync and raw work are unchanged.
        guard drainStartedAt == nil, captureWriter == nil, rawCaptureWriter == nil else {
            throw BackupCaptureVerification.Failure(reason: .metadataPending)
        }
        persistLiveRRArchive(force: true)
        await withCheckedContinuation { continuation in
            preferencesWriter.flush { continuation.resume() }
        }
        let revisionHandoff = snapshotPendingRevisionBatchesForArchiveEnqueue()
        if revisionHandoff.hasBatches {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                archiveWriter.persistRecordsReportingProgress(
                    [],
                    revisionBatches: revisionHandoff.batches
                ) { [weak self] result in
                    switch result {
                    case .success:
                        self?.completeRevisionHandoff(revisionHandoff, succeeded: true)
                        continuation.resume(returning: ())
                    case .failure(let error):
                        self?.completeRevisionHandoff(revisionHandoff, succeeded: false)
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
        let proof = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<BackupCaptureVerification, Error>) in
            archiveWriter.flushForBackup { result in
                continuation.resume(with: result)
            }
        }
        try Task.checkCancellation()
        guard drainStartedAt == nil, captureWriter == nil, rawCaptureWriter == nil else {
            throw BackupCaptureVerification.Failure(reason: .metadataPending)
        }
        return proof
    }

    /// Explicit recovery only; archived evidence remains available for reversal.
    func restoreSavedSleep(_ candidate: SleepRecoveryVault.Candidate) throws {
        let previousSummary = summary
        let previousSession = latestSleepSession
        defer {
            if summary != previousSummary || latestSleepSession != previousSession {
                sleepPublicationGeneration += 1
            }
            refreshUpgradePresentationFlags()
        }
        let encoder = JSONEncoder()
        if let previous = summary {
            try SleepRecoveryVault.preserve(encoder.encode(previous), key: Keys.summary, compress: true)
        }
        let overrides = UserDefaults.standard.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]] ?? [:]
        let restored = candidate.session.applyingSavedBounds(overrides)
        guard restored.endUnix > restored.startUnix else {
            throw PersistenceDiagnostics.Failure(message: "Invalid recorded sleep bounds.")
        }
        // Cancel in-flight analysis so it cannot undo the reviewed selection.
        cancelCanonicalHistoryAnalysis(.savedSleepRestore)
        metricsRequest += 1
        immediateSleepRequest += 1
        sleepCorrectionRevision += 1
        var updated = summary ?? .empty
        var sessions = updated.sleepSessions ?? []
        sessions.removeAll { max($0.startUnix, restored.startUnix) < min($0.endUnix, restored.endUnix) }
        sessions.append(restored)
        updated.sleepSessions = sessions.sorted { $0.endUnix < $1.endUnix }
        updated.sleepStaging = updated.latestHeldWakeEvaluationPending ? nil : updated.latestSleepSession?.staging
        // An explicit saved-window recovery can refine an already acknowledged
        // night before reanalysis. Keep edited bounds and unrelated receipts
        // subject to the same existing evidence policy.
        if let withWake = SavedBandMetrics.restoringManualWake(in: updated, defaults: .standard) {
            updated = withWake
        }
        try SleepRecoveryVault.preserve(encoder.encode(updated), key: Keys.summary, compress: true)
        summary = updated
        noteWakeActionPublication(.savedWindow)
        lastSleepAnalysis = nil
        estimatedSleepPerformance = nil
        immediateRecoveryDay = nil
        isAnalyzingHistory = false
        historyProgress = nil
        persistMetricsSnapshot()
        updateHistoryResearchAvailability()
        // Recalculation is separate: recovery does not invent HRV or Recovery.
    }

    /// Local work that can still change canonical sleep or DayMetrics. Capture
    /// replay, archive writes and an active drain all precede a canonical pass.
    private var upgradeSettlementLocalWorkPending: Bool {
        isAnalyzingHistory
            || historyNeedsHydration
            || canonicalProjectionProbeInFlight
            || historyRecoveryPending
            || historyRecoveryRunning
            || isSavingHistory
            || drainStartedAt != nil
            || morningPassRunning
            || morningPassPending
            || metricsRefreshPending
    }

    /// Fixed local-work flags for one settlement diagnostic, not a new gate.
    /// Called only at the existing enqueue/save evaluation boundaries.
    private func logUpgradeSettlementQualification(
        phase: String, reason: String
    ) {
        var pending: [String] = []
        if isAnalyzingHistory { pending.append("analysis") }
        if historyNeedsHydration { pending.append("hydration") }
        if canonicalProjectionProbeInFlight { pending.append("projection_probe") }
        if historyRecoveryPending { pending.append("recovery_pending") }
        if historyRecoveryRunning { pending.append("recovery_running") }
        if isSavingHistory { pending.append("saving") }
        if drainStartedAt != nil { pending.append("drain") }
        if morningPassRunning { pending.append("morning_running") }
        if morningPassPending { pending.append("morning_pending") }
        if metricsRefreshPending { pending.append("metrics_refresh") }
        let flags = pending.isEmpty ? "none" : pending.joined(separator: ",")
        BLEDiagnosticLog.shared.log(
            "history analysis settlementQualification phase=\(phase) reason=\(reason) " +
            "localPending=\(flags) stampCurrent=\(upgradeCanonicalPublicationCurrent) " +
            "unsaved=\(hasUnsavedArchiveRecords) incomplete=\(hasIncompleteHistory)"
        )
    }

    private var upgradeCanonicalPublicationCurrent: Bool {
        SleepUpgradeReconciliation.isCanonicalReconciliationCurrent(
            stamp: lastCanonicalReconciliation,
            currentSleepGeneration: sleepPublicationGeneration,
            currentCorrectionRevision: sleepCorrectionRevision,
            currentWakeRevision: manualWakeRevision,
            currentHistoryRevision: retainedHistoryRevision,
            retainedFirstUnix: retainedHistoricalSamples.first?.unix,
            retainedLastUnix: retainedHistoricalSamples.last?.unix
        )
    }

    private func recordValidatedCurrentNightIfEligible(calendar: Calendar = .current) {
        if SleepUpgradeReconciliation.isCurrentNightPublicationValid(
            summary: summary,
            days: days,
            immediateRecoveryDay: immediateRecoveryDay,
            sleepAnalysis: lastSleepAnalysis,
            estimatedSleepPerformance: estimatedSleepPerformance,
            calendar: calendar, classificationCalendar: calendar
        ) {
            validatedCurrentNightGeneration = sleepPublicationGeneration
        }
        refreshUpgradePresentationFlags()
    }

    private func refreshUpgradePresentationFlags() {
        let canonicalSettledLocally = upgradeCanonicalPublicationCurrent && !upgradeSettlementLocalWorkPending
        let historicalPending = SleepUpgradeReconciliation.shouldWithholdHistoricalScores(
            upgradePending: upgradeReconciliationPending,
            withholdArmedAtLaunch: upgradeWithholdsStaleScores,
            canonicalReconciliationSettledLocally: canonicalSettledLocally
        )
        if isHistoricalUpgradeReconciling != historicalPending {
            isHistoricalUpgradeReconciling = historicalPending
        }
        let hasValidatedCurrentNight = SleepUpgradeReconciliation.hasValidatedCurrentNightPublication(
            summary: summary,
            days: days,
            immediateRecoveryDay: immediateRecoveryDay,
            sleepAnalysis: lastSleepAnalysis,
            estimatedSleepPerformance: estimatedSleepPerformance,
            currentRuntimeValidatedGeneration: validatedCurrentNightGeneration,
            currentSleepGeneration: sleepPublicationGeneration
        )
        let withholdCurrentNight = SleepUpgradeReconciliation.shouldWithholdCurrentNightScores(
            upgradePending: upgradeReconciliationPending,
            withholdArmedAtLaunch: upgradeWithholdsStaleScores,
            hasValidatedCurrentNight: hasValidatedCurrentNight,
            canonicalReconciliationSettledLocally: canonicalSettledLocally
        )
        if isReconcilingSleepUpgrade != withholdCurrentNight {
            isReconcilingSleepUpgrade = withholdCurrentNight
        }
    }

    private func attemptUpgradeSettlementIfReady(samples: [V18Sample]) {
        guard upgradeReconciliationPending else { return }
        let settlement = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: days,
            samples: samples,
            hasUnsavedArchiveRecords: hasUnsavedArchiveRecords,
            hasIncompleteHistory: hasIncompleteHistory,
            hasPendingLocalWork: upgradeSettlementLocalWorkPending,
            canonicalPublicationCurrent: upgradeCanonicalPublicationCurrent
        )
        guard settlement.persistReconciledStamp else { return }
        persistSnapshotAndAttemptUpgradeSettlement(samples: samples)
    }

    private func persistSnapshotAndAttemptUpgradeSettlement(
        samples: [V18Sample], expectedSyncAt: Date? = nil, canonicalRequest: Int? = nil,
        directWakeCandidate: DirectWakeAcceptanceCandidate? = nil
    ) {
        if let canonicalRequest { canonicalSnapshotRequest = canonicalRequest }
        upgradeSettlementToken &+= 1
        let settlementToken = upgradeSettlementToken
        let publishedGeneration = sleepPublicationGeneration
        let canonicalGeneration = canonicalSleepGeneration
        let expectedCanonicalStamp = lastCanonicalReconciliation
        let currentStamp = SleepUpgradeReconciliation.BuildStamp.current()
        var initialBlocker: SleepUpgradeReconciliation.SettlementBlocker?
        let initialSettlement = SleepUpgradeReconciliation.evaluateSettlement(
            summary: summary,
            days: days,
            samples: samples,
            hasUnsavedArchiveRecords: hasUnsavedArchiveRecords,
            hasIncompleteHistory: hasIncompleteHistory,
            hasPendingLocalWork: upgradeSettlementLocalWorkPending,
            canonicalPublicationCurrent: upgradeCanonicalPublicationCurrent,
            onBlocker: { initialBlocker = $0 }
        )
        logUpgradeSettlementQualification(phase: "enqueue", reason: initialBlocker?.rawValue ?? "ready")
        let waitReceipt = upgradeReconciliationPending && initialBlocker == .latestSleepPending
            && canonicalRequest == metricsRequest && expectedSyncAt == lastHistorySyncAt
            ? currentSleepEvidenceWaitIdentity() : nil
        persistMetricsSnapshot { [weak self] saved in
            guard let self else { return }
            defer {
                if let canonicalRequest, self.canonicalSnapshotRequest == canonicalRequest {
                    self.canonicalSnapshotRequest = nil
                    // Run on success, failure or obsolete callback. A missing
                    // callback still cannot extend the fixed receipt deadline.
                    self.resumePendingForegroundHistory()
                    if self.canPresentSavedHistoryAwaitingSleepEvidence { self.objectWillChange.send() }
                }
            }
            guard self.upgradeSettlementToken == settlementToken,
                  self.sleepPublicationGeneration == publishedGeneration,
                  self.canonicalSleepGeneration == canonicalGeneration,
                  self.lastCanonicalReconciliation == expectedCanonicalStamp else {
                BLEDiagnosticLog.shared.log("history analysis snapshotOutcome=obsolete canonicalGeneration=\(canonicalGeneration)")
                return
            }
            guard saved else {
                BLEDiagnosticLog.shared.log("history analysis snapshotOutcome=failed canonicalGeneration=\(canonicalGeneration)")
                if self.upgradeReconciliationPending {
                    BLEDiagnosticLog.shared.log("sleepUpgradeReconciliation outcome=snapshot_save_failed")
                }
                return
            }
            BLEDiagnosticLog.shared.log("history analysis snapshotOutcome=saved canonicalGeneration=\(canonicalGeneration) archiveClean=\(!self.hasIncompleteHistory && !self.hasUnsavedArchiveRecords) settlementCandidate=\(initialSettlement.persistReconciledStamp)")
            if !self.hasIncompleteHistory, !self.hasUnsavedArchiveRecords {
                self.acceptDirectWakeOriginIfCurrent(directWakeCandidate)
                self.acceptedMetricRevision = canonicalGeneration
                UserDefaults.standard.set(canonicalGeneration, forKey: Keys.publishedMetricRevision)
                if let syncedAt = expectedSyncAt, syncedAt == self.lastHistorySyncAt,
                   syncedAt != self.lastPublishedHistorySyncAt {
                    // The completion timestamp is restored from preferences.
                    // An invalid date must neither crash telemetry nor attest
                    // that canonical metrics correspond to a valid receipt.
                    if let elapsed = HistoryArchiveMergePolicy.publicationElapsedMilliseconds(since: syncedAt) {
                        self.lastPublishedHistorySyncAt = syncedAt
                        UserDefaults.standard.set(syncedAt, forKey: Keys.lastPublishedHistorySyncAt)
                        BLEDiagnosticLog.shared.log("history canonicalMetricsPublished rev=\(canonicalGeneration) durableToPublishMs=\(elapsed)")
                    } else {
                        BLEDiagnosticLog.shared.log("history canonicalMetricsPublicationReceipt outcome=invalid_timestamp")
                    }
                }
            }
            if let waitReceipt, self.currentSleepEvidenceWaitIdentity() == waitReceipt,
               self.upgradeCanonicalPublicationCurrent, !self.hasIncompleteHistory,
               !self.hasUnsavedArchiveRecords, self.acceptedMetricRevision == canonicalGeneration,
               self.lastPublishedHistorySyncAt == waitReceipt.completedAt {
                self.sleepEvidenceWaitReceipt = waitReceipt
            }
            guard initialSettlement.persistReconciledStamp else {
                // Record the current flags without running a new eligibility
                // scan or weakening the original initial/final save gate.
                self.logUpgradeSettlementQualification(phase: "final_save", reason: "not_evaluated_initial_rejected")
                return
            }
            var finalBlocker: SleepUpgradeReconciliation.SettlementBlocker?
            let finalSettlement = SleepUpgradeReconciliation.evaluateSettlement(
                summary: self.summary,
                days: self.days,
                samples: self.retainedHistoricalSamples,
                hasUnsavedArchiveRecords: self.hasUnsavedArchiveRecords,
                hasIncompleteHistory: self.hasIncompleteHistory,
                hasPendingLocalWork: self.upgradeSettlementLocalWorkPending,
                canonicalPublicationCurrent: self.upgradeCanonicalPublicationCurrent,
                onBlocker: { finalBlocker = $0 }
            )
            self.logUpgradeSettlementQualification(phase: "final_save", reason: finalBlocker?.rawValue ?? "ready")
            guard SleepUpgradeReconciliation.canFinalizeSettlement(
                snapshotSaved: saved, initial: initialSettlement, final: finalSettlement
            ) else {
                BLEDiagnosticLog.shared.log("history analysis settlementOutcome=deferred_final_gate canonicalGeneration=\(canonicalGeneration)")
                return
            }
            guard let encoded = try? JSONEncoder().encode(currentStamp) else {
                BLEDiagnosticLog.shared.log("sleepUpgradeReconciliation outcome=stamp_encode_failed")
                return
            }
            UserDefaults.standard.set(encoded, forKey: Keys.reconciledBuildStamp)
            BLEDiagnosticLog.shared.log(
                "sleepUpgradeReconciliation outcome=settled revision=\(currentStamp.buildRevision)"
            )
            if finalSettlement.clearUpgradePending {
                let releaseExtendedWindow = self.upgradeReconciliationPending
                    && self.upgradeWithholdsStaleScores
                self.upgradeReconciliationPending = false
                self.upgradeWithholdsStaleScores = false
                if releaseExtendedWindow {
                    // Release the writer's shared extended buffer. The next
                    // normal foreground hydration returns to the 72h window.
                    self.archiveWriter.discardExtendedHydration()
                    self.historyNeedsHydration = true
                }
            }
            if finalSettlement.clearReconcilingFlag {
                self.refreshUpgradePresentationFlags()
            }
        }
    }

    private func persistMetricsSnapshot(completion: ((Bool) -> Void)? = nil) {
        // One atomic transaction for the canonical snapshot. Its completion
        // acknowledges durability, not merely enqueueing legacy preferences.
        let snapshot = SavedBandMetrics(days: days, summary: summary,
                                        sleepAnalysis: lastSleepAnalysis,
                                        estimatedSleepPerformance: estimatedSleepPerformance)
        preferencesWriter.writeBandMetrics(snapshot, support: historicalArchiveURL.deletingLastPathComponent(),
                                           removeLegacy: customArchiveURL == nil) { [weak self] saved in
            if !saved {
                self?.historySyncError = "Daily metrics snapshot could not be saved."
            }
            completion?(saved)
        }
    }

    private func merge(
        _ fresh: [DayMetrics], coverageStart: Int? = nil, coverageEnd: Int? = nil,
        editedDays: Set<String> = [],
        upgradeReconcile: Bool = false,
        repairedHistoricalSleepDays: Set<String> = [],
        canonicalStrainDays: Set<String> = [],
        daysWithCompleteOxygenCoverage: Set<String>,
        provisionalHeldWakeDays: Set<String> = [], provisionalHeldWakeSessions: [SleepSession] = [],
        calendar: Calendar = .current
    ) {
        guard !fresh.isEmpty else { return }
        let overrides = UserDefaults.standard.dictionary(forKey: SleepCorrectionStore.defaultsKey) as? [String: [Int]] ?? [:]
        let previousEditedDays = Set((summary?.sleepSessions ?? []).compactMap { session -> String? in
            guard SleepCorrectionStore.times(for: session.sourcePeriod, overrides: overrides) != nil else { return nil }
            return JournalStore.dayKey(
                for: Date(timeIntervalSince1970: TimeInterval(session.endUnix - 1)),
                calendar: SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
            )
        })
        func masksPendingDay(_ day: DayMetrics) -> Bool {
            ProvisionalHeldWakeEvaluation.masksDay(day, primaryPendingDays: provisionalHeldWakeDays,
                pendingSessions: provisionalHeldWakeSessions)
        }
        var map = Dictionary(uniqueKeysWithValues: days.map { day in
            (day.dateKey, masksPendingDay(day) ? day.awaitingHeldWakeEvaluation() : day)
        })
        // A short subsequent capture must not erase a fuller day's steps.
        // This is a conservative lower bound, NOT an additive daily total:
        // overlapping capture windows must never be double-counted.
        for day in fresh {
            guard let previous = map[day.dateKey] else {
                map[day.dateKey] = masksPendingDay(day)
                    ? day.awaitingHeldWakeEvaluation() : day
                continue
            }
            let isPrevEdited = previousEditedDays.contains(day.dateKey)
                || (previous.sleepStartUnix.map { overrides[String($0)] != nil } ?? false)
            // Historical auto-repair must never bypass the final saved-edit guard.
            if repairedHistoricalSleepDays.contains(day.dateKey) && isPrevEdited { continue }
            let replacesSleep = repairedHistoricalSleepDays.contains(day.dateKey)
                || DailyAnalysis.replacesSleep(
                previous: previous, fresh: day, coverageStart: coverageStart, coverageEnd: coverageEnd,
                isEdited: editedDays.contains(day.dateKey),
                previousIsEdited: isPrevEdited,
                upgradeReconcile: upgradeReconcile
            )
            // This proves timestamp rows only. mergeDay checks actual RR
            // payload completeness separately before granting authority.
            let exactNightCoverage = daysWithCompleteOxygenCoverage.contains(day.dateKey)
            let merged = DailyAnalysis.mergeDay(previous: previous, fresh: day,
                replacesSleep: replacesSleep,
                oxygenCoverageIsComplete: exactNightCoverage,
                temperatureCoverageIsComplete: exactNightCoverage,
                respiratoryCoverageIsComplete: exactNightCoverage,
                canonicalStrainIsAuthoritative: canonicalStrainDays.contains(day.dateKey))
            map[day.dateKey] = masksPendingDay(merged) ? merged.awaitingHeldWakeEvaluation() : merged
        }
        days = map.values.sorted { $0.dateKey < $1.dateKey }
        // Publish the final analyzed daily minimum after the persisted sensor
        // ledger, even when the analysis finishes after the history checkpoint.
        refreshRecordedTodaySteps()
        let today = JournalStore.dayKey(for: Date())
        let batch = map[today]?.strain
        let coverageEnd = map[today]?.zoneCoverageEndUnix
        let live = batch.flatMap {
            WhoopDerivedStrain.reconcileLive(
                batch: $0, liveDateKey: liveDayStrainKey, todayKey: today,
                raw: liveDayRawStrain, score: liveDayStrain,
                authoritativeBatch: canonicalStrainDays.contains(today),
                coverageEndExclusive: coverageEnd, lastLiveUnix: lastLiveStrainSampleUnix)
        }
        if liveDayStrainKey == today, canonicalStrainDays.contains(today),
           let old = liveDayStrain, let batch, batch < old, let live {
            let decision = live.score < old ? "canonical_correction" : "deferred_live_tail"
            BLEDiagnosticLog.shared.log("strain reconcile reason=\(decision) endExclusive=\(coverageEnd ?? -1) liveTail=\(lastLiveStrainSampleUnix ?? -1)")
        }
        if liveDayStrainKey != today {
            // A sync can cross midnight before the first live HR sample.
            // Establish today's ownership and clear yesterday's timestamp.
            liveDayStrainKey = today
            lastLiveStrainSampleUnix = nil
            liveDayRawStrain = live?.raw ?? 0.0
            liveDayStrain = live?.score
        } else if let live {
            liveDayRawStrain = live.raw
            liveDayStrain = live.score
        }
    }

    // MARK: - Notifications

    private var diagnosticPublishIntervalSeconds: TimeInterval {
        currentPowerBudget.tier == .nominal
            ? 5.0
            : max(5.0, currentPowerBudget.liveHUDPublishIntervalSeconds * 5.0)
    }

    private func publishNativeRoutes(at now: Date = Date(), force: Bool = false) {
        let minInterval = diagnosticPublishIntervalSeconds
        guard remainingNativeRoutes != pendingNativeRoutes,
              force || nativeRoutesPublishedAt.map({ now.timeIntervalSince($0) >= minInterval }) ?? true else { return }
        remainingNativeRoutes = pendingNativeRoutes
        nativeRoutesPublishedAt = now
    }

    private func publishPipelineDiagnostics(at now: Date = Date(), force: Bool = false) {
        let minInterval = diagnosticPublishIntervalSeconds
        guard rawPipelineDiagnostics != pendingPipelineDiagnostics,
              force || pipelineDiagnosticsPublishedAt.map({ now.timeIntervalSince($0) >= minInterval }) ?? true else { return }
        rawPipelineDiagnostics = pendingPipelineDiagnostics
        pipelineDiagnosticsPublishedAt = now
    }

    /// Preserve otherwise unspooled inbound sensor notifications from the
    /// confirmed physical peer. Keep these files in a separate diagnostic
    /// subdirectory: ordinary history replay scans the top-level captures only,
    /// so passive evidence cannot silently become trusted physiology or trim ACKs.
    private func capturePassiveLiveNotification(_ value: Data, uuid: CBUUID) -> Bool {
        guard captureWriter == nil, rawCaptureWriter == nil,
              drainStartedAt == nil, hrBondConfirmed, pendingPairID == nil,
              let peer = peripheral?.identifier.uuidString,
              let source = activeRevisionDeviceID,
              source.caseInsensitiveCompare(peer) == .orderedSame,
              uuid == BandUUID.data || uuid == BandUUID.heartRateMeasurement else { return false }
        let directory = capturesDirectoryURL.appendingPathComponent("passive-live", isDirectory: true)
        let generation = connectionGeneration
        let admission = passiveLiveWireCapture.record(
            value, channel: uuid.uuidString.lowercased(), source: source, directory: directory,
            onOpen: { [weak self] url in
                guard let self else { return }
                CaptureSourceRegistry.register(filename: url.lastPathComponent, source: source)
                self.archiveWriter.registerCaptureSource(filename: url.lastPathComponent, source: source)
            },
            onCheckpoint: { [weak self] url, size, modified in
                self?.archiveWriter.checkpointCaptureFileMetadata(
                    url: url,
                    source: source,
                    fileSize: size,
                    modifiedUnix: modified,
                    status: "passive_live_retained"
                )
            },
            onFlushFailure: { [weak self] in
                guard let self, self.connectionGeneration == generation else { return }
                self.pendingPipelineDiagnostics.recordPassiveWireFlushFailure()
                self.publishPipelineDiagnostics(force: true)
            })
        let admitted = admission == .admitted
        pendingPipelineDiagnostics.recordPassiveWireAdmission(
            byteCount: value.count, admitted: admitted, reason: admission.rawValue)
        return admitted
    }

    private func handleChunk(_ value: Data, uuid: CBUUID) {
        let charID = uuid.uuidString.lowercased()
        if drainStartedAt != nil, uuid == BandUUID.data {
            if !historySawDataAfterDispatch, let dispatched = historyRequestDispatchedAt {
                historySawDataAfterDispatch = true
                BLEDiagnosticLog.shared.log("history firstDataCallback dispatchMs=\(Int(Date().timeIntervalSince(dispatched) * 1000))")
            }
            transferBytes += value.count
            if historyRequestAcceptedAt != nil {
                historyBytesAfterAcceptance += value.count
            }
        }
        var wroteChunk = false
        var captureNotificationTime: Double?
        var rawNotificationTime: Double?
        if let writer = captureWriter, writer.acceptsWrites {
            captureNotificationTime = writer.chunk(value, uuid: charID)
            wroteChunk = writer.acceptsWrites
        }
        if let rawWriter = rawCaptureWriter {
            if rawWriter.acceptsWrites {
                rawNotificationTime = rawWriter.chunk(value, uuid: charID)
                wroteChunk = wroteChunk || rawWriter.acceptsWrites
            }
            if !rawWriter.acceptsWrites {
                stopBoundedRawIMUCapture(reason: "capture_storage_unavailable")
            }
        }
        if !wroteChunk, uuid == BandUUID.data {
            wroteChunk = capturePassiveLiveNotification(value, uuid: uuid)
        }
        pendingPipelineDiagnostics.recordNotificationChunk(
            characteristicUUID: charID,
            byteCount: value.count,
            wroteJSONL: wroteChunk
        )
        if uuid == BandUUID.memfault {
            // Crash/diagnostic transport has no established biometric framing.
            // Existing raw capture retains the notification; do not reassemble
            // it as heart rate, history, or a command response.
            pendingNativeRoutes.recordMemfaultChunk(bytes: value.count)
            publishNativeRoutes()
            publishPipelineDiagnostics()
            return
        }
        if uuid == BandUUID.data, let decoder = historyDecoder, let writer = captureWriter {
            let generation = historySyncGeneration
            let link = connectionGeneration
            let time = rawNotificationTime
            let researchWriter = rawCaptureWriter
            let admitted = decoder.submit(value, at: Date()) { [weak self, weak decoder, weak writer, weak researchWriter] result in
                guard let self, let decoder, let writer, self.historyDecoder === decoder,
                      self.captureWriter === writer, self.historySyncGeneration == generation,
                      self.connectionGeneration == link else { return }
                self.decodingHistoryBatch = true
                defer {
                    self.decodingHistoryBatch = false
                    self.finishCompletedDrainIfReady()
                }
                self.recordReassembly(result, channel: uuid, characteristicID: charID)
                let researchTime = researchWriter != nil && self.rawCaptureWriter === researchWriter ? time : nil
                self.decodingHistoryBatch = true
                for frame in result.frames {
                    guard self.historyDecoder === decoder else { break }
                    self.handleFrame(frame.bytes, uuid: uuid, captureNotificationTime: nil,
                                     rawNotificationTime: researchTime, decodedHistory: frame)
                }
                self.decodingHistoryBatch = false
                self.publishPipelineDiagnostics()
                // Completion may have arrived on a separate route while this
                // notification was queued. Revisit the existing drain gate only
                // after all decoded frames and integrity accounting are delivered.
                self.finishCompletedDrainIfReady()
            }
            if !writer.acceptsWrites || !admitted || decoder.isUnderPressure || writer.pressure.high {
                // Raw admission already ran. Stop while capacity remains and
                // leave this burst on the band for replay.
                recoverHistoryTransfer(reason: "capture or decode backlog reached its high-water mark")
            }
            return
        }

        let reassembler = reassemblers[uuid] ?? FrameReassembler()
        reassemblers[uuid] = reassembler
        let previousDropped = reassembler.droppedBytes
        let previousBad = reassembler.badFrames
        let previousUnsupported = reassembler.unsupportedFormatHeaders
        let frames = reassembler.feed(value)
        recordReassembly(HistoryNotificationDecoder.Result(
            frames: [], dropped: reassembler.droppedBytes - previousDropped,
            bad: reassembler.badFrames - previousBad,
            unsupportedHeaders: reassembler.unsupportedFormatHeaders - previousUnsupported
        ), channel: uuid, characteristicID: charID, frameCount: frames.count)
        for inner in frames {
            handleFrame(inner, uuid: uuid, captureNotificationTime: captureNotificationTime,
                        rawNotificationTime: rawNotificationTime)
        }
        publishPipelineDiagnostics()
    }

    private func recordReassembly(_ result: HistoryNotificationDecoder.Result, channel: CBUUID,
                                  characteristicID: String, frameCount: Int? = nil) {
        pendingPipelineDiagnostics.recordReassemblyResult(
            characteristicUUID: characteristicID,
            framesProduced: frameCount ?? result.frames.count,
            droppedBytesDelta: result.dropped,
            badFramesDelta: result.bad
        )
        if channel == BandUUID.data, drainStartedAt != nil {
            historyOffloadDataEvidence.recordReassembly(
                dropped: result.dropped, bad: result.bad,
                unsupported: result.unsupportedHeaders)
        }
        if channel == BandUUID.data, drainStartedAt != nil, (result.dropped > 0 || result.truncatedFrames > 0) {
            // The raw archive retains corrupt or truncated bytes. No affected burst can trim.
            burstCorruptBytes = true
            corruptFrameCount += max(result.bad, result.truncatedFrames)
            unknownRecordCount += result.unsupportedHeaders
            historyPersistenceStalled = true
            historySyncError = "A WHOOP history frame failed integrity validation. Retry sync to replay the chunk."
            let reason: QuarantineReason = result.truncatedFrames > 0 ? .truncatedPayload : .corruptFrames
            ingestQuarantineLedger.recordUndecodedFrame(reason: reason)
            ingestQuarantined = ingestQuarantineLedger.shouldRefuseBackfill
            BLEDiagnosticLog.shared.log("history frame integrity failed bad=\(corruptFrameCount) truncated=\(result.truncatedFrames) unknownFmt=\(unknownRecordCount) gen=\(linkGeneration)")
        }
    }

    private var historySequenceGapReason: String? {
        recordDedupTracker.openGapSummary.map { "Unresolved sequence gap(s): \($0)" }
    }

    private var historyRecoveredPacketCount: Int {
        recordDedupTracker.recoveredGapCount + transferIntegrityTracker.recoveredMissingCount
            + historyRecoveredMarkerSequenceCount
    }

    private func publishHistorySequenceProgress(recordIndex: UInt32?) {
        let previousGapCount = sequenceGapCount
        let newGapCount = recordDedupTracker.sequenceGapCount
        if newGapCount != previousGapCount {
            sequenceGapCount = newGapCount
            performanceMetrics.sequenceGapCount = newGapCount
            if newGapCount > previousGapCount {
                hasIncompleteHistory = true
                UserDefaults.standard.set(true, forKey: Keys.incompleteHistory)
            }
            let hasSequenceReason = incompleteHistoryReason?.hasPrefix("Unresolved sequence gap(s): ") == true
            if newGapCount > 0, incompleteHistoryReason == nil || hasSequenceReason {
                incompleteHistoryReason = historySequenceGapReason
            } else if newGapCount == 0 && missingPacketCount == 0 && corruptFrameCount == 0,
                      hasSequenceReason {
                incompleteHistoryReason = nil
            }
            BLEDiagnosticLog.shared.log("history sequence gapCount=\(sequenceGapCount) recovered=\(recordDedupTracker.recoveredGapCount) idx=\(recordIndex.map(String.init) ?? "none")")
        }
        let totalGapCount = missingPacketCount + newGapCount
        if packetGapCount != totalGapCount { packetGapCount = totalGapCount }
        let recoveredCount = historyRecoveredPacketCount
        if performanceMetrics.recoveredPacketCount != recoveredCount {
            performanceMetrics.recoveredPacketCount = recoveredCount
        }
    }

    private func handleFrame(_ inner: [UInt8], uuid: CBUUID,
                             captureNotificationTime: Double?, rawNotificationTime: Double?,
                             decodedHistory: HistoryNotificationDecoder.Frame? = nil) {
        let charID = uuid.uuidString.lowercased()
        var wroteFrame = false
        // Each writer has its own elapsed clock; retain its originating chunk time.
        if let writer = captureWriter, writer.acceptsWrites {
            // This decoder starts at the spool boundary, so its frames are
            // already reproducible from archived data notifications.
            if decodedHistory == nil {
                writer.frame(inner, uuid: charID, notificationTime: captureNotificationTime)
            }
            wroteFrame = writer.acceptsWrites
        }
        if let rawWriter = rawCaptureWriter, decodedHistory == nil || rawNotificationTime != nil {
            if rawWriter.acceptsWrites {
                rawWriter.frame(inner, uuid: charID, notificationTime: rawNotificationTime)
                wroteFrame = wroteFrame || rawWriter.acceptsWrites
            }
            if !rawWriter.acceptsWrites {
                stopBoundedRawIMUCapture(reason: "capture_storage_unavailable")
            }
        }
        pendingPipelineDiagnostics.recordParsedInner(
            characteristicUUID: charID,
            inner: inner,
            wroteJSONL: wroteFrame
        )
        guard let type = inner.first else { return }
        if uuid == BandUUID.data {
            if drainStartedAt != nil { historyOffloadDataEvidence.observe(type: type) }
            pendingNativeRoutes.recordDataType(type)
            // Surface both dedicated IMU packet types (51=0x33, 52=0x34)
            // alongside 0x2B in live diagnostics; raw capture stays unchanged.
            if type == 0x2B || type == 0x33 || type == 0x34 { publishNativeRoutes() }
        }
        var handledDataType = false
        // Reference-derived live optical route. The raw capture above has
        // already received this frame. Use a separate bounded live waveform
        // verifier; never queue live R20 for historical ACKs or scored metrics.
        if uuid == BandUUID.data, type == 0x2B, inner.count >= 2, inner[1] == 20 {
            if let optical = Gen5V20Record.decodeLive(inner) {
                liveR20PulseVerifier.ingest(optical)
                pendingPipelineDiagnostics.recordLiveOptical(optical, pulse: liveR20PulseVerifier)
            } else {
                liveR20PulseVerifier.interruptLiveStream()
                pendingPipelineDiagnostics.recordLiveOpticalInterruption(liveR20PulseVerifier)
                pendingPipelineDiagnostics.recordRejected("type43_v20_invalid")
            }
            handledDataType = true
        }
        // Observe the exact R10 candidate passively. Do not divert existing
        // Type-40 processing on the strength of an unverified layout.
        if uuid == BandUUID.data, let rawR10 = Gen5R10RawCandidate.decodeVerifiedInner(inner) {
            gen5R10Candidate = rawR10
            pendingPipelineDiagnostics.recordDecoded("type43_r10")
            handledDataType = true
        }
        if uuid == BandUUID.data, (type == BandPacket.realtimeImuStream || type == BandPacket.historicalImuStream) {
            if let raw = DedicatedIMURawRecord.decodeVerifiedInner(inner) {
                dedicatedIMURaw = raw
                pendingPipelineDiagnostics.recordDedicatedIMUCandidate(
                    packetType: type,
                    receivedAtUnix: Int(Date().timeIntervalSince1970)
                )
            } else {
                pendingPipelineDiagnostics.recordRejected(
                    type == BandPacket.realtimeImuStream ? "type51_invalid" : "type52_invalid"
                )
            }
            handledDataType = true
        }
        // OpenStrap protocol: live type-43 uses the same Gen5 IMU shape.
        // Keep this distinct from historical data, ECG, and measured HR.
        if uuid == BandUUID.data, type == 0x2B, let motion = Gen5IMUBuffer.decode(inner) {
            pendingPipelineDiagnostics.recordDecoded("type43_imu", rawIMUUnix: Int(motion.unix))
            handledDataType = true
            pendingIMUClassifierEvidence.ingest(motion)
            _ = pendingNativeDeepTelemetry.ingest(inner)
            if Self.isPersistableRevisionFrame(inner), let revisionSource = activeRevisionDeviceID {
                queuePendingRevisionFrame(inner, source: revisionSource)
            }
            if workoutIMURequested, wristState != .offWrist {
                _ = ingestLiveWorkoutIMU(motion, at: Date())
            } else if liveWorkoutStepSession == nil || wristState == .offWrist {
                liveWorkoutStepAccumulator.interrupt()
                liveWorkoutSteps = nil
            }
            if liveIMUTelemetry.map({ motion.unix > $0.unix }) ?? true {
                liveIMUTelemetry = NativeDeepTelemetry.Motion(motion)
                liveIMURhythm.ingest(motion)
            }
        }
        if uuid == BandUUID.commandFrom, helloExchange != nil {
            helloExchange?.receive(inner)
            confirmHelloIfReady()
        }
        if type == BandPacket.historicalData || type == BandPacket.metadata {
            guard drainStartedAt != nil, uuid == BandUUID.data,
                  historyRequestExchange != nil || historyRequestQueuedAt == nil && peripheral == nil else {
                pendingPipelineDiagnostics.recordRejected("historical_outside_drain_or_data_route")
                return
            }
        }
        // The raw writer above receives the same frame before any accounting.
        // Do not count live HR, command responses or asynchronous events on
        // other characteristics toward the HISTORY_END transport total.
        let countedHistoryFrame = drainStartedAt != nil &&
            historyBurstAccounting.observe(inner, onDataCharacteristic: uuid == BandUUID.data)

        // Archived integrity events are diagnostic evidence only; never replay
        // them as live wear/charging transitions or consume them as biometrics.
        if countedHistoryFrame, type == BandPacket.hardwareEvent,
           let packet = BandHardwareEventPacket.decode(inner),
           let diagnostic = packet.event?.sensorIntegrityDiagnostic {
            pendingPipelineDiagnostics.recordDecoded("archived_\(diagnostic)")
        }

        if uuid == BandUUID.events {
            // Observe source-order evidence before routing battery, condition,
            // or hardware events. Do not gate the actual handler on this
            // shadow check or infer packet loss from the shared sequence.
            if type == BandPacket.hardwareEvent, let framed = BandHardwareEventPacket.decode(inner) {
                let peer = peripheral?.identifier
                let available = peer.map { historyClock.permitsHistory(on: $0) } ?? false
                if let verdict = pendingNativeRoutes.observeFramedEvent(
                    framed, at: Date(), peer: peer, generation: connectionGeneration,
                    clockRevision: historyClock.revision, clockAvailable: available
                ) {
                    pendingPipelineDiagnostics.recordDecoded("contact_shadow_" + verdict.rawValue)
                }
                publishNativeRoutes()
            }
            if let puffin = PuffinPackEvent.decode(inner) {
                pendingPipelineDiagnostics.recordDecoded("puffin_event")
                lastPuffinPackEvent = puffin
                guard puffin.envelopeComplete else {
                    pendingPipelineDiagnostics.recordRejected("puffin_incomplete_envelope")
                    return
                }
                if let pct = puffin.batteryPercent, pct.isFinite, (0...100).contains(pct) {
                    batteryPackPercent = pct
                }
                if let serial = puffin.serial, !serial.isEmpty {
                    batteryPackSerial = serial
                }
                if (puffin.subEventID == 0x0002 || puffin.subEventID == 0x0014) && puffin.batteryPercent != nil {
                    applyBatteryPackAttachment(true)
                }
                BLEDiagnosticLog.shared.log("puffinEvent sub=0x\(String(format: "%04X", puffin.subEventID)) soc=\(puffin.batteryPercent.map { String(format: "%.1f%%", $0) } ?? "nil") serial=\(puffin.serial ?? "nil")")
            } else if let statusPacket = WhoopStatusPacket.decode(inner) {
                pendingPipelineDiagnostics.recordDecoded("status_event")
                if statusPacket.envelopeComplete {
                    handleStatusPacket(statusPacket)
                } else {
                    pendingPipelineDiagnostics.recordRejected("status_incomplete_envelope")
                }
            } else if let packet = BandHardwareEventPacket.decode(inner) {
                pendingPipelineDiagnostics.recordDecoded("hardware_event")
                pendingNativeRoutes.recordEvent(packet, at: Date())
                publishNativeRoutes()
                handleHardwareEventPacket(packet, innerType: type)
            }
        }

        // R16 raw ECG has a distinct live layout and its own verified decoder.
        // Preserve the original type-43 payload; do not reinterpret raw codes
        // as R17 filtered ECG or publish HR/HRV from them.
        if uuid == BandUUID.data, type == 0x2B, inner.count >= 2, inner[1] == 16 {
            handledDataType = true
            if let packet = MGRawECGPacket.decodeVerifiedInner(inner),
               Self.isPersistableRevisionFrame(inner) {
                _ = pendingNativeDeepTelemetry.ingest(inner)
                pendingPipelineDiagnostics.recordDecoded("type43_r16_" + packet.wireSignalShape.rawValue)
                if let revisionSource = activeRevisionDeviceID {
                    queuePendingRevisionFrame(inner, source: revisionSource)
                    if drainStartedAt == nil {
                        scheduleLiveRevisionFlushIfNeeded(
                            delay: 0.5,
                            immediate: pendingRevisionEntries.count >= Self.liveRevisionFlushThreshold
                        )
                    }
                }
            } else {
                pendingPipelineDiagnostics.recordRejected("type43_r16_invalid")
            }
        }
        if uuid == BandUUID.data, type == 0x2B,
           let packet = MGEcgPacket.decodeVerifiedInner(inner),
           Self.isPersistableRevisionFrame(inner) {
            _ = pendingNativeDeepTelemetry.ingest(inner)
            pendingPipelineDiagnostics.recordDecoded("type43_ecg")
            // Additional signal-shape evidence; preserve the existing route
            // count and passive R17 record semantics.
            pendingPipelineDiagnostics.recordDecoded("type43_r17_" + packet.wireSignalShape.rawValue)
            handledDataType = true
            if !packet.samples.isEmpty {
                passiveECG = packet
                pendingNativeRoutes.recordECG(packet, at: Date())
                publishNativeRoutes()
            }
            if let revisionSource = activeRevisionDeviceID {
                queuePendingRevisionFrame(inner, source: revisionSource)
                if drainStartedAt == nil {
                    scheduleLiveRevisionFlushIfNeeded(
                        delay: 0.5,
                        immediate: pendingRevisionEntries.count >= Self.liveRevisionFlushThreshold
                    )
                }
            }
        }
        if uuid == BandUUID.data, type == 0x2B, !handledDataType {
            pendingPipelineDiagnostics.recordRejected("type43_unrecognized")
        }

        if type == BandPacket.historicalData {
            if historicalRecordFrames == 0, let dispatched = historyRequestDispatchedAt {
                performanceMetrics.firstHistoryRecordLatencySeconds = Date().timeIntervalSince(dispatched)
            }
            historicalRecordFrames += 1
            if historicalRecordFrames == 1 {
                resumeDeferredHistoryStartupControls()
            }
        }
        if countedHistoryFrame || type == BandPacket.historicalData || type == BandPacket.metadata {
            drainFrames += 1
            lastFrameAt = Date()
        }
        if type == BandPacket.realtimeData {
            guard let env = Type40HeartRate.parseEnvelope(inner) else {
                pendingPipelineDiagnostics.recordRejected("type40_invalid")
                return
            }
            handleType40Envelope(env, captureNotificationTime: captureNotificationTime,
                qualifiesOffBodyResume: uuid == BandUUID.data && decodedHistory == nil && drainStartedAt == nil)
        } else if type == BandPacket.historicalData {
            if inner.count > 1 {
                pendingHistoryVersionCounts[Int(inner[1]), default: 0] += 1
            }
            // Observe the shared Gen5 sequence cursor BEFORE subtype returns so
            // interleaved v20/v21/v22/v26 packets do not create false sequence gaps.
            let revisionIsVerified = inner.count >= 13 && inner[1] != 18 &&
                Self.isPersistableRevisionFrame(inner)
            if revisionIsVerified, let header = V18Decoder.header(of: inner) {
                recordDedupTracker.observeGlobalSequenceHeader(
                    recordIndex: header.recordIndex, unix: Int(header.unix),
                    revision: header.version, subsecQ15: header.subsecQ15
                )
                publishHistorySequenceProgress(recordIndex: header.recordIndex)
            }
            // Waveform reconstruction and optical scoring use committed evidence.
            if revisionIsVerified, inner[1] == 20 || inner[1] == 26 {
                guard let revisionSource = activeRevisionDeviceID else {
                    historyPersistenceStalled = true
                    pendingPipelineDiagnostics.recordRejected("optical_source_unresolved")
                    return
                }
                queuePendingRevisionFrame(inner, source: revisionSource)
                burstUniqueValidatedCount += 1
                pendingPipelineDiagnostics.recordDecoded("v\(inner[1])")
                return
            }
            if revisionIsVerified, inner[1] == 24 {
                guard let revisionSource = activeRevisionDeviceID else {
                    historyPersistenceStalled = true
                    pendingPipelineDiagnostics.recordRejected("v24_source_unresolved")
                    return
                }
                queuePendingRevisionFrame(inner, source: revisionSource)
                burstUniqueValidatedCount += 1
                pendingPipelineDiagnostics.recordDecoded("v24")
                return
            }
            // OpenStrap: v26, v21, v20, and v22 are optical waveform, IMU, or
            // research telemetry records, NOT 1 Hz RR/HR biometric summaries.
            // Recognize them without inventing heartbeats or marking frames undecodable.
            let historicalIMU = Gen5IMUBuffer.decode(inner)
            if let imu = historicalIMU {
                pendingIMUClassifierEvidence.ingest(imu)
                pendingPipelineDiagnostics.recordDecoded("v21_hist", rawIMUUnix: Int(imu.unix))
            }
            let historicalEcg = MGEcgPacket.decodeVerifiedInner(inner)
            if let ecg = historicalEcg, !ecg.samples.isEmpty {
                passiveECG = ecg
                pendingPipelineDiagnostics.recordDecoded("r17_ecg_hist")
                pendingNativeRoutes.recordECG(ecg, at: Date())
                publishNativeRoutes(force: true)
            }
            if revisionIsVerified, pendingNativeDeepTelemetry.ingest(inner) || historicalEcg != nil {
                guard let revisionSource = activeRevisionDeviceID else {
                    historyPersistenceStalled = true
                    return
                }
                queuePendingRevisionFrame(inner, source: revisionSource)
                burstUniqueValidatedCount += 1
                if inner.count > 1 && historicalIMU == nil {
                    switch Int(inner[1]) {
                    case 16: pendingPipelineDiagnostics.recordDecoded("v16")
                    case 17: pendingPipelineDiagnostics.recordDecoded("v17")
                    case 20: pendingPipelineDiagnostics.recordDecoded("v20")
                    case 22: pendingPipelineDiagnostics.recordDecoded("v22")
                    case 26: pendingPipelineDiagnostics.recordDecoded("v26")
                    default: pendingPipelineDiagnostics.recordDecoded("historical_deep")
                    }
                }
                return
            }
            guard inner.count == 112,
                  let sample = decodedHistory == nil ? V18Decoder.decode(inner) : decodedHistory?.sample else {
                pendingHistoryUndecodableFrames += 1
                unknownRecordCount += 1
                ingestQuarantineLedger.recordUndecodedFrame(reason: .invalidVersion)
                ingestQuarantined = ingestQuarantineLedger.shouldRefuseBackfill
                let histVer = inner.count > 1 ? Int(inner[1]) : -1
                pendingPipelineDiagnostics.recordRejected("v\(histVer)_undecodable")
                return
            }
            pendingPipelineDiagnostics.recordDecoded("v18")
            let dedupVerdict = recordDedupTracker.evaluate(sample)
            publishHistorySequenceProgress(recordIndex: sample.header.recordIndex)
            switch dedupVerdict {
            case .duplicate:
                duplicatePacketCount = recordDedupTracker.duplicateCount
                performanceMetrics.duplicatePacketCount = duplicatePacketCount
                if duplicatePacketCount == 1 || duplicatePacketCount.isMultiple(of: 256) {
                    BLEDiagnosticLog.shared.log("duplicate history records=\(duplicatePacketCount) gen=\(historySyncGeneration)")
                }
                return
            case .upgradeRicher:
                richerRetransmissionCount = recordDedupTracker.richerRetransmissionCount
                performanceMetrics.richerRetransmissionCount = richerRetransmissionCount
                burstUniqueValidatedCount += 1
            case .acceptNew:
                burstUniqueValidatedCount += 1
            }
            guard capturedSamples.retainedCount < Self.historyPassRecordLimit,
                  capturedSamples.append(sample) else {
                stopHistoryAtCapacity("decoded record budget")
                return
            }
            performanceMetrics.receivedRecords = capturedSamples.count
            performanceMetrics.peakHistoryBufferRecords = max(performanceMetrics.peakHistoryBufferRecords, capturedSamples.retainedCount)
            drainCoverage.ingest(sample)
            offloadStepDiagnostics.observe(unix: sample.unix, counter: sample.stepCounter, wearing: sample.wearing)
            if !drainDiagnosticsTruncated {
                if memoryPressureRelief == nil && drainDiagnosticSamples.count < Self.historyDiagnosticLimit {
                    drainDiagnosticSamples.append(sample)
                } else {
                    drainDiagnosticSamples = []
                    drainDiagnosticsTruncated = true
                }
            }
            if !sample.rrIntervalsMS.isEmpty { pendingHistoryRRRecords += 1 }
            let declared = Int(inner[15])
            if declared <= 4 {
                pendingHistoryRRDeclared += declared
                pendingHistoryRRAccepted += sample.rrIntervalsMS.count
                pendingHistoryRRRejected += declared - sample.rrIntervalsMS.count
            } else {
                pendingHistoryRRRejected += 1 // malformed count byte
            }
        } else if type == BandPacket.metadata, inner.count >= 3 {
            pendingPipelineDiagnostics.recordDecoded("history_meta")
            if inner[2] == BandPacket.historyStart {
                historyBurstAccounting.begin()
            } else if inner[2] == BandPacket.historyEnd, inner.count >= 21 {
                let strapClockUnix = Int(
                    UInt32(inner[3])
                        | (UInt32(inner[4]) << 8)
                        | (UInt32(inner[5]) << 16)
                        | (UInt32(inner[6]) << 24)
                )
                if strapClockUnix >= 1_700_000_000 {
                    lastClockDriftObservation = clockDriftDetector.observe(
                        phoneUnix: Int(Date().timeIntervalSince1970),
                        strapUnix: strapClockUnix,
                        isOffloadActive: true
                    )
                }
                // WHOOP 5: eight-byte end_data token at absolute frame[21:29].
                // Keep the complete token: a truncated ACK can stall backfill.
                let token = Array(inner[13..<21])
                let expected = UInt32(inner[9]) | (UInt32(inner[10]) << 8) | (UInt32(inner[11]) << 16) | (UInt32(inner[12]) << 24)
                let transport = historyBurstAccounting.seal()
                let observed = transport.total
                let burstUndecodable = pendingHistoryUndecodableFrames - lastBurstUndecodableCount
                let burstUnique = burstUniqueValidatedCount
                let hadCorrupt = burstCorruptBytes
                lastBurstUndecodableCount = pendingHistoryUndecodableFrames
                burstUniqueValidatedCount = 0
                burstCorruptBytes = false

                let markerIdentity = Self.bareHistoryEndIdentity(
                    end: inner, transport: transport, hadUndecodable: burstUndecodable > 0, hadCorrupt: hadCorrupt)
                let bareRetry = markerIdentity != nil
                if historyBurstValidationToken == token, bareRetry { return }
                let repeatedBareEnd = markerIdentity != nil && previousBareHistoryEnd == markerIdentity
                previousBareHistoryEnd = markerIdentity
                if historyBurstValidationToken != nil, !bareRetry {
                    recoverHistoryTransfer(reason: "Overlapping history burst while validating the prior token")
                    return
                }
                let connectedDevice = peripheral?.identifier.uuidString ?? historyTestPeer
                let verifiedDevice = connectedDevice.flatMap { $0 == activeRevisionDeviceID && hrBondConfirmed ? $0 : nil }
                if bareRetry, historySequenceRecoveryToken == token, let device = verifiedDevice,
                   let writer = captureWriter, !historyPersistenceStalled, pendingHistoryFlushes == 0,
                   historicalRecordFrames == 0, capturedSamples.count == lastChunkCount,
                   !transferIntegrityTracker.hasUnrecoverableMissing {
                    historyBurstValidationToken = token
                    persistHistoryChunk(token: token, writer: writer, allowHardwareAck: true,
                                        burst: .marker(device: device, link: historyReceiptLink, end: Data(inner)))
                    return
                }

                let priorTransferReason = transferIntegrityTracker.incompleteReason
                let endDecision = transferIntegrityTracker.noteHistoryEnd(
                    token: token,
                    declaredExpectedFrames: expected,
                    transport: transport,
                    uniqueValidatedRecords: burstUnique,
                    burstHadUndecodableV18: burstUndecodable > 0,
                    burstHadCorruptBytes: hadCorrupt
                )
                switch endDecision {
                case .ignoreDuplicateInFlight, .ignoreAlreadyAcknowledged:
                    BLEDiagnosticLog.shared.log("ignoring duplicate HISTORY_END token=\(token.map { String(format: "%02x", $0) }.joined()) gen=\(historySyncGeneration)")
                    return
                case .persistOnlyIncomplete(let deficit, let allowRetryRecovery):
                    missingPacketCount = transferIntegrityTracker.missingPacketCount
                    packetGapCount = missingPacketCount + sequenceGapCount
                    performanceMetrics.missingPacketCount = missingPacketCount
                    if incompleteHistoryReason == nil || incompleteHistoryReason == priorTransferReason
                        || incompleteHistoryReason?.hasPrefix("Unresolved sequence gap(s): ") == true {
                        incompleteHistoryReason = transferIntegrityTracker.incompleteReason
                    }
                    hasIncompleteHistory = true
                    UserDefaults.standard.set(true, forKey: Keys.incompleteHistory)
                    BLEDiagnosticLog.shared.log("historyBurst INCOMPLETE declared=\(expected) observed=\(observed) distinct=\(transport.distinctFrames) records=\(transport.historicalRecords) events=\(transport.hardwareEvents) logs=\(transport.consoleLogs) puffin=\(transport.puffinEvents) candidateTotal=\(transport.candidateTotal) \(transport.typeSummary) scoped=\(transport.hasScopedBurst) decoded=\(burstUnique) deficit=\(deficit) retry=\(allowRetryRecovery) — withholding ACK")
                    if let writer = captureWriter {
                        persistHistoryChunk(token: token, writer: writer, allowHardwareAck: false)
                    }
                    if allowRetryRecovery, peripheral != nil {
                        let markerRetry = Self.isSequenceRecoveryMarkerRetry(
                            priorToken: historySequenceRecoveryToken, token: token,
                            declaredExpectedFrames: expected, transport: transport,
                            hadUndecodable: burstUndecodable > 0, hadCorruptBytes: hadCorrupt)
                        if !markerRetry { historySequenceRecoveryToken = nil }
                        let reason = repeatedBareEnd
                            ? "Band repeated history END without a payload"
                            : "history burst had missing or corrupt frames"
                        // A correlated abort can keep a responsive link even
                        // when this marker has no receipt and can never trim.
                        recoverHistoryTransfer(reason: reason,
                                               retainLinkAfterConfirmedAbort: markerRetry || repeatedBareEnd)
                    }
                case .persistAndAcknowledge(let allowHardwareAck, _):
                    missingPacketCount = transferIntegrityTracker.missingPacketCount
                    packetGapCount = missingPacketCount + sequenceGapCount
                    performanceMetrics.missingPacketCount = missingPacketCount
                    performanceMetrics.recoveredPacketCount = historyRecoveredPacketCount
                    let transferReason = transferIntegrityTracker.incompleteReason
                    if let priorTransferReason, incompleteHistoryReason == priorTransferReason,
                       transferReason != priorTransferReason {
                        incompleteHistoryReason = transferReason ?? historySequenceGapReason
                    }
                    BLEDiagnosticLog.shared.log("historyBurst VALID declared=\(expected) observed=\(observed) distinct=\(transport.distinctFrames) records=\(transport.historicalRecords) events=\(transport.hardwareEvents) logs=\(transport.consoleLogs) puffin=\(transport.puffinEvents) candidateTotal=\(transport.candidateTotal) \(transport.typeSummary) decoded=\(burstUnique) allowAck=\(allowHardwareAck) gen=\(historySyncGeneration)")
                    guard let writer = captureWriter else {
                        historyPersistenceStalled = true
                        transferIntegrityTracker.markTokenPersistenceOrAckFailed(
                            token, reason: "Capture writer unavailable before ACK")
                        finishCompletedDrainIfReady()
                        return
                    }
                    guard allowHardwareAck, let device = verifiedDevice,
                          !transferIntegrityTracker.hasUnrecoverableMissing, !historyPersistenceStalled else {
                        persistHistoryChunk(token: token, writer: writer)
                        if peripheral != nil { recoverHistoryTransfer(reason: "Unverified history burst or device") }
                        return
                    }
                    let currentEpoch = recordDedupTracker.currentEpoch
                    var gaps: [UInt32: HistorySequenceWindow] = [:]
                    for (key, window) in recordDedupTracker.gapWindows where key.epoch == currentEpoch {
                        gaps[key.recordIndex] = window
                    }
                    let receipt = HistoryBurstReceipt(
                        device: device, link: historyReceiptLink, capture: writer.url.lastPathComponent,
                        end: Data(inner), frameDigests: transport.frameDigests, epoch: currentEpoch, gaps: gaps,
                        unboundedGaps: gaps.count != recordDedupTracker.sequenceGapCount
                    )
                    historyBurstValidationToken = token
                    persistHistoryChunk(token: token, writer: writer, allowHardwareAck: true,
                                        burst: .validated(receipt, frames: transport.v18Frames))
                }
            } else if inner[2] == 3, drainStartedAt != nil {
                // Completion can be delivered before the queued ATT callback.
                historyCompletionReceived = true
                finishCompletedDrainIfReady()
            }
        } else if let cmdResult = BandCommandResult.decode(inner) {
            if firmwareBLELease != nil {
                receiveFirmwareBLEReply(inner, uuid: uuid)
                return
            }
            pendingPipelineDiagnostics.recordDecoded("command_response")
            lastCommandResponse = cmdResult
            // GET_DATA_RANGE can emit PENDING (0x02) then SUCCESS (0x01)
            // with the same origin sequence. Do not consume the exchange,
            // increment failure counters, or release the history request gate.
            if cmdResult.isPending && [
                BandCommand.getDataRange.rawValue,
                BandCommand.sendHistoricalData.rawValue,
                BandCommand.abortHistoricalTransmits.rawValue,
                BandCommand.historicalDataResult.rawValue,
                BandCommand.getClock.rawValue,
                BandCommand.getClockGen5.rawValue
            ].contains(cmdResult.commandOpcode) {
                if uuid == BandUUID.commandFrom, hrBondConfirmed, drainStartedAt != nil,
                   historyAbortReason == nil, cmdResult.commandOpcode == BandCommand.getDataRange.rawValue {
                    _ = historyRangePreflight?.notePending(sequence: cmdResult.originSequence)
                }
                BLEDiagnosticLog.shared.log("history command pending cmd=\(cmdResult.commandName) seq=\(cmdResult.originSequence) gen=\(historySyncGeneration)")
                return
            }
            if uuid == BandUUID.commandFrom {
                noteHistoryCommandResponse(cmdResult)
                noteContactClockReanchorResponse(cmdResult, inner: inner)
                if hrBondConfirmed,
                   clockPreflightPendingHistoryStart,
                   clockPreflightConnectionGeneration == connectionGeneration,
                   let expectedOp = clockPreflightOpcode,
                   cmdResult.commandOpcode == expectedOp,
                   cmdResult.resultCode != 0x02, // pending is not a final response
                   clockPreflightExchange?.receive(sequence: cmdResult.originSequence, success: cmdResult.isSuccess) == true {
                    clockPreflightResponse = cmdResult.isSuccess
                        ? Gen5ClockResponse.decodeFromCommandResponse(inner) : nil
                    completeClockPreflightIfReady()
                }
            }
            if cmdResult.commandOpcode == BandCommand.setIMUStream.rawValue {
                pendingPipelineDiagnostics.recordIMUCommandResult(success: cmdResult.isSuccess)
                if cmdResult.isSuccess && rawIMUCaptureActive {
                    rawIMUCaptureStatus = "Band ACKed IMU command — awaiting actual 0x2B/0x33/0x34 frames..."
                }
            }
            if cmdResult.isSuccess,
               (cmdResult.commandOpcode == BandCommand.stopRawData.rawValue ||
                (cmdResult.commandOpcode == BandCommand.setIMUStream.rawValue && rawIMUStopLastSentSeq == cmdResult.originSequence)) {
                if let peerID = stressDeviceID ?? peripheral?.identifier.uuidString,
                   UserDefaults.standard.string(forKey: Keys.pendingIMUStopDevice) == peerID {
                    UserDefaults.standard.removeObject(forKey: Keys.pendingIMUStopDevice)
                }
                rawIMUStopLastSentSeq = nil
            }
            if !cmdResult.isSuccess {
                commandFailureCount += 1
                if (cmdResult.commandOpcode == BandCommand.setIMUStream.rawValue ||
                    (cmdResult.commandOpcode == BandCommand.startRawData.rawValue && rawIMUStartLastSentSeq == cmdResult.originSequence)) {
                    imuProducerActive = false
                    if rawIMUCaptureActive {
                        rawIMUCaptureStatus = "\(cmdResult.commandName) rejected (code \(cmdResult.resultCode))."
                    }
                }
                if cmdResult.commandOpcode == BandCommand.setIMUStream.rawValue,
                   let sent = workoutIMULastSent, sent.sequence == cmdResult.originSequence,
                   sent.enabled == workoutIMURequested {
                    workoutIMURequested = false
                    workoutIMURejectedState = sent.enabled
                    workoutIMURetryAfter = Date().addingTimeInterval(5)
                    liveWorkoutStepAccumulator.interrupt()
                    liveWorkoutSteps = nil
                    workoutIMULastSent = nil
                }
            }
            BLEDiagnosticLog.shared.log(
                "commandResponse cmd=\(cmdResult.commandName) seq=\(cmdResult.originSequence) result=\(cmdResult.resultCode)"
            )
            if cmdResult.commandOpcode == BandCommand.getDataRange.rawValue {
                // Range replies from a retired transfer, the wrong route,
                // or duplicate sequences cannot mutate clock/frontier/dating
                // or CRC-gate state. GET_DATA_RANGE is issued only by this
                // drain's preflight. Keep the raw response in diagnostics.
                guard uuid == BandUUID.commandFrom, drainStartedAt != nil,
                      historyAbortReason == nil,
                      historyRangePreflight?.receive(sequence: cmdResult.originSequence) == true else {
                    pendingPipelineDiagnostics.recordRejected("history_range_uncorrelated")
                    BLEDiagnosticLog.shared.log("ignored uncorrelated history range seq=\(cmdResult.originSequence) gen=\(historySyncGeneration)")
                    return
                }
                let body = Array(inner.dropFirst(5))
                if cmdResult.isSuccess, let response = DataRangeResponse.decode(body) {
                    _ = dataRangeCrcGate.recordSuccess()
                    lastDataRangeResponse = response
                    if response.hasUsableRange {
                        historyRangePages = response.validatedPagesBehind
                        historyRangeUsedRecords = Int(response.usedRecords)
                        historyZeroRangeReceipt = emptyRangeObservationFence.observeZeroRange(
                            identity: currentForegroundReceiptIdentity, pages: historyRangePages,
                            usedRecords: historyRangeUsedRecords)
                        dataRangeFallbackDater.setDataRange(response)
                    } else {
                        historyRangePages = nil
                        historyRangeUsedRecords = nil
                        dataRangeFallbackDater.setDataRange(nil)
                        BLEDiagnosticLog.shared.log("getDataRange unusable rev=\(response.revision) validGeometry=\(response.hasValidRingGeometry) write=\(response.writePage) trim=\(response.trimPage) total=\(response.totalPages)")
                    }
                    BLEDiagnosticLog.shared.log("getDataRange decoded: write=\(response.writePage) trim=\(response.trimPage) behind=\(response.pagesBehind) used=\(response.usedRecords) usableRange=\(response.hasUsableRange) newest=\(response.newestUnix ?? 0)")
                    if response.hasUsableRange, let newest = response.newestUnix {
                        let obs = clockDriftDetector.observe(
                            phoneUnix: Int(Date().timeIntervalSince1970),
                            strapUnix: newest,
                            isOffloadActive: true
                        )
                        lastClockDriftObservation = obs
                        // Ignore a future-dated / implausible band clock instead of
                        // trusting its range. A future strap newest would otherwise
                        // make StuckStrapDetector report a false "stuck strap" and
                        // re-initiate the historical drain repeatedly.
                        if let accepted = HistoryFrontierClock.acceptedStrapNewest(
                            reported: newest, reference: Date().timeIntervalSince1970) {
                            strapReportedNewestUnix = accepted
                            if obs.isCrystalDriftPlausible {
                                dataRangeFallbackDater.noteRtcSynchronized()
                            } else {
                                _ = dataRangeFallbackDater.noteRtcFailure()
                            }
                        } else {
                            strapReportedNewestUnix = nil
                            _ = dataRangeFallbackDater.noteRtcFailure()
                            BLEDiagnosticLog.shared.log("getDataRange ignored future/implausible strap clock newest=\(newest)")
                        }
                    } else {
                        strapReportedNewestUnix = nil
                        _ = dataRangeFallbackDater.noteRtcFailure()
                    }
                    fallbackDatingActive = dataRangeFallbackDater.isFallbackDatingEnabled
                } else {
                    _ = dataRangeCrcGate.recordFailure()
                }
                // Apply the decoded range/dating evidence before waking the
                // request gate. Either ATT/reply ordering is supported.
                scheduleConfirmedHistoryStart()
            } else if cmdResult.commandOpcode == BandCommand.rebootStrap.rawValue {
                if cmdResult.isSuccess {
                    rebootExpectedDisconnect = true
                    isRebooting = true
                    rebootMessage = "WHOOP acknowledged reboot. Restarting hardware..."
                } else {
                    isRebooting = false
                    rebootMessage = "WHOOP refused reboot command (result code \(cmdResult.resultCode))"
                }
            } else if cmdResult.commandOpcode == BandHaptics.alarmOpcode ||
                      cmdResult.commandOpcode == BandHaptics.disableOpcode {
                guard uuid == BandUUID.commandFrom,
                      !cmdResult.isPending,
                      let pending = alarmAwaitingConfirmation,
                      pending.opcode == cmdResult.commandOpcode,
                      pending.generation == connectionGeneration,
                      pending.deviceID == (stressDeviceID ?? peripheral?.identifier.uuidString ?? ""),
                      alarmCommandExchange?.receive(sequence: cmdResult.originSequence, success: cmdResult.isSuccess) == true else {
                    pendingPipelineDiagnostics.recordRejected("alarm_uncorrelated_response")
                    return
                }
                alarmConfirmationDeadline?.cancel()
                alarmConfirmationDeadline = nil
                alarmAwaitingConfirmation = nil
                alarmWritePending = false
                if cmdResult.isSuccess {
                    let confirmedEpoch = pending.isArmed ? pending.targetEpoch : nil
                    WakeAlarm.confirmBandAlarm(
                        deviceID: pending.deviceID,
                        generation: pending.generation,
                        epoch: confirmedEpoch
                    )
                    nextBandAlarm = pending.targetDate
                    syncedAlarmMinutes = WakeAlarm.isEnabled ? WakeAlarm.wakeMinutes : nil
                    syncedAlarmEpoch = confirmedEpoch
                    alarmWasDisabled = !pending.isArmed
                    let hasCurrentAuthenticatedChannel = hrBondConfirmed && pendingPairID == nil &&
                        (simulatedCommandChannelForTesting || (peripheral?.state == .connected && commandCharacteristic != nil))
                    currentAlarmAcknowledgement = hasCurrentAuthenticatedChannel && !pending.deviceID.isEmpty &&
                        pending.isArmed && pending.opcode == BandHaptics.alarmOpcode ? pending : nil
                    bandAlarmMessage = pending.targetDate.map {
                        "Band acknowledged alarm for " + $0.formatted(date: .abbreviated, time: .shortened) + ". Live readback is unavailable."
                    } ?? "Band acknowledged alarm cancellation. Live readback is unavailable."
                    let updatedNext = WakeAlarm.nextEffectiveWakeDate()
                    let updatedEpoch = updatedNext.map { Int($0.timeIntervalSince1970) }
                    if updatedEpoch != confirmedEpoch { syncWakeAlarm(force: true) }
                } else {
                    currentAlarmAcknowledgement = nil
                    WakeAlarm.bandConfirmedEpoch = nil
                    syncedAlarmEpoch = nil
                    bandAlarmMessage = "Band refused alarm command (code \(cmdResult.resultCode)). Phone alert remains active."
                }
            }
        }
    }

    private func refreshNativeSensorSnapshot() {
        nativeSensorSnapshot = NativeSensorSnapshot.build(
            latestSample: retainedHistoricalSamples.last,
            statusPacket: lastStatusPacket,
            statusObservedAt: lastStatusObservedAt,
            fallbackWristState: wristState,
            fallbackWristObservedAt: lastWristStateChangeAt
        )
    }

    private func handleStatusPacket(_ packet: WhoopStatusPacket) {
        let now = Date()
        lastStatusPacket = packet
        lastStatusObservedAt = now
        if let mv = packet.batteryMV, (2500...4500).contains(mv) {
            batteryVoltageMV = mv
        }
        if let condWrist = packet.conditionWristStateRaw {
            conditionWristStateRaw = condWrist
        }
        if let pct = packet.batteryPercent, pct.isFinite, (0...100).contains(pct) {
            recordBattery(pct, source: .statusPacket, at: now)
            BLEDiagnosticLog.shared.log("statusPacket battery=\(pct)% tenths=\(packet.rawBatteryTenths ?? 0) mv=\(packet.batteryMV.map(String.init) ?? "nil")")
        }
        if let charging = packet.isCharging {
            applyChargingState(charging, source: "status packet")
        }
        if packet.contactState != .unknown {
            applyWearingStateTransition(packet.contactState, source: "statusPacket (raw=0x\(String(format: "%04X", packet.wristStateRaw ?? 0)))")
        }
        if let pages = packet.conditionPagesBehind {
            emptyRangeObservationFence.noteStatusPages(pages)
            conditionPagesBehind = pages
            if pages > 0, status.isReady, drainStartedAt == nil, !historyPersistenceStalled, !isSavingHistory {
                let syncCooldown = lastSyncAttempt.map { now.timeIntervalSince($0) >= HistorySyncPolicy.foregroundSeconds } ?? true
                let triggerCooldown = lastConditionBacklogSyncAt.map { now.timeIntervalSince($0) >= HistorySyncPolicy.foregroundSeconds } ?? true
                // A new positive status backlog outranks only an actual
                // ordinary hold. Manual, urgent and other existing paths are
                // unchanged; beginDrain consumes the queued intent normally.
                let releasesOrdinaryHold = ordinaryForegroundHoldArmed
                    && historyForegroundActive && foregroundHistoryIntent.pendingAt != nil
                    && currentForegroundReceiptIdentity != nil
                    && cleanForegroundReceipt?.identity == currentForegroundReceiptIdentity
                if releasesOrdinaryHold || (syncCooldown && triggerCooldown) {
                    lastConditionBacklogSyncAt = now
                    BLEDiagnosticLog.shared.log("statusPacket conditionPagesBehind=\(pages); triggering backlog sync")
                    readHistory()
                }
            }
        }
        refreshNativeSensorSnapshot()
    }

    static func isPersistableRevisionFrame(_ inner: [UInt8]) -> Bool {
        HistoryDatabase.isPersistableRevisionFrame(inner)
    }

    struct OpticalBurstReconciliationLedger {
        private(set) var currentEpoch: UInt64 = 0
        private var liveV26: [UInt32: (epoch: UInt64, candidate: V26RespiratoryEvidence.Candidate)] = [:]
        private var liveV20: [UInt32: (epoch: UInt64, candidate: V20OpticalRespiratoryEvidence.Candidate)] = [:]

        mutating func reset() {
            currentEpoch &+= 1
            liveV26.removeAll()
            liveV20.removeAll()
        }

        mutating func recordLive(
            v26 incomingV26: [V26RespiratoryEvidence.Candidate],
            v20 incomingV20: [V20OpticalRespiratoryEvidence.Candidate] = []
        ) {
            guard !incomingV26.isEmpty || !incomingV20.isEmpty else { return }
            currentEpoch &+= 1
            let epoch = currentEpoch
            for item in incomingV26 { liveV26[item.endUnix] = (epoch, item) }
            for item in incomingV20 { liveV20[item.endUnix] = (epoch, item) }
        }

        mutating func reconcile(
            authoritativeV26: [V26RespiratoryEvidence.Candidate],
            authoritativeV20: [V20OpticalRespiratoryEvidence.Candidate],
            minLiveEpochExclusive: UInt64,
            maxPerRevision: Int = 2048
        ) -> (v26: [V26RespiratoryEvidence.Candidate], v20: [V20OpticalRespiratoryEvidence.Candidate]) {
            liveV26 = liveV26.filter { $0.value.epoch > minLiveEpochExclusive }
            liveV20 = liveV20.filter { $0.value.epoch > minLiveEpochExclusive }

            var mergedV26: [UInt32: V26RespiratoryEvidence.Candidate] = [:]
            for item in authoritativeV26 { mergedV26[item.endUnix] = item }
            for (endUnix, entry) in liveV26 { mergedV26[endUnix] = entry.candidate }

            var mergedV20: [UInt32: V20OpticalRespiratoryEvidence.Candidate] = [:]
            for item in authoritativeV20 { mergedV20[item.endUnix] = item }
            for (endUnix, entry) in liveV20 { mergedV20[endUnix] = entry.candidate }

            return (
                Array(mergedV26.values.sorted { $0.endUnix < $1.endUnix }.suffix(maxPerRevision)),
                Array(mergedV20.values.sorted { $0.endUnix < $1.endUnix }.suffix(maxPerRevision))
            )
        }
    }

    private func mergeCompletedOpticalBursts(_ incoming: [V26RespiratoryEvidence.Candidate]) {
        guard !incoming.isEmpty else { return }
        opticalBurstLedger.recordLive(v26: incoming)
        var byEnd: [UInt32: V26RespiratoryEvidence.Candidate] = [:]
        for item in completedOpticalBursts { byEnd[item.endUnix] = item }
        for item in incoming { byEnd[item.endUnix] = item }
        completedOpticalBursts = Array(byEnd.values.sorted { $0.endUnix < $1.endUnix }.suffix(2048))
    }

    private func mergeCompletedV20OpticalBursts(_ incoming: [V20OpticalRespiratoryEvidence.Candidate]) {
        guard !incoming.isEmpty else { return }
        opticalBurstLedger.recordLive(v26: [], v20: incoming)
        var byEnd: [UInt32: V20OpticalRespiratoryEvidence.Candidate] = [:]
        for item in completedV20OpticalBursts { byEnd[item.endUnix] = item }
        for item in incoming { byEnd[item.endUnix] = item }
        completedV20OpticalBursts = Array(byEnd.values.sorted { $0.endUnix < $1.endUnix }.suffix(2048))
    }

    private func reconcilePublishedOpticalBursts(
        authoritativeV26: [V26RespiratoryEvidence.Candidate],
        authoritativeV20: [V20OpticalRespiratoryEvidence.Candidate],
        minLiveEpochExclusive: UInt64
    ) {
        let reconciled = opticalBurstLedger.reconcile(
            authoritativeV26: authoritativeV26,
            authoritativeV20: authoritativeV20,
            minLiveEpochExclusive: minLiveEpochExclusive
        )
        completedOpticalBursts = reconciled.v26
        completedV20OpticalBursts = reconciled.v20
    }

    func hydrateRevisionEvidenceIfNeeded() {
        guard let deviceID = activeRevisionDeviceID else { return }
        guard !revisionHydrationInFlight else {
            revisionHydrationPending = true
            return
        }
        guard revisionHydratedDeviceID != deviceID else { return }
        hydrateRevisionEvidenceSnapshot(force: false)
    }

    private func hydrateRevisionEvidenceSnapshot(force: Bool) {
        guard let deviceID = activeRevisionDeviceID, !deviceID.isEmpty else { return }
        if !optionalHistoryLaneAvailable {
            revisionHydrationPending = revisionHydrationPending || force || revisionHydratedDeviceID != deviceID
            return
        }
        revisionHydrationPending = false
        revisionHydrationGeneration += 1
        let capturedGeneration = revisionHydrationGeneration
        let capturedBurstEpoch = opticalBurstLedger.currentEpoch
        let capturedDeviceID = deviceID
        let workoutDatabaseURL = archiveWriter.databaseURL
        let horizonSeconds = Int64(PhysiologicalFeatureProvider.maxRetainedSeconds)
        let sleepEndUnix = (summary?.sleepSessions ?? []).map { $0.endUnix }.max() ?? 0
        let activityEndUnix = (summary?.activities ?? []).map { $0.endUnix }.max() ?? 0
        let maxAnchorUnix = max(retainedHistoricalSamples.last?.unix ?? 0,
                                max(sleepEndUnix, activityEndUnix))
        let windowEnd: Int64? = maxAnchorUnix > 0 ? Int64(maxAnchorUnix) + 1 : nil
        let windowStart: Int64? = windowEnd.map { max(0, $0 - horizonSeconds) }
        revisionHydrationInFlight = true
        let cancellation = HistoryAnalysisCancellation()
        revisionHydrationCancellation = cancellation
        archiveWriter.revisionEvidenceWithOpticalBursts(
            source: capturedDeviceID,
            limitPerRevision: 36_000,
            windowStartUnix: windowStart,
            windowEndUnixExclusive: windowEnd,
            burstLimit: 2048,
            shouldContinue: { !cancellation.isCancelled }
        ) { [weak self] result in
            guard let self else { return }
            self.analysisQueue.async(qos: .utility) { [weak self] in
                var deep = NativeDeepTelemetry()
                var imu = NativeIMUClassifierEvidence()
                var latestEcg: MGEcgPacket?
                if case .success(let snapshot) = result {
                    for frame in snapshot.recentFrames {
                        if cancellation.isCancelled { break }
                        if let record = Gen5IMUBuffer.decode(frame) { imu.ingest(record) }
                        if let ecg = MGEcgPacket.decodeVerifiedInner(frame), !ecg.samples.isEmpty { latestEcg = ecg }
                        _ = deep.ingest(frame)
                    }
                }
                let telemetry = deep
                let imuEvidence = imu
                let ecg = latestEcg
                let hydratedContinuousWorkouts = (try? HistoryDatabase(url: workoutDatabaseURL).queryContinuousWorkouts(source: capturedDeviceID, limit: 128)) ?? []
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard self.revisionHydrationGeneration == capturedGeneration,
                          self.activeRevisionDeviceID == capturedDeviceID else {
                        return
                    }
                    self.persistedContinuousWorkouts = hydratedContinuousWorkouts
                    self.revisionHydrationInFlight = false
                    self.revisionHydrationCancellation = nil
                    if cancellation.isCancelled || !self.allowsHistoryResearch {
                        self.revisionHydrationPending = true
                        self.updateHistoryResearchAvailability()
                        return
                    }
                    // A retry arriving during the failed read must not be lost. A
                    // successful snapshot already satisfies a coalesced request.
                    // defer also handles successful snapshots with no recent frames.
                    defer { self.updateHistoryResearchAvailability() }
                    switch result {
                    case .success(let snapshot):
                        let hadPublishedBursts = !self.completedOpticalBursts.isEmpty || !self.completedV20OpticalBursts.isEmpty
                        self.revisionHydratedDeviceID = snapshot.imuBackfillPending ? nil : capturedDeviceID
                        let mappedCounts = Dictionary(uniqueKeysWithValues: snapshot.counts.map { (Int($0.key), $0.value) })
                        if self.durableRevisionFrameCounts != mappedCounts {
                            self.durableRevisionFrameCounts = mappedCounts
                        }
                        self.reconcilePublishedOpticalBursts(
                            authoritativeV26: snapshot.opticalV26Bursts,
                            authoritativeV20: snapshot.opticalV20Bursts,
                            minLiveEpochExclusive: capturedBurstEpoch
                        )
                        let hadIMUSummaries = !self.retainedIMUSummaries.isEmpty
                        self.retainedIMUSummaries = snapshot.imuSecondSummaries
                        self.retainedIMUSummariesDeviceID = capturedDeviceID
                        if snapshot.imuBackfillPending && self.historyForegroundActive {
                            // Yield between bounded migration slices and preserve HyperSync's
                            // cancellation, memory-pressure and transfer priority gates.
                            DispatchQueue.main.asyncAfter(deadline: .now() + Self.liveRevisionHydrationMinInterval) { [weak self] in
                                guard let self, self.historyForegroundActive,
                                      self.activeRevisionDeviceID == capturedDeviceID,
                                      self.revisionHydrationGeneration == capturedGeneration,
                                      !self.revisionHydrationInFlight,
                                      !self.historyRecoveryRunning, !self.isAnalyzingHistory else { return }
                                if self.allowsHistoryResearch && !self.historicalBackfillRunning {
                                    self.hydrateRevisionEvidenceIfNeeded()
                                } else {
                                    self.revisionHydrationPending = true
                                }
                            }
                        }
                        if !snapshot.recentFrames.isEmpty {
                            self.retainedDeepFrames = Array(snapshot.recentFrames.suffix(512))
                            self.retainedDeepFramesDeviceID = capturedDeviceID
                            if force || !self.nativeDeepTelemetry.hasAnyRecords {
                                if telemetry.hasAnyRecords {
                                    self.nativeDeepTelemetry = telemetry
                                }
                            }
                            self.completedIMUClassifierEvidence.merge(imuEvidence)
                            if let ecg, self.passiveECG == nil {
                                self.passiveECG = ecg
                            }
                        }
                        self.syncRecoveryAuditState()
                        if !snapshot.recentFrames.isEmpty || !snapshot.opticalV26Bursts.isEmpty || !snapshot.opticalV20Bursts.isEmpty || !snapshot.imuSecondSummaries.isEmpty || hadIMUSummaries || hadPublishedBursts {
                            self.refreshRetainedDeepEvidenceReports(
                                expectedDeviceID: capturedDeviceID,
                                expectedGeneration: capturedGeneration,
                                deepFrames: snapshot.recentFrames
                            )
                        }
                        BLEDiagnosticLog.shared.log("revisionEvidence hydrated source=\(capturedDeviceID) counts=\(mappedCounts) bursts=\(snapshot.opticalV26Bursts.count)/\(snapshot.opticalV20Bursts.count)")
                    case .failure(let error):
                        self.revisionHydratedDeviceID = nil
                        if error is CancellationError {
                            self.revisionHydrationPending = true
                            return
                        }
                        self.retainedIMUSummaries = []
                        self.retainedIMUSummariesDeviceID = nil
                        self.multimodalSleepReport = nil
                        self.reconcilePublishedOpticalBursts(
                            authoritativeV26: [],
                            authoritativeV20: [],
                            minLiveEpochExclusive: capturedBurstEpoch
                        )
                        self.respiratoryEvidenceSummary = nil
                        self.opticalRRComparison = nil
                        self.syncRecoveryAuditState()
                        BLEDiagnosticLog.shared.log("revisionEvidence hydrate failed: \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    private func syncBlockedRecoveryAudit(_ error: Error) {
        // The existing operation has already failed. Publish only the latest
        // matching incomplete audit; this cannot acknowledge or settle data.
        guard error is HistoryCorruptionRecovery.AuthorityBlocked else { return }
        syncRecoveryAuditState(blockedOnly: true)
    }

    func syncRecoveryAuditState(blockedOnly: Bool = false) {
        guard let audit = archiveWriter.lastRecoveryAudit,
              !blockedOnly || audit.outcome == .authorityBlocked else { return }
        if lastRecoveryAudit != audit {
            lastRecoveryAudit = audit
        }
        recoveryIncomplete = audit.incomplete
        if audit.incomplete {
            hasIncompleteHistory = true
            UserDefaults.standard.set(true, forKey: Keys.incompleteHistory)
            if incompleteHistoryReason == nil {
                incompleteHistoryReason = audit.reason ?? "Database recovery completed with partial or untagged captures"
            }
        }
    }

    private func refreshRetainedDeepEvidenceReports(
        expectedDeviceID: String,
        expectedGeneration: Int? = nil,
        deepFrames: [[UInt8]] = [],
        activitiesOverride: [ActivitySession]? = nil,
        testing: Bool = false
    ) {
        guard (testing || (optionalHistoryLaneAvailable && !isSavingHistory)),
              !deepReportRunning else {
            deepReportPending = true
            return
        }
        let samples = retainedHistoricalSamples
        guard !samples.isEmpty || !deepFrames.isEmpty else { return }
        deepReportPending = false
        deepReportRunning = true
        let cancellation = HistoryAnalysisCancellation()
        deepReportCancellation = cancellation
        let generationAtStart = expectedGeneration ?? revisionHydrationGeneration
        let archiveRevAtStart = archiveRevisionCounter
        let canonicalSleepGenAtStart = canonicalSleepGeneration
        let opticalBursts = completedOpticalBursts
        let v20OpticalBursts = completedV20OpticalBursts
        let sessions = summary?.sleepSessions ?? []
        let latestSleepSnapshot = summary?.latestSleepSession
        let expectedSessionID = latestSleepSnapshot?.lifecycleID
        let needOxygen = (oxygenWindowEvidence == nil
            || oxygenWindowEvidenceSessionID != expectedSessionID
            || oxygenWindowEvidenceArchiveRevision != archiveRevAtStart)
        let sleepPeriods = sessions.map {
            SleepPeriod(startUnix: $0.startUnix, endUnix: $0.endUnix - 1, quietFraction: 0, meanHR: 0, wakeEvents: $0.movementBouts)
        }
        let activities = activitiesOverride ?? summary?.activities ?? []
        let daysSnapshot = days
        let calendar = Calendar.current
        let imuEvidence = completedIMUClassifierEvidence
        let clockIsReliable = !isClockInvalidForContract && !fallbackDatingActive && !ingestQuarantined
        let rhythmCandidate = nativeDeepTelemetry.rhythm.candidate ?? liveIMURhythm.candidate
        let framesCopy = deepFrames
        let imuSummariesCopy = retainedIMUSummariesDeviceID == expectedDeviceID ? retainedIMUSummaries : []
        let workoutDatabaseURL = archiveWriter.databaseURL

        analysisQueue.async(qos: .utility) { [weak self] in
            var delivered = false
            defer {
                if !delivered {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.deepReportRunning = false
                        self.deepReportCancellation = nil
                        self.clearRetainedDeepBuffersIfIdle()
                        self.updateHistoryResearchAvailability()
                    }
                }
            }
            guard !cancellation.isCancelled else { return }
            let provider = PhysiologicalFeatureProvider.build(
                deviceID: expectedDeviceID,
                archiveRevision: archiveRevAtStart,
                hydrationGeneration: generationAtStart,
                samples: samples,
                deepFrames: framesCopy,
                clockReliable: clockIsReliable,
                persistedV20Bursts: v20OpticalBursts,
                persistedV26Bursts: opticalBursts,
                persistedIMUSummaries: imuSummariesCopy
            )
            guard !cancellation.isCancelled else { return }
            let latestSleep = latestSleepSnapshot ?? sessions.last
            let imuReport = imuEvidence.compare(samples: samples, sleep: sleepPeriods, activities: activities)
            let fusion = latestSleep.flatMap {
                OpticalRRFusionEvidence.evaluate(opticalBursts, samples: samples,
                                                  startUnix: $0.startUnix, endUnix: $0.endUnix)
            }
            let comparison = opticalBursts.last.map {
                OpticalRRRespirationComparison.compare($0, samples: samples)
            }
            let oxygen = needOxygen ? OxygenWindowEvidence.calculate(samples) : nil
            guard !cancellation.isCancelled else { return }
            let sleepShadow = latestSleep.flatMap {
                SleepStager.evaluateMultimodalShadow(
                    provider: provider,
                    deviceID: expectedDeviceID,
                    session: $0,
                    minArchiveRevision: archiveRevAtStart
                )
            }
            let respSummary = latestSleep.flatMap {
                RespiratoryEvidenceSummary.evaluate(
                    provider: provider,
                    deviceID: expectedDeviceID,
                    samples: samples,
                    session: $0,
                    minArchiveRevision: archiveRevAtStart
                )
            }
            let matchedDay = latestSleep.flatMap { session in
                DailyAnalysis.recoveryDay(for: session, in: daysSnapshot)
            } ?? daysSnapshot.last(where: { $0.state == "sleep" })
            let oxyAssessment = OxygenPipelineAssessment.assess(
                day: matchedDay,
                session: latestSleep,
                samples: samples,
                provider: provider,
                deviceID: expectedDeviceID
            )
            let activityReport = ActivityMotionIntelligence.evaluate(
                provider: provider,
                deviceID: expectedDeviceID,
                activities: activities,
                sleepSessions: sessions,
                rhythmCandidate: rhythmCandidate,
                minArchiveRevision: archiveRevAtStart
            )
            let continuousReport = provider.evaluateContinuousActivityAndGym(
                expectedDeviceID: expectedDeviceID,
                restingHR: matchedDay?.restingHR ?? 62.0,
                minArchiveRevision: archiveRevAtStart,
                deepFrames: framesCopy
            )
            var allPersistedContinuous: [ContinuousActivityIntelligence.ContinuousSession] = continuousReport?.continuousSessions ?? []
            var allPersistedGymSets: [GymExerciseIntelligence.ExerciseSetSegment] = continuousReport?.gymSummary?.sets ?? []
            if let db = try? HistoryDatabase(url: workoutDatabaseURL) {
                if let continuousReport, !continuousReport.continuousSessions.isEmpty {
                    try? db.persistContinuousWorkouts(source: expectedDeviceID, sessions: continuousReport.continuousSessions)
                }
                allPersistedContinuous = (try? db.queryContinuousWorkouts(source: expectedDeviceID, limit: 128)) ?? (continuousReport?.continuousSessions ?? [])
                if let sets = continuousReport?.gymSummary?.sets, !sets.isEmpty {
                    try? db.persistShadowGymSets(source: expectedDeviceID, sets: sets)
                }
                allPersistedGymSets = (try? db.queryShadowGymSets(source: expectedDeviceID, limit: 128)) ?? (continuousReport?.gymSummary?.sets ?? [])
            }
            _ = calendar

            delivered = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.deepReportRunning = false
                self.deepReportCancellation = nil
                defer { self.updateHistoryResearchAvailability() }
                guard !cancellation.isCancelled, (testing || self.allowsHistoryResearch),
                      self.revisionHydrationGeneration == generationAtStart,
                      self.activeRevisionDeviceID == expectedDeviceID,
                      self.archiveRevisionCounter == archiveRevAtStart,
                      self.canonicalSleepGeneration == canonicalSleepGenAtStart,
                      self.summary?.latestSleepSession?.lifecycleID == expectedSessionID else {
                    return
                }
                self.featureProviderSnapshot = provider
                if let imuReport { self.nativeIMUClassifierReport = imuReport }
                if let fusion { self.opticalRRFusion = fusion }
                if let comparison { self.opticalRRComparison = comparison }
                if let oxygen {
                    self.oxygenWindowEvidence = oxygen
                    self.oxygenWindowEvidenceSessionID = expectedSessionID
                    self.oxygenWindowEvidenceArchiveRevision = archiveRevAtStart
                }
                self.multimodalSleepReport = sleepShadow
                self.respiratoryEvidenceSummary = respSummary
                self.oxygenPipelineAssessment = oxyAssessment
                self.activityMotionReport = activityReport
                self.continuousActivityReport = continuousReport
                if !allPersistedContinuous.isEmpty {
                    self.persistedContinuousWorkouts = allPersistedContinuous
                    self.hasMoreContinuousWorkouts = allPersistedContinuous.count >= 128
                }
                if !allPersistedGymSets.isEmpty {
                    self.persistedShadowGymSets = allPersistedGymSets
                }
                self.clearRetainedDeepBuffersIfIdle()
            }
        }
    }

    /// Bounds in-memory raw deep frames once background evidence evaluation finishes and persists to SQLite.
    private func clearRetainedDeepBuffersIfIdle(maxTailFrames: Int = 512) {
        guard !deepReportPending, !deepReportRunning, retainedDeepFrames.count > maxTailFrames else { return }
        retainedDeepFrames = Array(retainedDeepFrames.suffix(maxTailFrames))
    }

    func loadOlderContinuousWorkoutsPage(limit: Int = 64) {
        guard let deviceID = activeRevisionDeviceID, !deviceID.isEmpty else { return }
        let oldestStart = persistedContinuousWorkouts.map(\.startUnix).min()
        let clampedLimit = max(1, min(256, limit))
        let dbURL = archiveWriter.databaseURL
        analysisQueue.async(qos: .utility) { [weak self] in
            guard let db = try? HistoryDatabase(url: dbURL),
                  let page = try? db.queryContinuousWorkouts(source: deviceID, limit: clampedLimit, beforeStartUnix: oldestStart) else {
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !page.isEmpty else {
                    self?.hasMoreContinuousWorkouts = false
                    return
                }
                var byStart: [Int: ContinuousActivityIntelligence.ContinuousSession] = Dictionary(
                    uniqueKeysWithValues: self.persistedContinuousWorkouts.map { ($0.startUnix, $0) }
                )
                for row in page { byStart[row.startUnix] = row }
                self.persistedContinuousWorkouts = byStart.values.sorted { $0.startUnix < $1.startUnix }
                self.hasMoreContinuousWorkouts = page.count >= clampedLimit
            }
        }
    }

    var archiveRecoveryOutcomeForTesting: HistoryDatabase.SafeRecoveryOutcome? {
        archiveWriter.lastRecoveryOutcome
    }

    @discardableResult
    func simulatePowerBudgetChangeForTesting(
        isLowPowerModeEnabled: Bool,
        thermalState: ProcessInfo.ThermalState
    ) -> StrapPowerBudgetPolicy {
        handlePowerOrThermalConstraintChange(
            reason: "test_power_thermal",
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            thermalState: thermalState
        )
    }

    func setRetainedDeepFramesForTesting(
        _ frames: [[UInt8]],
        deviceID: String,
        samples: [V18Sample] = [],
        sleepSessions: [SleepSession] = [],
        activities: [ActivitySession] = []
    ) {
        preferredBandID = deviceID
        syncAssessmentIdentity()
        if !samples.isEmpty {
            retainedHistoricalSamples = samples
        }
        if !sleepSessions.isEmpty {
            var current = summary ?? .empty
            current.sleepSessions = sleepSessions
            summary = current
        }
        retainedDeepFrames = frames
        retainedDeepFramesDeviceID = deviceID
        refreshRetainedDeepEvidenceReports(
            expectedDeviceID: deviceID,
            deepFrames: frames,
            activitiesOverride: activities.isEmpty ? nil : activities,
            testing: true
        )
    }

    func setHistorySamplesForTesting(_ samples: [V18Sample], sleepSessions: [SleepSession] = []) {
        retainedHistoricalSamples = samples
        if !sleepSessions.isEmpty {
            var current = summary ?? .empty
            current.sleepSessions = sleepSessions
            summary = current
        }
    }

    func handleHistoryClockLossForTesting() {
        _ = dataRangeFallbackDater.noteRtcFailure()
        fallbackDatingActive = dataRangeFallbackDater.isFallbackDatingEnabled
    }

    func simulateDataRangeResponseForTesting(_ response: DataRangeResponse) {
        dataRangeFallbackDater.setDataRange(response)
        fallbackDatingActive = dataRangeFallbackDater.isFallbackDatingEnabled
    }

    func setPreferredBandIDForTesting(_ id: String?) {
        preferredBandID = id
        resetPublishedRevisionTelemetry(incrementGeneration: true)
        liveStressEstimate = nil
        lastLiveStressAttemptUnix = nil
        hydratePersistedStressMinutesIfNeeded(force: true)
        refreshRecordedTodaySteps()
    }

    var databaseURLForTesting: URL { archiveWriter.databaseURL }

    func setConsecutiveForegroundRecoverySlicesForTesting(_ count: Int, recoveryPending: Bool = true) {
        consecutiveForegroundRecoverySlices = count
        historyRecoveryPending = recoveryPending
    }

    func forceHydrateRevisionEvidenceForTesting() {
        hydrateRevisionEvidenceSnapshot(force: true)
    }

    func setBackgroundSyncCompletionForTesting(_ completion: @escaping (Bool) -> Void) {
        backgroundSyncSession = nil
        backgroundSyncCompletion = { success in
            completion(success)
            return true
        }
    }

    var archiveHydrationPendingForTesting: Bool { historyNeedsHydration && metricsRefreshPending }
    var archiveUnsavedRecordsForTesting: Bool { hasUnsavedArchiveRecords }
    var archiveWriterSlotsForTesting: Int { pendingArchiveWrites }

    func prepareExtendedHistoryHydrationForTesting() {
        upgradeReconciliationPending = true
        upgradeWithholdsStaleScores = true
        historyNeedsHydration = true
        metricsRefreshPending = true
    }

    func simulateHistoryMemoryPressureForTesting() {
        handleHistoryMemoryPressure()
    }

    #if DEBUG
    /// Deliver the exact already-scheduled relief work item, without waiting
    /// 60 seconds in a native regression. Do not clear flags or call analysis
    /// directly. Retire the queued timer delivery after synchronous execution.
    @discardableResult
    func deliverScheduledHistoryMemoryReliefForTesting() -> Bool {
        guard let scheduled = memoryPressureRelief else { return false }
        scheduled.perform()
        scheduled.cancel()
        return memoryPressureRelief == nil
    }
    #endif

    var retainedHistoryCountForTesting: Int { retainedHistoricalSamples.count }

    func probeArchiveHydrationContinuationForTesting(_ rows: [V18Sample], foreground: Bool,
        completion: @escaping (HistoryArchiveMergeOutcome, Bool) -> Void) {
        if foreground { _ = foregroundHistoryIntent.activate(at: Date()) }
        else { foregroundHistoryIntent.deactivate() }
        historyRecoveryPending = false
        mergeHistoricalArchive(rows, retriesRemaining: 0) { [weak self] outcome in
            guard let self else { completion(.failed, false); return }
            var continued = false
            self.continueAfterHydratedArchive(outcome) { continued = true }
            completion(outcome, continued)
        }
    }

    // Actual read-only probe and current-state admission. Test-only generation
    // advance simulates a queued stale callback without a radio or user data.
    func probeCanonicalProjectionFreshnessForTesting(saved: CaptureSummary?,
        savedDays: [DayMetrics] = [], advanceGeneration: Bool = false,
        completion: @escaping (Bool, Bool) -> Void) {
        _ = foregroundHistoryIntent.activate(at: Date())
        historyRecoveryPending = false
        summary = saved
        days = savedDays
        historyNeedsHydration = false
        metricsRefreshPending = false
        #if DEBUG
        advanceProjectionProbeGenerationForTesting = advanceGeneration
        #endif
        inspectCanonicalProjectionFreshness { [weak self] admitted in
            completion(admitted, self?.archiveHydrationPendingForTesting == true)
        }
    }

    #if DEBUG
    func probeCoalescedCanonicalProjectionForTesting(saved: CaptureSummary?,
        completion: @escaping ([Bool], Bool) -> Void) {
        _ = foregroundHistoryIntent.activate(at: Date())
        historyRecoveryPending = false
        summary = saved
        days = []
        historyNeedsHydration = false
        metricsRefreshPending = false
        advanceProjectionProbeGenerationForTesting = true
        var results: [Bool] = []
        canonicalProjectionProbeObserverForTesting = { [weak self] admitted in
            guard let self else { return }
            results.append(admitted)
            if results.count == 2 {
                self.canonicalProjectionProbeObserverForTesting = nil
                completion(results, self.archiveHydrationPendingForTesting)
            }
        }
        refreshCanonicalProjectionAndContinue() // A queued; invalidate its generation at callback
        refreshCanonicalProjectionAndContinue() // B external intent must survive A
    }
    #endif

    func retryArchivePersistenceForTesting(completion: @escaping () -> Void) {
        mergeHistoricalArchive([]) { _ in completion() }
    }

    var hasPendingRevisionEntriesForTesting: Bool {
        !pendingRevisionEntries.isEmpty
    }

    func completeQueuedCommandsForTesting() {
        while !commandQueue.isEmpty {
            let cmd = commandQueue.removeFirst()
            let seq = commandSeq
            commandSeq &+= 1
            if cmd.opcode == BandCommand.stopRawData.rawValue ||
                (cmd.opcode == BandCommand.setIMUStream.rawValue && cmd.body == [0x01, 0x00]) {
                rawIMUStopLastSentSeq = seq
            }
            if cmd.opcode == BandHaptics.alarmOpcode || cmd.opcode == BandHaptics.disableOpcode {
                alarmCommandExchange = HistoryCommandExchange(sequence: seq)
            }
            cmd.onWrite?()
        }
    }

    var lastDispatchedCommandSeqForTesting: UInt8 { commandSeq &- 1 }
    var isAlarmWritePendingForTesting: Bool { alarmWritePending }
    var isAlarmAwaitingConfirmationForTesting: Bool { alarmAwaitingConfirmation != nil }
    var pendingIMUStopDeviceForTesting: String? { UserDefaults.standard.string(forKey: Keys.pendingIMUStopDevice) }

    func setPendingIMUStopDeviceForTesting(_ id: String?) {
        if let id { UserDefaults.standard.set(id, forKey: Keys.pendingIMUStopDevice) }
        else { UserDefaults.standard.removeObject(forKey: Keys.pendingIMUStopDevice) }
    }

    func receiveEventFrameForTesting(_ inner: [UInt8]) {
        handleFrame(inner, uuid: BandUUID.events, captureNotificationTime: nil, rawNotificationTime: nil)
    }

    func receiveCommandResponseFrameForTesting(_ inner: [UInt8]) {
        handleFrame(inner, uuid: BandUUID.commandFrom, captureNotificationTime: nil, rawNotificationTime: nil)
    }

    func runPendingIMUStopRecoveryForTesting() {
        sendBoundedPendingRawIMUStopIfNeeded()
    }

    /// Testing helpers for deterministic lease, status, Puffin, and event injection.
    func setAuthenticatedForTesting(_ authenticated: Bool) {
        hrBondConfirmed = authenticated
        status = authenticated ? .ready : .idle
        transportLifecycle = authenticated ? .ready : .disconnected(nil)
    }

    func setConnectedReadyForLeaseTesting(_ connected: Bool) {
        hrBondConfirmed = connected
        simulatedCommandChannelForTesting = connected
        hrConnectedAt = connected ? (hrConnectedAt ?? Date()) : nil
        status = connected ? .ready : .idle
        transportLifecycle = connected ? .ready : .disconnected(nil)
    }

    func hasActiveEligibleRRConsumer(now: Date = Date()) -> Bool {
        let plan = currentSensorStreamPlan(now: now)
        return plan.activeConsumerKinds.contains(.liveStressMonitor)
            || plan.activeConsumerKinds.contains(.activeWorkout)
            || plan.activeConsumerKinds.contains(.watchRelay)
            || isLiveSession
    }

    private func recordValidRRPacketArrival(source: String, at now: Date) {
        lastValidRRAt = now
        rrRearmAttempts = 0
        let cutoff = now.addingTimeInterval(-60)
        recentType40RRTimestamps.removeAll { $0 < cutoff }
        recentStandard2A37RRTimestamps.removeAll { $0 < cutoff }
        if source == "WHOOP Type-40" {
            recentType40RRTimestamps.append(now)
        } else if source == "Bluetooth 2A37" {
            recentStandard2A37RRTimestamps.append(now)
        }
        _ = evaluateRRStreamHealth(now: now, generation: connectionGeneration)
    }

    @discardableResult
    func evaluateRRStreamHealth(
        now: Date = Date(),
        generation: UInt64? = nil
    ) -> RRStreamHealthEvaluator.Evaluation {
        let expectedGen = generation ?? connectionGeneration
        guard expectedGen == connectionGeneration else {
            staleCallbackRejections += 1
            return RRStreamHealthEvaluator.Evaluation(
                reason: rrStreamDiagnostics.reason,
                action: .none,
                secondsSinceLastValidRR: rrStreamDiagnostics.secondsSinceLastValidRR,
                secondsSinceLastLiveHR: rrStreamDiagnostics.secondsSinceLastLiveHR
            )
        }

        let plan = currentSensorStreamPlan(now: now)
        let hasEligible = plan.activeConsumerKinds.contains(.liveStressMonitor)
            || plan.activeConsumerKinds.contains(.activeWorkout)
            || plan.activeConsumerKinds.contains(.watchRelay)
            || isLiveSession
        let isForegroundOrCritical = historyForegroundActive
            || isLiveSession
            || plan.activeConsumerKinds.contains(.activeWorkout)
            || plan.activeConsumerKinds.contains(.watchRelay)
        let historyOwnsLink = drainStartedAt != nil
            || isSavingHistory
            || isAnalyzingHistory
            || historyStartupControlsHeld
        let handshakeBusy = pickerMode
            || status == .authenticating
            || preparingHistoryAfterHello
            || clockPreflightPendingHistoryStart
        let linkConnected = isConnected || simulatedCommandChannelForTesting
        let onWrist = wristState == .onWrist && !explicitOffBody

        let eval = RRStreamHealthEvaluator.evaluate(
            now: now,
            connected: linkConnected,
            authenticated: hrBondConfirmed,
            handshakeOrPickerBusy: handshakeBusy,
            isCharging: isCharging,
            onWrist: onWrist,
            hasEligibleRRConsumer: hasEligible,
            historyOwnsLink: historyOwnsLink,
            isForegroundOrWorkoutCritical: isForegroundOrCritical,
            connectedAt: hrConnectedAt,
            consumerActivatedAt: rrConsumerActivatedAt,
            lastValidRRAt: lastValidRRAt,
            lastLiveHRAt: lastLiveHRAt,
            lastRearmAt: lastRRRearmAt,
            rearmAttempts: rrRearmAttempts
        )

        var resolvedReason = eval.reason
        if eval.action == .resubscribeNotifyOnly,
           !commandInFlight,
           hrBondConfirmed,
           linkConnected,
           !historyOwnsLink,
           !handshakeBusy {
            lastRRRearmAt = now
            rrRearmAttempts += 1
            resubscribeNotifyCharacteristics()
            ensureHeartRateStream()
            syncSensorStreamPlan(now: now, reason: "rr_stream_rearm")
        } else if eval.action == .resubscribeNotifyOnly && commandInFlight {
            resolvedReason = .boundedRearmCooldown
        }

        let cutoff = now.addingTimeInterval(-60)
        recentType40RRTimestamps.removeAll { $0 < cutoff }
        recentStandard2A37RRTimestamps.removeAll { $0 < cutoff }
        let hasFreshHR = eval.secondsSinceLastLiveHR.map { $0 <= 10 } ?? false

        rrStreamDiagnostics = RRStreamDiagnostics(
            reason: resolvedReason,
            hasEligibleRRConsumer: hasEligible,
            hasFreshHR: hasFreshHR,
            type40RRPacketsPerMinute: Double(recentType40RRTimestamps.count),
            standard2A37RRPacketsPerMinute: Double(recentStandard2A37RRTimestamps.count),
            secondsSinceLastValidRR: eval.secondsSinceLastValidRR,
            secondsSinceLastLiveHR: eval.secondsSinceLastLiveHR,
            recommendedAction: eval.action,
            rearmAttempts: rrRearmAttempts,
            lastEvaluatedAt: now
        )
        return eval
    }

    func simulateDrainStartForTesting(reason: String = "drain_start") {
        syncSensorStreamPlan(reason: reason)
    }

    // Simulate the startup reservation, not a successful hardware transfer.
    func setHistoryStartupControlHoldForTesting(_ held: Bool) {
        preparingHistoryAfterHello = held
        if !held { resumeDeferredHistoryStartupControls() }
    }

    func simulateStatusPacketForTesting(_ packet: WhoopStatusPacket) {
        handleStatusPacket(packet)
    }

    func simulatePuffinEventInnerForTesting(_ inner: [UInt8]) {
        handleFrame(inner, uuid: BandUUID.events, captureNotificationTime: nil, rawNotificationTime: nil)
    }

    func armPendingAlarmForTesting(
        deviceID: String,
        opcode: UInt8,
        targetEpoch: Int?,
        seq: UInt8,
        simulateATTWriteCompleted: Bool = true,
        pendingGeneration: UInt64? = nil
    ) {
        preferredBandID = deviceID
        alarmConfirmationDeadline?.cancel()
        alarmConfirmationDeadline = nil
        alarmCommandExchange = HistoryCommandExchange(sequence: seq)
        if simulateATTWriteCompleted {
            alarmCommandExchange?.noteWrite()
            alarmWritePending = false
        } else {
            alarmWritePending = true
        }
        let targetDate = targetEpoch.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        alarmAwaitingConfirmation = PendingAlarmConfirmation(
            deviceID: deviceID,
            generation: pendingGeneration ?? connectionGeneration,
            opcode: opcode,
            targetEpoch: targetEpoch,
            targetDate: targetDate,
            isArmed: targetEpoch != nil
        )
    }

    func expireAlarmConfirmationTimeoutForTesting(deviceID: String) {
        handleAlarmConfirmationTimeout(deviceID: deviceID, generation: connectionGeneration)
    }

    func armPendingIMUStopForTesting(deviceID: String, stopSeq: UInt8?) {
        preferredBandID = deviceID
        rawIMUStopLastSentSeq = stopSeq
        UserDefaults.standard.set(deviceID, forKey: Keys.pendingIMUStopDevice)
    }

    var hasPendingIMUStopForTesting: Bool {
        UserDefaults.standard.string(forKey: Keys.pendingIMUStopDevice) != nil
    }

    func feedDataInnerForTesting(_ inner: [UInt8]) {
        handleFrame(inner, uuid: BandUUID.data, captureNotificationTime: nil, rawNotificationTime: nil)
    }

    func flushLivePendingRevisionsForTesting() {
        flushLivePendingRevisionsNow(forceHydrate: true)
    }

    func runHistoricalBackfillSliceForTesting() {
        runHistoricalBackfillSlice()
    }

    private func recordBattery(_ percent: Double, source: BandBatteryEvidence.Source, at now: Date = Date()) {
        batteryEvidence.record(percent, source: source, at: now)
        publishBattery(at: now)
    }

    private func publishBattery(at now: Date) {
        let reading = batteryEvidence.best(at: now, authenticated: hrBondConfirmed)
        if let reading, let deviceID = preferredBandID, peripheral?.identifier.uuidString == deviceID,
           lastBandBatteryReading?.deviceID != deviceID
               || reading.observedAt >= (lastBandBatteryReading?.observedAt ?? .distantPast) {
            let next = LastBandBatteryReading(deviceID: deviceID, percent: reading.percent,
                                              observedAt: reading.observedAt, source: reading.source)
            if lastBandBatteryReading != next {
                lastBandBatteryReading = next
                if let bytes = try? JSONEncoder().encode(next) {
                    UserDefaults.standard.set(bytes, forKey: LastBandBatteryReading.storageKey)
                }
            }
        }
        if batteryPercent != reading?.percent { batteryPercent = reading?.percent }
        if batteryObservedAt != reading?.observedAt { batteryObservedAt = reading?.observedAt }
        if batterySource != reading?.source { batterySource = reading?.source }
        if batteryEvidence.disagreement(at: now, authenticated: hrBondConfirmed),
           lastBatteryConflictAt.map({ now.timeIntervalSince($0) >= 600 }) ?? true {
            lastBatteryConflictAt = now
            BLEDiagnosticLog.shared.log("battery telemetry disagreement: fresh vendor reading preferred over standard GATT")
        }
    }

    private func firmwareProvenanceDeviceScope(for peer: UUID) -> String {
        let key = peer.uuidString
        var map = (UserDefaults.standard.dictionary(forKey: Keys.firmwareDeviceScopeMap) as? [String: String]) ?? [:]
        if let existing = map[key], !existing.isEmpty {
            return existing
        }
        let token = "band-\(UUID().uuidString.prefix(12).lowercased())"
        map[key] = token
        UserDefaults.standard.set(map, forKey: Keys.firmwareDeviceScopeMap)
        return token
    }

    private func observeFirmwareChange(_ version: String, peer: UUID) {
        guard peer.uuidString == preferredBandID, pendingPairID == nil,
              let previous = UserDefaults.standard.string(forKey: Keys.cachedFirmware),
              previous != version else { return }
        let scope = firmwareProvenanceDeviceScope(for: peer)
        // Mark uncertain transition continuity before recording the new version.
        firmwareProvenanceStore.markUnknownGap(
            deviceScope: scope,
            sessionID: firmwareProvenanceSessionID,
            observedUnix: Date().timeIntervalSince1970
        )
        let notice = "Band firmware version changed (\(previous) → \(version)); verify decoder compatibility."
        if firmwareChangeNotice != notice {
            firmwareChangeNotice = notice
            BLEDiagnosticLog.shared.log(notice)
        }
    }

    func applyBatteryPackAttachment(_ attached: Bool) {
        batteryPackAttached = attached
        BLEDiagnosticLog.shared.log("batteryPackAttached=\(attached) charging=\(isCharging)")
    }

    func applyChargingState(_ charging: Bool, source: String) {
        chargingObservedAt = Date()
        guard isCharging != charging else { return }
        isCharging = charging
        BLEDiagnosticLog.shared.log("charging=\(charging) (\(source))")
        if charging && rawIMUCaptureActive {
            stopBoundedRawIMUCapture(reason: "charger_attached")
        }
        reconcileWorkoutStepStream(sessionID: liveWorkoutStepSession, recording: workoutStepRecordingRequested)
        reconcileIMUProducer()
        refreshNativeSensorSnapshot()
    }

    func applyWearingStateTransition(_ newState: WristContactState, source: String, explicit: Bool = false) {
        if explicit && newState == .offWrist {
            explicitOffBody = true
            lastType40HRAt = nil
            hrStabilizationUntil = nil
        }
        if explicit && newState == .onWrist {
            explicitOffBody = false
            liveContactFence.clearOff()
        }
        guard !explicitOffBody || newState != .onWrist else { return }
        let previousState = wristState
        wristOffDebounceTask?.cancel()
        wristOffDebounceTask = nil

        switch newState {
        case .onWrist:
            if wristState != .onWrist {
                wristState = .onWrist
                isWearing = true
                lastWristStateChangeAt = Date()
                BLEDiagnosticLog.shared.log("wristState -> onWrist (\(source))")
            }
        case .offWrist:
            if wristState != .offWrist {
                wristState = .offWrist
                isWearing = false
                liveHeartRate = nil
                lastWristStateChangeAt = Date()
                BLEDiagnosticLog.shared.log("wristState -> offWrist (\(source)); live HR cleared")
            }
        case .uncertain:
            if wristState == .onWrist {
                wristState = .uncertain
                lastWristStateChangeAt = Date()
                BLEDiagnosticLog.shared.log("wristState -> uncertain (\(source))")
            }
        case .unknown:
            if wristState != .unknown {
                wristState = .unknown
                isWearing = false
                lastWristStateChangeAt = Date()
                BLEDiagnosticLog.shared.log("wristState -> unknown (\(source))")
            }
        }
        if wristState != previousState {
            resetLiveStressInput()
            lastLiveStressAttemptUnix = nil
            liveStressEstimate = nil
            liveStressV3Estimate = nil
            refreshNativeSensorSnapshot()
            if wristState == .offWrist && rawIMUCaptureActive {
                stopBoundedRawIMUCapture(reason: "off_wrist")
            }
            reconcileWorkoutStepStream(sessionID: liveWorkoutStepSession, recording: workoutStepRecordingRequested)
            reconcileIMUProducer()
        }
        if explicit && newState == .offWrist { noteExplicitOffForOffBodyBacklog() }
    }

    func clearCommandEmissionLogForTesting() {
        commandEmissionLogForTesting.removeAll()
    }

    func beginAuthenticatedHistoricalDrainForTesting() {
        historyTestPeer = preferredBandID
        hrBondConfirmed = true
        status = .draining
        transportLifecycle = .ready
        commandEmissionLogForTesting.removeAll()
        startCaptureFile()
        drainStartedAt = Date()
        historyCompletionReceived = false
    }

    #if DEBUG
    var confirmedScopedFrameCountForTesting: Int { confirmedScopedFrameCount }
    var historyChunkPersistencePendingForTesting: Bool { pendingHistoryFlushes > 0 }
    // Observe the actual decoded completion, not submission to the async decoder.
    var historyCompletionReceivedForTesting: Bool { historyCompletionReceived }

    func requestHistoryStartAdmissionForTesting(continuing: Bool) {
        precondition(historyStartAdmissionProbeForTesting != nil)
        startDraining(continuing: continuing)
    }

    func prepareParkedHistoryRetryForTesting(device: String, token: [UInt8]) -> UUID {
        setPreferredBandIDForTesting(device)
        historySequenceRecoveryToken = token
        historyRepairCooldownUntil = Date().addingTimeInterval(90)
        historySequenceRetryParked = true
        prepareHistoryRetry()
        return historyReceiptLink
    }
    #endif

    func feedHistoricalInnerForTesting(_ inner: [UInt8]) {
        handleFrame(inner, uuid: BandUUID.data, captureNotificationTime: nil, rawNotificationTime: nil)
    }

    #if DEBUG
    func beginMarkerRetryForTesting(token: [UInt8]) {
        historySequenceRecoveryToken = token
        beginAuthenticatedHistoricalDrainForTesting()
    }

    var markerValidationPendingForTesting: Bool { historyBurstValidationToken != nil }

    func armWrittenHistoryRequestForTesting(sequence: UInt8, pages: Int) {
        precondition(drainStartedAt != nil)
        historyRangePages = pages
        historyRequestExchange = HistoryCommandExchange(sequence: sequence)
        historyRequestExchange?.noteWrite()
        historyRequestWrittenAt = Date()
        lastFrameAt = drainStartedAt
    }

    var historyRequestStateForTesting: (
        written: Date?, accepted: Date?, lastFrame: Date?, pages: Int?, records: Int,
        bytesAfterAcceptance: Int, evidence: HistoryOffloadDataEvidence
    ) {
        (historyRequestWrittenAt, historyRequestAcceptedAt, lastFrameAt, historyRangePages,
         historicalRecordFrames, historyBytesAfterAcceptance, historyOffloadDataEvidence)
    }
    #endif

    func feedHistoricalDataChunkForTesting(_ data: Data) {
        handleChunk(data, uuid: BandUUID.data)
    }

    /// Test seam for the real range-reply handler without a CoreBluetooth radio.
    /// It never sends a command or bypasses the production correlation gate.
    func armHistoryRangePreflightForTesting(sequence: UInt8, now: Date = Date()) {
        precondition(drainStartedAt != nil)
        historyRangePreflight = HistoryRangePreflight(queuedAt: now)
        historyRangePreflight?.noteDispatch(sequence: sequence)
        historyRangePreflight?.noteWrite(at: now)
        historyRangePages = nil
        historyRangeUsedRecords = nil
    }

    func feedHistoryCommandReplyForTesting(_ inner: [UInt8], onCommandRoute: Bool = true) {
        handleFrame(inner, uuid: onCommandRoute ? BandUUID.commandFrom : BandUUID.data,
                    captureNotificationTime: nil, rawNotificationTime: nil)
    }

    // Shared by the decoded BLE path and deterministic regression tests.
    func handleType40Envelope(
        _ env: Type40HeartRate.Envelope,
        now: Date = Date(),
        captureNotificationTime: Double? = nil,
        qualifiesOffBodyResume: Bool = false
    ) {
        pendingPipelineDiagnostics.recordDecoded("type40")
        type40HRPackets += 1
        if env.wearing == false {
            // During stabilization window (started on wrist-on or reconnect), suppress off-wrist
            // transitions from zero-HR packets. Explicit wrist-off (0x0A) always takes precedence.
            if env.bpm == 0, !explicitOffBody, let until = hrStabilizationUntil, now < until {
                BLEDiagnosticLog.shared.log("HR=0 during stabilization window, ignoring wearing=false")
                return
            }
            applyWearingStateTransition(.offWrist, source: "Type-40 wearing=0", explicit: true)
            return
        }
        if env.wearing == true {
            applyWearingStateTransition(.onWrist, source: "Type-40 wearing=1", explicit: true)
            if qualifiesOffBodyResume, offBodyBacklogRetryLease != nil,
               authenticatedContactScope != nil {
                // A buffered/stale Type-40 must not accelerate this new retry
                // lane. Reuse the existing clock resolver, without affecting
                // the existing contact/HR/RR publication behavior.
                let previousMax = lastMaxVerifiedBandTimeByGeneration?.generation == connectionGeneration
                    ? lastMaxVerifiedBandTimeByGeneration?.maxUnix : nil
                let clock = Type40ClockResolver.resolve(strapUnix: env.strapUnix, subsecQ15: env.subsecQ15,
                    deliveryUnix: now.timeIntervalSince1970, captureNotificationTime: captureNotificationTime,
                    clockSynchronized: true, previousMaxBandUnix: previousMax)
                if clock.clockVerified, !clock.staleBufferedAtReceipt, !clock.clockResetDetected,
                   let measured = clock.resolvedMeasurementUnix,
                   let unix = env.strapUnix, let subsec = env.subsecQ15, subsec < 32768,
                   (0...LiveHeartRateState.freshnessSeconds).contains(now.timeIntervalSince1970 - measured) {
                    noteVerifiedOnForOffBodyBacklog(measuredTick: UInt64(unix) * 32768 + UInt64(subsec))
                }
            }
        }
        guard acceptsUnconfirmedWearHR, env.hasValidHR else { return }
        lastType40HRAt = now
        let bpm = env.bpm
        let rrMS = env.rrMS
        staleHRReconnects = 0
        liveHeartRate = bpm
        if env.wearing != false {
            applyWearingStateTransition(.onWrist, source: "Type-40 live HR")
        }

        // Valid HR terminates the stabilization window immediately.
        if hrStabilizationUntil != nil {
            hrStabilizationUntil = nil
            BLEDiagnosticLog.shared.log("HR stabilization window cleared (valid HR received)")
        }
        if case .connected = status {
            status = .streaming(bpm: bpm)
        } else if case .ready = status {
            status = .streaming(bpm: bpm)
        } else if case .streaming = status {
            status = .streaming(bpm: bpm)
        }
        recordLiveHR(bpm)
        lastLiveHRAt = now
        // When a verified walking card already exists, update measured HR
        // at a system-friendly cadence. HR never increments the step count.
        let todaysStrain = liveDayStrainDateKey == JournalStore.dayKey(for: Date())
            ? liveDayStrain : nil
        Task { @MainActor in
            CapturedStepsLiveActivityController.shared.updateVitals(
                heartRate: bpm, estimatedStrain: todaysStrain
            )
        }
        liveHRNotificationCount += 1
        hrRecoveryAttempts = 0
        if !rrMS.isEmpty {
            type40RRPackets += 1
            let clockSynchronized = peripheral.map { historyClock.permitsHistory(on: $0.identifier) } ?? false
            let previousMax = lastMaxVerifiedBandTimeByGeneration?.generation == connectionGeneration
                ? lastMaxVerifiedBandTimeByGeneration?.maxUnix : nil
            let clockResolution = Type40ClockResolver.resolve(
                strapUnix: env.strapUnix,
                subsecQ15: env.subsecQ15,
                deliveryUnix: now.timeIntervalSince1970,
                captureNotificationTime: captureNotificationTime,
                clockSynchronized: clockSynchronized,
                clockOffsetSeconds: 0.0,
                previousMaxBandUnix: previousMax
            )
            if clockResolution.clockResetDetected {
                lastMaxVerifiedBandTimeByGeneration = nil
                shadowMeasurementWindows.resetForReconnectOrDeviceSwitch(
                    deviceToken: verifiedV2StressToken,
                    generation: connectionGeneration
                )
                pendingPipelineDiagnostics.recordRejected("type40_clock_reset")
            } else if clockResolution.clockVerified,
                      !clockResolution.staleBufferedAtReceipt,
                      let resolvedUnix = clockResolution.resolvedMeasurementUnix {
                let prevHigh = previousMax ?? resolvedUnix
                lastMaxVerifiedBandTimeByGeneration = (connectionGeneration, max(prevHigh, resolvedUnix))
            }
            let hasDiscontinuity = (env.rrInvalidSlotMask ?? 0) != 0
            let sample = LiveSample(
                unix: Int(now.timeIntervalSince1970),
                heartRate: bpm,
                rrIntervalsMS: rrMS,
                rrDeclaredCount: hasDiscontinuity ? env.rrDeclaredCount : nil,
                rrInvalidSlotMask: hasDiscontinuity ? env.rrInvalidSlotMask : nil
            )
            let provenance = LiveRRRecord.PacketProvenance(
                strapUnix: env.strapUnix,
                strapSubsecQ15: env.subsecQ15,
                packetRevision: env.revision,
                captureNotificationTime: captureNotificationTime,
                deviceID: stressDeviceID,
                connectionGeneration: connectionGeneration,
                clockSynchronized: clockSynchronized,
                clockOffsetSeconds: clockResolution.clockOffsetSeconds,
                measurementUnix: clockResolution.resolvedMeasurementUnix,
                staleBufferedAtReceipt: clockResolution.staleBufferedAtReceipt,
                clockRejectionReason: clockResolution.rejectionReason,
                rrDeclaredCount: env.rrDeclaredCount,
                rrInvalidSlotMask: env.rrInvalidSlotMask,
                packetIdentityKey: LiveRRRecord.packetIdentityKey(
                    source: "WHOOP Type-40",
                    deviceID: stressDeviceID,
                    connectionGeneration: connectionGeneration,
                    strapUnix: env.strapUnix,
                    strapSubsecQ15: env.subsecQ15,
                    receivedAtUnix: now.timeIntervalSince1970,
                    sample: sample
                )
            )
            archiveLiveRR(
                unix: Int(now.timeIntervalSince1970),
                heartRate: bpm,
                intervals: rrMS,
                source: "WHOOP Type-40",
                receivedAt: now,
                rrDeclaredCount: env.rrDeclaredCount,
                rrInvalidSlotMask: env.rrInvalidSlotMask,
                provenance: provenance
            )
            liveRRIntervalsMS = Array((liveRRIntervalsMS + rrMS).suffix(120))
        } else if let rejection = env.rrRejectionReason, rejection != "no_rr_count" {
            pendingPipelineDiagnostics.recordRejected("type40_rr_\(rejection)")
        }
        if isLiveSession {
            let unix = Int(now.timeIntervalSince1970)
            let hasDiscontinuity = (env.rrInvalidSlotMask ?? 0) != 0
            let sample = LiveSample(
                unix: unix,
                heartRate: bpm,
                rrIntervalsMS: rrMS,
                rrDeclaredCount: hasDiscontinuity ? env.rrDeclaredCount : nil,
                rrInvalidSlotMask: hasDiscontinuity ? env.rrInvalidSlotMask : nil
            )
            if liveSamples.last?.unix == unix {
                // Prefer RR-bearing packets over HR-only packets.
                if !rrMS.isEmpty || liveSamples[liveSamples.count - 1].rrIntervalsMS.isEmpty {
                    liveSamples[liveSamples.count - 1] = sample
                }
            } else {
                liveSamples.append(sample)
            }
        }
        // A BLE notification can wake the app while its periodic timer is suspended.
        // Use the same backoff and authenticated drain as the periodic sync.
        if !workoutStepRecordingRequested {
            let now = Date()
            if let increase = capturedTodayIncreaseAt,
               (0...240).contains(now.timeIntervalSince(increase)) {
                // Keep an already-detected walk on the walking history cadence.
                refreshWorkoutStepHistoryIfNeeded(now: now)
            } else {
                refreshAutomaticHistoryIfDue()
            }
        }
    }

    func handleHardwareEventPacket(_ packet: BandHardwareEventPacket, innerType: UInt8, now: Date = Date()) {
        BLEDiagnosticLog.shared.log("hwEvent id=0x\(String(format: "%04X", packet.rawEventID)) event=\(packet.event.map { "\($0)" } ?? "unknown") ts=\(packet.timestamp ?? 0)")
        if innerType == 0x30, let evidence = packet.staticBinaryLabel {
            BLEDiagnosticLog.shared.log("static5810Label=\(evidence.text) offset=0x\(String(evidence.fileOffset, radix: 16)) wireVerified=false")
        }
        guard innerType != 0x30 || packet.envelopeComplete else {
            pendingPipelineDiagnostics.recordRejected("event_incomplete_envelope")
            return
        }
        guard packet.isValidLiveMutation else { return }
        let framed = innerType == BandPacket.hardwareEvent
        let wristEdge = packet.event == .wristOn || packet.event == .wristOff
        let scope = contactOrderingScope
        let uptime = contactOrderingUptime
        let contactTick = (framed && wristEdge && packet.payload.isEmpty)
            ? liveContactFence.tick(packet, scope: scope, uptime: uptime) : nil
        if wristEdge, packet.event == .wristOn, explicitOffBody,
           !liveContactFence.allowsOn(scope: scope, tick: contactTick) {
            pendingPipelineDiagnostics.recordRejected("event_duplicate_or_late")
            return
        }
        // An exact replay cannot repeat contact or capture side effects even
        // when no clock anchor can order this event. This does not authorize ON.
        if framed, wristEdge, !liveContactFence.admitWristReceipt(packet) {
            pendingPipelineDiagnostics.recordRejected("event_duplicate_or_late")
            return
        }
        // Contact-only observation precedes independent opcode deduplication: an
        // earlier bad reset cannot suppress a later qualified marker in this fence.
        // Do not alter receipt ordering/dispatch on the actual clock/history path.
        let contactEpochBefore = liveContactFence.epoch
        if framed { liveContactFence.observeClockMarker(packet, scope: scope, uptime: uptime) }
        let qualifiedClockReset = liveContactFence.epoch != contactEpochBefore
        if qualifiedClockReset && explicitOffBody {
            pendingContactClockEpoch = liveContactFence.epoch
        }
        // The contact-only marker has its own existing qualification gate.
        // A later SET_RTC can also release a pending RTC-loss hold.
        defer {
            if qualifiedClockReset || (framed && packet.event == .setRTC) {
                startPendingContactClockReanchorIfReady()
            }
        }
        if framed, !wristEdge || contactTick != nil, let ts = packet.timestamp, ts > 0 {
            let dev = stressDeviceID ?? peripheral?.identifier.uuidString
            let subsec = packet.subsecQ15 ?? 0
            if let prev = lastHardwareEventTimestamps[packet.rawEventID],
               prev.generation == connectionGeneration,
               prev.deviceID == dev,
               (!wristEdge || prev.contactEpoch == liveContactFence.epoch),
               (ts < prev.unix || (ts == prev.unix && subsec <= prev.subsec)) {
                pendingPipelineDiagnostics.recordRejected("event_duplicate_or_late")
                return
            }
            lastHardwareEventTimestamps[packet.rawEventID] = (connectionGeneration, dev, ts, subsec, liveContactFence.epoch)
        }
        if wristEdge && packet.event == .wristOff {
            liveContactFence.recordOff(scope: scope, tick: contactTick, uptime: uptime)
        }
        if innerType == BandPacket.hardwareEvent,
           let diagnostic = packet.event?.sensorIntegrityDiagnostic {
            // A binary-reported integrity event is not a calibrated quality
            // measurement. Observe it without changing physiological state.
            pendingPipelineDiagnostics.recordDecoded(diagnostic)
            return
        }
        switch packet.rawEventID {
        case UInt16(BandHardwareEvent.chargingOn.rawValue):
            applyChargingState(true, source: "hardware event 0x07")
        case UInt16(BandHardwareEvent.chargingOff.rawValue):
            applyChargingState(false, source: "hardware event 0x08")
        case UInt16(BandHardwareEvent.rtcLost.rawValue) where innerType == 0x30:
            handleHistoryClockLoss()
        case UInt16(BandHardwareEvent.setRTC.rawValue) where innerType == 0x30:
            if let peer = peripheral?.identifier { historyClock.noteSynchronization(on: peer) }
            resumePendingForegroundHistory()
        case UInt16(BandHardwareEvent.wristOn.rawValue):
            // Wrist-on event (0x09) starts stabilization window to suppress zero-HR packets
            // during sensor warm-up. Window is cleared by first valid HR or explicit off-wrist.
            if wristState != .onWrist {
                startHRStabilization(now: now)
                BLEDiagnosticLog.shared.log("HR stabilization window started on wrist-on (\(Int(Self.hrStabilizationWindowSeconds))s)")
            }
            applyWearingStateTransition(.onWrist, source: "hardware event 0x09", explicit: true)
            if framed, let contactTick { noteVerifiedOnForOffBodyBacklog(measuredTick: contactTick) }
        case UInt16(BandHardwareEvent.wristOff.rawValue):
            // Explicit wrist-off (0x0A) always takes precedence and clears stabilization window.
            hrStabilizationUntil = nil
            BLEDiagnosticLog.shared.log("HR stabilization window cleared (explicit wrist-off 0x0A)")
            applyWearingStateTransition(.offWrist, source: "hardware event 0x0A", explicit: true)
        case UInt16(BandHardwareEvent.doubleTap.rawValue):
            lastDoubleTapAt = Date()
            BLEDiagnosticLog.shared.log("doubleTap registered (hardware event 0x0E)")
        case UInt16(BandHardwareEvent.boot.rawValue) where innerType == BandPacket.hardwareEvent:
            imuProducerActive = false
            pendingPipelineDiagnostics.recordDecoded("hardware_boot")
            BLEDiagnosticLog.shared.log("hwEvent boot observed (0x0F); volatile producer state cleared")
        case UInt16(BandHardwareEvent.flashInitComplete.rawValue) where innerType == BandPacket.hardwareEvent:
            pendingPipelineDiagnostics.recordDecoded("flash_init_complete")
            BLEDiagnosticLog.shared.log("hwEvent flashInitComplete observed (0x1C)")
            if status.isReady, drainStartedAt == nil, !historyPersistenceStalled, !isSavingHistory,
               hasIncompleteHistory || historyRecoveryPending {
                refreshAutomaticHistoryIfDue()
            }
        case UInt16(BandHardwareEvent.pairingMode.rawValue):
            // An observed protocol event, not a direct measurement of LED light.
            lastPairingModeEventAt = Date()
            BLEDiagnosticLog.shared.log("pairingMode event observed (0x12)")
        case UInt16(BandHardwareEvent.batteryPackConnected.rawValue):
            applyBatteryPackAttachment(true)
            BLEDiagnosticLog.shared.log("batteryPack connected (hardware event 0x15)")
        case UInt16(BandHardwareEvent.batteryPackRemoved.rawValue):
            applyBatteryPackAttachment(false)
            BLEDiagnosticLog.shared.log("batteryPack removed (hardware event 0x16)")
        case UInt16(BandHardwareEvent.bleBonded.rawValue):
            // A firmware bond event (0x1F) is not proof that CLIENT_HELLO was acknowledged.
            // Keep the transport readiness gate tied to the verified HELLO response.
            isBonded = true
            BLEDiagnosticLog.shared.log("bleBonded observed (hardware event 0x1F); CLIENT_HELLO confirmation remains independent")
        case UInt16(BandHardwareEvent.bleHRProfileEnable.rawValue):
            isBroadcastingHR = true
        case UInt16(BandHardwareEvent.bleRealtimeHROn.rawValue):
            BLEDiagnosticLog.shared.log("realtimeHR confirmed active (hardware event 0x21)")
        case UInt16(BandHardwareEvent.bleRealtimeHROff.rawValue):
            BLEDiagnosticLog.shared.log("realtimeHR confirmed off (hardware event 0x22)")
        case UInt16(BandHardwareEvent.genericFirmwareEvent0x7C.rawValue):
            // Event 0x7C: Generic firmware event 0x7C (opaque; do not assign semantic meaning).
            // Payload bytes are preserved for diagnostics but not interpreted.
            BLEDiagnosticLog.shared.log("genericFirmwareEvent0x7C observed (0x7C), payload=\(packet.payload.map { String(format: "%02X", $0) }.joined())")
            pendingPipelineDiagnostics.recordDecoded("generic_firmware_event_0x7C")
        default:
            BLEDiagnosticLog.shared.log("hwEvent unhandled/unknown id=0x\(String(format: "%04X", packet.rawEventID))")
        }
    }

    func hasFreshType40HeartRate(at now: Date) -> Bool {
        guard acceptsUnconfirmedWearHR, let lastType40HRAt else { return false }
        return (0...LiveHeartRateState.freshnessSeconds).contains(now.timeIntervalSince(lastType40HRAt))
    }

    private func handleHeartRate(_ characteristic: CBCharacteristic) {
        guard let value = characteristic.value,
              let reading = StandardHeartRate.parse(value),
              (25...230).contains(reading.heartRate) else { return }
        standardHRPackets += 1
        guard acceptsUnconfirmedWearHR else { return }
        hrStabilizationUntil = nil
        // Retain valid standard 0x2A37 R-R intervals even while Type-40 HR
        // remains fresh for display. Only HR display is suppressed below.
        if !reading.rrMS.isEmpty {
            standardRRPackets += 1
            let now2A37 = Date()
            archiveLiveRR(
                unix: Int(now2A37.timeIntervalSince1970),
                heartRate: reading.heartRate,
                intervals: reading.rrMS,
                source: "Bluetooth 2A37",
                receivedAt: now2A37
            )
            liveRRIntervalsMS = Array((liveRRIntervalsMS + reading.rrMS).suffix(120))
        }
        // Prefer the Gen5 stream while it is fresh; SIG remains a live fallback.
        guard !hasFreshType40HeartRate(at: Date()) else { return }
        staleHRReconnects = 0
        liveHeartRate = reading.heartRate
        applyWearingStateTransition(.onWrist, source: "standard HR 0x2A37")
        if case .connected = status {
            status = .streaming(bpm: reading.heartRate)
        } else if case .ready = status {
            status = .streaming(bpm: reading.heartRate)
        } else if case .streaming = status {
            status = .streaming(bpm: reading.heartRate)
        }
        recordLiveHR(reading.heartRate)
        lastLiveHRAt = Date()
        liveHRNotificationCount += 1
        hrRecoveryAttempts = 0
        lastMessage = nil
        guard isLiveSession else { return }
        let unix = Int(Date().timeIntervalSince1970)
        let sample = LiveSample(unix: unix, heartRate: reading.heartRate, rrIntervalsMS: reading.rrMS)
        if liveSamples.last?.unix == unix {
            // Type-40 and standard 2A37 can arrive in the same second.
            // An HR-only notification must never erase previously received
            // R-R beats. Prefer the standard 2A37 R-R source when available.
            let previous = liveSamples[liveSamples.count - 1]
            if !reading.rrMS.isEmpty || previous.rrIntervalsMS.isEmpty {
                liveSamples[liveSamples.count - 1] = sample
            }
        } else {
            liveSamples.append(sample)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension BandLink: CBCentralManagerDelegate {
    private func armRestoredConnectingTimeout(for restored: CBPeripheral, generation: UInt64) {
        restoredConnectingDeadline?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.generationGate.accept(callbackGeneration: generation),
                  self.restorationCoordinator.matchesConnectingTimeout(identifier: restored.identifier, generation: generation),
                  self.peripheral === restored,
                  restored.state == .connecting else {
                return
            }
            self.restorationCoordinator.clear()
            self.lastDisconnectionReason = .restorationConnectingTimedOut
            self.lastConnectionRepair = "Recovered stranded restored connecting peripheral"
            BLEDiagnosticLog.shared.log("restored connecting timeout id=\(restored.identifier.uuidString) gen=\(generation); cancelling and rescheduling reconnect")
            self.central.cancelPeripheralConnection(restored)
            self.resetLink()
            if self.wantsConnection, self.central.state == .poweredOn {
                self.scheduleReconnect(wasAuthenticated: false, fastFailure: false)
            }
        }
        restoredConnectingDeadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoredConnectingTimeoutSeconds, execute: work)
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        guard let restored = peripherals.first(where: { $0.identifier.uuidString == preferredBandID }) else { return }
        let generation = connectionGeneration
        let now = Date()
        let recoveryPaused = isBondRecoveryPauseActive(at: now)
        let action = restorationCoordinator.receiveRestoredPeripheral(
            identifier: restored.identifier,
            name: restored.name,
            state: restored.state,
            preferredBandID: preferredBandID,
            explicitlyDisconnected: explicitlyDisconnected,
            bondRecoveryPaused: recoveryPaused,
            centralPoweredOn: central.state == .poweredOn,
            generation: generation
        )
        if case .ignored = action {} else if case .cancelUnwanted = action {} else {
            if let id = preferredBandID {
                _ = beginBoundedRecoveryProbeIfPaused(now: now, for: id)
            }
            performanceMetrics.restorationResumeCount += 1
            restoredRearmPeer = (restored.state == .connected || restored.state == .connecting)
                ? restored.identifier : nil
        }
        BLEDiagnosticLog.shared.log(
            "willRestoreState peripheral=\(restored.identifier.uuidString) state=\(restored.state.rawValue) central=\(central.state.rawValue) action=\(action)"
        )
        switch action {
        case .ignored:
            return
        case .cancelUnwanted:
            wantsConnection = false
            lastDisconnectionReason = recoveryPaused ? .authenticationLost : .explicitDisconnect
            lastConnectionRepair = recoveryPaused
                ? "Restoration held during bond recovery cooldown"
                : "Cancelled unwanted restored peripheral"
            central.cancelPeripheralConnection(restored)
            return
        case .deferUntilPoweredOn:
            wantsConnection = true
            peripheral = restored
            restored.delegate = self
            bandName = restored.name ?? preferredBandName
            status = .connecting(bandName ?? "Restored strap")
            transportLifecycle = .restoring(peripheralID: restored.identifier, awaitingPowerOn: true)
            // Strict CoreBluetooth invariant: never issue discoverServices / connect
            // until centralManagerDidUpdateState transitions to .poweredOn.
            return
        case .handleConnectedImmediately:
            wantsConnection = true
            peripheral = restored
            restored.delegate = self
            bandName = restored.name ?? preferredBandName
            status = .connecting(bandName ?? "Restored strap")
            centralManager(central, didConnect: restored)
        case .monitorConnecting:
            wantsConnection = true
            peripheral = restored
            restored.delegate = self
            bandName = restored.name ?? preferredBandName
            status = .connecting(bandName ?? "Restored strap")
            transportLifecycle = .connecting(attempt: max(1, reconnectAttempt + 1))
            armRestoredConnectingTimeout(for: restored, generation: generation)
        case .connectDisconnectedImmediately:
            wantsConnection = true
            peripheral = restored
            restored.delegate = self
            bandName = restored.name ?? preferredBandName
            status = .connecting(bandName ?? "Restored strap")
            requestConnection(restored)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if let restored = peripheral {
                let resumeAction = restorationCoordinator.consumeOnPoweredOn(currentState: restored.state)
                switch resumeAction {
                case .handleConnected:
                    BLEDiagnosticLog.shared.log("poweredOn resuming restored connected peripheral id=\(restored.identifier.uuidString)")
                    centralManager(central, didConnect: restored)
                    return
                case .monitorConnectingWithTimeout:
                    BLEDiagnosticLog.shared.log("poweredOn monitoring restored connecting peripheral id=\(restored.identifier.uuidString)")
                    transportLifecycle = .connecting(attempt: max(1, reconnectAttempt + 1))
                    armRestoredConnectingTimeout(for: restored, generation: connectionGeneration)
                    return
                case .connectDisconnected:
                    BLEDiagnosticLog.shared.log("poweredOn connecting restored disconnected peripheral id=\(restored.identifier.uuidString)")
                    requestConnection(restored)
                    return
                case .cancelAndReconnect:
                    central.cancelPeripheralConnection(restored)
                    resetLink()
                    reconnectSavedPeripheralOrScan()
                    return
                case .none:
                    break
                }
            } else {
                restorationCoordinator.clear()
            }
            let now = Date()
            if !explicitlyDisconnected, !pickerMode, pendingPairID == nil,
               !isBondRecoveryPauseActive(at: now),
               wantsConnection || preferredBandID != nil {
                if let id = preferredBandID,
                   !beginBoundedRecoveryProbeIfPaused(now: now, for: id) {
                    status = .idle
                    transportLifecycle = .disconnected(lastDisconnectionReason)
                    return
                }
                wantsConnection = true
                reconnectSavedPeripheralOrScan()
            } else {
                status = preferredBandID == nil ? .unpaired : .idle
                transportLifecycle = preferredBandID == nil ? .unpaired : .disconnected(lastDisconnectionReason)
            }
        case .poweredOff:
            lastDisconnectionReason = .bluetoothPoweredOff
            bluetoothInterruptedAt = Date()
            restorationCoordinator.clear()
            resetLink()
            isLiveSession = false
            sessionStartedUnix = nil
            liveSamples = []
            if pickerMode {
                pickerTimeout?.cancel()
                pickerTimeout = nil
                isFindingBands = false
                pickerMode = false
            }
            status = .poweredOff
            transportLifecycle = .bluetoothUnavailable(.poweredOff)
            refreshRecordedTodaySteps()
        case .unauthorized:
            cancelReconnectWake()
            lastDisconnectionReason = .bluetoothUnauthorized
            status = .unauthorized
            transportLifecycle = .bluetoothUnavailable(.permissionDenied)
        case .unsupported:
            cancelReconnectWake()
            lastDisconnectionReason = .bluetoothUnsupported
            status = .unsupported
            transportLifecycle = .bluetoothUnavailable(.unsupported)
        default:
            cancelReconnectWake()
            status = .idle
            transportLifecycle = .bluetoothUnavailable(.initializing)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let overflowServices = (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID]) ?? []
        let serviceData = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]) ?? [:]
        // WHOOP 5.0 and MG use the same fd4b Gen5 transport. Some
        // advertisements omit a local name or put fd4b in overflow/service
        // data, so accepting only the visible UUID or "WHOOP" name misses them.
        let advertisedName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let identifier = peripheral.identifier.uuidString
        let serviceIDs = (services + overflowServices + Array(serviceData.keys)).map { $0.uuidString }
        guard BandDiscovery.isWhoopAdvertisement(
            serviceIDs: serviceIDs, names: [advertisedName, peripheral.name ?? ""],
            isKnownBand: identifier == preferredBandID,
            isConnectable: (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        ) else { return }

        let name = !advertisedName.isEmpty ? advertisedName
            : (peripheral.name ?? "WHOOP 5.0 / MG")
        discoveredPeripherals[identifier] = peripheral
        discoveredBands = BandDiscovery.merge(
            discoveredBands,
            adding: DiscoveredBand(
                id: identifier,
                uuid: peripheral.identifier,
                name: name,
                rssi: RSSI.intValue,
                lastSeenUnix: Int(Date().timeIntervalSince1970)
            )
        )

        // The picker/pairing flow only lists sightings; the user taps the band to connect.
        if pickerMode {
            if !isConnected { status = .deviceFound(name) }
            return
        }
        guard wantsConnection, pendingPairID == nil else { return }
        // With a saved band, ignore the other strap even if it advertises first.
        if let preferredBandID, identifier != preferredBandID { return }
        // A duplicate advertisement can arrive after connect was requested.
        // Never replace a connecting/connected peripheral with another callback.
        if let current = self.peripheral,
           current.state == .connecting || current.state == .connected { return }

        // A queued discovery can arrive after a fast failure, even after
        // stopScan. Respect the same retry floor before changing link state.
        if deferReconnectUntilEligible() { return }

        central.stopScan()
        scanTimeout?.cancel()
        scanTimeout = nil
        bandName = name
        peripheral.delegate = self
        self.peripheral = peripheral
        status = .connecting(name)
        requestConnection(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central.state == .poweredOn else {
            BLEDiagnosticLog.shared.log("didConnect deferred until poweredOn id=\(peripheral.identifier.uuidString)")
            return
        }
        guard wantsConnection, peripheral === self.peripheral else {
            generationGate.rejectStalePeripheral()
            staleCallbackRejections = generationGate.staleCallbackRejections
            central.cancelPeripheralConnection(peripheral)
            return
        }
        let now = Date()
        didConnectAt = now
        if let start = connectAttemptStartedAt {
            let latency = max(0, now.timeIntervalSince(start))
            if performanceMetrics.coldStartConnectLatencySeconds == nil {
                performanceMetrics.coldStartConnectLatencySeconds = latency
            } else {
                performanceMetrics.reconnectLatencySeconds = latency
            }
            connectAttemptStartedAt = nil
        }
        if let interrupted = bluetoothInterruptedAt {
            performanceMetrics.btInterruptionRecoveryCount += 1
            performanceMetrics.lastBTInterruptionRecoverySeconds = max(0, now.timeIntervalSince(interrupted))
            bluetoothInterruptedAt = nil
        }
        restorationCoordinator.clear()
        scanTimeout?.cancel()
        scanTimeout = nil
        central.stopScan()
        cancelReconnectWake()
        reconnectAttempt = 0
        pendingPairDeadline?.cancel()
        pendingPairDeadline = nil
        // A restored/standing connection is a fresh GATT session. Rebuild
        // subscriptions and protocol state instead of reusing stale handles.
        let rearmRestoredSubscriptions = restoredRearmPeer == peripheral.identifier
        resetLink()
        if rearmRestoredSubscriptions {
            restoredCCCDRearm.markRestoredSessionNeedsRearm()
        }
        // Restore the reference before discovery callbacks can arrive.
        self.peripheral = peripheral
        singleFlightConnectTargetID = peripheral.identifier
        armHandshakeDeadline(seconds: 40)
        bandName = peripheral.name ?? preferredBandName ?? bandName
        deviceSetupPhase = .discoveringServices
        transportLifecycle = .discoveringServices
        status = .authenticating
        refreshRecordedTodaySteps()
        lastMessage = "Bluetooth connected; discovering WHOOP services…"
        peripheral.delegate = self
        hrConnectedAt = Date()
        startHRStabilization()
        startHRWatchdog()
        peripheral.discoverServices([
            BandUUID.service,
            BandUUID.heartRateService,
            BandUUID.batteryService,
            BandUUID.deviceInfoService
        ])
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        // Switching bands cancels the old link; its callback must not wipe the
        // new one.
        guard peripheral === self.peripheral else {
            generationGate.rejectStalePeripheral()
            staleCallbackRejections = generationGate.staleCallbackRejections
            return
        }
        restorationCoordinator.clear()
        if pendingPairID != nil {
            abortPendingPair(error?.localizedDescription ?? "Could not pair selected band.")
            return
        }
        let pairingLost = error.map { isPairingInformationLost($0) } ?? false
        let fastFailure = lastConnectionRequestAt.map { Date().timeIntervalSince($0) < 2 } ?? false
        let nsError = error as NSError?
        lastDisconnectionReason = pairingLost
            ? .pairingInformationRemoved
            : .connectFailed(code: nsError?.code)
        resetLink()
        if pairingLost {
            // Retain the known identity; stop active retries and permit only
            // a bounded recovery probe. A true stale OS bond may need user action.
            wantsConnection = false
            cancelReconnectWake()
            bondRecoveryPausedAt = Date()
            lastConnectionRepair = "Bond recovery paused"
            let message = "Bluetooth pairing was removed. If recovery fails, forget the WHOOP in iPhone Bluetooth settings and use Search Other Band."
            status = .failed(message)
            transportLifecycle = .failed(.pairingInformationRemoved)
            return
        }
        let message = error.map { "Could not connect: \($0.localizedDescription)" } ?? "Could not connect"
        status = .failed(message)
        transportLifecycle = .failed(lastDisconnectionReason ?? .connectFailed(code: nil))
        scheduleReconnect(fastFailure: fastFailure)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral === self.peripheral else {
            generationGate.rejectStalePeripheral()
            staleCallbackRejections = generationGate.staleCallbackRejections
            return
        }
        restorationCoordinator.clear()
        if pendingPairID != nil {
            abortPendingPair(lastMessage ?? error?.localizedDescription ?? "Selected band disconnected before pairing completed.")
            return
        }
        let wasAuthenticated = hrBondConfirmed
        if !wasAuthenticated, wantsConnection { noteHandshakeFailure() }
        if wasAuthenticated, wantsConnection, preferredBandID == peripheral.identifier.uuidString {
            // Existing authenticated history drain fetches retained backlog on
            // the next HELLO; never mark a dropped link as a completed sync.
            hasIncompleteHistory = true
            UserDefaults.standard.set(true, forKey: Keys.incompleteHistory)
            lastConnectionRepair = "Link lost; retained history will be requested on reconnect"
        }
        let fastFailure = lastConnectionRequestAt.map { Date().timeIntervalSince($0) < 2 } ?? false
        let wasPicking = pickerMode
        let nsError = error as NSError?
        if rebootExpectedDisconnect {
            lastDisconnectionReason = .strapRebootExpected
        } else if explicitlyDisconnected {
            lastDisconnectionReason = .explicitDisconnect
        } else if let error, isPairingInformationLost(error) {
            lastDisconnectionReason = .pairingInformationRemoved
        } else {
            lastDisconnectionReason = .peripheralDisconnected(code: nsError?.code, domain: nsError?.domain)
        }
        if drainStartedAt == nil, !pendingRevisionEntries.isEmpty {
            flushLivePendingRevisionsNow()
        }
        if preferredBandID == peripheral.identifier.uuidString {
            firmwareProvenanceStore.markUnknownGap(
                deviceScope: firmwareProvenanceDeviceScope(for: peripheral.identifier),
                sessionID: firmwareProvenanceSessionID,
                observedUnix: Date().timeIntervalSince1970
            )
            firmwareProvenanceSessionID = UUID().uuidString
        }
        resetLink()
        isLiveSession = false
        sessionStartedUnix = nil
        liveSamples = []
        if rebootExpectedDisconnect {
            rebootExpectedDisconnect = false
            status = .connecting("Rebooting WHOOP…")
            transportLifecycle = .reconnecting(attempt: max(1, reconnectAttempt + 1), reason: .strapRebootExpected)
            lastMessage = "WHOOP is restarting; waiting for re-advertisement…"
            scheduleReconnect()
            return
        }
        status = .disconnected(
            error.map { $0.localizedDescription } ?? "Strap disconnected"
        )
        transportLifecycle = preferredBandID == nil
            ? .unpaired
            : .disconnected(lastDisconnectionReason)
        refreshRecordedTodaySteps()
        if wasPicking {
            startPairingScan()
        } else if wantsConnection {
            scheduleReconnect(wasAuthenticated: wasAuthenticated, fastFailure: fastFailure)
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BandLink: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil, peripheral === self.peripheral, hrBondConfirmed,
              peripheral.state == .connected, (-127...0).contains(RSSI.intValue) else { return }
        connectionRSSI = RSSI.intValue
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else {
            generationGate.rejectStalePeripheral()
            staleCallbackRejections = generationGate.staleCallbackRejections
            return
        }
        if let error {
            let reason = BandDisconnectionReason.serviceDiscoveryFailed(error.localizedDescription)
            lastDisconnectionReason = reason
            transportLifecycle = .failed(reason)
            status = .failed("Service discovery failed: \(error.localizedDescription)")
            return
        }
        if (peripheral.services ?? []).contains(where: { $0.uuid == BandUUID.service }) {
            discoveryGate.notePrimaryServiceDiscovered()
            transportLifecycle = .discoveringCharacteristics
        }
        for service in peripheral.services ?? [] {
            switch service.uuid {
            case BandUUID.service:
                peripheral.discoverCharacteristics(
                    [BandUUID.commandTo] + BandUUID.notifiable + [BandUUID.research08, BandUUID.research09], for: service
                )
            case BandUUID.heartRateService:
                peripheral.discoverCharacteristics([BandUUID.heartRateMeasurement], for: service)
            case BandUUID.batteryService:
                peripheral.discoverCharacteristics([BandUUID.batteryLevel], for: service)
            case BandUUID.deviceInfoService:
                peripheral.discoverCharacteristics(BandUUID.disCharacteristics, for: service)
            default:
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard peripheral === self.peripheral else {
            generationGate.rejectStalePeripheral()
            staleCallbackRejections = generationGate.staleCallbackRejections
            return
        }
        if let error {
            lastMessage = "Characteristics unavailable: \(error.localizedDescription)"
            if service.uuid == BandUUID.service {
                let reason = BandDisconnectionReason.characteristicDiscoveryFailed(error.localizedDescription)
                lastDisconnectionReason = reason
                transportLifecycle = .failed(reason)
                status = .failed("WHOOP GATT characteristic discovery failed: \(error.localizedDescription)")
            }
            return
        }
        if service.uuid == BandUUID.service {
            discoveryGate.notePrimaryServiceDiscovered()
            let identifiers = (service.characteristics ?? []).map(\.uuid)
            pendingNativeRoutes.recordCharacteristicDiscovery(
                found08: identifiers.contains(BandUUID.research08),
                found09: identifiers.contains(BandUUID.research09))
            publishNativeRoutes(force: true)
        }
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case BandUUID.commandTo:
                commandCharacteristic = characteristic
                discoveryGate.noteCommandWriteDiscovered()
            case BandUUID.heartRateMeasurement:
                hrCharacteristic = characteristic
                if characteristic.properties.contains(.notify) {
                    if !characteristic.isNotifying {
                        peripheral.setNotifyValue(true, for: characteristic)
                    } else {
                        hrSubscriptionConfirmedAt = Date()
                    }
                } else {
                    lastMessage = "The band did not expose HR notifications on 0x2A37."
                }
            case BandUUID.firmwareRevision, BandUUID.hardwareRevision, BandUUID.serialNumber, BandUUID.modelNumber, BandUUID.softwareRevision, BandUUID.manufacturerName:
                if characteristic.properties.contains(.read) {
                    peripheral.readValue(for: characteristic)
                }
            case BandUUID.batteryLevel:
                batteryCharacteristic = characteristic
                peripheral.readValue(for: characteristic)
                if characteristic.properties.contains(.notify), !characteristic.isNotifying {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            default:
                if BandUUID.notifiable.contains(characteristic.uuid),
                   !notifyCharacteristics.contains(where: { $0.uuid == characteristic.uuid }) {
                    notifyCharacteristics.append(characteristic)
                    // Restored cached CCCD state is not proof of fresh delivery.
                    // The existing serialized registration planner owns all writes.
                    let active = characteristic.isNotifying && !restoredCCCDRearm.needsRearm
                    discoveryGate.noteNotifiableDiscovered(characteristic.uuid, isNotifying: active)
                    if active {
                        subscribed.insert(characteristic.uuid)
                    }
                }
            }
        }
        if service.uuid == BandUUID.service, commandCharacteristic != nil,
           deviceSetupPhase == .discoveringServices {
            deviceSetupPhase = .preparingNotifications
            transportLifecycle = .subscribingNotifications(remaining: discoveryGate.requiredNotifiableCountRemaining)
        }
        advanceInitialNotificationRegistration()
        if hrBondConfirmed { resubscribeNotifyCharacteristics() }
        maybeBeginHandshake()
        confirmHelloIfReady()
        enqueueInitialHistoryRequestIfReady()
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        BLEDiagnosticLog.shared.log("notifyState uuid=\(characteristic.uuid.uuidString) notifying=\(characteristic.isNotifying) error=\(error?.localizedDescription ?? "none") gen=\(linkGeneration)")
        guard peripheral === self.peripheral else {
            generationGate.rejectStalePeripheral()
            staleCallbackRejections = generationGate.staleCallbackRejections
            return
        }
        // An OFF callback is only the first half of a restored CCCD cycle.
        // Do not complete or advance the serialized planner until ON settles.
        if restoredCCCDRearm.pendingOffUUIDs.contains(characteristic.uuid) {
            if error == nil {
                if restoredCCCDRearm.shouldReenableAfterNotifyState(uuid: characteristic.uuid, isNotifying: characteristic.isNotifying) {
                    subscribed.remove(characteristic.uuid)
                    discoveryGate.noteSubscriptionState(characteristic.uuid, isNotifying: false)
                    peripheral.setNotifyValue(true, for: characteristic)
                    return
                }
                BLEDiagnosticLog.shared.log("restored CCCD off transition not confirmed uuid=\(characteristic.uuid.uuidString)")
                subscribed.remove(characteristic.uuid)
                discoveryGate.noteSubscriptionState(characteristic.uuid, isNotifying: false)
                if characteristic.uuid == BandUUID.memfault {
                    _ = initialNotificationRegistration.complete(characteristic.uuid, notifying: false)
                    discoveryGate.noteOptionalMemfaultFailure()
                    advanceInitialNotificationRegistration()
                } else {
                    central.cancelPeripheralConnection(peripheral)
                }
                return
            }
            restoredCCCDRearm.clearPending(characteristic.uuid)
        }
        // CoreBluetooth may report transient ATT security errors while the
        // existing link negotiates encryption. Retry that exact CCCD before
        // falling back to the established pairing/HELLO recovery.
        if let error, !characteristic.isNotifying,
           peripheral.state == .connected, !hrBondConfirmed, !handshakeStarted,
           !helloBondProbe,
           let delay = initialNotificationRegistration.retryAuthentication(
               characteristic.uuid, transient: Self.isTransientRegistrationAuthentication(error)) {
            subscribed.remove(characteristic.uuid)
            discoveryGate.noteSubscriptionState(characteristic.uuid, isNotifying: false)
            let generation = connectionGeneration
            let link = linkGeneration
            let uuid = characteristic.uuid
            BLEDiagnosticLog.shared.log("initial CCCD transient authentication; retry in place uuid=\(uuid.uuidString)")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak peripheral] in
                guard let self, let peripheral, peripheral === self.peripheral,
                      peripheral.state == .connected, self.connectionGeneration == generation,
                      self.linkGeneration == link, !self.hrBondConfirmed,
                      !self.handshakeStarted, !self.helloBondProbe,
                      self.initialNotificationRegistration.pending == uuid else { return }
                peripheral.setNotifyValue(true, for: characteristic)
            }
            return
        }
        let initialCallback = initialNotificationRegistration.complete(
            characteristic.uuid, notifying: error == nil && characteristic.isNotifying)
        if initialCallback, initialNotificationRegistration.optionalMemfaultFailed {
            discoveryGate.noteOptionalMemfaultFailure()
        }
        if let error {
            if characteristic.uuid == BandUUID.heartRateMeasurement {
                hrResubscribePending = false
            }
            subscribed.remove(characteristic.uuid)
            discoveryGate.noteSubscriptionState(characteristic.uuid, isNotifying: false)
            if initialCallback, characteristic.uuid == BandUUID.memfault {
                BLEDiagnosticLog.shared.log("optional initial Memfault subscription unavailable; continue gen=\(linkGeneration)")
                advanceInitialNotificationRegistration()
                return
            }
            if characteristic.uuid == BandUUID.commandFrom || characteristic.uuid == BandUUID.data {
                BLEDiagnosticLog.shared.log("required subscription failed uuid=\(characteristic.uuid.uuidString)")
            }
            if isAuthenticationError(error) {
                lastMessage = "The strap needs pairing before it will stream. Accept the prompt, then reconnect."
                if characteristic.uuid == BandUUID.commandFrom || characteristic.uuid == BandUUID.data {
                    if !hrBondConfirmed {
                        deviceSetupPhase = .awaitingSystemPairing
                        transportLifecycle = .awaitingSystemPairing
                    }
                    maybeBeginHandshake(bondProbe: true)
                }
            } else {
                lastMessage = "Subscribe failed: \(error.localizedDescription)"
                if characteristic.uuid == BandUUID.commandFrom || characteristic.uuid == BandUUID.data {
                    lastDisconnectionReason = .notificationSubscriptionFailed(error.localizedDescription)
                }
            }
            return
        }
        if characteristic.isNotifying {
            subscribed.insert(characteristic.uuid)
        } else {
            subscribed.remove(characteristic.uuid)
        }
        discoveryGate.noteSubscriptionState(characteristic.uuid, isNotifying: characteristic.isNotifying)
        if !hrBondConfirmed && deviceSetupPhase == .preparingNotifications {
            transportLifecycle = .subscribingNotifications(remaining: discoveryGate.requiredNotifiableCountRemaining)
        }
        if characteristic.uuid == BandUUID.heartRateMeasurement {
            if characteristic.isNotifying {
                hrSubscriptionConfirmedAt = Date()
                if !hrBondConfirmed { hrSubscribedBeforeBond = true }
            }
        }
        if !initialCallback || characteristic.isNotifying || characteristic.uuid == BandUUID.memfault {
            advanceInitialNotificationRegistration()
        }
        maybeBeginHandshake()
        confirmHelloIfReady()
        enqueueInitialHistoryRequestIfReady()
        if characteristic.uuid == BandUUID.heartRateMeasurement {
            if !characteristic.isNotifying {
                if !hasFreshType40HeartRate(at: Date()) { liveHeartRate = nil }
                if hrResubscribePending {
                    hrResubscribePending = false
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            } else {
                hrResubscribePending = false
            }
        }
    }

    private func decodeDISString(_ data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        let raw = String(decoding: data, as: UTF8.self)
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        return cleaned.isEmpty ? nil : cleaned
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if characteristic.uuid == BandUUID.data, peripheral === self.peripheral, drainStartedAt != nil,
           error != nil || peripheral.state != .connected {
            historyRejectedDataCallbacks += 1
        }
        if characteristic.uuid == BandUUID.data, !rejectedDataCallbackLogged,
           (peripheral !== self.peripheral || error != nil || peripheral.state != .connected) {
            rejectedDataCallbackLogged = true
            BLEDiagnosticLog.shared.log("rejected data callback stalePeer=\(peripheral !== self.peripheral) error=\(error?.localizedDescription ?? "none") state=\(peripheral.state.rawValue) bytes=\(characteristic.value?.count ?? 0) gen=\(linkGeneration)")
        }
        guard peripheral === self.peripheral else {
            generationGate.rejectStalePeripheral()
            staleCallbackRejections = generationGate.staleCallbackRejections
            return
        }
        guard error == nil, peripheral.state == .connected else { return }
        lastPacketReceivedAt = Date()
        switch characteristic.uuid {
        case BandUUID.heartRateMeasurement:
            if let value = characteristic.value, !value.isEmpty {
                let admitted = capturePassiveLiveNotification(value, uuid: characteristic.uuid)
                pendingPipelineDiagnostics.recordNotificationChunk(
                    characteristicUUID: characteristic.uuid.uuidString, byteCount: value.count,
                    wroteJSONL: admitted)
                publishPipelineDiagnostics()
            }
            handleHeartRate(characteristic)
        case BandUUID.firmwareRevision:
            if let version = decodeDISString(characteristic.value) {
                firmwareIdentityReads[BandUUID.firmwareRevision] = (version, Date())
                observeFirmwareChange(version, peer: peripheral.identifier)
                firmwareRevision = version
                if pendingPairID == nil {
                    UserDefaults.standard.set(version, forKey: Keys.cachedFirmware)
                    firmwareProvenanceStore.observe(
                        deviceScope: firmwareProvenanceDeviceScope(for: peripheral.identifier),
                        sessionID: firmwareProvenanceSessionID,
                        observedUnix: Date().timeIntervalSince1970,
                        firmwareVersion: version,
                        source: .disFirmwareRead
                    )
                }
                pendingPipelineDiagnostics.updateDeviceMetadata(
                    firmwareRevision: version,
                    hardwareRevision: hardwareRevision,
                    modelNumber: modelNumber
                )
                publishPipelineDiagnostics(force: true)
            }
        case BandUUID.hardwareRevision:
            if let hw = decodeDISString(characteristic.value) {
                firmwareIdentityReads[BandUUID.hardwareRevision] = (hw, Date())
                hardwareRevision = hw
                if pendingPairID == nil { UserDefaults.standard.set(hw, forKey: Keys.cachedHardware) }
                pendingPipelineDiagnostics.updateDeviceMetadata(
                    firmwareRevision: firmwareRevision,
                    hardwareRevision: hw,
                    modelNumber: modelNumber
                )
                publishPipelineDiagnostics(force: true)
            }
        case BandUUID.serialNumber:
            if let serial = decodeDISString(characteristic.value) {
                serialNumber = serial
                if pendingPairID == nil { UserDefaults.standard.set(serial, forKey: Keys.cachedSerial) }
            }
        case BandUUID.modelNumber:
            if let model = decodeDISString(characteristic.value) {
                firmwareIdentityReads[BandUUID.modelNumber] = (model, Date())
                modelNumber = model
                currentBandModel = model
                if pendingPairID == nil { UserDefaults.standard.set(model, forKey: Keys.cachedModel) }
                pendingPipelineDiagnostics.updateDeviceMetadata(
                    firmwareRevision: firmwareRevision,
                    hardwareRevision: hardwareRevision,
                    modelNumber: model
                )
                publishPipelineDiagnostics(force: true)
            }
        case BandUUID.batteryLevel:
            if let value = characteristic.value, let level = value.first, level <= 100 {
                recordBattery(Double(level), source: .standardGATT)
            }
        default:
            if BandUUID.notifiable.contains(characteristic.uuid),
               let value = characteristic.value, !value.isEmpty {
                handleChunk(value, uuid: characteristic.uuid)
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        BLEDiagnosticLog.shared.log("didWrite char=\(characteristic.uuid.uuidString) err=\(error?.localizedDescription ?? "none") gen=\(linkGeneration) helloInFlight=\(commandInFlight)")
        guard peripheral === self.peripheral else {
            generationGate.rejectStalePeripheral()
            staleCallbackRejections = generationGate.staleCallbackRejections
            return
        }
        if firmwareBLELease != nil {
            if characteristic == commandCharacteristic { firmwareBLEWriteCompleted(error: error) }
            return
        }
        guard characteristic == commandCharacteristic,
              commandInFlight, !commandWriteTimedOut else { return }
        if error == nil, commandQueue.first?.opcode == BandCommand.historicalDataResult.rawValue {
            // The owner trace confirms a separate firmware 0x17 result. Keep
            // the ATT slot until both callbacks have been received.
            guard historyAckTransferGeneration == historySyncGeneration else { return }
            historyAckExchange?.noteWrite()
            completeHistoryAcknowledgementIfReady()
            return
        }
        commandDeadline?.cancel()
        commandDeadline = nil
        if let error {
            if let id = commandQueue.first?.contactClockReanchorID {
                retireContactClockReanchor(id: id)
                if !isAuthenticationError(error) {
                    // Actual ATT failure callback owns this slot. The optional
                    // evidence read failed; no retry and no history failure.
                    completeCommandSent()
                    return
                }
                // Authentication loss must still take the normal failure
                // path below, not be hidden by the optional evidence read.
            }
            if commandQueue.first?.opcode == BandCommand.clientHello.rawValue { helloExchange = nil }
            if isAuthenticationError(error), commandQueue.first?.contactClockReanchorID == nil, helloAttempts < 2 {
                helloAttempts += 1
                if !hrBondConfirmed {
                    deviceSetupPhase = .awaitingSystemPairing
                    transportLifecycle = .awaitingSystemPairing
                }
                lastMessage = "Waiting for the pairing prompt — accept it to authenticate the strap."
                let generation = linkGeneration
                let connGen = connectionGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    guard let self else { return }
                    guard self.generationGate.accept(callbackGeneration: connGen),
                          self.linkGeneration == generation else {
                        self.staleCallbackRejections = self.generationGate.staleCallbackRejections
                        return
                    }
                    self.commandInFlight = false
                    self.pump()
                }
                return
            }
            if let failed = commandQueue.first, let onFailure = failed.onFailure {
                commandQueue.removeFirst()
                onFailure(error.localizedDescription)
                commandInFlight = false
                pump()
                return
            }
            let failure = "The strap rejected a command: \(error.localizedDescription)"
            lastDisconnectionReason = isAuthenticationError(error)
                ? .authenticationLost
                : .commandWriteTimedOut(opcode: commandQueue.first?.opcode ?? 0)
            if drainStartedAt != nil { finishDrain(reason: failure, restoreConnectedState: false) }
            historySyncError = failure
            status = .failed(failure)
            transportLifecycle = .failed(lastDisconnectionReason ?? .authenticationLost)
            // Repeated authentication rejection needs a new user-initiated
            // pairing attempt, rather than an endless background reconnect.
            if isAuthenticationError(error) {
                wantsConnection = false
                bondRecoveryPausedAt = Date()
                lastConnectionRepair = "Authentication recovery paused"
            }
            // End the failed ATT link before retrying. A reconnect attempt
            // against an already-connected peripheral cannot restart bonding.
            central.cancelPeripheralConnection(peripheral)
            return
        }
        let finished = commandQueue.first?.opcode
        let onWrite = commandQueue.first?.onWrite
        if finished == BandCommand.setGenericHRProfile.rawValue {
            hrEnableQueued = false
            let bodyByte = commandQueue.first?.body.first ?? 0x01
            hrProfileEnabled = (bodyByte == 0x01)
            isBroadcastingHR = hrProfileEnabled
        }
        completeCommandSent()
        onWrite?()
        if finished == BandCommand.clientHello.rawValue {
            if !hrBondConfirmed { deviceSetupPhase = .authenticating }
            armHandshakeDeadline(seconds: 10)
            resubscribeNotifyCharacteristics()
            if helloBondProbe {
                // An authenticated CCCD can require an initial hello write to
                // trigger pairing. Send a fresh hello after enabling command
                // notifications so the real reply can be correlated.
                helloExchange = nil
                helloBondProbe = false
                handshakeStarted = false
                advanceInitialNotificationRegistration()
                maybeBeginHandshake()
            } else {
                helloExchange?.writeCompleted = true
                confirmHelloIfReady()
            }
        }
    }


    // MARK: - Manufacturer-authorized firmware transport

    /// Refresh only DIS metadata, on the existing authenticated link. Do not
    /// infer fresh hardware or firmware identity from UserDefaults or HELLO
    /// cached values. This is not an update request.
    func refreshFirmwareInstallIdentity() {
        guard firmwareBLELease == nil, hrBondConfirmed, let peripheral,
              peripheral.state == .connected, !commandInFlight, commandQueue.isEmpty,
              drainStartedAt == nil, !isSavingHistory else { return }
        let required = [BandUUID.firmwareRevision, BandUUID.hardwareRevision, BandUUID.modelNumber]
        for service in peripheral.services ?? [] {
            for characteristic in service.characteristics ?? []
                where required.contains(characteristic.uuid) && characteristic.properties.contains(.read) {
                peripheral.readValue(for: characteristic)
            }
        }
        if let batteryCharacteristic, batteryCharacteristic.properties.contains(.read) {
            peripheral.readValue(for: batteryCharacteristic)
        }
    }

    private func observedFirmwareBLEIdentity() -> FirmwareInstallLinkEvidence? {
        guard let peripheral, peripheral.state == .connected,
              preferredBandID == peripheral.identifier.uuidString, pendingPairID == nil,
              hrBondConfirmed, isBonded,
              let fw = firmwareIdentityReads[BandUUID.firmwareRevision],
              let hw = firmwareIdentityReads[BandUUID.hardwareRevision],
              let model = firmwareIdentityReads[BandUUID.modelNumber],
              firmwareRevision == fw.value, hardwareRevision == hw.value, modelNumber == model.value,
              !fw.value.isEmpty, !hw.value.isEmpty, !model.value.isEmpty else { return nil }
        return FirmwareInstallLinkEvidence(deviceID: peripheral.identifier.uuidString,
            device: .init(model: model.value, hardware: hw.value, firmware: fw.value),
            generation: linkGeneration, authenticated: true,
            identityObservedAt: min(fw.at, min(hw.at, model.at)),
            batteryPercent: batteryPercent, batteryObservedAt: batteryObservedAt)
    }

    func claimFirmwareBLE(deviceID: String, device: FirmwarePackageDelivery.Device,
                          targetVersion: String, imageSHA256: String) -> UUID? {
        // This check precedes EVERY claim. There are no shipping approved
        // targets. Do not replace it with a preference/developer toggle.
        guard FirmwareBLEReleaseApproval.permits(device: device, targetVersion: targetVersion,
                                                imageSHA256: imageSHA256),
              firmwareBLELease == nil, historyForegroundActive, status.isReady,
              !pickerMode, pendingPairID == nil, !commandInFlight, commandQueue.isEmpty,
              currentWriteID == nil, !commandWriteTimedOut,
              drainStartedAt == nil, historyAbortReason == nil, historyRestartWork == nil,
              !clockPreflightPendingHistoryStart, contactClockReanchor == nil, backgroundSyncCompletion == nil,
              !isSavingHistory, !isAnalyzingHistory, !historyRecoveryRunning,
              !historyRecoveryPending, !historyPersistenceStalled, !hasIncompleteHistory,
              !hasUnsavedArchiveRecords, pendingRevisionEntries.isEmpty, !revisionPersistenceFailed,
              captureWriter == nil, rawCaptureWriter == nil, !rawIMUCaptureActive,
              !isLiveSession, !isBroadcastingHR, !alarmWritePending, !testingBuzz, !isRebooting,
              !sensorLeaseRegistry.currentPlan().activeConsumerKinds.contains(where: { $0.isCriticalUserSession }),
              let commandCharacteristic, commandCharacteristic.properties.contains(.write),
              subscribed.contains(BandUUID.commandFrom),
              notifyCharacteristics.contains(where: { $0.uuid == BandUUID.commandFrom && $0.isNotifying }),
              let observed = observedFirmwareBLEIdentity(), observed.deviceID == deviceID,
              observed.device == device, observed.hasFreshIdentity(at: Date()), observed.hasSafeBattery(at: Date())
        else { return nil }
        let session = FirmwareBLELease(deviceID: deviceID, generation: linkGeneration, device: device)
        firmwareBLELease = session
        lastMessage = "Authorized firmware transport has exclusive ownership."
        return session.token
    }

    func firmwareBLEEvidence(lease: UUID) -> FirmwareInstallLinkEvidence? {
        guard let session = firmwareBLELease, session.token == lease, !session.retiring,
              session.generation == linkGeneration, historyForegroundActive,
              !isLiveSession, !isBroadcastingHR, !rawIMUCaptureActive,
              !sensorLeaseRegistry.currentPlan().activeConsumerKinds.contains(where: { $0.isCriticalUserSession }),
              drainStartedAt == nil, captureWriter == nil, !commandInFlight, commandQueue.isEmpty,
              let observed = observedFirmwareBLEIdentity(), observed.deviceID == session.deviceID,
              observed.device == session.device, observed.hasSafeBattery(at: Date()) else { return nil }
        return observed
    }

    /// Only the claimed adapter can reach this write path. Normal command
    /// scheduling remains suspended through disconnect, even after a timeout.
    /// No automatic retry (including the ordinary ATT authentication retry).
    @MainActor
    func sendFirmwareBLE(_ command: FirmwareGen5TransferPlan.Command,
                         lease: UUID) async -> FirmwareInstallReply? {
        do { try await Task.sleep(nanoseconds: UInt64(Self.commandSpacing * 1_000_000_000)) }
        catch { return nil }
        guard !Task.isCancelled, firmwareBLEEvidence(lease: lease) != nil,
              let session = firmwareBLELease, session.exchange == nil, session.continuation == nil,
              let peripheral, let characteristic = commandCharacteristic else { return nil }
        let sequence = commandSeq
        let frame = Data(Gen5Frame.build([BandPacket.command, sequence, command.operation.rawValue] + Array(command.body)))
        guard frame.count <= peripheral.maximumWriteValueLength(for: .withResponse) else { return nil }
        commandSeq &+= 1
        return await withCheckedContinuation { completion in
            session.exchange = FirmwareBLEReplyExchange(operation: command.operation, sequence: sequence)
            session.continuation = completion
            let timeout = DispatchWorkItem { [weak self, weak session] in
                guard let self, let session, self.firmwareBLELease === session,
                      session.exchange?.sequence == sequence else { return }
                self.retireFirmwareBLE(session)
            }
            session.timeout = timeout
            // Bound the whole exchange, not just the ATT callback.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timeout)
            peripheral.writeValue(frame, for: characteristic, type: .withResponse)
        }
    }

    private func receiveFirmwareBLEReply(_ inner: [UInt8], uuid: CBUUID) {
        guard let session = firmwareBLELease, !session.retiring,
              session.generation == linkGeneration,
              var exchange = session.exchange else { return }
        guard exchange.receive(inner, onCommandRoute: uuid == BandUUID.commandFrom) else { return }
        session.exchange = exchange
        if let reply = exchange.completedReply { session.finish(reply) }
    }

    private func firmwareBLEWriteCompleted(error: Error?) {
        guard let session = firmwareBLELease, !session.retiring,
              session.generation == linkGeneration,
              var exchange = session.exchange else { return }
        guard error == nil else { retireFirmwareBLE(session); return }
        exchange.noteWrite()
        session.exchange = exchange
        if let reply = exchange.completedReply { session.finish(reply) }
    }

    private func retireFirmwareBLE(_ session: FirmwareBLELease) {
        guard firmwareBLELease === session else { return }
        session.retiring = true
        session.finish(nil)
        // Keep the lease installed until resetLink; a delayed ATT completion
        // must never settle a newly dispatched normal history command.
        if let peripheral, peripheral.state == .connected || peripheral.state == .connecting {
            central.cancelPeripheralConnection(peripheral)
        }
    }

    func releaseFirmwareBLE(lease: UUID) {
        guard let session = firmwareBLELease, session.token == lease else { return }
        retireFirmwareBLE(session)
    }


    /// Read-only query for archived 1 Hz band heart-rate samples overlapping a
    /// time window (e.g. a saved GPS run). Calls `completion` on the main queue.
    func readHeartRateSamples(from startUnix: Int, through endUnix: Int,
                              completion: @escaping ([(unix: Int, bpm: Int)]) -> Void) {
        guard startUnix <= endUnix else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        archiveWriter.samples(from: startUnix, through: endUnix) { result in
            switch result {
            case .success(let rows):
                let pairs = rows.compactMap { row -> (unix: Int, bpm: Int)? in
                    let bpm = Int(row.heartRate)
                    guard row.wearing, (40...230).contains(bpm) else { return nil }
                    return (unix: row.unix, bpm: bpm)
                }
                completion(pairs)
            case .failure:
                completion([])
            }
        }
    }
}
