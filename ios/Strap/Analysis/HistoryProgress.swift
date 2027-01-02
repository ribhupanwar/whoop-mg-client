import Foundation

/// One foreground request per activation. Only an actual drain consumes it:
/// connecting, waiting for clock preflight or saving another pass leaves it queued.
struct ForegroundHistoryIntent {
    /// Exact volatile identity of a clean, current-link completion. This never
    /// inherits the persisted last-history timestamp across another peer or link.
    struct ReceiptIdentity: Equatable {
        let peer: UUID
        let connectionGeneration: UInt64
        let historyGeneration: Int
        let clockRevision: Int
    }

    struct CleanReceipt: Equatable {
        let identity: ReceiptIdentity
        let completedUptime: TimeInterval
    }

    /// Volatile identity of an actual canonical input admitted after a clean
    /// transfer. A live lease alone cannot prove that its inputs are current.
    struct CanonicalInputScope: Equatable {
        let receipt: CleanReceipt
        let completedAt: Date
        let request: Int
        let retainedRevision: Int
        let retainedFirstUnix: Int
        let retainedLastUnix: Int
        let sleepGeneration: Int
        let correctionRevision: Int
        let wakeRevision: Int

        /// Diagnostic-only lifetime of a previously admitted, background-
        /// cancelled canonical input. This is not a clean-drain eligibility
        /// proof and never extends the original transfer receipt deadline.
        func canObserveBackgroundCancellation(currentRequest: Int, refreshPending: Bool,
                                              nowUptime: TimeInterval) -> Bool {
            guard request == currentRequest, refreshPending,
                  receipt.completedUptime.isFinite, receipt.completedUptime >= 0,
                  nowUptime.isFinite, nowUptime >= receipt.completedUptime else { return false }
            let deadline = receipt.completedUptime + HistorySyncPolicy.foregroundSeconds
            return deadline.isFinite && nowUptime < deadline
        }
    }

    /// The receipt fixes the deadline; repeated activations cannot extend it.
    /// Callers must independently establish current authentication, clean
    /// durability and no urgent, recovery or known-backlog obligation.
    func deferralDeadline(nowUptime: TimeInterval, receipt: CleanReceipt?,
                          currentIdentity: ReceiptIdentity?, clean: Bool,
                          canonicalWorkPending: Bool) -> TimeInterval? {
        fixedReceiptDeadline(nowUptime: nowUptime, receipt: receipt,
            currentIdentity: currentIdentity, clean: clean, eligible: canonicalWorkPending)
    }

    /// Ordinary settled reopen does not create new work before the same fixed
    /// deadline. Only proven steady saved/current work can use this lane.
    func ordinaryDeferralDeadline(nowUptime: TimeInterval, receipt: CleanReceipt?,
                                  currentIdentity: ReceiptIdentity?, clean: Bool,
                                  savedCurrent: Bool, canonicalWorkCurrent: Bool) -> TimeInterval? {
        fixedReceiptDeadline(nowUptime: nowUptime, receipt: receipt,
            currentIdentity: currentIdentity, clean: clean,
            eligible: savedCurrent || canonicalWorkCurrent)
    }

    private func fixedReceiptDeadline(nowUptime: TimeInterval, receipt: CleanReceipt?,
                                      currentIdentity: ReceiptIdentity?, clean: Bool,
                                      eligible: Bool) -> TimeInterval? {
        guard isActive, pendingAt != nil, clean, eligible,
              let receipt, let currentIdentity, receipt.identity == currentIdentity,
              receipt.completedUptime.isFinite, receipt.completedUptime >= 0,
              nowUptime.isFinite, nowUptime >= receipt.completedUptime else { return nil }
        let deadline = receipt.completedUptime + HistorySyncPolicy.foregroundSeconds
        return deadline.isFinite && nowUptime < deadline ? deadline : nil
    }

    private(set) var isActive = false
    private var sceneIsActive = false
    private(set) var pendingAt: Date?

    @discardableResult
    mutating func activate(at now: Date) -> Bool {
        guard !sceneIsActive else { return false }
        sceneIsActive = true
        isActive = true
        if pendingAt == nil { pendingAt = now }
        return true
    }

    mutating func sceneBecameInactive() {
        sceneIsActive = false
    }

    mutating func deactivate() {
        sceneBecameInactive()
        isActive = false
        pendingAt = nil
    }

    mutating func beginDrain() -> Date? {
        defer { pendingAt = nil }
        return pendingAt
    }
}

/// Memory ownership, not a presentation flag. A cancelled/superseded
/// worker owns its captured rows until both its body and any earlier enqueued
/// result callback have returned. The main queue exclusively owns the token.
struct CanonicalHistoryWorkerLease {
    private(set) var owner: Int?
    var isActive: Bool { owner != nil }

    @discardableResult
    mutating func acquire(request: Int) -> Bool {
        guard owner == nil else { return false }
        owner = request
        return true
    }

    @discardableResult
    mutating func release(request: Int) -> Bool {
        guard owner == request else { return false }
        owner = nil
        return true
    }

    /// Called in the worker's defer on its serial queue, AFTER enqueueing a
    /// submitted result on the serial callback queue. The fence cannot execute
    /// until the worker closure returns; FIFO callback ordering also puts
    /// release behind the result callback, including every rejected result.
    static func enqueueReleaseFence(on workerQueue: DispatchQueue,
                                    callbackQueue: DispatchQueue = .main,
                                    completion: @escaping () -> Void) {
        workerQueue.async {
            callbackQueue.async { completion() }
        }
    }
}

enum HistorySyncPresentation: Equatable {
    case idle, preparing, receiving, validating, saving, analyzing, awaitingSleepEvidence, complete, failed

