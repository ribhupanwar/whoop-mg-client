import Foundation

/// Single semantic rollup enum for upcoming Gemini UI presentation.
/// Every state reflects real BLE, storage, and analysis truth (no faked states).
enum BandConnectionSemanticState: String, Equatable, CaseIterable {
    case disconnected = "Disconnected"
    case searching = "Searching"
    case connecting = "Connecting"
    case discovering = "Discovering"
    case authenticating = "Authenticating"
    case ready = "Ready"
    case synchronizing = "Synchronizing"
    case validating = "Validating"
    case saving = "Saving"
    case calculating = "Calculating"
    case upToDate = "Up to date"
    case recoverableFailure = "Recoverable failure"
    case incompleteHistory = "Incomplete history"
}

/// Independent Pillar 1: BLE transport readiness.
enum BandTransportReadinessContract: Equatable {
    case disconnected(BandDisconnectionReason?)
    case recoverableFailure(BandDisconnectionReason)
    case searching
    case connecting
    case discovering
    case authenticating
    case ready
}

/// Independent Pillar 2: Historical packet offload & SQLite durability state.
enum BandHistorySynchronizationContract: Equatable {
    case idle
    case synchronizing
    case validating
    case saving
    case upToDate
    case recoverableFailure(String)
    case incompleteHistory(missingPackets: Int, sequenceGaps: Int, reason: String)
}

/// Independent Pillar 3: Derived physiological metric computation state.
enum BandMetricCalculationContract: Equatable {
    case idle
    case calculating
    case upToDate
}

/// Observable backend state contract for UI integration without redesigning views.
/// Keeps transport readiness, historical synchronization, and metric calculation
/// independently observable alongside measured throughput and durable record counts.
struct BandConnectionUIStateContract: Equatable {
    let semanticState: BandConnectionSemanticState
    let transportReadiness: BandTransportReadinessContract
    let historicalSync: BandHistorySynchronizationContract
    let metricCalculation: BandMetricCalculationContract

    /// Actual measured counts and freshness (never fabricated).
    let receivedRecords: Int
    let durableRecords: Int
    let dataFreshnessUnix: Int?
    let dataFreshnessDate: Date?
    let throughputBytesPerSecond: Double
    let throughputRecordsPerSecond: Double
    let missingPacketCount: Int
    let sequenceGapCount: Int
    let duplicatePacketCount: Int
    let richerRetransmissionCount: Int
    /// Strictly `nil` unless an exact measured numerator and positive denominator exist.
    let progressFraction: Double?

