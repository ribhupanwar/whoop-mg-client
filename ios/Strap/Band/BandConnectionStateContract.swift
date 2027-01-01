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

/// Actionable diagnostic health state distinguishing link-not-ready, off-wrist,
/// sensor dropout, stalled history, clock loss, DB stall, auth loss, and rebooting.
enum BandDeviceHealthDiagnostic: String, Equatable, CaseIterable {
    case healthy = "Healthy"
    case unpaired = "Unpaired"
    case bluetoothUnavailable = "Bluetooth unavailable"
    case connectedProtocolNotReady = "Connected (protocol not ready)"
    case liveHeartRateOnly = "Connected (live HR only)"
    case readyNoSensorPackets = "Ready (awaiting sensor packets)"
    case stalledHistoricalTransfer = "Historical transfer stalled"
    case offWrist = "Off-wrist"
    case sensorDropoutSuspected = "Sensor dropout suspected"
    case authenticationFailed = "Authentication failed"
    case persistenceFailure = "Database persistence failure"
    case firmwareRebooting = "Firmware rebooting"
    case invalidDeviceClock = "Invalid device clock"
}

/// Observable backend state contract for UI integration without redesigning views.
/// Keeps transport readiness, pairing state, historical transfer, durable storage,
/// missing history, metric calculation, data freshness, throughput, and health independent.
struct BandConnectionUIStateContract: Equatable {
    let semanticState: BandConnectionSemanticState
    let transportReadiness: BandTransportReadinessContract
    let historicalSync: BandHistorySynchronizationContract
    let metricCalculation: BandMetricCalculationContract
    let deviceHealth: BandDeviceHealthDiagnostic

    /// Explicit pairing & failure metadata.
    let isPaired: Bool
    let connectionFailureReason: BandDisconnectionReason?

    /// Actual measured counts and freshness (never fabricated).
    let receivedRecords: Int
    let durableRecords: Int
    let acknowledgedRecords: Int
    let dataFreshnessUnix: Int?
    let dataFreshnessDate: Date?
    let throughputBytesPerSecond: Double
    let throughputRecordsPerSecond: Double
    let missingPacketCount: Int
    let recoveredGapCount: Int
    let sequenceGapCount: Int
    let corruptFrameCount: Int
    let unknownRecordCount: Int
    let duplicatePacketCount: Int
    let richerRetransmissionCount: Int
    /// Strictly `nil` unless an exact measured numerator and positive denominator exist.
    let progressFraction: Double?

    init(
        transportLifecycle: BandTransportLifecycleState,
        status: BandStatus,
        setupPhase: BandDeviceSetupPhase?,
        isPaired: Bool = true,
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
        acknowledgedRecords: Int = 0,
        expectedTotalRecords: Int? = nil,
        dataFreshnessUnix: Int?,
        throughputBytesPerSecond: Double,
        throughputRecordsPerSecond: Double,
        missingPacketCount: Int,
        recoveredGapCount: Int = 0,
        sequenceGapCount: Int,
        corruptFrameCount: Int = 0,
        unknownRecordCount: Int = 0,
        duplicatePacketCount: Int,
        richerRetransmissionCount: Int,
        connectionFailureReason: BandDisconnectionReason? = nil,
        isRebooting: Bool = false,
        isStrapStuck: Bool = false,
        isClockInvalid: Bool = false,
        isHistoryPersistenceStalled: Bool = false,
        wristState: WristContactState = .unknown,
        livePacketCount: Int = 0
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
        } else if hasIncompleteHistory || missingPacketCount > 0 || sequenceGapCount > 0 || corruptFrameCount > 0 {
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

        // 4. Device health diagnostic pillar
        let health: BandDeviceHealthDiagnostic
        if isRebooting {
            health = .firmwareRebooting
        } else if !isPaired {
            health = .unpaired
        } else if case .bluetoothUnavailable = transportLifecycle {
            health = .bluetoothUnavailable
        } else if case .failed(let reason) = transportLifecycle {
            switch reason {
            case .authenticationLost, .pairingInformationRemoved, .helloTimedOut:
                health = .authenticationFailed
            default:
                health = .connectedProtocolNotReady
            }
        } else if isHistoryPersistenceStalled {
            health = .persistenceFailure
        } else if isClockInvalid {
            health = .invalidDeviceClock
        } else if isStrapStuck {
            health = .stalledHistoricalTransfer
        } else if status.isConnected && !handshakeConfirmed {
            health = livePacketCount > 0 ? .liveHeartRateOnly : .connectedProtocolNotReady
        } else if wristState == .offWrist {
            health = .offWrist
        } else if handshakeConfirmed && livePacketCount == 0 && !drainActive {
            health = .readyNoSensorPackets
        } else {
            health = .healthy
        }

        // 5. Deterministic semantic rollup (no invented progress %)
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
        self.deviceHealth = health
        self.isPaired = isPaired
        self.connectionFailureReason = connectionFailureReason
        self.receivedRecords = receivedRecords
        self.durableRecords = durableRecords
        self.acknowledgedRecords = acknowledgedRecords
        self.dataFreshnessUnix = dataFreshnessUnix
        self.dataFreshnessDate = dataFreshnessUnix.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        self.throughputBytesPerSecond = throughputBytesPerSecond
        self.throughputRecordsPerSecond = throughputRecordsPerSecond
        self.missingPacketCount = missingPacketCount
        self.recoveredGapCount = recoveredGapCount
        self.sequenceGapCount = sequenceGapCount
        self.corruptFrameCount = corruptFrameCount
        self.unknownRecordCount = unknownRecordCount
        self.duplicatePacketCount = duplicatePacketCount
        self.richerRetransmissionCount = richerRetransmissionCount
        self.progressFraction = fraction
    }
}

extension BandLink {
    /// Independent, observable backend connection & sync state contract
    /// (transport, pairing, sync durability, calculation, and health exposed separately).
    var connectionStateContract: BandConnectionUIStateContract {
        let freshnessUnix = newestDurableUnixForContract ?? latestRetainedSampleUnixForContract
        let clockInvalid = isClockInvalidForContract
        return BandConnectionUIStateContract(
            transportLifecycle: transportLifecycle,
            status: status,
            setupPhase: deviceSetupPhase,
            isPaired: preferredBandID != nil,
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
            acknowledgedRecords: performanceMetrics.acknowledgedRecords,
            expectedTotalRecords: nil,
            dataFreshnessUnix: freshnessUnix,
            throughputBytesPerSecond: max(historyTransferBytesPerSecond, performanceMetrics.historyThroughputBytesPerSecond),
            throughputRecordsPerSecond: performanceMetrics.historyThroughputRecordsPerSecond,
            missingPacketCount: missingPacketCount,
            recoveredGapCount: performanceMetrics.recoveredPacketCount,
            sequenceGapCount: sequenceGapCount,
            corruptFrameCount: corruptFrameCountForContract,
            unknownRecordCount: unknownRecordCountForContract,
            duplicatePacketCount: duplicatePacketCount,
            richerRetransmissionCount: richerRetransmissionCount,
            connectionFailureReason: lastDisconnectionReason,
            isRebooting: isRebooting,
            isStrapStuck: isStrapStuck,
            isClockInvalid: clockInvalid,
            isHistoryPersistenceStalled: historyPersistenceStalledForContract,
            wristState: wristState,
            livePacketCount: liveHRNotificationCount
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