    /// Volatile proof of a successful canonical snapshot save for a specific
    /// completed transfer. This does NOT certify sleep evidence or the durable
    /// upgrade build stamp, and is never restored from saved preferences.
    struct SleepEvidenceWaitReceipt: Equatable {
        let request: Int
        let canonicalGeneration: Int
        let settlementToken: Int
        let transfer: ForegroundHistoryIntent.ReceiptIdentity
        let completedAt: Date

        func canDisplay(current: Self?, publishedAt: Date?, acceptedRevision: Int,
                        canonicalCurrent: Bool, upgradePending: Bool, boundaryPending: Bool,
                        operationalWorkPending: Bool, cleanArchive: Bool) -> Bool {
            self == current && canonicalGeneration > 0 && acceptedRevision == canonicalGeneration
                && publishedAt == completedAt && canonicalCurrent && upgradePending && boundaryPending
                && !operationalWorkPending && cleanArchive
        }
    }

    init(preparing: Bool, receiving: Bool, validating: Bool, saving: Bool,
         analyzing: Bool, failed: Bool, incomplete: Bool, hasDurableCompletion: Bool,
         metricsPending: Bool = false, awaitingSleepEvidence: Bool = false) {
        if validating { self = .validating }
        else if receiving { self = .receiving }
        else if preparing { self = .preparing }
        else if saving { self = .saving }
        else if analyzing { self = .analyzing }
        else if awaitingSleepEvidence && metricsPending && hasDurableCompletion && !failed && !incomplete {
            self = .awaitingSleepEvidence
        }
        else if metricsPending && !failed && !incomplete { self = .analyzing }
        else if failed { self = .failed }
        else if hasDurableCompletion && !incomplete { self = .complete }
        else { self = .idle }
    }

    var isWorking: Bool {
        switch self {
        case .preparing, .receiving, .validating, .saving, .analyzing: return true
        case .idle, .awaitingSleepEvidence, .complete, .failed: return false
        }
    }
}

/// Counters describe measured work. Network progress has no invented percentage.
struct HistoryProgress: Equatable {
    /// Each label marks entry into real work. These units have no known percentage.
    enum Preparation: String {
        case sampleSummary = "Reading the local sample window"
        case restingHR = "Analyzing resting heart rate"
        case restingHRV = "Analyzing resting HRV"
        case sleepPeriods = "Checking sleep periods"
        case sleepSessions = "Preparing sleep sessions"
        case awakeStrain = "Analyzing awake strain"
        case steps = "Summarizing steps"
        case activities = "Checking activities"
        case stressWindows = "Checking stress windows"
        case stressEngine = "Analyzing stress evidence"
        case respiration = "Checking respiratory evidence"
        case oxygen = "Checking oxygen evidence"
        case stressShares = "Summarizing stress evidence"
        case boundaryEvidence = "Checking sleep boundary evidence"
        case retainedSessions = "Reconciling retained sleep sessions"
        case dailyIndex = "Preparing daily metric ranges"
        case firstDay = "Checking the first day's metrics"
        case historicalSleepRepair = "Checking older sleep sessions"
        case canonicalStrainReconciliation = "Reconciling daily strain"
        case dailyMetricsMerge = "Reconciling daily metrics"
        case stressCalibration = "Checking stress calibration"
        case awakeStressShare = "Summarizing awake stress"
        case outsideWorkoutStressShare = "Summarizing stress outside workouts"
        case stressSeries = "Preparing stress history"
        case retainedLiveRR = "Checking retained heart rhythm evidence"
        case stressV2 = "Analyzing stress history"
        case stressV3Reference = "Checking stress research reference"
        case stressV3 = "Analyzing stress research evidence"
        case incrementalSummary = "Preparing metric checkpoints"
        case latestSleepReport = "Preparing latest sleep report"
        case restDiagnostics = "Checking resting signal quality"
        case dailySleepReports = "Preparing daily sleep reports"

        var isPostNight: Bool {
            switch self {
            case .sampleSummary, .restingHR, .restingHRV, .sleepPeriods, .sleepSessions: return false
            default: return true
            }
        }
    }

    enum PreparationOutcome: String { case started, completed, cancelled }

    /// A synchronous, optional diagnostic span on the existing analysis queue.
    /// It has no ownership of scheduling, persistence, or metric publication.
    /// A completed span means this work returned, not that history was saved.
    struct PreparationTrace {
        private var active: Preparation?
        private let observe: ((Preparation, PreparationOutcome) -> Void)?

        init(observe: ((Preparation, PreparationOutcome) -> Void)? = nil) {
            self.observe = observe
        }

        mutating func begin(_ phase: Preparation, shouldContinue: () -> Bool,
                            progress: ((Preparation) -> Void)? = nil) -> Bool {
            guard active == nil, shouldContinue() else { return false }
            active = phase
            observe?(phase, .started)
            progress?(phase)
            guard shouldContinue() else {
                finish(.cancelled)
                return false
            }
            return true
        }

        mutating func end(shouldContinue: () -> Bool) -> Bool {
            let continuing = shouldContinue()
            finish(continuing ? .completed : .cancelled)
            return continuing
        }

        mutating func finish(_ outcome: PreparationOutcome) {
            guard outcome != .started, let phase = active else { return }
            active = nil
            observe?(phase, outcome)
        }
    }

    enum Stage: String {
        case preparing, nights, days, finishing

        var title: String {
            switch self {
            case .preparing: return "Preparing"
            case .nights: return "Analyzing Sleep"
            case .days: return "Updating Daily Metrics"
            case .finishing: return "Finalizing Metrics"
            }
        }
    }
    let stage: Stage
    let completed: Int
    let total: Int
    let reused: Int
    let startedAt: Date
    let lastStepAt: Date
    var preparation: Preparation? = nil

