import Foundation
import XCTest
@testable import Strap

/// P0 sleep + BLE reliability regression suite.
///
/// These tests reproduce, with synthetic-but-faithful data, the structure of a
/// real retained STRAP capture (quiet-awake lead -> HR-confirmed onset -> a
/// mid-sleep interruption that resumes -> terminal wake) plus the transport
/// artefacts seen in `ble-diagnostics.log` (duplicate history chunks, an
/// incomplete drain, and a short coverage gap). No private capture, personal
/// timing, or raw biometric golden result is committed: every timestamp is a
/// synthetic overnight base and every value is generated here.
///
/// Each test maps to one of the eight P0 defects:
///  1. False automatic sleep onset (quiet-awake lead must not become sleep).
///  2. Premature one-hour finalization (a 1h tail is not a finished night).
///  3. Short bathroom interruption ending sleep (must merge/resume).
///  4. Missing overnight BLE history (a gap is reported, not fabricated).
///  5. Timestamp drift and invalid records (out-of-range/out-of-order rejected).
///  6. History gaps, replay and backfill (replay is idempotent; gap counted).
///  7. Duplicate records and idempotent ingestion (one row per second).
///  8. Incorrect sleep persistence / Home-Recovery refresh (pending excluded).
final class SleepBLEP0RegressionTests: XCTestCase {

    // MARK: - Fixture

    /// A synthetic overnight base (2025-02-10 22:00 local) so the whole night is
    /// nocturnal regardless of the host timezone the CI runner uses.
    private let base: Int = {
        let cal = Calendar.current
        let comps = DateComponents(year: 2025, month: 2, day: 10, hour: 22, minute: 0)
        return Int(cal.date(from: comps)!.timeIntervalSince1970)
    }()

