import CoreLocation
import XCTest
@testable import Strap

final class WorkoutExperienceTests: XCTestCase {
    func testCountdownStartsExactlyOnceAndExcludesCountdownTime() throws {
        let directory = temporaryDirectory()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let recorder = makeRecorder(directory, now: { now })
        var countdown = WorkoutCountdown()
        countdown.begin()
        let request = try XCTUnwrap(countdown.id)
        countdown.begin()
        XCTAssertEqual(countdown.id, request)
        XCTAssertEqual(countdown.number, 3)

        for number in [2, 1] {
            now += 1
            XCTAssertFalse(countdown.advance(request))
            XCTAssertEqual(countdown.number, number)
            XCTAssertNil(recorder.currentSession)
        }
        now += 1
        if countdown.advance(request) { recorder.start(activity: .run, trackRoute: false) }
        let session = try XCTUnwrap(recorder.currentSession)
        XCTAssertEqual(session.startedAt, now)
        XCTAssertEqual(recorder.elapsedSeconds, 0)
        XCTAssertNil(countdown.number)
        XCTAssertFalse(countdown.advance(request))
        recorder.start(activity: .walk, trackRoute: false)
        XCTAssertEqual(recorder.currentSession?.id, session.id)
        now += 8
        recorder.tick()
        XCTAssertEqual(recorder.elapsedSeconds, 8)
    }

    func testCancelledCountdownCannotAdvanceOrStartAnotherRequest() throws {
        var countdown = WorkoutCountdown()
        countdown.begin()
        let cancelled = try XCTUnwrap(countdown.id)
        XCTAssertFalse(countdown.advance(cancelled))
        countdown.cancel()
        XCTAssertNil(countdown.number)
        XCTAssertFalse(countdown.advance(cancelled))
        countdown.begin()
        XCTAssertNotEqual(countdown.id, cancelled)
        XCTAssertFalse(countdown.advance(cancelled))
        XCTAssertEqual(countdown.number, 3)
    }

    @MainActor
    func testAcceptedWorkoutHeartRateStaysDeduplicatedAcrossPauseAndResume() throws {
        let directory = temporaryDirectory()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let recorder = makeRecorder(directory, now: { now })
        let band = BandLink(restoreIdentifier: nil)
        let coordinator = WorkoutLiveActivityCoordinator(band: band, recorder: recorder, isPreview: { true })
        func sample(_ bpm: Int, age: TimeInterval = 0, connected: Bool = true) {
            coordinator.handleLiveHR(bpm: bpm, observedAt: now - age, connected: connected, now: now)
        }

        recorder.start(activity: .lift, trackRoute: false)
        sample(170, age: 1) // Fresh on screen, captured before the workout.
        XCTAssertNil(recorder.liveHeartRateSummary.average)
        now += 10
        sample(179, age: 9) // From this workout, outside the freshness window.
        sample(190, connected: false)
        sample(145)
        sample(200) // Duplicate observation timestamp.
        now += 3
        sample(152)
        recorder.pause()
        XCTAssertEqual(recorder.elapsedSeconds, 13)
        now += 40
        sample(175)
        recorder.tick()
        XCTAssertEqual(recorder.elapsedSeconds, 13)
        recorder.resume()
        sample(168, age: 1) // Buffered across the pause boundary.
        now += 5
        sample(160)
        XCTAssertEqual(recorder.recentHeartRate.map(\.bpm), [145, 152, 160])
        XCTAssertEqual(recorder.liveHeartRateSummary.average, 152)
        XCTAssertEqual(recorder.liveHeartRateSummary.maximum, 160)
        recorder.stop()
        let metrics = try XCTUnwrap(recorder.currentSession?.metrics)
        XCTAssertEqual(metrics.elapsedSeconds, 18)
        XCTAssertEqual(metrics.averageHeartRate, 152)
        XCTAssertEqual(metrics.maximumHeartRate, 160)
    }

    func testGPSPermissionStatesDoNotDependOnFixCount() {
        typealias GPS = WorkoutGPSAvailability
        XCTAssertEqual(GPS.resolve(tracking: false, servicesEnabled: false, authorization: .denied), .off)
        XCTAssertEqual(GPS.resolve(tracking: true, servicesEnabled: false, authorization: .authorizedWhenInUse), .servicesDisabled)
        XCTAssertEqual(GPS.resolve(tracking: true, servicesEnabled: true, authorization: .notDetermined), .waitingForPermission)
        XCTAssertEqual(GPS.resolve(tracking: true, servicesEnabled: true, authorization: .restricted), .denied)
        XCTAssertEqual(GPS.resolve(tracking: true, servicesEnabled: true, authorization: .denied), .denied)
        XCTAssertEqual(GPS.resolve(tracking: true, servicesEnabled: true, authorization: .authorizedWhenInUse), .available)
        XCTAssertEqual(GPS.resolve(tracking: true, servicesEnabled: true, authorization: .authorizedAlways), .available)
    }

