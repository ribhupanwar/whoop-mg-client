import XCTest
@testable import Strap

@MainActor
private final class MockWorkoutLiveActivitySink: WorkoutLiveActivitySink {
    struct UpdateCall: Equatable {
        let sessionID: UUID?
        let phase: WorkoutPhase
        let heartRate: Int?
        let zone: Int?
        let distanceMeters: Double
        let elapsedSeconds: Int
        let steps: Int?
        let cadenceSPM: Double?
        let isConnected: Bool
        let estimatedStrain: Double?
        let estimatedActiveCalories: Int?
    }

    struct FinishCall: Equatable {
        let sessionID: UUID?
        let finalSteps: Int?
        let finalCadenceSPM: Double?
        let stepsAreEstimated: Bool
        let isConnected: Bool
    }

    var startedSessions: [(WorkoutSession, Bool)] = []
    var updates: [UpdateCall] = []
    var finishedCalls: [FinishCall] = []
    var endCount = 0

    func start(session: WorkoutSession, isConnected: Bool) {
        startedSessions.append((session, isConnected))
    }

    func update(session: WorkoutSession?, phase: WorkoutPhase, heartRate: Int?, maxHeartRate: Double?,
                distanceMeters: Double, elapsedSeconds: Int, steps: Int?,
                stepsObservedAt: Date?, isConnected: Bool, estimatedStrain: Double?, estimatedActiveCalories: Int?,
                stepsAreEstimated: Bool) {
        updateWithCadence(
            session: session, phase: phase, heartRate: heartRate, maxHeartRate: maxHeartRate,
            distanceMeters: distanceMeters, elapsedSeconds: elapsedSeconds, steps: steps, cadenceSPM: nil,
            stepsObservedAt: stepsObservedAt, isConnected: isConnected, estimatedStrain: estimatedStrain,
            estimatedActiveCalories: estimatedActiveCalories, stepsAreEstimated: stepsAreEstimated
        )
    }

    func updateWithCadence(
        session: WorkoutSession?, phase: WorkoutPhase, heartRate: Int?, maxHeartRate: Double?,
        distanceMeters: Double, elapsedSeconds: Int, steps: Int?, cadenceSPM: Double?,
        stepsObservedAt: Date?, isConnected: Bool, estimatedStrain: Double?,
        estimatedActiveCalories: Int?, stepsAreEstimated: Bool
    ) {
        let zone: Int? = {
            guard let bpm = heartRate, let maxHeartRate, maxHeartRate > 0 else { return nil }
            return min(5, max(1, Int((Double(bpm) / maxHeartRate) / 0.1) - 4))
        }()
        updates.append(UpdateCall(
            sessionID: session?.id,
            phase: phase,
            heartRate: heartRate,
            zone: zone,
            distanceMeters: distanceMeters,
            elapsedSeconds: elapsedSeconds,
            steps: steps,
            cadenceSPM: cadenceSPM,
            isConnected: isConnected,
            estimatedStrain: estimatedStrain,
            estimatedActiveCalories: estimatedActiveCalories
        ))
    }

    func end() {
        endCount += 1
    }

    func finish(
        session: WorkoutSession?, finalSteps: Int?, finalCadenceSPM: Double?,
        stepsObservedAt: Date?, stepsAreEstimated: Bool, isConnected: Bool
    ) {
        finishedCalls.append(FinishCall(
            sessionID: session?.id,
            finalSteps: finalSteps,
            finalCadenceSPM: finalCadenceSPM,
            stepsAreEstimated: stepsAreEstimated,
            isConnected: isConnected
        ))
        endCount += 1
    }
}