    var title: String {
        switch stage {
        case .preparing:
            return preparation?.isPostNight == true ? "Analyzing your metrics" : "Preparing your history"
        case .nights: return "Analyzing sleep"
        case .days: return "Updating daily metrics"
        case .finishing: return "Finalizing your metrics"
        }
    }
    var fraction: Double? {
        guard total > 0, stage == .nights || stage == .days else { return nil }
        return min(1, max(0, Double(completed) / Double(total)))
    }
    func detail(now: Date) -> String {
        let age = max(0, Int(now.timeIntervalSince(lastStepAt)))
        if stage == .preparing || (stage == .finishing && preparation != nil) {
            let action = preparation?.rawValue ?? "Waiting for local analysis to start"
            return age >= 120 ? "\(action). Last progress \(age)s ago." : action
        }
        if age >= 120 { return "Last progress \(age)s ago." }
        guard total > 0 else { return "Your results update here automatically." }
        let unit = stage == .nights ? "nights" : "days"
        var text = "\(completed) of \(total) \(unit) · \(reused) reused"
        // Reused work is nearly instant: do not infer an ETA from cached units.
        if reused == 0, completed >= 3, completed < total {
            let elapsed = now.timeIntervalSince(startedAt)
            if elapsed >= 5 {
                let seconds = Int(ceil(elapsed / Double(completed) * Double(total - completed)))
                text += " · about \(max(1, (seconds + 59) / 60)) min left"
            }
        }
        return text
    }
}

enum HistorySyncPolicy {
    static let periodicSeconds: TimeInterval = 15 * 60
    static let foregroundSeconds: TimeInterval = 90

    enum InitialDrainTimeout: Equatable {
        case notificationReadiness
        case rangeWrite
        case commandWrite
        case firmwareResponse
        case firstFrame

        /// A silent or unresponsive offload must not retry on the same
        /// potentially stalled notification stream after abort succeeds.
        var reconnectAfterConfirmedAbort: Bool {
            self == .firstFrame || self == .firmwareResponse
        }
    }

    // Independent bounded budgets for readiness and queuing. The existing
    // first-frame deadline is still measured in full after the actual ATT
    // write callback, not when the request was placed in the command queue.
    static let historyNotificationReadinessSeconds: TimeInterval = 25
    static let historyRequestWriteSeconds: TimeInterval = 60

    static func initialDrainTimeout(now: Date, startedAt: Date,
                                    queuedAt: Date?, writtenAt: Date?,
                                    firstFrameSeconds: TimeInterval, acceptedAt: Date? = nil,
                                    rangePreflight: HistoryRangePreflight? = nil) -> InitialDrainTimeout? {
        if let writtenAt {
            if let acceptedAt {
                return now.timeIntervalSince(max(writtenAt, acceptedAt)) >= firstFrameSeconds ? .firstFrame : nil
            }
            return now.timeIntervalSince(writtenAt) >= firstFrameSeconds ? .firmwareResponse : nil
        }
        if let queuedAt {
            return now.timeIntervalSince(queuedAt) >= historyRequestWriteSeconds ? .commandWrite : nil
        }
        if let rangePreflight {
            // A delayed range query must not consume the independent budget
            // for SEND_HISTORICAL_DATA.
            if let rangeWritten = rangePreflight.writtenAt {
                // Fallback becomes eligible after five seconds. If the
                // notification route vanished, bound that readiness wait too.
                return now.timeIntervalSince(rangeWritten) >= historyNotificationReadinessSeconds
                    ? .notificationReadiness : nil
            }
            return now.timeIntervalSince(rangePreflight.queuedAt) >= historyRequestWriteSeconds
                ? .rangeWrite : nil
        }
        return now.timeIntervalSince(startedAt) >= historyNotificationReadinessSeconds
            ? .notificationReadiness : nil
    }

    /// Repeated no-progress sessions keep the existing short recovery
    /// budget, but consecutive exhausted cycles back off rather than
    /// continuously reconnecting every 90 seconds. Never infer that a
    /// sleeping or unresponsive band has no stored records.
    static func silentHistoryCooldown(consecutiveFailures: Int) -> TimeInterval {
        let cycles = max(0, consecutiveFailures) / 3
        let exponent = min(4, max(0, cycles - 1))
        return min(periodicSeconds, foregroundSeconds * Double(1 << exponent))
    }

    static func emptyCompletionIncident(historicalFrames: Int, reportedPages: Int?,
                                        recoveringSilentOffload: Bool) -> HistoryOffloadIncident.Stage? {
        guard historicalFrames == 0 else { return nil }
        if let reportedPages, reportedPages > 0 { return .backlogWithoutRecords }
        if recoveringSilentOffload, reportedPages == nil { return .emptyRecoveryWithoutRange }
        return nil
    }

    /// One same-link reattempt is allowed only after an explicit empty completion
    /// on an accepted, demonstrably responsive data route. The caller must first
    /// confirm the existing non-trimming abort exchange. Never use byte count alone
    /// or this policy as evidence of a completed history transfer.
    static func shouldRetryResponsiveEmptyCompletion(
        incident: HistoryOffloadIncident, repairAttempts: Int, silentFailures: Int
    ) -> Bool {
        guard incident.stage == .backlogWithoutRecords, repairAttempts == 0, silentFailures == 0,
              incident.requestWritten, incident.requestAccepted,
              let pages = incident.reportedPages, pages > 0,
              incident.historicalFrames == 0, incident.dataBytesAfterAcceptance > 0,
              incident.rejectedDataCallbacks == 0,
              let evidence = incident.dataRouteEvidence, evidence.historicalFrames == 0,
              evidence.droppedBytes == 0, evidence.badFrames == 0,
              evidence.unsupportedHeaders == 0 else { return false }
        return evidence.nonMetadataFrames > 0
    }

