import CoreBluetooth
import XCTest
@testable import Strap

final class BandConnectionLifecycleRegressionTests: XCTestCase {

    // MARK: - 1. 100 Simulated Reconnect Cycles

    func test100SimulatedReconnectCyclesPreservePairingAndBoundState() {
        var generationGate = BandConnectionGenerationGate()
        var discoveryGate = BandDiscoverySubscriptionGate()
        var restoration = BandRestoredStateCoordinator()
        let bandID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let defaults = UserDefaults(suiteName: "strap.test.100reconnect.\(UUID().uuidString)")!
        let preferredKey = "strap.band.preferred.id.v1"
        defaults.set(bandID.uuidString, forKey: preferredKey)

        for cycle in 1...100 {
            let gen = generationGate.advance()
            discoveryGate.reset()
            XCTAssertFalse(discoveryGate.canBeginHello)
            XCTAssertFalse(discoveryGate.isSubscriptionReadyForHelloConfirmation)

            let restoreAction = restoration.receiveRestoredPeripheral(
                identifier: bandID,
                name: "WHOOP MG",
                state: .disconnected,
                preferredBandID: defaults.string(forKey: preferredKey),
                explicitlyDisconnected: false,
                bondRecoveryPaused: false,
                centralPoweredOn: false,
                generation: gen
            )
            XCTAssertEqual(
                restoreAction,
                .deferUntilPoweredOn(.init(identifier: bandID, name: "WHOOP MG", stateRaw: CBPeripheralState.disconnected.rawValue, generation: gen))
            )
            XCTAssertTrue(restoration.awaitingPowerOn)

            let resume = restoration.consumeOnPoweredOn(currentState: .disconnected)
            XCTAssertEqual(resume, .connectDisconnected(bandID))

            // Simulate complete essential discovery & notification subscription before ready
            discoveryGate.notePrimaryServiceDiscovered()
            discoveryGate.noteCommandWriteDiscovered()
            discoveryGate.noteNotifiableDiscovered(BandUUID.commandFrom, isNotifying: false)
            discoveryGate.noteNotifiableDiscovered(BandUUID.data, isNotifying: false)
            discoveryGate.noteNotifiableDiscovered(BandUUID.events, isNotifying: false)
            XCTAssertFalse(discoveryGate.canBeginHello)

            discoveryGate.noteSubscriptionState(BandUUID.commandFrom, isNotifying: true)
            XCTAssertTrue(discoveryGate.canBeginHello)
            XCTAssertFalse(discoveryGate.isSubscriptionReadyForHelloConfirmation)

            discoveryGate.noteSubscriptionState(BandUUID.data, isNotifying: true)
            discoveryGate.noteSubscriptionState(BandUUID.events, isNotifying: true)
            XCTAssertTrue(discoveryGate.isSubscriptionReadyForHelloConfirmation)

            let backoffDelay = ReconnectBackoffPolicy.delay(forAttempt: cycle)
            XCTAssertLessThanOrEqual(backoffDelay, 30.0)
            XCTAssertGreaterThanOrEqual(backoffDelay, 1.0)
            XCTAssertEqual(defaults.string(forKey: preferredKey), bandID.uuidString)
        }
        XCTAssertEqual(generationGate.generation, 101)
    }

    // MARK: - 2. Bluetooth OFF/ON & Pairing Preservation

    func testBluetoothOffOnTransitionsContractWithoutErasingPairing() {
        let link = BandLink(restoreIdentifier: nil)
        let savedID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        UserDefaults.standard.set(savedID, forKey: "strap.band.preferred.id.v1")
        defer { UserDefaults.standard.removeObject(forKey: "strap.band.preferred.id.v1") }

        let freshLink = BandLink(restoreIdentifier: nil)
        XCTAssertEqual(freshLink.preferredBandID, savedID)
        XCTAssertEqual(freshLink.connectionStateContract.semanticState, .disconnected)

        let btOffContract = BandConnectionUIStateContract(
            transportLifecycle: .bluetoothUnavailable(.poweredOff),
            status: .poweredOff,
            setupPhase: nil,
            handshakeConfirmed: false,
            drainActive: false,
            validatingBurst: false,
            isSavingHistory: false,
            isAnalyzingHistory: false,
            isReconcilingSleepUpgrade: false,
            hasIncompleteHistory: false,
            incompleteReason: nil,
            historySyncError: nil,
            lastHistorySyncAt: nil,
            receivedRecords: 0,
            durableRecords: 0,
            dataFreshnessUnix: nil,
            throughputBytesPerSecond: 0,
            throughputRecordsPerSecond: 0,
            missingPacketCount: 0,
            sequenceGapCount: 0,
            duplicatePacketCount: 0,
            richerRetransmissionCount: 0
        )
        XCTAssertEqual(btOffContract.transportReadiness, .disconnected(.bluetoothPoweredOff))
        XCTAssertEqual(btOffContract.semanticState, .disconnected)
        XCTAssertNil(btOffContract.progressFraction)
        XCTAssertTrue(BandDisconnectionReason.bluetoothPoweredOff.preservesPairing)

        let btOnConnecting = BandConnectionUIStateContract(
            transportLifecycle: .connecting(attempt: 1),
            status: .connecting("WHOOP MG"),
            setupPhase: nil,
            handshakeConfirmed: false,
            drainActive: false,
            validatingBurst: false,
            isSavingHistory: false,
            isAnalyzingHistory: false,
            isReconcilingSleepUpgrade: false,
            hasIncompleteHistory: false,
            incompleteReason: nil,
            historySyncError: nil,
            lastHistorySyncAt: nil,
            receivedRecords: 0,
            durableRecords: 0,
            dataFreshnessUnix: nil,
            throughputBytesPerSecond: 0,
            throughputRecordsPerSecond: 0,
            missingPacketCount: 0,
            sequenceGapCount: 0,
            duplicatePacketCount: 0,
            richerRetransmissionCount: 0
        )
        XCTAssertEqual(btOnConnecting.transportReadiness, .connecting)
        XCTAssertEqual(btOnConnecting.semanticState, .connecting)
        _ = link
    }