@MainActor
final class WorkoutLiveActivityCoordinatorTests: XCTestCase {
    func testBandIMUStepsAdvanceWithoutRecountingDuplicateOrGappedBlocks() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        func block(_ unix: UInt32) -> Gen5IMUBuffer {
            let axis = (0..<100).map { sample in
                1 + 0.22 * sin(2 * Double.pi * 1.8 * (Double(unix) + Double(sample) / 100))
            }
            let zero = Array(repeating: 0.0, count: 100)
            return Gen5IMUBuffer(version: 21, recordIndex: unix, unix: unix, rawSubsecond: 0,
                                 accelerationG: [axis, zero, zero], angularVelocityDPS: [zero, zero, zero])
        }
        var accumulator = LiveWorkoutStepAccumulator()
        for second in UInt32(1)..<11 {
            XCTAssertNil(accumulator.ingest(block(second), at: date.addingTimeInterval(Double(second))))
        }
        let first = try XCTUnwrap(accumulator.ingest(block(11), at: date.addingTimeInterval(11)))
        let next = try XCTUnwrap(accumulator.ingest(block(12), at: date.addingTimeInterval(12)))
        XCTAssertGreaterThan(first.count, 0)
        XCTAssertGreaterThan(next.count, first.count)
        XCTAssertLessThanOrEqual(next.count - first.count, 4)
        XCTAssertNil(accumulator.ingest(block(12), at: date.addingTimeInterval(12)))
        XCTAssertNil(accumulator.ingest(block(14), at: date.addingTimeInterval(14)))
        accumulator.interrupt()
        XCTAssertNil(accumulator.ingest(block(15), at: date.addingTimeInterval(15)))
        for second in UInt32(16)..<25 {
            XCTAssertNil(accumulator.ingest(block(second), at: date.addingTimeInterval(Double(second))))
        }
        let resumed = try XCTUnwrap(accumulator.ingest(block(25), at: date.addingTimeInterval(25)))
        XCTAssertGreaterThan(resumed.count - next.count, 4)
        XCTAssertEqual(resumed.gaitObservedSeconds, 17)
        XCTAssertEqual(accumulator.gaitRuns.count, 2)
        accumulator.reconnect()
        XCTAssertNil(accumulator.ingest(block(25), at: date.addingTimeInterval(27)))
    }

    func testMeasuredIMUDeliveryRateRejectsSlowOrBurstTransport() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        func times(_ interval: Double) -> [Date] {
            (0..<11).map { date.addingTimeInterval(Double($0) * interval) }
        }
        XCTAssertEqual(LiveWorkoutStepAccumulator.deliveredRate(times(1)), 100)
        XCTAssertNil(LiveWorkoutStepAccumulator.deliveredRate(times(3)))
        XCTAssertNil(LiveWorkoutStepAccumulator.deliveredRate(times(0.1)))
        XCTAssertNil(LiveWorkoutStepAccumulator.deliveredRate(times(0)))
    }

    func testContinuousStationaryIntervalRestoresGaitWarmupCredit() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        func block(_ unix: UInt32, moving: Bool) -> Gen5IMUBuffer {
            let axis = (0..<100).map { sample in
                moving ? 1 + 0.22 * sin(2 * Double.pi * 1.8 * (Double(unix) + Double(sample) / 100)) : 1.0
            }
            let zero = Array(repeating: 0.0, count: 100)
            return Gen5IMUBuffer(version: 21, recordIndex: unix, unix: unix, rawSubsecond: 0,
                                 accelerationG: [axis, zero, zero], angularVelocityDPS: [zero, zero, zero])
        }
        var accumulator = LiveWorkoutStepAccumulator()
        for second in UInt32(1)...40 {
            _ = accumulator.ingest(block(second, moving: second <= 15),
                at: date.addingTimeInterval(Double(second)))
        }
        let stationary = try XCTUnwrap(accumulator.ingest(block(41, moving: false), at: date.addingTimeInterval(41)))
        var resumed: LiveWorkoutStepReading?
        for second in UInt32(42)...71 {
            if let reading = accumulator.ingest(block(second, moving: true), at: date.addingTimeInterval(Double(second))),
               reading.count > stationary.count + 4 {
                resumed = reading
                break
            }
        }
        let restoredCredit = try XCTUnwrap(resumed, "Gait must regain more than four steps after the stationary interval")
        XCTAssertGreaterThan(restoredCredit.count - stationary.count, 4)
    }

    func testOverlappingGaitWindowsAreCreditedAtMostOnceAfterClassificationDrop() {
        var ledger = LiveGaitCreditLedger()
        func windows() -> [LiveGaitPedometer.WindowCredit] {
            (3...10).map { .init(endSecond: $0, steps: 2) }
        }
        let first = ledger.accept(windows(), endingAt: 11)
        XCTAssertEqual(first.map { $0.second }, Array(UInt32(4)...11))
        XCTAssertTrue(ledger.accept([], endingAt: 12).isEmpty)
        let resumed = ledger.accept(windows(), endingAt: 13)
        XCTAssertEqual(resumed.map { $0.second }, [12, 13])
        XCTAssertTrue(ledger.accept(windows(), endingAt: 13).isEmpty)
        XCTAssertTrue(ledger.accept(windows(), endingAt: 11).isEmpty)
        XCTAssertEqual(ledger.accept(windows(), endingAt: 30).count, 8)
    }

    func testWidgetReloadCoalescerFiresTrailingUpdateAfterCooldown() async throws {
        var now: TimeInterval = 100
        let coalescer = WidgetReloadCoalescer(minimumInterval: 0.15, now: { now })
        var fires = 0

        coalescer.requestReload { fires += 1 }
        XCTAssertEqual(fires, 1, "First request should fire immediately")

        now += 0.02
        let trailing = expectation(description: "Latest trailing reload fires")
        coalescer.requestReload { fires += 2 }
        coalescer.requestReload {
            fires += 10
            trailing.fulfill()
        }
        XCTAssertEqual(fires, 1, "Requests inside cooldown should coalesce")

        now += 0.20
        await fulfillment(of: [trailing], timeout: 3)
        XCTAssertEqual(fires, 11, "Only the latest trailing request should fire after cooldown")
    }

    func testCoordinatorRecordsDedupedHRPauseResumeAndDisconnectWithoutView() {
        let band = BandLink(restoreIdentifier: nil)
        let recorder = WorkoutRecorder()
        let sink = MockWorkoutLiveActivitySink()
        let coordinator = WorkoutLiveActivityCoordinator(
            band: band,
            recorder: recorder,
            sink: sink,
            maxHeartRate: { 190 },
            isPreview: { true }
        )

        recorder.start(activity: .lift, trackRoute: false)
        coordinator.handlePhaseChange(.recording)
        XCTAssertEqual(sink.startedSessions.count, 1)
        XCTAssertEqual(sink.startedSessions.first?.0.hasGPS, false)

        let t1 = Date()
        coordinator.handleLiveHR(bpm: 142, observedAt: t1, connected: true, now: t1)
        // Duplicate timestamp must not record a second sample.
        coordinator.handleLiveHR(bpm: 142, observedAt: t1, connected: true, now: t1.addingTimeInterval(1))
        let t2 = t1.addingTimeInterval(2)
        coordinator.handleLiveHR(bpm: 150, observedAt: t2, connected: true, now: t2)
        coordinator.handleLiveHR(bpm: 142, observedAt: t1, connected: true, now: t2)

        recorder.pause()
        coordinator.handlePhaseChange(.paused)
        XCTAssertEqual(sink.updates.last?.phase, .paused)

        // HR arriving while paused must not be added to workout samples.
        let t3 = t2.addingTimeInterval(2)
        coordinator.handleLiveHR(bpm: 165, observedAt: t3, connected: true, now: t3)

        recorder.resume()
        coordinator.handlePhaseChange(.recording)
        let t4 = t3.addingTimeInterval(2)
        coordinator.handleLiveHR(bpm: 155, observedAt: t4, connected: true, now: t4)

        // BLE disconnect must report disconnected without forwarding stale HR.
        coordinator.handleLiveHR(bpm: 155, observedAt: t4, connected: false, now: t4.addingTimeInterval(1))
        XCTAssertEqual(sink.updates.last?.isConnected, false)
        XCTAssertNil(sink.updates.last?.heartRate)

        recorder.stop(save: true)
        coordinator.handlePhaseChange(.saved)
        XCTAssertEqual(sink.endCount, 1)
        XCTAssertEqual(recorder.savedWorkouts.first?.metrics.averageHeartRate, 149)
        XCTAssertEqual(recorder.savedWorkouts.first?.metrics.maximumHeartRate, 155)
        if let savedID = recorder.savedWorkouts.first?.id {
            recorder.deleteWorkout(id: savedID)
        }
    }

    func testWorkoutContentStateBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
            "heartRate": 148,
            "zone": 3,
            "distanceMeters": 1250.0,
            "paceSecondsPerKilometer": 310,
            "steps": 1800,
            "paused": false,
            "lastSampleAt": 0
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WorkoutActivityAttributes.ContentState.self, from: legacyJSON)
        XCTAssertEqual(decoded.heartRate, 148)
        XCTAssertEqual(decoded.zone, 3)
        XCTAssertEqual(decoded.steps, 1800)
        XCTAssertNil(decoded.elapsedSeconds)
        XCTAssertNil(decoded.timerAnchor)
        XCTAssertNil(decoded.isConnected)
        XCTAssertNil(decoded.estimatedStrain)
        XCTAssertNil(decoded.estimatedActiveCalories)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(decoded.freshIslandSteps(at: now))
        var observed = decoded
        observed.stepsObservedAt = now
        XCTAssertEqual(observed.freshIslandSteps(at: now.addingTimeInterval(120)), 1800)
        XCTAssertNil(observed.freshIslandSteps(at: now.addingTimeInterval(121)))
        XCTAssertNil(observed.freshIslandSteps(at: now.addingTimeInterval(-1)))
        observed.isConnected = false
        XCTAssertNil(observed.freshIslandSteps(at: now))
        var rotating = decoded
        rotating.estimatedActiveCalories = 12
        rotating.estimatedStrain = 2.4
        XCTAssertEqual(rotating.compactMetrics(for: .running, hasGPS: true),
                       [.pace, .distance, .calories, .strain, .elapsed])
        XCTAssertEqual(rotating.compactMetrics(for: .walking, hasGPS: true),
                       [.steps, .distance, .calories, .strain, .elapsed])
        XCTAssertEqual(rotating.compactMetrics(for: .other, hasGPS: false),
                       [.calories, .strain, .elapsed])
        XCTAssertEqual(rotating.compactMetrics(for: .running, hasGPS: false),
                       [.calories, .strain, .elapsed])
        rotating.elapsedSeconds = 0
        XCTAssertEqual(rotating.compactMetric(for: .walking, hasGPS: true), .steps)
        rotating.elapsedSeconds = 10
        XCTAssertEqual(rotating.compactMetric(for: .walking, hasGPS: true), .distance)
        rotating.elapsedSeconds = 20
        XCTAssertEqual(rotating.compactMetric(for: .walking, hasGPS: true), .calories)
        XCTAssertEqual(WorkoutActivityAttributes.displayKind("indoorWalk"), .walking)
        XCTAssertEqual(WorkoutActivityAttributes.displayKind("treadmill"), .running)
        XCTAssertEqual(WorkoutActivityAttributes.displayKind("lift"), .other)
    }

    private func makeWalkIMUBlock(
        unix: UInt32,
        recordIndex: UInt32,
        cadenceSPM: Double = 108.0
    ) -> Gen5IMUBuffer {
        let freq = cadenceSPM / 60.0
        var ax: [Double] = [], ay: [Double] = [], az: [Double] = []
        var gx: [Double] = [], gy: [Double] = [], gz: [Double] = []
        ax.reserveCapacity(100); ay.reserveCapacity(100); az.reserveCapacity(100)
        gx.reserveCapacity(100); gy.reserveCapacity(100); gz.reserveCapacity(100)
        for i in 0..<100 {
            let t = Double(unix % 10_000) + Double(i) / 100.0
            ax.append(0.94 + 0.22 * sin(2 * Double.pi * freq * t) + 0.06 * sin(Double.pi * freq * t))
            ay.append(0.35 + 0.12 * sin(Double.pi * freq * t))
            az.append(0.08 * cos(Double.pi * freq * t))
            gx.append(30.0 * sin(Double.pi * freq * t))
            gy.append(10.0)
            gz.append(95.0 * sin(2 * Double.pi * freq * t))
        }
        return Gen5IMUBuffer(
            version: 21,
            recordIndex: recordIndex,
            unix: unix,
            rawSubsecond: 15400,
            accelerationG: [ax, ay, az],
            angularVelocityDPS: [gx, gy, gz]
        )
    }

    func testWorkoutStopSaveFinalizesStepsAndCadenceWithPauseResumeReplayAndIdempotency() {
        let band = BandLink(restoreIdentifier: nil)
        let recorder = WorkoutRecorder()
        let sink = MockWorkoutLiveActivitySink()
        var suppressNotice = false
        let coordinator = WorkoutLiveActivityCoordinator(
            band: band,
            recorder: recorder,
            sink: sink,
            maxHeartRate: { 190 },
            isPreview: { suppressNotice }
        )
        withExtendedLifetime(coordinator) {
            let baseUnix: UInt32 = 1_800_010_000
            let baseDate = Date().addingTimeInterval(-35.0)
            recorder.start(activity: .walk, trackRoute: false)
            guard let walkSessionID = recorder.currentSession?.id else {
                return XCTFail("Expected active walk session")
            }
            defer { recorder.deleteWorkout(id: walkSessionID) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            band.setWorkoutIMUStreamRequestedForTesting(true)

            for s in 0..<15 {
                _ = band.ingestLiveWorkoutIMU(
                    makeWalkIMUBlock(unix: baseUnix + UInt32(s), recordIndex: UInt32(10 + s)),
                    at: baseDate.addingTimeInterval(Double(s))
                )
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let prePauseSteps = band.liveWorkoutSteps?.count ?? 0
            XCTAssertGreaterThan(prePauseSteps, 10)
            XCTAssertEqual(recorder.liveStepSummary?.steps, prePauseSteps)
            coordinator.handleLiveHR(
                bpm: 132,
                observedAt: baseDate.addingTimeInterval(14.5),
                connected: true,
                now: baseDate.addingTimeInterval(14.5)
            )
            XCTAssertEqual(sink.updates.last?.steps, prePauseSteps)
            XCTAssertNotNil(sink.updates.last?.cadenceSPM)

            // Pause flushes trailing buffered steps cleanly without clearing progress.
            recorder.pause()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let pausedSteps = band.liveWorkoutSteps?.count ?? 0
            XCTAssertGreaterThanOrEqual(pausedSteps, prePauseSteps)
            coordinator.handleLiveHR(
                bpm: 128,
                observedAt: baseDate.addingTimeInterval(14.5),
                connected: true,
                now: baseDate.addingTimeInterval(16.0)
            )
            XCTAssertEqual(sink.updates.last?.phase, .paused)
            XCTAssertEqual(sink.updates.last?.steps, pausedSteps)

            // Resume + packet replay of an already-processed timestamp must NOT double-credit.
            recorder.resume()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            band.setWorkoutIMUStreamRequestedForTesting(true)
            let replayed = band.ingestLiveWorkoutIMU(
                makeWalkIMUBlock(unix: baseUnix + 10, recordIndex: 20),
                at: baseDate.addingTimeInterval(16.0)
            )
            XCTAssertNil(replayed)
            XCTAssertEqual(band.liveWorkoutSteps?.count, pausedSteps)

            // Stream a short post-resume tail (< 11s) so trailing steps depend on stop(save: true) finalize().
            for s in 20..<26 {
                _ = band.ingestLiveWorkoutIMU(
                    makeWalkIMUBlock(unix: baseUnix + UInt32(s), recordIndex: UInt32(30 + (s - 20))),
                    at: baseDate.addingTimeInterval(Double(s))
                )
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            let countBeforeStop = recorder.savedWorkouts.count
            suppressNotice = true
            recorder.stop(save: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            guard let saved = recorder.savedWorkouts.first(where: { $0.id == walkSessionID }),
                  recorder.savedWorkouts.count == countBeforeStop + 1 else {
                return XCTFail("Expected newly saved workout session")
            }
            XCTAssertGreaterThan(saved.metrics.steps ?? 0, pausedSteps)
            XCTAssertNotNil(saved.metrics.cadenceSPM)
            if let cad = saved.metrics.cadenceSPM {
                XCTAssertEqual(cad, 108.0, accuracy: 4.0)
            }
            XCTAssertEqual(saved.metrics.stepsAreEstimated, true)
            XCTAssertNil(band.recordedTodayFromLedger, "Live workout IMU steps must never populate daily V18 step ledger")
            XCTAssertEqual(sink.finishedCalls.count, 1)
            XCTAssertEqual(sink.finishedCalls.first?.sessionID, saved.id)
            XCTAssertEqual(sink.finishedCalls.first?.finalSteps, saved.metrics.steps)
            XCTAssertEqual(sink.finishedCalls.first?.finalCadenceSPM, saved.metrics.cadenceSPM)
            XCTAssertEqual(sink.finishedCalls.first?.stepsAreEstimated, true)

            // Repeated finalize or repeated stop/save must remain idempotent.
            let refinalized = band.finalizeWorkoutSteps(for: saved.id, save: true, at: baseDate.addingTimeInterval(30))
            XCTAssertEqual(refinalized?.count, saved.metrics.steps)
            recorder.stop(save: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(recorder.savedWorkouts.count, countBeforeStop + 1)
            XCTAssertEqual(sink.finishedCalls.count, 1)
        }
    }

    func testShortFourStepOnsetBoutMatchesBatchAndDoesNotDoubleCountDailyLedger() {
        let peakTimes = [0.1336, 0.7971, 1.6324, 2.5504]
        let totalSamples = 1500
        var mag = [Double](repeating: 1.0, count: totalSamples)
        var gs = [Double](repeating: 2.0, count: totalSamples)
        let gv = [Bool](repeating: true, count: totalSamples)
        for pt in peakTimes {
            let center = Int((pt * 100.0).rounded())
            for k in -24...24 {
                let idx = center + k
                if idx >= 0 && idx < totalSamples {
                    let dt = Double(k) / 100.0
                    mag[idx] += 0.34 * exp(-0.5 * pow(dt / 0.06, 2)) - 0.11 * exp(-0.5 * pow((dt - 0.14) / 0.08, 2))
                    gs[idx] += 110.0 * exp(-0.5 * pow(dt / 0.09, 2))
                }
            }
        }
        let batch = LiveGaitPedometer.estimate(
            magnitude: mag,
            gyroSpeedDPS: gs,
            gyroValid: gv,
            sampleRateHz: 100.0,
            includeTrailingEdge: true
        )
        XCTAssertEqual(batch.steps, 4)

        var accumulator = LiveWorkoutStepAccumulator()
        let startUnix: UInt32 = 1_800_020_000
        let baseDate = Date()
        for s in 0..<15 {
            let ax = Array(mag[(s * 100)..<((s + 1) * 100)])
            let zero = [Double](repeating: 0.0, count: 100)
            let gz = Array(gs[(s * 100)..<((s + 1) * 100)])
            let block = Gen5IMUBuffer(
                version: 21,
                recordIndex: UInt32(s),
                unix: startUnix + UInt32(s),
                rawSubsecond: 15400,
                accelerationG: [ax, zero, zero],
                angularVelocityDPS: [zero, zero, gz]
            )
            _ = accumulator.ingest(block, at: baseDate.addingTimeInterval(Double(s)))
        }
        let finalized = accumulator.finalize(at: baseDate.addingTimeInterval(15.0))
        XCTAssertEqual(finalized.count, 4, "Streaming must match batch 4-step count on early onset bout")
        XCTAssertNotNil(finalized.exactSessionCadenceSPM)
        if let cad = finalized.exactSessionCadenceSPM {
            XCTAssertEqual(cad, batch.cadenceSPM, accuracy: 2.0)
        }

        // Daily historical V18 ledger stays completely independent of live IMU estimates.
        let band = BandLink(restoreIdentifier: nil)
        XCTAssertNil(band.recordedTodayFromLedger)
        XCTAssertEqual(DailyStepLedger.bestRecordedMinimum(archive: 900, ledger: 1234), 1234)
        let isoRecorder = WorkoutRecorder()
        let isoSink = MockWorkoutLiveActivitySink()
        let isoCoordinator = WorkoutLiveActivityCoordinator(band: band, recorder: isoRecorder, sink: isoSink, maxHeartRate: { 190 }, isPreview: { false })
        withExtendedLifetime(isoCoordinator) {
            isoRecorder.start(activity: .walk, trackRoute: false)
            if let walkID = isoRecorder.currentSession?.id {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                band.setWorkoutIMUStreamRequestedForTesting(true)
                for s in 0..<15 {
                    let ax = Array(mag[(s * 100)..<((s + 1) * 100)])
                    let zero = [Double](repeating: 0.0, count: 100)
                    let gz = Array(gs[(s * 100)..<((s + 1) * 100)])
                    _ = band.ingestLiveWorkoutIMU(
                        Gen5IMUBuffer(version: 21, recordIndex: UInt32(s), unix: startUnix + 1000 + UInt32(s), rawSubsecond: 15400, accelerationG: [ax, zero, zero], angularVelocityDPS: [zero, zero, gz]),
                        at: baseDate.addingTimeInterval(Double(s))
                    )
                }
                let fin = band.finalizeWorkoutSteps(for: walkID, save: true, at: baseDate.addingTimeInterval(15.0))
                XCTAssertEqual(fin?.count, 4)
                _ = band.finalizeWorkoutSteps(for: walkID, save: false, at: baseDate.addingTimeInterval(15.0))
                isoRecorder.stop(save: false)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
        }
        XCTAssertNil(band.recordedTodayFromLedger)
        XCTAssertNil(band.capturedTodayFromLedger)
    }

    func testNonGaitWorkoutDoesNotPersistLiveStepsAndDiscardClearsBufferedSteps() {
        let band = BandLink(restoreIdentifier: nil)
        let recorder = WorkoutRecorder()
        let sink = MockWorkoutLiveActivitySink()
        var suppressNotice = false
        let coordinator = WorkoutLiveActivityCoordinator(
            band: band,
            recorder: recorder,
            sink: sink,
            maxHeartRate: { 190 },
            isPreview: { suppressNotice }
        )
        withExtendedLifetime(coordinator) {
            recorder.start(activity: .lift, trackRoute: false)
            guard let liftID = recorder.currentSession?.id else {
                return XCTFail("Expected active lift session")
            }
            defer { recorder.deleteWorkout(id: liftID) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let countBefore = recorder.savedWorkouts.count
            suppressNotice = true
            recorder.stop(save: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(recorder.savedWorkouts.count, countBefore + 1)
            let savedLift = recorder.savedWorkouts.first(where: { $0.id == liftID })
            XCTAssertNil(savedLift?.metrics.steps)
            XCTAssertNil(savedLift?.metrics.cadenceSPM)
            XCTAssertNil(savedLift?.metrics.stepsAreEstimated)

            suppressNotice = false
            recorder.start(activity: .run, trackRoute: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            band.setWorkoutIMUStreamRequestedForTesting(true)
            let baseDate = Date().addingTimeInterval(-15.0)
            for s in 0..<12 {
                _ = band.ingestLiveWorkoutIMU(
                    makeWalkIMUBlock(unix: 1_800_030_000 + UInt32(s), recordIndex: UInt32(s)),
                    at: baseDate.addingTimeInterval(Double(s))
                )
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertGreaterThan(band.liveWorkoutSteps?.count ?? 0, 0)
            recorder.stop(save: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertNil(band.liveWorkoutSteps)
            XCTAssertNil(recorder.liveStepSummary)
        }
    }
}