    init(
        transportLifecycle: BandTransportLifecycleState,
        status: BandStatus,
        setupPhase: BandDeviceSetupPhase?,
        handshakeConfirmed: Bool,
        drainActive: Bool,
        validatingBurst: Bool,
        isSavingHistory: Bool,
        isAnalyzingHistory: Bool,
        isReconcilingSleepUpgrade: Bool,
        hasIncompleteHistory: Bool,
        incompleteReason: String?,
        historySyncError: String?,
        lastHistorySyncAt: Date?,
        receivedRecords: Int,
        durableRecords: Int,
        expectedTotalRecords: Int? = nil,
        dataFreshnessUnix: Int?,
        throughputBytesPerSecond: Double,
        throughputRecordsPerSecond: Double,
        missingPacketCount: Int,
        sequenceGapCount: Int,
        duplicatePacketCount: Int,
        richerRetransmissionCount: Int
    ) {
        // 1. Transport readiness pillar
        let transport: BandTransportReadinessContract
        if handshakeConfirmed && status.isReady {
            transport = .ready
        } else {
            switch transportLifecycle {
            case .ready:
                transport = handshakeConfirmed ? .ready : .authenticating
            case .authenticating, .awaitingSystemPairing:
                transport = .authenticating
            case .discoveringServices, .discoveringCharacteristics, .subscribingNotifications:
                transport = .discovering
            case .searching:
                transport = .searching
            case .connecting, .restoring, .reconnecting:
                transport = .connecting
            case .failed(let reason):
                transport = .recoverableFailure(reason)
            case .bluetoothUnavailable:
                transport = .disconnected(
                    status == .poweredOff ? .bluetoothPoweredOff :
                    status == .unauthorized ? .bluetoothUnauthorized :
                    status == .unsupported ? .bluetoothUnsupported : nil
                )
            case .unpaired:
                transport = .disconnected(.unpaired)
            case .disconnected(let reason):
                if let phase = setupPhase, status.isConnected {
                    switch phase {
                    case .discoveringServices, .preparingNotifications: transport = .discovering
                    case .authenticating, .awaitingSystemPairing: transport = .authenticating
                    }
                } else {
                    transport = .disconnected(reason)
                }
            }
        }

        // 2. Historical synchronization pillar
        let sync: BandHistorySynchronizationContract
        if isSavingHistory {
            sync = .saving
        } else if validatingBurst {
            sync = .validating
        } else if drainActive || status == .draining {
            sync = .synchronizing
        } else if hasIncompleteHistory || missingPacketCount > 0 || sequenceGapCount > 0 {
            let reason = incompleteReason
                ?? historySyncError
                ?? "Partial history transfer; retry sync for remaining records."
            sync = .incompleteHistory(
                missingPackets: missingPacketCount,
                sequenceGaps: sequenceGapCount,
                reason: reason
            )
        } else if let historySyncError, !historySyncError.isEmpty {
            sync = .recoverableFailure(historySyncError)
        } else if lastHistorySyncAt != nil {
            sync = .upToDate
        } else {
            sync = .idle
        }

        // 3. Metric calculation pillar
        let metric: BandMetricCalculationContract
        if isAnalyzingHistory || isReconcilingSleepUpgrade {
            metric = .calculating
        } else if dataFreshnessUnix != nil || lastHistorySyncAt != nil {
            metric = .upToDate
        } else {
            metric = .idle
        }

        // 4. Deterministic semantic rollup (no invented progress %)
        let resolvedSemantic: BandConnectionSemanticState
        switch transport {
        case .searching:
            resolvedSemantic = .searching
        case .connecting:
            resolvedSemantic = .connecting
        case .discovering:
            resolvedSemantic = .discovering
        case .authenticating:
            resolvedSemantic = .authenticating
        case .recoverableFailure:
            if case .saving = sync {
                resolvedSemantic = .saving
            } else if case .calculating = metric {
                resolvedSemantic = .calculating
            } else {
                resolvedSemantic = .recoverableFailure
            }
        case .disconnected:
            if case .saving = sync {
                resolvedSemantic = .saving
            } else if case .calculating = metric {
                resolvedSemantic = .calculating
            } else if case .incompleteHistory = sync {
                resolvedSemantic = .incompleteHistory
            } else if case .recoverableFailure = sync {
                resolvedSemantic = .recoverableFailure
            } else {
                resolvedSemantic = .disconnected
            }
        case .ready:
            switch sync {
            case .saving:
                resolvedSemantic = .saving
            case .validating:
                resolvedSemantic = .validating
            case .synchronizing:
                resolvedSemantic = .synchronizing
            case .incompleteHistory:
                resolvedSemantic = metric == .calculating ? .calculating : .incompleteHistory
            case .recoverableFailure:
                resolvedSemantic = metric == .calculating ? .calculating : .recoverableFailure
            case .upToDate:
                resolvedSemantic = metric == .calculating ? .calculating : .upToDate
            case .idle:
                resolvedSemantic = metric == .calculating ? .calculating : .ready
            }
        }

        // Exact measured fraction only; never fabricate percentages.
        let fraction: Double?
        if let expectedTotal = expectedTotalRecords, expectedTotal > 0, drainActive || isSavingHistory {
            fraction = min(1.0, max(0.0, Double(durableRecords) / Double(expectedTotal)))
        } else {
            fraction = nil
        }

        self.semanticState = resolvedSemantic
        self.transportReadiness = transport
        self.historicalSync = sync
        self.metricCalculation = metric
        self.receivedRecords = receivedRecords
        self.durableRecords = durableRecords
        self.dataFreshnessUnix = dataFreshnessUnix
        self.dataFreshnessDate = dataFreshnessUnix.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        self.throughputBytesPerSecond = throughputBytesPerSecond
        self.throughputRecordsPerSecond = throughputRecordsPerSecond
        self.missingPacketCount = missingPacketCount
        self.sequenceGapCount = sequenceGapCount
        self.duplicatePacketCount = duplicatePacketCount
        self.richerRetransmissionCount = richerRetransmissionCount
        self.progressFraction = fraction
    }
}

extension BandLink {
    /// Independent, observable backend connection & sync state contract
    /// (transport, sync durability, and metric calculation exposed separately).
    var connectionStateContract: BandConnectionUIStateContract {
        let freshnessUnix = newestDurableUnixForContract ?? latestRetainedSampleUnixForContract
        return BandConnectionUIStateContract(
            transportLifecycle: transportLifecycle,
            status: status,
            setupPhase: deviceSetupPhase,
            handshakeConfirmed: hrBondConfirmed,
            drainActive: isDrainActiveForContract,
            validatingBurst: isValidatingHistoryBurstForContract,
            isSavingHistory: isSavingHistory,
            isAnalyzingHistory: isAnalyzingHistory,
            isReconcilingSleepUpgrade: isReconcilingSleepUpgrade,
            hasIncompleteHistory: hasIncompleteHistoryForContract,
            incompleteReason: incompleteHistoryReason,
            historySyncError: historySyncError,
            lastHistorySyncAt: lastHistorySyncAt,
            receivedRecords: performanceMetrics.receivedRecords,
            durableRecords: max(historyDurableRecords, performanceMetrics.durableRecords),
            expectedTotalRecords: nil,
            dataFreshnessUnix: freshnessUnix,
            throughputBytesPerSecond: max(historyTransferBytesPerSecond, performanceMetrics.historyThroughputBytesPerSecond),
            throughputRecordsPerSecond: performanceMetrics.historyThroughputRecordsPerSecond,
            missingPacketCount: missingPacketCount,
            sequenceGapCount: sequenceGapCount,
            duplicatePacketCount: duplicatePacketCount,
            richerRetransmissionCount: richerRetransmissionCount
        )
    }

    var transportReadinessContract: BandTransportReadinessContract {
        connectionStateContract.transportReadiness
    }

    var historicalSyncContract: BandHistorySynchronizationContract {
        connectionStateContract.historicalSync
    }

    var metricCalculationContract: BandMetricCalculationContract {
        connectionStateContract.metricCalculation
    }
}