    func testSaveFailureAllowsResumeAndRetryWithoutDoubleSave() throws {
        let directory = temporaryDirectory()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let recorder = makeRecorder(directory, now: { now })
        // A file where the archive directory belongs causes a real write failure.
        let archiveDirectory = directory.appendingPathComponent("Strap")
        try Data().write(to: archiveDirectory)
        var finalized = 0
        recorder.liveStepSessionFinalizer = { _, _, _ in
            finalized += 1
            return nil
        }
        recorder.start(activity: .walk, trackRoute: false)
        let id = recorder.currentSession?.id
        now += 15
        recorder.addHeartRateSample(140, observedAt: now)
        recorder.pause()
        recorder.stop()
        XCTAssertTrue(recorder.saveFailed)
        XCTAssertEqual(recorder.phase, .paused)
        XCTAssertEqual(recorder.currentSession?.id, id)
        XCTAssertEqual(recorder.elapsedSeconds, 15)
        XCTAssertEqual(recorder.liveHeartRateSummary.average, 140)
        XCTAssertEqual(finalized, 0)
        XCTAssertTrue(recorder.savedWorkouts.isEmpty)

        try FileManager.default.removeItem(at: archiveDirectory)
        now += 60
        recorder.resume()
        now += 4
        recorder.addHeartRateSample(160, observedAt: now)
        recorder.pause()
        recorder.stop()
        recorder.stop()
        XCTAssertEqual(recorder.phase, .saved)
        XCTAssertFalse(recorder.saveFailed)
        XCTAssertEqual(finalized, 1)
        XCTAssertEqual(recorder.savedWorkouts.count, 1)
        XCTAssertEqual(recorder.savedWorkouts.first?.id, id)
        XCTAssertEqual(recorder.savedWorkouts.first?.metrics.averageHeartRate, 150)
        XCTAssertEqual(recorder.savedWorkouts.first?.metrics.elapsedSeconds, 19)
        XCTAssertEqual(recorder.savedWorkouts.first?.endedAt, now)
        let pause = try XCTUnwrap(recorder.savedWorkouts.first?.exportPauses?.first)
        XCTAssertEqual(pause.end.timeIntervalSince(pause.start), 60)
    }

    func testStopRetryFreezesFirstIntentAndFinalizesOnlyOnce() throws {
        let directory = temporaryDirectory(), start = Date(timeIntervalSince1970: 1_800_000_000)
        var now = start, finalizers = [Date](), snapshots = 0, exports = [WorkoutSession]()
        let history = WorkoutHistory(defaults: nil, directory: directory)
        let recorder = WorkoutRecorder(history: history, now: { now }, exportRunToHealth: false,
                                      notifyStrava: { session, _ in exports.append(session) })
        let blocked = directory.appendingPathComponent("Strap")
        try Data().write(to: blocked)
        recorder.liveStepSessionSnapshot = { _, at in
            snapshots += 1
            return .init(steps: 23 * snapshots, cadenceSPM: nil, observedAt: at, isEstimated: true)
        }
        recorder.liveStepSessionFinalizer = { _, _, date in finalizers.append(date); return nil }
        recorder.start(activity: .walk, trackRoute: false)
        now += 15
        recorder.stop()
        XCTAssertTrue(recorder.saveFailed)
        XCTAssertTrue(exports.isEmpty)
        XCTAssertTrue(finalizers.isEmpty)
        now += 60
        recorder.resume(automatic: true)
        XCTAssertEqual(recorder.phase, .paused)
        try FileManager.default.removeItem(at: blocked)
        recorder.stop()
        recorder.stop()
        let session = try XCTUnwrap(history.all().first)
        XCTAssertEqual(session.endedAt, start + 15)
        XCTAssertEqual(session.metrics.elapsedSeconds, 15)
        XCTAssertEqual(session.metrics.steps, 23)
        XCTAssertEqual(session.exportPauses, [])
        XCTAssertEqual(snapshots, 1)
        XCTAssertEqual(finalizers, [start + 15])
        XCTAssertEqual(exports, [session])
    }