    /// Maximum gap between the band's newest record and the durable archive
    /// frontier allowed to confirm an empty drain (OpenStrap/edge `kDrainedEmptyGapSec`).
    static let emptyDrainFrontierGapSeconds: Int = 300

    /// Maximum age of the newest durably stored record allowed to treat an
    /// empty `HISTORY_COMPLETE` pass as "up to date". Multi-day / 36h-old
    /// archives must not be marked current simply because a drain came back empty.
    static let recentEmptyFrontierMaxAgeSeconds: TimeInterval = 6 * 3600

    /// Correlated empty-drain confirmation: only confirm the durable archive as
    /// current when authenticated connected hardware finishes with matching
    /// generation/connection/clock, positively correlated zero-backlog range
    /// evidence arrived, zero unsaved records or gaps exist, and the durable
    /// frontier is valid, non-future, and sufficiently recent.
    static func canConfirmEmptyDrainAsUpToDate(
        now: Date,
        completed: Bool,
        persistClean: Bool,
        integrityClean: Bool,
        generationMatches: Bool,
        connectionMatches: Bool,
        clockRevisionMatches: Bool,
        authenticated: Bool,
        rangePreflightConfirmed: Bool,
        reportedPages: Int?,
        reportedUsedRecords: Int = 0,
        strapReportedNewestUnix: Int?,
        durableFrontierUnix: Int?,
        maxFrontierAgeSeconds: TimeInterval = recentEmptyFrontierMaxAgeSeconds
    ) -> Bool {
        guard completed, persistClean, integrityClean,
              generationMatches, connectionMatches, clockRevisionMatches,
              authenticated, rangePreflightConfirmed else {
            return false
        }
        guard reportedPages == 0, reportedUsedRecords == 0 else { return false }
        guard let frontier = durableFrontierUnix, frontier > 0 else { return false }
        let nowSec = now.timeIntervalSince1970
        guard ClockDrift.isAcceptable(strapClock: Double(frontier), reference: nowSec) else {
            return false
        }
        guard let strapNewest = strapReportedNewestUnix, strapNewest > 0,
              ClockDrift.isAcceptable(strapClock: Double(strapNewest), reference: nowSec) else {
            return false
        }
        if strapNewest > frontier + emptyDrainFrontierGapSeconds {
            return false
        }
        let age = nowSec - Double(frontier)
        return age >= -ClockDrift.futureToleranceS && age <= maxFrontierAgeSeconds
    }

    // Bounded catch-up budget: only advancing, durably sealed passes qualify.
    static let maximumContinuationAttempts = 12
    static func shouldSync(now: Date, lastAttempt: Date?, manual: Bool = false,
                           foreground: Bool = false, emptyStreak: Int = 0) -> Bool {
        if manual { return true }
        guard let last = lastAttempt else { return true }
        let backoff = min(4.0, pow(2, Double(max(0, min(emptyStreak - 2, 2)))))
        let floor = foreground ? foregroundSeconds : periodicSeconds * backoff
        return now.timeIntervalSince(last) >= floor
    }

    /// A foreground resume must retry a persisted, incomplete night even when
    /// the normal foreground cooldown has not elapsed. A timed-out drain can
    /// leave a saved night truncated (e.g. an early wake with the band still
    /// reporting sleep); the cooldown must not suppress its recovery attempt.
    /// readHistory() still enforces pairing and active-drain guards.
    static func shouldResumeIncompleteForeground(hasIncompleteHistory: Bool,
                                                 now: Date, lastAttempt: Date?,
                                                 foreground: Bool = true) -> Bool {
        hasIncompleteHistory || shouldSync(now: now, lastAttempt: lastAttempt, foreground: foreground)
    }

    /// A first explicit End Sleep can request the normal authenticated
    /// history pull when recent measurements are missing, even if the
    /// previous drain completed normally. Use the existing foreground
    /// freshness/cooldown rather than introducing a new sensor threshold.
    /// A future-dated measurement does not authorize another pull.
    static func shouldRefreshForManualSleepEnd(now: Date, latestRetainedUnix: Int?,
                                                lastAttempt: Date?, alreadyAcknowledged: Bool) -> Bool {
        guard !alreadyAcknowledged,
              shouldSync(now: now, lastAttempt: lastAttempt, foreground: true) else { return false }
        guard let latestRetainedUnix else { return true }
        let age = now.timeIntervalSince1970 - Double(latestRetainedUnix)
        return age >= foregroundSeconds
    }

    /// Chase only a genuinely advancing, still-old backlog. Never spin on
    /// duplicate/empty chunks or a future-dated strap clock.
    static func shouldContinue(timedOut: Bool, sealedAndAcknowledged: Bool, newestInserted: Int?, previous: Int?, attempts: Int, now: Date) -> Bool {
        guard timedOut, sealedAndAcknowledged, attempts < maximumContinuationAttempts, let newest = newestInserted, newest > 0,
              previous.map({ newest > $0 }) ?? true else { return false }
        let lag = now.timeIntervalSince1970 - Double(newest)
        return lag > 5 * 60
    }
}

/// Tied to the peer that reported RTC loss, including across reconnects.
struct HistoryClockGate {
    private var invalidPeers: Set<UUID> = []
    private(set) var revision = 0

    mutating func noteLoss(on peer: UUID) {
        invalidPeers.insert(peer)
        revision &+= 1
    }
    mutating func noteSynchronization(on peer: UUID) {
        invalidPeers.remove(peer)
    }