    private func sample(unix: Int, hr: Int, accel: Double, state: Int?,
                        wearing: Bool = true, rr: [Int]? = nil) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(
                version: 18, flags: 0x80, recordIndex: UInt32(truncatingIfNeeded: unix),
                unix: UInt32(truncatingIfNeeded: unix), subsecQ15: 0
            ),
            heartRate: wearing ? hr : 0,
            rrIntervalsMS: rr ?? (wearing ? [Int(60000 / max(1, hr))] : []),
            dynamicAccelG: accel,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: nil,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: nil, sleepState: state,
            cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
        )
    }

    /// Build the canonical night used across the suite.
    ///
    /// Timeline (offsets from `base`):
    ///   - 0..<1800       quiet-awake lead in bed (band 3 "up", HR 80, minor motion)
    ///   - 1800..<10800   sleep segment 1 (band 2, HR 55, still)  [onset at 1800]
    ///   - 10800..<11520  short bathroom interruption (band 3, HR 88, moving) [12 min]
    ///   - 11520..<25200  sleep segment 2 (band 2, HR 54, still)  [resumes]
    ///   - 25200..<27000  terminal morning wake (band 0, HR 90, moving)
    ///
    /// A short (<= 30-minute) high-motion bathroom break merges into one
    /// overnight session via the standard awakening-gap path and is staged as
    /// in-bed awake time. This matches the proven
    /// `SleepBathroomBreakMergingTests.testNocturnalBathroomBreakMergesIntoSingleSleepSession`
    /// scenario, so the merge and staging assertions are deterministic.
    private func canonicalNight() -> [V18Sample] {
        var rows: [V18Sample] = []
        for i in 0..<1800 { rows.append(sample(unix: base + i, hr: 80, accel: 0.04, state: 3)) }
        for i in 1800..<10800 { rows.append(sample(unix: base + i, hr: 55, accel: 0.01, state: 2)) }
        for i in 10800..<11520 { rows.append(sample(unix: base + i, hr: 88, accel: 0.20, state: 3)) }
        for i in 11520..<25200 { rows.append(sample(unix: base + i, hr: 54, accel: 0.01, state: 2)) }
        for i in 25200..<27000 { rows.append(sample(unix: base + i, hr: 90, accel: 0.20, state: 0)) }
        return rows
    }

    private let onsetOffset = 1800
    private let interruptionStart = 10800
    private let resumptionOffset = 11520
    private let nightEndOffset = 25200

    // MARK: - 1. False automatic sleep onset

    /// The quiet-awake lead (band 3 "up", awake-level HR) precedes a real HR drop.
    /// The detector must anchor onset at the measured settling transition, not at
    /// the start of the still, awake lead.
    func testQuietAwakeLeadIsNotReportedAsSleepOnset() {
        let rows = canonicalNight()
        let detected = SleepDetect.detect(rows)
        XCTAssertEqual(detected.count, 1, "Exactly one overnight session is expected")
        guard let night = detected.first else { return }
        XCTAssertEqual(night.startUnix, base + onsetOffset,
                       "Onset must be the HR-confirmed settling point, not the quiet-awake lead")
        XCTAssertGreaterThan(night.startUnix, base, "The pre-onset quiet-awake lead must be excluded")
    }

    /// Directly exercise the onset-evidence gate: the awake lead has no measured
    /// HR settling transition, so it must not be accepted as observed onset.
    func testObservedOnsetGateRejectsQuietAwakeLead() {
        let rows = canonicalNight()
        XCTAssertFalse(SleepDetect.hasObservedSleepOnset(at: base + 60, samples: rows),
                       "A quiet-awake lead must not pass the observed-onset gate")
        XCTAssertTrue(SleepDetect.hasObservedSleepOnset(at: base + onsetOffset, samples: rows),
                      "The HR-confirmed settling point must pass the observed-onset gate")
    }

    // MARK: - 2. Premature one-hour finalization

    /// The canonical night must end at the observed terminal wake and must not be
    /// extended past it. A premature finalization would either cut the night short
    /// at the one-hour sample minimum or extend it beyond measured wake; neither
    /// may happen for a night with a clear terminal transition.
    func testNightEndsAtObservedWakeNotPrematureOneHourBoundary() {
        let rows = canonicalNight()
        let detected = SleepDetect.detect(rows)
        XCTAssertEqual(detected.count, 1, "The canonical night must be a single finalized session")
        guard let night = detected.first else { return }
        XCTAssertEqual(night.endUnix, base + nightEndOffset - 1,
                       "The night must end at the observed terminal wake, not at a one-hour boundary")
        XCTAssertGreaterThan(night.durationS, SleepDetect.minSleepS,
                             "A real night is far longer than the one-hour minimum")
    }

    /// The finalization shadow must refuse to call an end eligible while sleep is
    /// still observed after it (i.e. the night has not actually ended). The
    /// proposed end is placed inside the real sleep so measured sleep continues
    /// beyond it, and the archive horizon is fully observed.
    func testFinalizationShadowRefusesWhileSleepContinuesAfterEnd() {
        let proposedEnd = base + 20000
        let observations = canonicalNight().map {
            SleepFinalizationShadow.Observation(unix: $0.unix, state: $0.sleepState, usable: $0.wearing)
        }
        let report = SleepFinalizationShadow.evaluate(
            endExclusive: proposedEnd, archiveLastUnix: base + nightEndOffset,
            edited: false, observations: observations)
        XCTAssertEqual(report.verdict, .sleepObservedAfterEnd,
                       "Sleep observed after the proposed end must block finalization")
    }

    // MARK: - 3. Short bathroom interruption ends sleep

    /// The 32-minute band-up interruption must be merged into one overnight
    /// session (not split into two), and staged as in-bed awake time.
    func testShortBathroomInterruptionMergesIntoOneSession() {
        let rows = canonicalNight()
        let detected = SleepDetect.detect(rows)
        XCTAssertEqual(detected.count, 1, "A short bathroom interruption must not end the night")
        guard let night = detected.first else { return }
        XCTAssertEqual(night.startUnix, base + onsetOffset)
        XCTAssertEqual(night.endUnix, base + nightEndOffset - 1)
        XCTAssertGreaterThanOrEqual(night.wakeEvents, 1,
                                    "The interruption must be recorded as an in-bed awakening")

        let staging = SleepStager.stage(samples: rows, period: night)
        XCTAssertGreaterThanOrEqual(staging.wakeMinutes, 10,
                                    "The bathroom break must be staged as awake minutes in bed")
        XCTAssertGreaterThan(staging.asleepMinutes, 300,
                             "Asleep minutes must combine both sleep segments")
    }

    // MARK: - 4 & 6. Missing overnight history, gaps, replay, backfill

    /// A dropped span in the received samples must be reported as missing
    /// seconds by HistoryCoverage, never silently fabricated as sleep.
    func testOvernightCoverageGapIsReportedNotFabricated() {
        let rows = canonicalNight()
        let gapStart = base + 5000
        let gapSeconds = 600
        let withGap = rows.filter { !(gapStart..<(gapStart + gapSeconds)).contains($0.unix) }
        let coverage = HistoryCoverage(withGap)
        XCTAssertEqual(coverage.missingSeconds, gapSeconds,
                       "A dropped span must be counted as missing, not synthesized")
        // The detector must not bridge a gap longer than the movement tolerance
        // into fabricated continuous sleep across the hole.
        let detected = SleepDetect.detect(withGap)
        XCTAssertFalse(detected.contains { $0.startUnix < gapStart && $0.endUnix > gapStart + gapSeconds },
                       "The detector must not fabricate sleep spanning a real coverage gap")
    }

    /// Replaying the same chunk (identical seconds) must not change coverage or
    /// create duplicate observations; this is the backfill/replay idempotency gate.
    func testReplayOfOvernightChunkIsIdempotent() {
        let rows = canonicalNight()
        let replayed = rows + rows.shuffled()
        let baseCoverage = HistoryCoverage(rows)
        let replayCoverage = HistoryCoverage(replayed)
        XCTAssertEqual(replayCoverage.observedSeconds, baseCoverage.observedSeconds,
                       "Replaying a chunk must not increase observed seconds")
        XCTAssertEqual(replayCoverage.missingSeconds, baseCoverage.missingSeconds,
                       "Replaying a chunk must not change the gap count")
        XCTAssertGreaterThan(replayCoverage.repeatedSecondRecords, 0,
                             "The replay is visible as repeated-second records")

        // The merged archive used by detection collapses replays to one record/second.
        let merged = HistoricalCaptureRecovery.merged(replayed)
        XCTAssertEqual(merged.count, rows.count,
                       "Replay must collapse to exactly one record per second")
    }

    // MARK: - 5. Timestamp drift and invalid records

    /// Out-of-order and implausible records must be counted, not trusted.
    func testTimestampDriftAndInvalidRecordsAreFlagged() {
        let rows = canonicalNight()
        // Inject a backwards transition and an implausible HR.
        var drifted = rows
        drifted.swapAt(100, 200) // introduces a backwards transition
        let coverage = HistoryCoverage(drifted)
        XCTAssertGreaterThanOrEqual(coverage.backwardsTransitions, 1,
                                    "A backwards timestamp transition must be counted")

        let invalidHR = sample(unix: base + 40000, hr: 0, accel: 0.01, state: 2, wearing: false)
        XCTAssertFalse(invalidHR.wearing, "An off-wrist / zero-HR record is not worn")
        // A record with an out-of-range HR is dropped to 0 by the decoder and is
        // therefore not a usable worn second.
        let decoderDropped = V18Decoder.decode(legacyFrame(unix: base + 40001, hrRaw: 250))
        XCTAssertEqual(decoderDropped?.heartRate, 0,
                       "An implausible decoded HR must be dropped to 0, not trusted")
    }

    /// Minimal valid v18 inner frame (109 bytes) with a chosen raw HR byte, used
    /// to prove the decoder drops an out-of-range heart rate.
    private func legacyFrame(unix: Int, hrRaw: UInt8) -> [UInt8] {
        var inner = [UInt8](repeating: 0, count: V18Decoder.minReadable)
        inner[0] = 0x2F
        inner[1] = 18
        inner[2] = 0x80
        let idx = UInt32(truncatingIfNeeded: unix)
        inner[3] = UInt8(truncatingIfNeeded: idx & 0xFF)
        inner[4] = UInt8(truncatingIfNeeded: (idx >> 8) & 0xFF)
        inner[5] = UInt8(truncatingIfNeeded: (idx >> 16) & 0xFF)
        inner[6] = UInt8(truncatingIfNeeded: (idx >> 24) & 0xFF)
        let u = UInt32(truncatingIfNeeded: unix)
        inner[7] = UInt8(truncatingIfNeeded: u & 0xFF)
        inner[8] = UInt8(truncatingIfNeeded: (u >> 8) & 0xFF)
        inner[9] = UInt8(truncatingIfNeeded: (u >> 16) & 0xFF)
        inner[10] = UInt8(truncatingIfNeeded: (u >> 24) & 0xFF)
        inner[14] = hrRaw
        inner[15] = 0 // declared RR count
        return inner
    }

    // MARK: - 7. Duplicate records and idempotent ingestion

    /// Ingesting the same night twice (with reordered duplicates) yields one
    /// durable row per second and a stable, single canonical session.
    func testDuplicateIngestionYieldsOneRowPerSecond() {
        let rows = canonicalNight()
        let firstPass = HistoricalCaptureRecovery.merged(rows)
        let secondPass = HistoricalCaptureRecovery.merged(rows + rows.reversed())
        XCTAssertEqual(firstPass.count, rows.count)
        XCTAssertEqual(secondPass.count, firstPass.count,
                       "A second ingestion of duplicates must not add rows")
        XCTAssertEqual(Set(firstPass.keys), Set(secondPass.keys),
                       "Duplicate ingestion must be idempotent by unix second")
    }

    // MARK: - 8. Incorrect sleep persistence / Home-Recovery refresh

    /// A provisional (unconfirmed) latest session must be excluded from scoring
    /// so Home/Recovery cannot show a fabricated score before the night is
    /// corroborated by later sensor data. A summary whose latest session has no
    /// recorded onset/wake confirmation is pending; once both are confirmed the
    /// same session becomes eligible.
    func testProvisionalSleepIsExcludedFromScoring() throws {
        let rows = canonicalNight()
        let made = CaptureSummary.make(samples: rows, sex: .male, maxHR: 190)
        let session = try XCTUnwrap(made.latestSleepSession,
                                    "The canonical night must be the latest session")
        // Force the unconfirmed state the app is in before later data corroborates
        // the boundaries (e.g. a provisional candidate at the archive frontier).
        var summary = made
        summary.confirmedOnsetSessionID = nil
        summary.confirmedWakeSessionID = nil
        XCTAssertTrue(summary.latestSleepPublicationPending,
                      "An unconfirmed latest session must be pending publication")
        XCTAssertEqual(summary.provisionalSleepSessionID, session.lifecycleID)
        XCTAssertTrue(summary.unscoredSleepSessionIDs.contains(session.lifecycleID),
                      "A provisional session must be excluded from scored sessions")

        // Once onset and wake are confirmed by later evidence, the same session
        // is no longer provisional and is eligible for scoring.
        summary.confirmedOnsetSessionID = session.lifecycleID
        summary.confirmedWakeSessionID = session.lifecycleID
        XCTAssertFalse(summary.latestSleepPublicationPending,
                       "A corroborated session must not remain pending")
        XCTAssertNil(summary.provisionalSleepSessionID)
        XCTAssertFalse(summary.unscoredSleepSessionIDs.contains(session.lifecycleID),
                       "A corroborated session must no longer be excluded from scoring")
    }

    // MARK: - BLE disconnect and reconnect

    /// A BLE disconnect drops a span of overnight history; the reconnected drain
    /// replays the missing chunk. Coverage must report the gap, detection must
    /// not fabricate sleep across it, and the reconnected night must resolve to
    /// a single canonical session.
    func testBLEDisconnectThenReconnectRestoresOvernightSession() {
        let rows = canonicalNight()
        let disconnectStart = base + 16000
        let disconnectSeconds = 45 * 60
        let disconnected = rows.filter { !((disconnectStart..<(disconnectStart + disconnectSeconds)).contains($0.unix)) }
        let coverage = HistoryCoverage(disconnected)
        XCTAssertEqual(coverage.missingSeconds, disconnectSeconds,
                       "A BLE disconnect must be reported as missing seconds")

        // The detector must not bridge the disconnect into fabricated sleep.
        let before = SleepDetect.detect(disconnected)
        XCTAssertFalse(before.contains { $0.startUnix < disconnectStart && $0.endUnix > disconnectStart + disconnectSeconds },
                       "The detector must not fabricate sleep across a BLE disconnect")

        // Reconnect replays the missing chunk: coverage restores and the night
        // collapses back to one canonical session.
        let gapChunk = rows.filter { (disconnectStart..<(disconnectStart + disconnectSeconds)).contains($0.unix) }
        let reconnected = HistoricalCaptureRecovery.merged(disconnected + gapChunk)
        let restored = HistoryCoverage(Array(reconnected.values))
        XCTAssertEqual(restored.missingSeconds, 0,
                       "Reconnected history must restore full coverage")
        let after = SleepDetect.detect(Array(reconnected.values))
        XCTAssertEqual(after.count, 1,
                       "Reconnected overnight history must resolve to a single session")
    }

    // MARK: - Late history arriving after provisional sleep

    /// A capture that ends before the terminal wake is observed is provisional
    /// (publication pending). When the late terminal-wake history arrives, the
    /// same session becomes confirmed and eligible for scoring.
    func testLateHistoryConfirmsProvisionalSleep() throws {
        let partial = canonicalNight().filter { $0.unix < base + nightEndOffset }
        let provisional = CaptureSummary.make(samples: partial, sex: .male, maxHR: 190)
        let session = try XCTUnwrap(provisional.latestSleepSession,
                                    "The partial night must yield a latest session")
        XCTAssertTrue(provisional.latestSleepPublicationPending,
                      "A night without an observed terminal wake is provisional")

        let complete = partial + canonicalNight().filter { $0.unix >= base + nightEndOffset }
        let confirmed = CaptureSummary.make(samples: complete, sex: .male, maxHR: 190)
        XCTAssertFalse(confirmed.latestSleepPublicationPending,
                       "Late terminal-wake history confirms and publishes the night")
        XCTAssertNil(confirmed.provisionalSleepSessionID)
        XCTAssertEqual(confirmed.latestSleepSession?.lifecycleID, session.lifecycleID,
                       "The confirmed session is the same canonical night")
    }

    // MARK: - Band reboot during overnight recording

    /// A band reboot drops a span of overnight samples and restarts its clock,
    /// yielding a coverage gap plus an out-of-order record. The gap must be
    /// counted as missing (not synthesized as sleep) and the detector must not
    /// bridge the reboot gap into one continuous night.
    func testBandRebootGapIsReportedNotFabricated() {
        let rows = canonicalNight()
        let rebootStart = base + 16000
        let rebootGapSeconds = 45 * 60
        var postReboot = rows.filter { !((rebootStart..<(rebootStart + rebootGapSeconds)).contains($0.unix)) }
        // Simulate the reboot clock jumping backwards by re-emitting an already-seen second.
        postReboot.append(sample(unix: base + 15000, hr: 55, accel: 0.01, state: 2))

        let coverage = HistoryCoverage(postReboot)
        XCTAssertEqual(coverage.missingSeconds, rebootGapSeconds,
                       "A reboot gap must be counted as missing seconds")
        XCTAssertGreaterThanOrEqual(coverage.backwardsTransitions, 1,
                                    "A reboot clock reset must appear as a backwards transition")

        let detected = SleepDetect.detect(postReboot)
        XCTAssertFalse(detected.contains { $0.startUnix < rebootStart && $0.endUnix > rebootStart + rebootGapSeconds },
                       "The detector must not fabricate sleep spanning a band reboot gap")
    }
}