    func testRelaunchRetriesJournalWithoutExtendingOrRepeatingEffects() throws {
        let directory = temporaryDirectory(), start = Date(timeIntervalSince1970: 1_800_000_000)
        let history = WorkoutHistory(defaults: nil, directory: directory)
        let folder = directory.appendingPathComponent("Strap")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let primary = folder.appendingPathComponent("workouts-v1.json")
        let corrupt = Data("unreadable".utf8)
        try corrupt.write(to: primary)
        var now = start
        let original = makeRecorder(directory, now: { now })
        original.start(activity: .walk, trackRoute: false)
        now += 15
        original.stop()
        let pending = try XCTUnwrap(history.pendingFinish())
        XCTAssertEqual(try Data(contentsOf: primary), corrupt)
        XCTAssertTrue(original.saveFailed)
        now += 60
        var handoffs = [WorkoutSession](), finalizers = [Date]()
        let restored = WorkoutRecorder(history: WorkoutHistory(defaults: nil, directory: directory),
            now: { now }, exportRunToHealth: false, notifyStrava: { saved, _ in handoffs.append(saved) })
        restored.liveStepSessionFinalizer = { _, _, date in finalizers.append(date); return nil }
        XCTAssertEqual(restored.phase, .paused)
        XCTAssertEqual(restored.currentSession?.id, pending.id)
        restored.resume() // active segment internals weren't checkpointed; no invented samples
        XCTAssertEqual(restored.phase, .paused)
        try FileManager.default.removeItem(at: primary)
        restored.stop()
        restored.stop()
        XCTAssertEqual(handoffs, [pending])
        XCTAssertEqual(finalizers, [start + 15])
        XCTAssertEqual(pending.metrics.elapsedSeconds, 15)
        XCTAssertEqual(pending.endedAt, start + 15)
        XCTAssertEqual(history.all(), [pending])
        XCTAssertNil(try history.pendingFinish())

        // Kill window after the primary write, before journal cleanup.
        XCTAssertEqual(history.commitFinish(pending), .alreadyCommitted)
        let relaunched = makeRecorder(directory, now: { now })
        XCTAssertEqual(relaunched.phase, .idle)
        XCTAssertNil(try history.pendingFinish())
        XCTAssertEqual(history.all(), [pending])
    }

    func testDiscardClearsLiveSamplesWithoutWritingHistory() {
        let directory = temporaryDirectory()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recorder = makeRecorder(directory, now: { now })
        recorder.start(activity: .lift, trackRoute: false)
        recorder.addHeartRateSample(140, observedAt: now)
        recorder.pause()
        recorder.discard()
        recorder.stop()
        XCTAssertEqual(recorder.phase, .discarded)
        XCTAssertNil(recorder.currentSession)
        XCTAssertNil(recorder.liveHeartRateSummary.average)
        XCTAssertTrue(recorder.recentHeartRate.isEmpty)
        XCTAssertTrue(recorder.savedWorkouts.isEmpty)
    }

    @MainActor
    func testOnlyAcceptedVendorReadingsHoldPriorityOverStandardHeartRate() {
        let band = BandLink(restoreIdentifier: nil)
        let now = Date()
        func vendor(_ bpm: Int, wearing: Bool?, delay: TimeInterval) {
            band.handleType40Envelope(.init(revision: 2, strapUnix: nil, subsecQ15: nil,
                                           bpm: bpm, rrMS: [], wearing: wearing, locationRaw: nil), now: now + delay)
        }

        vendor(0, wearing: nil, delay: 0)
        XCTAssertFalse(band.hasFreshType40HeartRate(at: now))
        vendor(144, wearing: true, delay: 1)
        XCTAssertTrue(band.hasFreshType40HeartRate(at: now + 2))
        vendor(0, wearing: nil, delay: 8)
        XCTAssertFalse(band.hasFreshType40HeartRate(at: now + 10))
        vendor(148, wearing: true, delay: 11)
        vendor(0, wearing: false, delay: 12)
        XCTAssertFalse(band.hasFreshType40HeartRate(at: now + 12))
        XCTAssertNil(band.liveHeartRate)
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { XCTFail("Could not create isolated workout archive: \(error)") }
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeRecorder(_ directory: URL, now: @escaping () -> Date) -> WorkoutRecorder {
        WorkoutRecorder(history: WorkoutHistory(defaults: nil, directory: directory), now: now, exportRunToHealth: false, notifyStrava: { _, _ in })
    }
}