    // MARK: - 3. Restored Connecting Peripherals

    func testRestoredConnectingPeripheralDefersUntilPoweredOnAndDetectsStuckTimeout() {
        var coordinator = BandRestoredStateCoordinator()
        let savedID = UUID(uuidString: "CAFEBABE-1111-2222-3333-444455556666")!
        let foreignID = UUID(uuidString: "DEADBEEF-1111-2222-3333-444455556666")!

        // Unknown peripheral must be ignored
        let ignored = coordinator.receiveRestoredPeripheral(
            identifier: foreignID,
            name: "Other Strap",
            state: .connected,
            preferredBandID: savedID.uuidString,
            explicitlyDisconnected: false,
            bondRecoveryPaused: false,
            centralPoweredOn: false,
            generation: 1
        )
        XCTAssertEqual(ignored, .ignored)

        // Restored connecting peripheral while central != .poweredOn must defer (no premature discoverServices)
        let deferred = coordinator.receiveRestoredPeripheral(
            identifier: savedID,
            name: "My WHOOP",
            state: .connecting,
            preferredBandID: savedID.uuidString,
            explicitlyDisconnected: false,
            bondRecoveryPaused: false,
            centralPoweredOn: false,
            generation: 7
        )
        if case .deferUntilPoweredOn(let entry) = deferred {
            XCTAssertEqual(entry.identifier, savedID)
            XCTAssertEqual(entry.generation, 7)
        } else {
            XCTFail("Expected deferUntilPoweredOn when central state is not poweredOn")
        }
        XCTAssertTrue(coordinator.awaitingPowerOn)

        // Once central powers on while still .connecting, arm bounded connecting watchdog
        let resume = coordinator.consumeOnPoweredOn(currentState: .connecting)
        XCTAssertEqual(resume, .monitorConnectingWithTimeout(savedID))
        XCTAssertFalse(coordinator.awaitingPowerOn)
        XCTAssertTrue(coordinator.matchesConnectingTimeout(identifier: savedID, generation: 7))
        XCTAssertFalse(coordinator.matchesConnectingTimeout(identifier: savedID, generation: 8))

        // Restored .connected resumes directly only after .poweredOn
        coordinator.clear()
        let deferredConnected = coordinator.receiveRestoredPeripheral(
            identifier: savedID,
            name: "My WHOOP",
            state: .connected,
            preferredBandID: savedID.uuidString,
            explicitlyDisconnected: false,
            bondRecoveryPaused: false,
            centralPoweredOn: false,
            generation: 9
        )
        XCTAssertNotEqual(deferredConnected, .handleConnectedImmediately(savedID))
        XCTAssertEqual(coordinator.consumeOnPoweredOn(currentState: .connected), .handleConnected(savedID))
    }

    // MARK: - 4. Stale Callback Rejection & Command Prioritization

    func testStaleConnectionCallbacksAreRejectedAndNeverInterruptInFlightAck() {
        var gate = BandConnectionGenerationGate()
        let firstGen = gate.generation
        XCTAssertTrue(gate.accept(callbackGeneration: firstGen, peripheralMatches: true))

        let nextGen = gate.advance()
        XCTAssertFalse(gate.accept(callbackGeneration: firstGen, peripheralMatches: true))
        XCTAssertFalse(gate.accept(callbackGeneration: nextGen, peripheralMatches: false))
        XCTAssertEqual(gate.staleCallbackRejections, 2)

        // Priority insertion never interrupts element 0 (in-flight write, such as 0x17 ACK)
        struct TestCmd: Equatable {
            let id: String
            let priority: BandCommandPriority
        }
        var queue: [TestCmd] = [
            TestCmd(id: "in-flight-ack", priority: .criticalAck),
            TestCmd(id: "low-profile", priority: .low),
            TestCmd(id: "normal-buzz", priority: .normal),
        ]
        let insertAckIdx = BandCommandQueueScheduler.insertionIndex(
            in: queue,
            inFlight: true,
            priority: .criticalAck,
            priorityOf: \.priority
        )
        XCTAssertEqual(insertAckIdx, 1, "In-flight index 0 must never be displaced")
        queue.insert(TestCmd(id: "second-ack", priority: .criticalAck), at: insertAckIdx)
        XCTAssertEqual(queue.map(\.id), ["in-flight-ack", "second-ack", "low-profile", "normal-buzz"])
    }

