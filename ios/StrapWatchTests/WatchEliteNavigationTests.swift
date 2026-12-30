import XCTest
@testable import StrapWatch

final class WatchEliteNavigationTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_798_000_000)

    private func fix(_ lat: Double, _ lon: Double = 0, at seconds: Double = 0,
                     accuracy: Double = 4, ele: Double? = nil) -> StrapWatch.WatchFix {
        StrapWatch.WatchFix(latitude: lat, longitude: lon, date: start.addingTimeInterval(seconds),
                            accuracy: accuracy, elevationMeters: ele)
    }

    func testGPSReadinessStates() {
        XCTAssertEqual(WatchGPSReadiness.evaluate(fix: nil, now: start), .searching)
        XCTAssertEqual(WatchGPSReadiness.evaluate(fix: fix(0, accuracy: 5), now: start), .locked)
        XCTAssertEqual(WatchGPSReadiness.evaluate(fix: fix(0, accuracy: 18), now: start), .fair)
        XCTAssertEqual(WatchGPSReadiness.evaluate(fix: fix(0, accuracy: 25), now: start), .searching)
        XCTAssertEqual(WatchGPSReadiness.evaluate(fix: fix(0, accuracy: 5), now: start.addingTimeInterval(20)), .stale)
        XCTAssertEqual(WatchGPSReadiness.evaluate(fix: fix(0, at: 10), now: start), .searching)
    }

    func testLiveSensorLabelsRejectMissingStaleFutureAndPreviousSegmentValues() {
        func value(_ bpm: Double?, _ offset: Double?, now: Double = 30) -> Double? {
            WatchSensorFreshness.value(bpm, measuredAt: offset.map { start.addingTimeInterval($0) },
                                       activeSince: start.addingTimeInterval(10),
                                       now: start.addingTimeInterval(now), range: 35...230)
        }
        XCTAssertEqual(value(148, 25), 148)
        XCTAssertNil(value(148, nil))
        XCTAssertNil(value(148, 5))
        XCTAssertNil(value(148, 10, now: 31))
        XCTAssertNil(value(148, 33))
        XCTAssertNil(value(.nan, 25))
        XCTAssertNil(value(0, 25))
    }

    func testWatchBundleContainsAndResolvesLicensedFaces() {
        XCTAssertEqual(WatchTypography.activeFaces, WatchTypography.requiredFaces)
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSMotionUsageDescription") as? String)
    }

    func testPaceSmootherRejectsSpikesAndResetsAcrossGap() {
        var smoother = WatchPaceSmoother(windowSeconds: 18)
        XCTAssertNil(smoother.push(fix(0, at: 0)))
        let pace1 = smoother.push(fix(0.0005, at: 15))
        XCTAssertNotNil(pace1)
        XCTAssertEqual(pace1 ?? 0, 269.8, accuracy: 3)
        let afterSpike = smoother.push(fix(0.01, at: 16))
        XCTAssertEqual(afterSpike ?? 0, pace1 ?? 0, accuracy: 0.1)
        XCTAssertNil(smoother.push(fix(0.0006, at: 40)))
    }

    func testGPXElevationParsingProgressAndGeometricTurnInference() throws {
        let gpx = """
        <gpx xmlns="http://www.topografix.com/GPX/1/1"><trk><trkseg>
        <trkpt lat="0.0000" lon="0.0000"><ele>100.0</ele></trkpt>
        <trkpt lat="0.0009" lon="0.0000"><ele>110.0</ele></trkpt>
        <trkpt lat="0.0009" lon="0.0009"><ele>115.0</ele></trkpt>
        </trkseg></trk></gpx>
        """
        let route = try StrapWatch.WatchRoute(gpx: Data(gpx.utf8))
        XCTAssertTrue(route.hasElevation)
        XCTAssertEqual(route.elevationGainMeters, 15.0, accuracy: 0.1)
        XCTAssertEqual(route.totalDistanceMeters, 200.15, accuracy: 2.0)

        let turns = route.effectiveTurns()
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(turns.first?.direction, .right)

        let progress = route.progress(along: fix(0.00045, 0))
        XCTAssertNotNil(progress)
        XCTAssertEqual(progress?.offRouteMeters ?? 99, 0, accuracy: 1.0)
        XCTAssertEqual(progress?.distanceAlongMeters ?? 0, 50.0, accuracy: 2.0)

        let coach = StrapWatch.WatchCoaching()
        let upcoming = coach.upcomingTurn(on: route, near: fix(0.00045, 0))
        XCTAssertEqual(upcoming?.direction, .right)
        XCTAssertEqual(upcoming?.distanceMeters ?? 0, 50.0, accuracy: 2.0)
    }

    func testBackToStartRetraceAndArrival() {
        let breadcrumbs = [[fix(0, 0, at: 0), fix(0.001, 0, at: 30), fix(0.002, 0, at: 60)]]
        let mid = WatchBackToStart.evaluate(breadcrumbs: breadcrumbs, currentFix: fix(0.002, 0, at: 60))
        XCTAssertNotNil(mid)
        XCTAssertFalse(mid?.arrived ?? true)
        XCTAssertGreaterThan(mid?.distanceToStartMeters ?? 0, 200)
        XCTAssertEqual(mid?.bearingDegrees ?? 0, 180, accuracy: 2)

        let arrived = WatchBackToStart.evaluate(breadcrumbs: breadcrumbs, currentFix: fix(0.0001, 0, at: 120))
        XCTAssertTrue(arrived?.arrived ?? false)
    }

    func testRaceGhostAndTerrainPacingGuards() {
        XCTAssertNil(WatchRaceGhost.evaluate(distanceMeters: 50, elapsedSeconds: 15, targetPaceSecondsPerKm: 300))
        let ahead = WatchRaceGhost.evaluate(distanceMeters: 1_000, elapsedSeconds: 280, targetPaceSecondsPerKm: 300)
        XCTAssertEqual(ahead?.deltaSeconds ?? 0, -20, accuracy: 0.1)
        XCTAssertTrue(ahead?.isAhead ?? false)

        XCTAssertNil(WatchTerrainPacing.gradeAdjustedPace(paceSecondsPerKm: 300, distanceMeters: 100, elevationDeltaMeters: nil))
        XCTAssertNil(WatchTerrainPacing.gradeAdjustedPace(paceSecondsPerKm: 300, distanceMeters: 100, elevationDeltaMeters: 50))
        let gapUphill = WatchTerrainPacing.gradeAdjustedPace(paceSecondsPerKm: 300, distanceMeters: 100, elevationDeltaMeters: 10)
        XCTAssertNotNil(gapUphill)
        XCTAssertLessThan(gapUphill ?? 999, 250)
    }

    func testQualifiedEffortRequiresValidAnchorsAndSamples() {
        var effort = WatchQualifiedEffort()
        effort.record(bpm: 150, at: start, restingHR: 0, maxHR: 190)
        XCTAssertNil(effort.strain)

        effort.record(bpm: 150, at: start, restingHR: 55, maxHR: 190)
        effort.record(bpm: 155, at: start.addingTimeInterval(60), restingHR: 55, maxHR: 190)
        XCTAssertNil(effort.strain)
        effort.record(bpm: 160, at: start.addingTimeInterval(120), restingHR: 55, maxHR: 190)
        XCTAssertNotNil(effort.strain)
        XCTAssertGreaterThan(effort.strain ?? 0, 0)
    }

    func testBatteryPolicyModes() {
        let normal = WatchBatteryPolicy.evaluate(batteryLevel: 0.85, lowPowerMode: false, isLuminanceReduced: false)
        XCTAssertEqual(normal.mode, .normal)
        XCTAssertEqual(normal.uiRefreshSeconds, 1)

        let lowBat = WatchBatteryPolicy.evaluate(batteryLevel: 0.15, lowPowerMode: false, isLuminanceReduced: false)
        XCTAssertEqual(lowBat.mode, .saver)
        XCTAssertEqual(lowBat.uiRefreshSeconds, 5)
        XCTAssertEqual(lowBat.gpsDistanceFilterMeters, 10)

        let aod = WatchBatteryPolicy.evaluate(batteryLevel: 0.85, lowPowerMode: false, isLuminanceReduced: true)
        XCTAssertEqual(aod.mode, .ambient)
        XCTAssertEqual(aod.uiRefreshSeconds, 5)
    }

    func testVoiceCoachTimeSplitFuelIntervalAndFinishCues() {
        var policy = WatchVoiceCoachPolicy()
        policy.splitFrequency = .every5min
        policy.fuelIntervalMinutes = 20
        policy.intervalWorkSeconds = 120
        policy.intervalRestSeconds = 60
        policy.speakFinishPrediction = true

        var state = WatchVoiceCoachState()
        state.reset(policy: policy)

        let cues1 = state.pollCues(elapsed: 120, distanceMeters: 500, targetRaceMeters: 10_000,
                                   projectedFinishSeconds: 3_000, policy: policy)
        XCTAssertEqual(cues1.count, 1)
        XCTAssertEqual(cues1.first?.haptic, .interval)

        let cues2 = state.pollCues(elapsed: 1_200, distanceMeters: 5_000, targetRaceMeters: 10_000,
                                   projectedFinishSeconds: 3_000, policy: policy)
        XCTAssertTrue(cues2.contains { $0.haptic == .split })
        XCTAssertTrue(cues2.contains { $0.haptic == .fuel })
        XCTAssertTrue(cues2.contains { $0.haptic == .finish })
    }

    func testPersonalRecordsAndCardiacDrift() {
        var prs = WatchPersonalRecords()
        let first = prs.update(distanceMeters: 5_000, activeSeconds: 1_500)
        XCTAssertEqual(first, ["1K", "5K"])
        let slower = prs.update(distanceMeters: 5_000, activeSeconds: 1_600)
        XCTAssertTrue(slower.isEmpty)
        let faster10K = prs.update(distanceMeters: 10_000, activeSeconds: 2_800)
        XCTAssertEqual(faster10K, ["1K", "5K", "10K"])

        XCTAssertNil(WatchCardiacDrift.evaluate(hrSamples: [], firstHalfDistance: 500,
                                                secondHalfDistance: 500, totalElapsed: 600))
        let hrs = (0..<8).map { (elapsed: Double($0 * 60 + 60), bpm: 140.0) }
            + (0..<8).map { (elapsed: Double($0 * 60 + 960), bpm: 154.0) }
        let drift = WatchCardiacDrift.evaluate(hrSamples: hrs, firstHalfDistance: 3_000,
                                               secondHalfDistance: 3_000, totalElapsed: 1_800)
        XCTAssertNotNil(drift)
        XCTAssertEqual(drift?.driftPercent ?? 0, 9.09, accuracy: 0.5)
    }

    func testStravaGPXEncoderAndOfflineQueue() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = StrapWatch.WatchRunFiles(root: dir)
        let queue = WatchStravaUploadQueue(files: files)

        var run = StrapWatch.WatchRun(at: start)
        run.segments = [[fix(0, 0, at: 0, ele: 100), fix(0.001, 0, at: 30, ele: 105)]]
        run.finish(at: start.addingTimeInterval(30))

        let gpx = String(data: WatchStravaGPXEncoder.encode(run: run), encoding: .utf8) ?? ""
        XCTAssertTrue(gpx.contains("<trkpt lat=\"0.0\" lon=\"0.0\"><ele>100.0</ele>"))
        XCTAssertTrue(gpx.contains("<type>running</type>"))

        try queue.enqueue(run)
        XCTAssertEqual(queue.pendingRuns().count, 1)
        let state = await queue.flush(credentials: nil)
        XCTAssertEqual(state, .queued(pendingCount: 1))
    }

    func testWatchRunCadenceAndQualifiedStrainSerialization() throws {
        var run = StrapWatch.WatchRun(at: start)
        run.cadenceSpm = 176.5
        run.qualifiedStrain = 14.8
        run.heartRate = 162
        run.calories = 420
        run.healthSaved = true

        let encoded = try JSONEncoder().encode(run)
        let decoded = try JSONDecoder().decode(StrapWatch.WatchRun.self, from: encoded)
        XCTAssertEqual(decoded.cadenceSpm, 176.5)
        XCTAssertEqual(decoded.qualifiedStrain, 14.8)
        XCTAssertEqual(decoded.heartRate, 162)
        XCTAssertEqual(decoded.calories, 420)
        XCTAssertTrue(decoded.healthSaved)
    }

    func testStravaUploadQueueDuplicateSuppressionAndLedgerPersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = StrapWatch.WatchRunFiles(root: dir)
        let queue = WatchStravaUploadQueue(files: files)

        var run = StrapWatch.WatchRun(at: start)
        run.finish(at: start.addingTimeInterval(60))

        try queue.enqueue(run)
        XCTAssertEqual(queue.pendingRuns().count, 1)

        // Simulating marking as uploaded in ledger
        let uploadedLedgerURL = dir.appendingPathComponent("strava_uploaded.json")
        try files.write([run.id.uuidString], to: uploadedLedgerURL)

        // Once uploaded, enqueuing again is a no-op
        try queue.enqueue(run)
        XCTAssertEqual(queue.uploadedIDs(), Set([run.id.uuidString]))
        XCTAssertTrue(queue.pendingRuns().isEmpty)
    }

    func testStravaUnreadableAcceptedLedgerFailsClosed() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = StrapWatch.WatchRunFiles(root: dir)
        let queue = WatchStravaUploadQueue(files: files)
        var run = StrapWatch.WatchRun(at: start)
        run.finish(at: start.addingTimeInterval(60))
        try queue.enqueue(run)
        let ledger = dir.appendingPathComponent("strava_accepted.json")
        try Data("not-json".utf8).write(to: ledger)
        let creds = WatchStravaCredentials(clientId: "test", clientSecret: "",
                                           accessToken: "test", refreshToken: "",
                                           expiresAtUnix: Date().timeIntervalSince1970 + 3600, grantedScope: "activity:write")
        let state = await queue.flush(credentials: creds)
        guard case .failed = state else { return XCTFail("Unreadable ledger must fail closed") }
        XCTAssertEqual(queue.pendingRuns().count, 1)
        XCTAssertTrue(queue.uploadedIDs().isEmpty)
        XCTAssertEqual(try Data(contentsOf: ledger), Data("not-json".utf8))
    }

    func testStravaInvalidAcceptedIDDoesNotMarkUploaded() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = StrapWatch.WatchRunFiles(root: dir)
        let queue = WatchStravaUploadQueue(files: files)
        var run = StrapWatch.WatchRun(at: start)
        run.finish(at: start.addingTimeInterval(60))
        try queue.enqueue(run)
        try files.write([run.id.uuidString: -1], to: dir.appendingPathComponent("strava_accepted.json"))
        let creds = WatchStravaCredentials(clientId: "test", clientSecret: "",
                                           accessToken: "test", refreshToken: "",
                                           expiresAtUnix: Date().timeIntervalSince1970 + 3600, grantedScope: "activity:write")
        let state = await queue.flush(credentials: creds)
        guard case .failed = state else { return XCTFail("Invalid upload ID must fail closed") }
        XCTAssertEqual(queue.pendingRuns().count, 1)
        XCTAssertTrue(queue.uploadedIDs().isEmpty)
    }

    func testStravaIndoorWatchRunCanonicalIdentityAndPhoneReceiptDedup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = StrapWatch.WatchRunFiles(root: dir)
        let queue = WatchStravaUploadQueue(files: files)

        let fitStart = Date(timeIntervalSince1970: 1_700_000_000)
        var indoorRun = StrapWatch.WatchRun(at: fitStart)
        indoorRun.distance = 2500
        indoorRun.meanHeartRate = 151
        indoorRun.heartRateSampleCount = 600
        indoorRun.finish(at: fitStart.addingTimeInterval(900))

        let canonical = WatchStravaGPXEncoder.canonicalWorkout(from: indoorRun)
        XCTAssertTrue(canonical.isIndoor)
        XCTAssertEqual(canonical.canonicalID, StravaCanonicalWorkout.canonicalRunID(for: indoorRun.id))
        let fit = try StravaActivityFileEncoder.encodeFIT(canonical)
        XCTAssertEqual(fit[0], 14)
        XCTAssertEqual(String(data: fit[8..<12], encoding: .ascii), ".FIT")

        try queue.enqueue(indoorRun)
        XCTAssertEqual(queue.pendingRuns().count, 1)

        // Simulate iPhone sending back an upload receipt for this same Watch run ID
        try queue.markExternallyUploaded(
            canonicalID: canonical.canonicalID,
            activityID: 444555,
            source: .phoneGPSRun,
            sport: .indoorRun,
            startedAtUnix: canonical.startedAtUnix,
            endedAtUnix: canonical.endedAtUnix,
            distanceMeters: canonical.distanceMeters,
            legacyRunID: indoorRun.id.uuidString
        )
        let legacyFile = dir.appendingPathComponent("strava_queue", isDirectory: true)
            .appendingPathComponent(indoorRun.id.uuidString + ".json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyFile.path))
        XCTAssertTrue(queue.pendingRuns().isEmpty)
        XCTAssertTrue(queue.uploadedIDs().contains(canonical.canonicalID))
        XCTAssertTrue(queue.uploadedIDs().contains(indoorRun.id.uuidString))
    }
}