    func permitsHistory(on peer: UUID) -> Bool { !invalidPeers.contains(peer) }
}

/// Generation-scoped read-only GET_DATA_RANGE preflight. Wait for the actual
/// ATT write and correlated response, in either order. A missing/unsupported
/// response is not evidence of an empty archive: allow one bounded fallback
/// after the write, leaving the range unknown.
struct HistoryRangePreflight {
    static let responseWaitSeconds: TimeInterval = 5
    let queuedAt: Date
    private(set) var sequence: UInt8?
    private(set) var writtenAt: Date?
    private(set) var receivedResponse = false
    private(set) var receivedPending = false

    init(queuedAt: Date) { self.queuedAt = queuedAt }

    mutating func noteDispatch(sequence: UInt8) {
        self.sequence = sequence
        writtenAt = nil
        receivedResponse = false
        receivedPending = false
    }

    mutating func noteWrite(at now: Date) {
        guard sequence != nil, writtenAt == nil else { return }
        writtenAt = now
    }

    @discardableResult
    mutating func notePending(sequence: UInt8) -> Bool {
        guard self.sequence == sequence, !receivedResponse else { return false }
        receivedPending = true
        return true
    }

    @discardableResult
    mutating func receive(sequence: UInt8) -> Bool {
        guard self.sequence == sequence, !receivedResponse else { return false }
        receivedResponse = true
        return true
    }

    /// A callback wakeup requires both observations, never merely a pending
    /// response or the timer's deliberately bounded unknown-range fallback.
    var isConfirmed: Bool { writtenAt != nil && receivedResponse }

    func maySendHistory(now: Date) -> Bool {
        guard let writtenAt else { return false }
        // Only fall back when no matching reply arrived. A matching PENDING
        // confirms that the firmware is still servicing this range query.
        // The outer notification-readiness deadline remains the hard bound.
        return receivedResponse || (!receivedPending &&
            now.timeIntervalSince(writtenAt) >= Self.responseWaitSeconds)
    }
}

/// ATT completions and firmware responses can arrive in either order.
struct HistoryCommandExchange {
    enum Response: Equatable { case accepted, rejected }
    let sequence: UInt8
    private(set) var response: Response?
    private(set) var written = false

    var isConfirmed: Bool { written && response == .accepted }

    mutating func noteWrite() { written = true }

    @discardableResult
    mutating func receive(sequence: UInt8, success: Bool) -> Bool {
        guard self.sequence == sequence, response == nil else { return false }
        response = success ? .accepted : .rejected
        return true
    }
}


/// Bounded per-pass data-channel census. Only CRC-validated inner frames reach
/// observe; each UInt8 type has at most one counter. No payload or health values
/// are stored. A metadata frame or a realtime frame is not a history record.
struct HistoryOffloadDataEvidence: Codable, Equatable {
    private(set) var typeCounts: [UInt8: Int] = [:]
    private(set) var droppedBytes = 0
    private(set) var badFrames = 0
    private(set) var unsupportedHeaders = 0

    mutating func observe(type: UInt8) {
        typeCounts[type, default: 0] += 1
    }

    mutating func recordReassembly(dropped: Int, bad: Int, unsupported: Int) {
        droppedBytes += dropped
        badFrames += bad
        unsupportedHeaders += unsupported
    }

    var historicalFrames: Int { typeCounts[BandPacket.historicalData, default: 0] }
    var nonMetadataFrames: Int {
        typeCounts.filter { $0.key != BandPacket.metadata }.values.reduce(0, +)
    }

    var summary: String {
        let types = typeCounts.keys.sorted().map {
            String(format: "0x%02X:%d", Int($0), typeCounts[$0, default: 0])
        }.joined(separator: ",")
        return "Data types: \(types.isEmpty ? "none" : types) · Dropped bytes: \(droppedBytes) · Bad frames: \(badFrames) · Unsupported headers: \(unsupportedHeaders)"
    }
}

/// A local, peer-scoped record of a failed history transfer. A successful
/// command reply is not evidence of a functioning historical data stream.
/// Counters describe this pass only; they never assert a firmware defect.
struct HistoryOffloadIncident: Codable, Equatable {
    enum Stage: String, Codable {
        case notificationReadiness, rangeWrite, commandWrite, firmwareResponse
        case firstFrame, backlogWithoutRecords, emptyRecoveryWithoutRange, persistence
        case sequenceContinuity, markerVerification, burstVerification
    }

    let peerID: String
    let observedAt: Date
    let firmware: String?
    let stage: Stage
    let requestWritten: Bool
    let requestAccepted: Bool
    let reportedPages: Int?
    let dataBytesDuringPass: Int
    let dataBytesAfterAcceptance: Int
    let rejectedDataCallbacks: Int
    let historicalFrames: Int
    // Nil for receipts persisted by older IPA versions.
    var dataRouteEvidence: HistoryOffloadDataEvidence? = nil
    var unverifiedSequenceGaps: Int? = nil
    // Nil = prior app did not record this evidence. Positive only after a
    // scoped payload was persisted and its normal correlated ACK completed.
    var confirmedScopedFrameCount: Int? = nil

    var shouldOfferBacklogCapture: Bool {
        stage == .backlogWithoutRecords && historicalFrames == 0 &&
        requestWritten && requestAccepted && (reportedPages ?? 0) > 0 && dataBytesDuringPass > 0
    }

    func belongs(to peerID: String?) -> Bool {
        peerID == self.peerID
    }