    // MARK: - 5. Connection UI State Contract Coverage (All 13 Semantic States)

    func testConnectionUIStateContractCoversAll13SemanticStatesWithoutFakePercentages() {
        func make(
            lifecycle: BandTransportLifecycleState = .ready,
            status: BandStatus = .ready,
            setup: BandDeviceSetupPhase? = nil,
            confirmed: Bool = true,
            drain: Bool = false,
            validating: Bool = false,
            saving: Bool = false,
            analyzing: Bool = false,
            reconciling: Bool = false,
            incomplete: Bool = false,
            incompleteReason: String? = nil,
            error: String? = nil,
            lastSync: Date? = nil,
            received: Int = 0,
            durable: Int = 0,
            expected: Int? = nil,
            freshness: Int? = nil
        ) -> BandConnectionUIStateContract {
            BandConnectionUIStateContract(
                transportLifecycle: lifecycle,
                status: status,
                setupPhase: setup,
                handshakeConfirmed: confirmed,
                drainActive: drain,
                validatingBurst: validating,
                isSavingHistory: saving,
                isAnalyzingHistory: analyzing,
                isReconcilingSleepUpgrade: reconciling,
                hasIncompleteHistory: incomplete,
                incompleteReason: incompleteReason,
                historySyncError: error,
                lastHistorySyncAt: lastSync,
                receivedRecords: received,
                durableRecords: durable,
                expectedTotalRecords: expected,
                dataFreshnessUnix: freshness,
                throughputBytesPerSecond: 1024,
                throughputRecordsPerSecond: 120,
                missingPacketCount: 0,
                sequenceGapCount: 0,
                duplicatePacketCount: 0,
                richerRetransmissionCount: 0
            )
        }

        XCTAssertEqual(make(lifecycle: .disconnected(nil), status: .idle, confirmed: false).semanticState, .disconnected)
        XCTAssertEqual(make(lifecycle: .searching, status: .scanning, confirmed: false).semanticState, .searching)
        XCTAssertEqual(make(lifecycle: .connecting(attempt: 1), status: .connecting("WHOOP"), confirmed: false).semanticState, .connecting)
        XCTAssertEqual(make(lifecycle: .discoveringServices, status: .authenticating, setup: .discoveringServices, confirmed: false).semanticState, .discovering)
        XCTAssertEqual(make(lifecycle: .authenticating, status: .authenticating, setup: .authenticating, confirmed: false).semanticState, .authenticating)
        XCTAssertEqual(make().semanticState, .ready)

        let syncing = make(status: .draining, drain: true, received: 200, durable: 100)
        XCTAssertEqual(syncing.semanticState, .synchronizing)
        XCTAssertNil(syncing.progressFraction, "Zero fabricated percentage without known bounded denominator")

        let boundedSync = make(status: .draining, drain: true, received: 200, durable: 100, expected: 400)
        XCTAssertEqual(boundedSync.progressFraction ?? -1, 0.25, accuracy: 0.0001)

        XCTAssertEqual(make(drain: true, validating: true).semanticState, .validating)
        XCTAssertEqual(make(saving: true).semanticState, .saving)
        XCTAssertEqual(make(analyzing: true).semanticState, .calculating)
        XCTAssertEqual(make(lastSync: Date(), freshness: 1_800_000_000).semanticState, .upToDate)
        XCTAssertEqual(make(lifecycle: .failed(.commandWriteTimedOut(opcode: 0x16)), status: .failed("timeout"), confirmed: false).semanticState, .recoverableFailure)
        XCTAssertEqual(make(incomplete: true, incompleteReason: "Missing packets").semanticState, .incompleteHistory)

        // Verify independent observability: transport ready while history incomplete and metrics calculating
        let split = make(analyzing: true, incomplete: true, incompleteReason: "Gap detected")
        XCTAssertEqual(split.transportReadiness, .ready)
        XCTAssertEqual(split.metricCalculation, .calculating)
        if case .incompleteHistory(_, _, let reason) = split.historicalSync {
            XCTAssertEqual(reason, "Gap detected")
        } else {
            XCTFail("Historical sync must independently retain incompleteHistory while metric calculation runs")
        }
    }
}
