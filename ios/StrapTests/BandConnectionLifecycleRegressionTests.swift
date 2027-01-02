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
            XCTAssertFalse(discoveryGate.canBeginHello(bondProbe: false))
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
            // Bond probe can trigger Just-Works pairing once commandTo exists, but standard
            // authenticated HELLO waits for all discovered vendor notifications.
            XCTAssertTrue(discoveryGate.canBeginHello(bondProbe: true))
            XCTAssertFalse(discoveryGate.canBeginHello(bondProbe: false))

            discoveryGate.noteNotifiableDiscovered(BandUUID.commandFrom, isNotifying: false)
            discoveryGate.noteNotifiableDiscovered(BandUUID.data, isNotifying: false)
            discoveryGate.noteNotifiableDiscovered(BandUUID.events, isNotifying: false)
            XCTAssertFalse(discoveryGate.canBeginHello(bondProbe: false))

            discoveryGate.noteSubscriptionState(BandUUID.commandFrom, isNotifying: true)
            XCTAssertFalse(discoveryGate.canBeginHello(bondProbe: false))
            XCTAssertFalse(discoveryGate.isSubscriptionReadyForHelloConfirmation)

            discoveryGate.noteSubscriptionState(BandUUID.data, isNotifying: true)
            XCTAssertFalse(discoveryGate.canBeginHello(bondProbe: false))
            discoveryGate.noteSubscriptionState(BandUUID.events, isNotifying: true)
            XCTAssertTrue(discoveryGate.canBeginHello(bondProbe: false))
            XCTAssertTrue(discoveryGate.isSubscriptionReadyForHelloConfirmation)

            let backoffDelay = ReconnectBackoffPolicy.delay(forAttempt: cycle)
            XCTAssertLessThanOrEqual(backoffDelay, 30.0)
            XCTAssertGreaterThanOrEqual(backoffDelay, 1.0)
            XCTAssertEqual(defaults.string(forKey: preferredKey), bandID.uuidString)
        }
        XCTAssertEqual(generationGate.generation, 101)
    }

    func testNormalHelloWaitsForEveryDiscoveredNotificationAndPreservesBondProbe() {
        var gate = BandDiscoverySubscriptionGate()
        gate.notePrimaryServiceDiscovered()
        gate.noteCommandWriteDiscovered()
        for uuid in [BandUUID.commandFrom, BandUUID.data, BandUUID.events, BandUUID.memfault] {
            gate.noteNotifiableDiscovered(uuid, isNotifying: false)
        }
        // Pairing can still start when notifications are refused for lack of a bond.
        XCTAssertTrue(gate.canBeginHello(bondProbe: true))
        gate.noteSubscriptionState(BandUUID.commandFrom, isNotifying: true)
        gate.noteSubscriptionState(BandUUID.events, isNotifying: true)
        gate.noteSubscriptionState(BandUUID.memfault, isNotifying: true)
        XCTAssertFalse(gate.canBeginHello(bondProbe: false))
        gate.noteSubscriptionState(BandUUID.data, isNotifying: true)
        XCTAssertTrue(gate.canBeginHello(bondProbe: false))
        gate.noteSubscriptionState(BandUUID.data, isNotifying: false)
        XCTAssertFalse(gate.canBeginHello(bondProbe: false))
        XCTAssertTrue(gate.canBeginHello(bondProbe: true))
        gate.noteSubscriptionState(BandUUID.data, isNotifying: true)
        XCTAssertTrue(gate.canBeginHello(bondProbe: false))
        gate.reset()
        XCTAssertFalse(gate.canBeginHello(bondProbe: false))
        XCTAssertFalse(gate.canBeginHello(bondProbe: true))
    }

    func testInitialRegistrationSerializesVendorRoutesAndWaitsForSettling() {
        var plan = BandInitialNotificationRegistration()
        let available = Set(BandInitialNotificationRegistration.order)
        var active: Set<CBUUID> = []
        let start = Date(timeIntervalSince1970: 100)
        guard case .wait = plan.next(available: available, active: active, now: start) else {
            return XCTFail("Expected a pre-registration delay")
        }
        let t = start.addingTimeInterval(0.61)
        XCTAssertEqual(plan.next(available: available, active: active, now: t), .subscribe(BandUUID.commandFrom))
        XCTAssertEqual(plan.next(available: available, active: active, now: t), .idle)
        XCTAssertFalse(plan.complete(BandUUID.data, notifying: true))
        for (i, uuid) in BandInitialNotificationRegistration.order.enumerated() {
            if i > 0 {
                XCTAssertEqual(plan.next(available: available, active: active, now: t), .subscribe(uuid))
            }
            XCTAssertTrue(plan.complete(uuid, notifying: true))
            active.insert(uuid)
        }
        guard case .wait = plan.next(available: available, active: active, now: t) else {
            return XCTFail("Expected a post-registration delay")
        }
        XCTAssertFalse(plan.ready)
        XCTAssertEqual(plan.next(available: available, active: active, now: t.addingTimeInterval(0.51)), .ready)
        XCTAssertTrue(plan.ready)
    }

    func testInitialRegistrationContinuesAfterOptionalMemfaultRefusal() {
        var plan = BandInitialNotificationRegistration()
        let available = Set(BandInitialNotificationRegistration.order)
        let start = Date(timeIntervalSince1970: 100)
        var active: Set<CBUUID> = [BandUUID.commandFrom]
        _ = plan.next(available: available, active: active, now: start)
        let t = start.addingTimeInterval(0.61)
        XCTAssertEqual(plan.next(available: available, active: active, now: t), .subscribe(BandUUID.memfault))
        XCTAssertTrue(plan.complete(BandUUID.memfault, notifying: false))
        XCTAssertTrue(plan.optionalMemfaultFailed)
        XCTAssertEqual(plan.next(available: available, active: active, now: t), .subscribe(BandUUID.data))
        XCTAssertTrue(plan.complete(BandUUID.data, notifying: true))
        active.insert(BandUUID.data)
        XCTAssertEqual(plan.next(available: available, active: active, now: t), .subscribe(BandUUID.events))
        var gate = BandDiscoverySubscriptionGate()
        gate.notePrimaryServiceDiscovered()
        gate.noteCommandWriteDiscovered()
        for uuid in BandInitialNotificationRegistration.order {
            gate.noteNotifiableDiscovered(uuid, isNotifying: uuid != BandUUID.memfault)
        }
        XCTAssertFalse(gate.canBeginHello)
        gate.noteOptionalMemfaultFailure()
        XCTAssertTrue(gate.canBeginHello)
        gate.reset()
        XCTAssertFalse(gate.optionalMemfaultFailed)
    }

    // MARK: - 2. Bluetooth OFF/ON & Pairing Preservation

    func testBluetoothOffOnTransitionsContractWithoutErasingPairing() {
        let savedID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        UserDefaults.standard.set(savedID, forKey: "strap.band.preferred.id.v1")
        defer { UserDefaults.standard.removeObject(forKey: "strap.band.preferred.id.v1") }

        let freshLink = BandLink(restoreIdentifier: nil)
        XCTAssertEqual(freshLink.preferredBandID, savedID)
        XCTAssertEqual(freshLink.connectionStateContract.semanticState, .disconnected)
        XCTAssertTrue(freshLink.connectionStateContract.isPaired)

        let btOffContract = BandConnectionUIStateContract(
            transportLifecycle: .bluetoothUnavailable(.poweredOff),
            status: .poweredOff,
            setupPhase: nil,
            isPaired: true,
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
            richerRetransmissionCount: 0,
            connectionFailureReason: .bluetoothPoweredOff
        )
        XCTAssertEqual(btOffContract.transportReadiness, .disconnected(.bluetoothPoweredOff))
        XCTAssertEqual(btOffContract.semanticState, .disconnected)
        XCTAssertEqual(btOffContract.deviceHealth, .bluetoothUnavailable)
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
    }

    // MARK: - 3. Restored Connecting Peripherals

    func testRestoredConnectingPeripheralDefersUntilPoweredOnAndDetectsStuckTimeout() {
        var coordinator = BandRestoredStateCoordinator()
        let savedID = UUID(uuidString: "CAFEBABE-1111-2222-3333-444455556666")!
        let foreignID = UUID(uuidString: "DEADBEEF-1111-2222-3333-444455556666")!

        XCTAssertEqual(
            coordinator.receiveRestoredPeripheral(
                identifier: foreignID,
                name: "Other Strap",
                state: .connected,
                preferredBandID: savedID.uuidString,
                explicitlyDisconnected: false,
                bondRecoveryPaused: false,
                centralPoweredOn: false,
                generation: 1
            ),
            .ignored
        )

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

        let resume = coordinator.consumeOnPoweredOn(currentState: .connecting)
        XCTAssertEqual(resume, .monitorConnectingWithTimeout(savedID))
        XCTAssertFalse(coordinator.awaitingPowerOn)
        XCTAssertTrue(coordinator.matchesConnectingTimeout(identifier: savedID, generation: 7))
        XCTAssertFalse(coordinator.matchesConnectingTimeout(identifier: savedID, generation: 8))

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

    // MARK: - 4. Same-Peripheral Stale Callbacks, Command Priority & Starvation Protection

    func testStaleCallbacksOnSamePeripheralRejectedAndCommandPriorityProtectsInFlightAck() {
        var gate = BandConnectionGenerationGate()
        let firstGen = gate.generation
        XCTAssertTrue(gate.accept(callbackGeneration: firstGen, peripheralMatches: true))

        // Even when peripheral pointer/identity is unchanged, advancing generation rejects prior callbacks.
        let nextGen = gate.advance()
        XCTAssertFalse(gate.accept(callbackGeneration: firstGen, peripheralMatches: true))
        XCTAssertFalse(gate.accept(callbackGeneration: nextGen, peripheralMatches: false))
        XCTAssertEqual(gate.staleCallbackRejections, 2)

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

        // Starvation protection: sustained high-priority bursts allow older low-priority item to run
        let starvedIdx = BandCommandQueueScheduler.insertionIndex(
            in: queue,
            inFlight: true,
            priority: .high,
            consecutiveHighDispatches: BandCommandQueueScheduler.maxConsecutiveHighDispatches,
            priorityOf: \.priority
        )
        XCTAssertEqual(starvedIdx, queue.count)
    }

    // MARK: - 5. FrameReassembler Hardening (Fragmentation, Timeout, Overflow & Unsupported Format)

    func testFrameReassemblerRecoversFromFragmentedHeaderTimeoutOverflowAndUnsupportedFormat() {
        let reassembler = FrameReassembler(maxBufferBytes: 32_768, partialFrameTimeoutSeconds: 5.0)
        let inner: [UInt8] = [BandPacket.commandResponse, 0x01, BandCommand.clientHello.rawValue, 0x01, 0x01]
        let validFrame = Gen5Frame.build(inner)

        // 1. Split right inside the 8-byte header (bytes 0..<3, then remainder)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(reassembler.feed(Array(validFrame.prefix(3)), now: t0).isEmpty)
        let recovered = reassembler.feed(Array(validFrame.dropFirst(3)), now: t0.addingTimeInterval(0.05))
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(reassembler.diagnostics.fragmentedHeadersRecovered, 1)

        // 2. Truncated partial frame stalls > timeout -> discarded cleanly so next valid frame succeeds
        XCTAssertTrue(reassembler.feed(Array(validFrame.prefix(10)), now: t0).isEmpty)
        let afterTimeout = reassembler.feed(validFrame, now: t0.addingTimeInterval(6.0))
        XCTAssertEqual(afterTimeout.count, 1)
        XCTAssertEqual(reassembler.diagnostics.partialTimeouts, 1)

        // 3. Unsupported format header with valid CRC16 recorded accurately
        var unsupportedHeader: [UInt8] = [Gen5Frame.startOfFrame, 0x02, 0x08, 0x00, 0x00, 0x01]
        let crc = BandChecksums.crc16Modbus(unsupportedHeader[0..<6])
        unsupportedHeader.append(UInt8(crc & 0xFF))
        unsupportedHeader.append(UInt8(crc >> 8))
        _ = reassembler.feed(unsupportedHeader, now: t0.addingTimeInterval(7.0))
        XCTAssertEqual(reassembler.unsupportedFormatHeaders, 1)
        XCTAssertTrue(reassembler.diagnostics.observedUnsupportedFormats.contains(0x02))
    }

    // MARK: - 6. Connection UI State Contract Coverage (All 13 Semantic States + Health Diagnostics)

    func testConnectionUIStateContractCoversAll13SemanticStatesWithoutFakePercentages() {
        func make(
            lifecycle: BandTransportLifecycleState = .ready,
            status: BandStatus = .ready,
            setup: BandDeviceSetupPhase? = nil,
            isPaired: Bool = true,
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
                isPaired: isPaired,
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
                acknowledgedRecords: durable,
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
    }

    func testGen5ClockResponseDecodesPhysical0x0BAndSynthetic0x93Payloads() throws {
        // Observed physical capture from dec05_history_peek.jsonl:
        // 24 17 0B 02 01 E7 D6 13 6B 8F 42 00 00 00 00 00 -> unix 1796462311, subsec 0x428F
        let bytes0B: [UInt8] = [
            0x24, 0x17, 0x0B, 0x02, 0x01,
            0xE7, 0xD6, 0x13, 0x6B, 0x8F, 0x42, 0x00, 0x00, 0x00, 0x00, 0x00
        ]
        let decoded0B = try XCTUnwrap(Gen5ClockResponse.decodeFromCommandResponse(bytes0B))
        XCTAssertEqual(decoded0B.opcode, 0x0B)
        XCTAssertEqual(decoded0B.strapUnix, 1_796_462_311)
        XCTAssertEqual(decoded0B.subsecQ15, 0x428F)
        XCTAssertEqual(decoded0B.evidenceSource, .physicalCapture0x0B)

        // Synthetic / public-protocol 0x93 fixture: [status=0x01][unix u32 LE]
        let bytes93: [UInt8] = [
            0x24, 0x04, 0x93, 0x03, 0x01,
            0x01, 0xE7, 0xD6, 0x13, 0x6B
        ]
        let decoded93 = try XCTUnwrap(Gen5ClockResponse.decodeFromCommandResponse(bytes93))
        XCTAssertEqual(decoded93.opcode, 0x93)
        XCTAssertEqual(decoded93.strapUnix, 1_796_462_311)
        XCTAssertNil(decoded93.subsecQ15)
        XCTAssertEqual(decoded93.evidenceSource, .syntheticOrPublic0x93)

        // Reject failed resultCode or implausible unix
        var failed = bytes0B
        failed[4] = 0x00
        XCTAssertNil(Gen5ClockResponse.decodeFromCommandResponse(failed))

        XCTAssertEqual(BandCommandPriority.default(for: BandCommand.getClock.rawValue), .high)
        XCTAssertEqual(BandCommandPriority.default(for: BandCommand.getClockGen5.rawValue), .high)
    }

    func testBandLinkClockPreflightRequiresCommandFromOriginSeqAndATTWrite() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClockPreflight-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let band = BandLink(
            restoreIdentifier: nil,
            captureDirectory: dir.appendingPathComponent("captures", isDirectory: true),
            archiveURL: dir.appendingPathComponent("history.json")
        )
        let sequence = band.beginClockPreflightForTesting(timeoutSeconds: 5.0)
        let response: [UInt8] = [0x24, 0x10, 0x0B, sequence, 0x01, 0xE7, 0xD6, 0x13, 0x6B, 0x8F, 0x42]
        band.feedClockCommandResponseForTesting(response)
        XCTAssertNil(band.lastClockDriftObservation)

        band.setAuthenticatedForTesting(true)
        XCTAssertTrue(band.isClockPreflightPendingForTesting)
        band.feedClockCommandResponseForTesting(response, uuid: BandUUID.data)
        XCTAssertNil(band.lastClockDriftObservation)
        var stale = response
        stale[3] = sequence &+ 1
        band.feedClockCommandResponseForTesting(stale)
        XCTAssertNil(band.lastClockDriftObservation)
        var wrongOpcode = response
        wrongOpcode[2] = 0x93
        band.feedClockCommandResponseForTesting(wrongOpcode)
        XCTAssertNil(band.lastClockDriftObservation)
        var pending = response
        pending[4] = 0x02
        band.feedClockCommandResponseForTesting(pending)
        XCTAssertTrue(band.isClockPreflightPendingForTesting)

        // A response can precede ATT completion. Do not publish or start
        // history until both signals belong to this exchange.
        band.feedClockCommandResponseForTesting(response)
        XCTAssertNil(band.lastClockDriftObservation)
        XCTAssertTrue(band.isClockPreflightPendingForTesting)
        var duplicate = response
        duplicate[5] = 0x00
        band.feedClockCommandResponseForTesting(duplicate)
        band.completeClockPreflightWriteForTesting()
        XCTAssertFalse(band.isClockPreflightPendingForTesting)
        XCTAssertEqual(band.lastClockDriftObservation?.strapUnix, 1_796_462_311)
        XCTAssertNotNil(band.clockPreflightLastOutcomeForTesting)
        let oldObservation = band.lastClockDriftObservation
        band.feedClockCommandResponseForTesting(duplicate)
        XCTAssertEqual(band.lastClockDriftObservation, oldObservation)
    }

    @MainActor
    func testBandLinkClockPreflightUnsupportedInvalidAndTimeoutFallThroughSafely() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClockPreflightFallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let band = BandLink(
            restoreIdentifier: nil,
            captureDirectory: dir.appendingPathComponent("captures", isDirectory: true),
            archiveURL: dir.appendingPathComponent("history.json")
        )
        band.setAuthenticatedForTesting(true)

        let unsupportedSeq = band.beginClockPreflightForTesting(timeoutSeconds: 5.0)
        band.completeClockPreflightWriteForTesting()
        XCTAssertTrue(band.isClockPreflightPendingForTesting)
        band.feedClockCommandResponseForTesting([0x24, 0x10, 0x0B, unsupportedSeq, 0x03])
        XCTAssertFalse(band.isClockPreflightPendingForTesting)
        XCTAssertEqual(band.clockPreflightLastOutcomeForTesting, "clock_preflight_unsupported_or_rejected")
        XCTAssertNil(band.lastClockDriftObservation)

        let invalidSeq = band.beginClockPreflightForTesting(timeoutSeconds: 5.0)
        band.feedClockCommandResponseForTesting([0x24, 0x10, 0x0B, invalidSeq, 0x01])
        band.completeClockPreflightWriteForTesting()
        XCTAssertFalse(band.isClockPreflightPendingForTesting)
        XCTAssertEqual(band.clockPreflightLastOutcomeForTesting, "clock_preflight_invalid_payload")
        XCTAssertNil(band.lastClockDriftObservation)

        let timedOutSeq = band.beginClockPreflightForTesting(timeoutSeconds: 0.05)
        let late: [UInt8] = [0x24, 0x10, 0x0B, timedOutSeq, 0x01, 0xE7, 0xD6, 0x13, 0x6B]
        band.feedClockCommandResponseForTesting(late)
        XCTAssertNil(band.lastClockDriftObservation)
        let deadline = Date().addingTimeInterval(1.0)
        while band.isClockPreflightPendingForTesting && Date() < deadline {
            // Suspend the main-actor test so the actual main-queue deadline
            // callback can run; a nested RunLoop is not a queue-yield contract.
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(band.isClockPreflightPendingForTesting)
        XCTAssertEqual(band.clockPreflightLastOutcomeForTesting, "clock_preflight_timeout")
        band.completeClockPreflightWriteForTesting()
        band.feedClockCommandResponseForTesting(late)
        XCTAssertNil(band.lastClockDriftObservation)
    }

    func testExhaustedHistoryRecoveryStillAbortsDispatchedTransferBeforeDisconnect() {
        for attempts in [2, 3, 9] {
            let plan = BandLink.historyRecoveryDisposition(
                attempts: attempts, requiresAbort: true, hasRequest: true, reconnectAfterAbort: false
            )
            XCTAssertTrue(plan.exhausted)
            XCTAssertTrue(plan.shouldAbort)
            XCTAssertTrue(plan.reconnect)
        }
    }

    func testSequenceValidationRetryExhaustionKeepsLinkOnlyAfterConfirmedAbort() {
        for attempt in [0, 1, 2, 9] {
            let validated = BandLink.historyRecoveryDisposition(
                attempts: attempt, requiresAbort: true, hasRequest: true,
                reconnectAfterAbort: false, retainLinkAfterConfirmedAbort: true)
            XCTAssertEqual(validated.exhausted, attempt >= 2)
            XCTAssertTrue(validated.shouldAbort)
            XCTAssertFalse(validated.reconnect)
        }
        let silent = BandLink.historyRecoveryDisposition(
            attempts: 2, requiresAbort: true, hasRequest: true,
            reconnectAfterAbort: true, retainLinkAfterConfirmedAbort: true)
        XCTAssertTrue(silent.reconnect, "Explicit fresh-link recovery must win")
        let noRequest = BandLink.historyRecoveryDisposition(
            attempts: 2, requiresAbort: true, hasRequest: false,
            reconnectAfterAbort: false, retainLinkAfterConfirmedAbort: true)
        XCTAssertFalse(noRequest.shouldAbort)
        XCTAssertTrue(noRequest.reconnect, "No correlated abort can prove safe same-link retirement")
        let noAbort = BandLink.historyRecoveryDisposition(
            attempts: 2, requiresAbort: false, hasRequest: true,
            reconnectAfterAbort: false, retainLinkAfterConfirmedAbort: true)
        XCTAssertTrue(noAbort.reconnect)
    }

    func testSequenceRecoveryMarkerMustMatchPreviouslyValidatedTokenAndHaveNoPayload() {
        let token: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        var accounting = HistoryBurstFrameAccounting()
        let markerOnly = accounting.seal()
        func qualifies(_ prior: [UInt8]?, _ current: [UInt8],
                       _ evidence: HistoryBurstFrameAccounting.Evidence,
                       expected: UInt32 = 56, undecodable: Bool = false, corrupt: Bool = false) -> Bool {
            BandLink.isSequenceRecoveryMarkerRetry(priorToken: prior, token: current,
                declaredExpectedFrames: expected, transport: evidence,
                hadUndecodable: undecodable, hadCorruptBytes: corrupt)
        }
        XCTAssertTrue(qualifies(token, token, markerOnly))
        XCTAssertFalse(qualifies(nil, token, markerOnly))
        XCTAssertFalse(qualifies(token, [9], markerOnly))
        XCTAssertFalse(qualifies(token, token, markerOnly, expected: 0))
        XCTAssertFalse(qualifies(token, token, markerOnly, undecodable: true))
        XCTAssertFalse(qualifies(token, token, markerOnly, corrupt: true))
        accounting.begin()
        XCTAssertFalse(qualifies(token, token, accounting.seal()), "New scoped empty burst is not an END-only retry")
        accounting.begin()
        XCTAssertTrue(accounting.observe([BandPacket.consoleLog, 1], onDataCharacteristic: true))
        XCTAssertFalse(qualifies(token, token, accounting.seal()))
    }

    func testHistoryRecoveryDoesNotAbortWhenNoRequestWasDispatched() {
        for attempts in [0, 1, 2] {
            let plan = BandLink.historyRecoveryDisposition(
                attempts: attempts, requiresAbort: true, hasRequest: false, reconnectAfterAbort: true
            )
            XCTAssertEqual(plan.exhausted, attempts >= 2)
            XCTAssertFalse(plan.shouldAbort)
        }
        let readiness = BandLink.historyRecoveryDisposition(
            attempts: 2, requiresAbort: false, hasRequest: true, reconnectAfterAbort: false
        )
        XCTAssertFalse(readiness.shouldAbort)
    }

    func testHistoryRecoveryPreservesOrdinarySameLinkAndFreshLinkRepair() {
        for attempts in [0, 1] {
            for freshLink in [false, true] {
                let plan = BandLink.historyRecoveryDisposition(
                    attempts: attempts, requiresAbort: true, hasRequest: true, reconnectAfterAbort: freshLink
                )
                XCTAssertFalse(plan.exhausted)
                XCTAssertTrue(plan.shouldAbort)
                XCTAssertEqual(plan.reconnect, freshLink)
            }
        }
    }

    func testHistoryTransferIntegrityTrackerBoundedRetryParityWithholdsAckOnMissingPackets() {
        var tracker = HistoryTransferIntegrityTracker()
        XCTAssertEqual(tracker.maxGapRetries, 3)

        let token: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        for attempt in 1...3 {
            let decision = tracker.noteHistoryEnd(
                token: token,
                declaredExpectedFrames: 100,
                observedRawFrames: 93, // 7 missing packets
                distinctTransportFrames: 93,
                uniqueValidatedRecords: 93,
                hasScopedBurst: true
            )
            XCTAssertEqual(
                decision,
                .persistOnlyIncomplete(deficit: 7, allowRetryRecovery: true),
                "Attempt \(attempt) must withhold ACK and allow bounded retry"
            )
        }
        let exhausted = tracker.noteHistoryEnd(
            token: token,
            declaredExpectedFrames: 100,
            observedRawFrames: 93,
            distinctTransportFrames: 93,
            uniqueValidatedRecords: 93,
            hasScopedBurst: true
        )
        XCTAssertEqual(exhausted, .persistOnlyIncomplete(deficit: 7, allowRetryRecovery: false))
        XCTAssertTrue(tracker.hasUnrecoverableMissing)
    }

    func testRestoredCCCDCycleDoesNotAdvanceInitialRegistrationUntilOn() {
        var rearm = RestoredCCCDRearmTracker()
        var planner = BandInitialNotificationRegistration()
        rearm.markRestoredSessionNeedsRearm()
        let available: Set<CBUUID> = [BandUUID.commandFrom, BandUUID.data]
        let start = Date(timeIntervalSince1970: 100)
        _ = planner.next(available: available, active: [], now: start)
        XCTAssertEqual(planner.next(available: available, active: [], now: start.addingTimeInterval(1)), .subscribe(BandUUID.commandFrom))
        XCTAssertEqual(rearm.actionOnDiscovery(uuid: BandUUID.commandFrom, isNotifying: true), .cycleOffThenOn)
        XCTAssertTrue(rearm.shouldReenableAfterNotifyState(uuid: BandUUID.commandFrom, isNotifying: false))
        XCTAssertFalse(rearm.shouldReenableAfterNotifyState(uuid: BandUUID.commandFrom, isNotifying: false))
        XCTAssertEqual(planner.pending, BandUUID.commandFrom)
        XCTAssertEqual(planner.next(available: available, active: [], now: start.addingTimeInterval(2)), .idle)
        XCTAssertTrue(planner.complete(BandUUID.commandFrom, notifying: true))
        XCTAssertEqual(planner.next(available: available, active: [BandUUID.commandFrom], now: start.addingTimeInterval(3)), .subscribe(BandUUID.data))
        rearm.reset()
        XCTAssertEqual(rearm.actionOnDiscovery(uuid: BandUUID.data, isNotifying: true), .alreadyActive)
    }

    func testBackgroundHistoryBudgetPolicyBoundaries() {
        XCTAssertTrue(BackgroundHistoryBudgetPolicy.canStartHistoryDrain(isForeground: true, hasActiveBGProcessingTask: false, backgroundTimeRemaining: 0))
        XCTAssertTrue(BackgroundHistoryBudgetPolicy.canStartHistoryDrain(isForeground: false, hasActiveBGProcessingTask: true, backgroundTimeRemaining: 0))
        XCTAssertTrue(BackgroundHistoryBudgetPolicy.canStartHistoryDrain(isForeground: false, hasActiveBGProcessingTask: false, backgroundTimeRemaining: 15))
        XCTAssertFalse(BackgroundHistoryBudgetPolicy.canStartHistoryDrain(isForeground: false, hasActiveBGProcessingTask: false, backgroundTimeRemaining: 14.9))
        XCTAssertFalse(BackgroundHistoryBudgetPolicy.canStartHistoryDrain(isForeground: false, hasActiveBGProcessingTask: false, backgroundTimeRemaining: .nan))
        XCTAssertTrue(BackgroundHistoryBudgetPolicy.canStartHistoryDrain(isForeground: false, hasActiveBGProcessingTask: false, backgroundTimeRemaining: .infinity))
        XCTAssertFalse(BackgroundHistoryBudgetPolicy.shouldAbortActiveDrain(isForeground: true, hasActiveBGProcessingTask: false, backgroundTimeRemaining: 0))
        XCTAssertFalse(BackgroundHistoryBudgetPolicy.shouldAbortActiveDrain(isForeground: false, hasActiveBGProcessingTask: true, backgroundTimeRemaining: 0))
        XCTAssertFalse(BackgroundHistoryBudgetPolicy.shouldAbortActiveDrain(isForeground: false, hasActiveBGProcessingTask: false, backgroundTimeRemaining: 5.1))
        XCTAssertTrue(BackgroundHistoryBudgetPolicy.shouldAbortActiveDrain(isForeground: false, hasActiveBGProcessingTask: false, backgroundTimeRemaining: 5))
        XCTAssertTrue(BackgroundHistoryBudgetPolicy.shouldAbortActiveDrain(isForeground: false, hasActiveBGProcessingTask: false, backgroundTimeRemaining: .nan))
    }

    func testBootAndFlashInitEventsDecodeWithoutChangingIncompleteHistoryOnIdleLink() throws {
        let band = BandLink(restoreIdentifier: nil)
        let incompleteBefore = band.hasIncompleteHistoryForContract
        let events: [(UInt8, BandHardwareEvent)] = [(0x0F, .boot), (0x1C, .flashInitComplete)]
        for (opcode, event) in events {
            let packet = try XCTUnwrap(BandHardwareEventPacket.decode([0x30, 0x01, opcode, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
            XCTAssertEqual(packet.event, event)
            band.handleHardwareEventPacket(packet, innerType: BandPacket.hardwareEvent)
        }
        XCTAssertEqual(band.hasIncompleteHistoryForContract, incompleteBefore)
    }
}