    var diagnosis: String {
        switch stage {
        case .notificationReadiness:
            return "History notification subscription was not ready."
        case .rangeWrite:
            return "The history range query write was not confirmed."
        case .commandWrite:
            return "The history request write was not confirmed."
        case .firmwareResponse:
            return "No final firmware response to the history request was observed."
        case .backlogWithoutRecords:
            if historicalFrames == 0, let confirmed = confirmedScopedFrameCount, confirmed > 0 {
                return "A history burst without sensor frames was saved and acknowledged. Sensor history is still unverified."
            }
            return "The band reported stored pages before transfer, but no historical sensor frames arrived."
        case .emptyRecoveryWithoutRange:
            return "The recovery pass completed without records or a confirmed history range."
        case .persistence:
            return "History reached the app, but a durable archive write failed."
        case .sequenceContinuity:
            if let count = unverifiedSequenceGaps, count > 0 {
                return "STRAP could not verify \(count) sequence \(count == 1 ? "gap" : "gaps") in the received history. Saved data is retained."
            }
            return "STRAP could not verify continuity in the received history. Saved data is retained."
        case .markerVerification:
            return "The band sent an end marker without replaying records. STRAP could not verify the prior burst."
        case .burstVerification:
            return "STRAP could not verify the durable burst. The band was not asked to discard it."
        case .firstFrame:
            if dataBytesDuringPass > 0 {
                return "Data-channel bytes arrived, but no history records were decoded."
            }
            if rejectedDataCallbacks > 0 {
                return "The history request was accepted, but data callbacks were rejected."
            }
            return "The history request was accepted, but no nonempty data callbacks arrived."
        }
    }

    var evidence: String {
        let pages = reportedPages.map(String.init) ?? "unknown"
        let base = "ATT write: \(requestWritten ? "confirmed" : "unconfirmed") · Firmware reply: \(requestAccepted ? "accepted" : "not confirmed") · Reported pages: \(pages) · Data bytes: \(dataBytesDuringPass) · Bytes after acceptance: \(dataBytesAfterAcceptance) · Rejected callbacks: \(rejectedDataCallbacks) · History frames: \(historicalFrames)"
        let gaps = unverifiedSequenceGaps.map { " · Unverified sequence gaps: \($0)" } ?? ""
        let confirmed = confirmedScopedFrameCount.map { " · Confirmed archived frames: \($0)" } ?? ""
        return base + gaps + confirmed + (dataRouteEvidence.map { " · " + $0.summary } ?? "")
    }
}

/// A finite, link-local retry pause for an explicitly off-body band which
/// completed an accepted positive-backlog request with durably acknowledged
/// auxiliary frames but no sensor history. This is NOT a completion or ACK proof.
struct OffBodyBacklogRetryLease: Equatable {
    enum Decision: Equatable { case waiting, ready, invalid }

    static let failureReason = "completion arrived without sensor history after a reported backlog"
    static let failureMessage = "History sync stopped (\(failureReason)). Saved data is safe; retry to fetch the remaining records."

    let identity: ForegroundHistoryIntent.ReceiptIdentity
    let startedUptime: TimeInterval
    let deadlineUptime: TimeInterval

    /// Scheduling-only Q15 observation within one exact correlated device
    /// clock anchor. A different or missing anchor is never early-wake proof.
    struct WakeTick: Equatable {
        let anchorID: UUID
        let tick: UInt64
    }

    struct WakeAuthority: Equatable {
        private(set) var floor: WakeTick?
        private(set) var observedOn: WakeTick?

        init(floor: WakeTick?) { self.floor = floor }

        mutating func noteVerifiedOn(measured: WakeTick, current: WakeTick?) -> Bool {
            guard observedOn == nil, let floor, let current,
                  floor.tick > 0, floor.anchorID == measured.anchorID,
                  current.anchorID == measured.anchorID,
                  measured.tick > floor.tick, measured.tick <= current.tick else { return false }
            observedOn = measured
            return true
        }

        // Only advance an already-qualified floor in the same anchor.
        // Unavailable, replaced or backwards clock evidence makes this
        // episode deadline-only. An accepted OFF always revokes early release.
        mutating func noteExplicitOff(current: WakeTick?) -> Bool {
            let previous = self
            if let floor, let current, floor.anchorID == current.anchorID,
               current.tick >= floor.tick, current.tick > 0 {
                self.floor = current
            } else {
                floor = nil
            }
            observedOn = nil
            return self != previous
        }

        func canRelease(current: WakeTick?) -> Bool {
            guard let floor, let observedOn, let current,
                  floor.anchorID == observedOn.anchorID, current.anchorID == observedOn.anchorID,
                  observedOn.tick > floor.tick else { return false }
            return observedOn.tick <= current.tick
        }
    }

    private(set) var wakeAuthority: WakeAuthority
    var verifiedOn: Bool { wakeAuthority.observedOn != nil }

    static func qualifies(incident: HistoryOffloadIncident, identity: ForegroundHistoryIntent.ReceiptIdentity?,
                          rangeConfirmed: Bool, explicitlyOffBody: Bool, otherwiseClean: Bool) -> Bool {
        guard let identity, explicitlyOffBody, rangeConfirmed, otherwiseClean,
              incident.belongs(to: identity.peer.uuidString),
              incident.stage == .backlogWithoutRecords,
              incident.requestWritten, incident.requestAccepted,
              let pages = incident.reportedPages, pages > 0,
              incident.historicalFrames == 0,
              let scoped = incident.confirmedScopedFrameCount, scoped > 0,
              incident.dataBytesAfterAcceptance > 0,
              incident.rejectedDataCallbacks == 0,
              (incident.unverifiedSequenceGaps ?? 0) == 0,
              let evidence = incident.dataRouteEvidence,
              evidence.historicalFrames == 0, evidence.nonMetadataFrames > 0,
              evidence.droppedBytes == 0, evidence.badFrames == 0, evidence.unsupportedHeaders == 0 else { return false }
        return true
    }

    init?(identity: ForegroundHistoryIntent.ReceiptIdentity, nowUptime: TimeInterval,
          silentFailures: Int, wakeAuthority: WakeAuthority = .init(floor: nil)) {
        let deadline = nowUptime + HistorySyncPolicy.silentHistoryCooldown(consecutiveFailures: silentFailures)
        guard nowUptime.isFinite, nowUptime >= 0, deadline.isFinite, deadline > nowUptime else { return nil }
        self.identity = identity
        startedUptime = nowUptime
        deadlineUptime = deadline
        self.wakeAuthority = wakeAuthority
    }

    /// Only a qualified, causally newer explicit live ON for this link releases.
    mutating func noteVerifiedOn(identity: ForegroundHistoryIntent.ReceiptIdentity?,
                                 measured: WakeTick, current: WakeTick?) -> Bool {
        guard self.identity == identity else { return false }
        return wakeAuthority.noteVerifiedOn(measured: measured, current: current)
    }

    mutating func noteExplicitOff(identity: ForegroundHistoryIntent.ReceiptIdentity?,
                                  current: WakeTick?) -> Bool {
        guard self.identity == identity else { return false }
        return wakeAuthority.noteExplicitOff(current: current)
    }

    func decision(identity: ForegroundHistoryIntent.ReceiptIdentity?, nowUptime: TimeInterval,
                  currentClock: WakeTick?, stillIncompleteForSameReason: Bool) -> Decision {
        guard self.identity == identity, stillIncompleteForSameReason,
              nowUptime.isFinite, nowUptime >= startedUptime else { return .invalid }
        if wakeAuthority.canRelease(current: currentClock) { return .ready }
        return nowUptime < deadlineUptime ? .waiting : .ready
    }
}

/// A small, successfully closed raw capture from a failed history pass.
/// Eligibility is independent of archive recovery and never authorizes BLE writes.
struct FailedHistoryCapture: Equatable {
    static let maxShareBytes: Int64 = 4 * 1024 * 1024
    let url: URL
    let peerID: String
    let generation: Int

    static func selectAfterClose(
        _ current: Self?, url: URL, size: Int64, peerID: String, generation: Int,
        preferredPeerID: String?, pairing: Bool
    ) -> Self? {
        guard !pairing, preferredPeerID == peerID,
              size > 0, size <= maxShareBytes,
              url.isFileURL, url.pathExtension == "strapcap",
              current.map({ $0.generation < generation }) ?? true else { return current }
        return Self(url: url, peerID: peerID, generation: generation)
    }

    func belongs(to preferredPeerID: String?, pairing: Bool) -> Bool {
        !pairing && peerID == preferredPeerID
    }
}

/// Volatile scope for a prior positive, integrity-clean transfer. It is never
/// restored from preferences and cannot survive a peer, link, clock or
/// intervening history-generation change.
struct WarmEmptyDrainScope: Equatable {
    struct PositiveCompletion: Equatable {
        let receipt: ForegroundHistoryIntent.CleanReceipt
        let checkpointSequence: UInt64
    }

    let prior: PositiveCompletion
    let current: ForegroundHistoryIntent.ReceiptIdentity

    static func next(prior: PositiveCompletion?, cleanReceipt: ForegroundHistoryIntent.CleanReceipt?,
                     beforeDrain: ForegroundHistoryIntent.ReceiptIdentity?,
                     rawClean: Bool, nowUptime: TimeInterval) -> Self? {
        guard rawClean, let prior, let cleanReceipt, let beforeDrain,
              prior.receipt == cleanReceipt, cleanReceipt.identity == beforeDrain,
              beforeDrain.historyGeneration > 0,
              prior.checkpointSequence > 0, prior.checkpointSequence <= UInt64(Int64.max),
              nowUptime.isFinite, cleanReceipt.completedUptime.isFinite,
              cleanReceipt.completedUptime >= 0, nowUptime >= cleanReceipt.completedUptime,
              nowUptime - cleanReceipt.completedUptime <= HistorySyncPolicy.recentEmptyFrontierMaxAgeSeconds
        else { return nil }
        let (generation, overflow) = beforeDrain.historyGeneration.addingReportingOverflow(1)
        guard !overflow else { return nil }
        return Self(prior: prior, current: .init(peer: beforeDrain.peer,
            connectionGeneration: beforeDrain.connectionGeneration, historyGeneration: generation,
            clockRevision: beforeDrain.clockRevision))
    }

    func matches(_ identity: ForegroundHistoryIntent.ReceiptIdentity?) -> Bool {
        identity == current
    }

    static func explicitZeroRange(confirmed: Bool, pages: Int?, usedRecords: Int?) -> Bool {
        confirmed && pages == 0 && usedRecords == 0
    }

    /// A new validated empty checkpoint erased the positive counters. Only
    /// the exact warm recheck may prove its frontier; a later unrelated
    /// positive checkpoint must not silently rescue it. Other legacy/direct
    /// zero-result routes retain their existing verified-frontier read.
    static func mayQueryFinalFrontier(acknowledgedNewZeroCheckpoint: Bool, hasWarmRecheck: Bool) -> Bool {
        !acknowledgedNewZeroCheckpoint || hasWarmRecheck
    }
}

/// Connection-local sequence of observed positive backlog reports. A zero
/// range response observes a point in this sequence, not the last cached
/// status value. A later positive followed by a later zero still invalidates
/// the earlier range. Overflow fails closed until a new link owns the fence.
struct EmptyRangeObservationFence {
    struct Receipt: Equatable {
        let identity: ForegroundHistoryIntent.ReceiptIdentity
        let positiveOrdinal: UInt64
    }

    private(set) var positiveOrdinal: UInt64?

    init(positiveOrdinal: UInt64? = 0) {
        self.positiveOrdinal = positiveOrdinal
    }

    mutating func noteStatusPages(_ pages: Int) {
        guard pages > 0, let ordinal = positiveOrdinal else { return }
        let (next, overflow) = ordinal.addingReportingOverflow(1)
        positiveOrdinal = overflow ? nil : next
    }

    // Capture at the correlated usable response, even before its ATT write
    // completion; existing confirmation still requires both observations.
    func observeZeroRange(identity: ForegroundHistoryIntent.ReceiptIdentity?, pages: Int?,
                          usedRecords: Int?) -> Receipt? {
        guard let identity, pages == 0, usedRecords == 0, let positiveOrdinal else { return nil }
        return .init(identity: identity, positiveOrdinal: positiveOrdinal)
    }

    func accepts(_ receipt: Receipt?, identity: ForegroundHistoryIntent.ReceiptIdentity?) -> Bool {
        guard let receipt, let positiveOrdinal else { return false }
        return receipt.identity == identity && receipt.positiveOrdinal == positiveOrdinal
    }
}

/// The retained diagnostic incident remains available in Firmware Lab, but
/// must not describe a different, current, explicitly zero-range transfer.
enum HistorySyncWarningPresentation {
    static let unverifiedZeroRange = "The band reported no stored records. Archive freshness could not be verified. Saved records are retained."
    static let unverifiedChangedZeroRange = "The band reported backlog after an empty range. Archive freshness could not be verified. Saved records are retained."

    static func incidentForCard(_ incident: HistoryOffloadIncident?, incomplete: Bool,
                                currentError: String?) -> HistoryOffloadIncident? {
        guard incomplete, currentError != unverifiedZeroRange,
              currentError != unverifiedChangedZeroRange else { return nil }
        return incident
    }

    enum FailureKind: Hashable {
        case attention, auxiliaryUnverified, qualifiedRetryWait
    }

    struct FailureCard: Equatable {
        let kind: FailureKind
        // Keep the actual failure visible even while an existing retry lease
        // is waiting. This is presentation, not a completion decision.
        let detail: String

        var title: String {
            switch kind {
            case .attention: return "History sync needs attention"
            case .auxiliaryUnverified: return "Sensor history still unverified"
            case .qualifiedRetryWait: return "Waiting to retry band history"
            }
        }

        private static let qualifiedWaitGuidance = "STRAP has paused another request after the band was reported off wrist during the last transfer. Sensor history is still unverified. If the band is off wrist, wear it. STRAP will retry when the normal sync checks allow it."

        var usesWarningTone: Bool { kind != .qualifiedRetryWait }
        var headerSymbol: String { usesWarningTone ? "exclamationmark.circle" : "clock" }
        var diagnosticsInitiallyCollapsed: Bool { kind == .qualifiedRetryWait }
        var primaryDetail: String {
            diagnosticsInitiallyCollapsed ? Self.qualifiedWaitGuidance : detail
        }

        var guidance: String? {
            switch kind {
            case .attention: return nil
            case .auxiliaryUnverified:
                return "The retained incident records an acknowledged burst without historical sensor frames. This does not establish data loss. If the band is off wrist, wear it and retry sync when available."
            case .qualifiedRetryWait: return Self.qualifiedWaitGuidance
            }
        }

        // Qualified wait copy already occupies the primary detail. The raw
        // failure remains available through the collapsed details disclosure.
        var inlineGuidance: String? { diagnosticsInitiallyCollapsed ? nil : guidance }
    }

    /// The caller supplies the existing peer-filtered card incident. Describe
    /// that failure without inferring current wear, authorizing a retry, or
    /// treating acknowledged auxiliary bytes as sensor history. Only the
    /// existing scoped scheduler lease authorizes wait copy.
    static func failureCard(incident: HistoryOffloadIncident?, incomplete: Bool,
                            currentError: String?, qualifiedRetryWaiting: Bool,
                            competingFailureEvidence: Bool) -> FailureCard {
        let detail = currentError ?? "History is incomplete. The previous failure was retained locally."
        let attention = FailureCard(kind: .attention, detail: detail)
        guard incomplete, !competingFailureEvidence,
              currentError == OffBodyBacklogRetryLease.failureMessage,
              let incident, incident.stage == .backlogWithoutRecords,
              incident.requestWritten, incident.requestAccepted,
              let pages = incident.reportedPages, pages > 0,
              incident.historicalFrames == 0,
              let confirmed = incident.confirmedScopedFrameCount, confirmed > 0,
              incident.dataBytesDuringPass > 0, incident.dataBytesAfterAcceptance > 0,
              incident.dataBytesAfterAcceptance <= incident.dataBytesDuringPass,
              incident.rejectedDataCallbacks == 0,
              (incident.unverifiedSequenceGaps ?? 0) == 0,
              let evidence = incident.dataRouteEvidence, evidence.historicalFrames == 0,
              evidence.typeCounts.values.allSatisfy({ $0 > 0 }),
              evidence.typeCounts.contains(where: { $0.key != BandPacket.metadata && $0.value > 0 }),
              evidence.droppedBytes == 0, evidence.badFrames == 0,
              evidence.unsupportedHeaders == 0 else { return attention }

        return FailureCard(kind: qualifiedRetryWaiting ? .qualifiedRetryWait : .auxiliaryUnverified,
                           detail: detail)
    }
}
