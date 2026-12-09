import Combine
import XCTest
@testable import Strap

/// Native behavioral regression tests for the UI pipeline V3 correction.
/// BandLink-level completion gating has no test seam in this base; see the
/// two archive-writer tests below for what is and is not covered.
final class UIPipelineV3RegressionTests: XCTestCase {
    private var cancellables = Set<AnyCancellable>()
    /// 23:00 UTC, so a session starting here classifies as overnight.
    private let nightStart = 1_799_967_600

    override func tearDown() {
        cancellables.removeAll()
        super.tearDown()
    }

    // MARK: - Fixtures

    /// A fully classified (complete) session built without sensor samples.
    private func session(start: Int, hours: Double, edited: Bool = false) -> SleepSession {
        let end = start + Int(hours * 3600)
        let staging = SleepStaging(
            segments: [SleepStageSegment(startUnix: start, endUnix: end, stage: .light)],
            deepMinutes: 0, lightMinutes: Double(end - start) / 60, remMinutes: 0, wakeMinutes: 0,
            epochs: (end - start) / 30, hrCoverage: 1, reason: nil)
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: staging, heartRate: [], movementBouts: 0,
            isEdited: edited, sourceEndUnix: end, bandSleepConfirmed: true, timezoneIdentifier: "UTC")
    }

    private func incompleteSession(start: Int, hours: Double) -> SleepSession {
        let end = start + Int(hours * 3600)
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: .unavailable, heartRate: [], movementBouts: 0,
            isEdited: false, sourceEndUnix: end, bandSleepConfirmed: true, timezoneIdentifier: "UTC")
    }

    private func day(for session: SleepSession, rhr: Double = 58, hrv: Double = 40) -> DayMetrics {
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(session.endUnix - 1)), calendar: .current)
        return DayMetrics(dateKey: key, state: "sleep", restingHR: rhr, lnRMSSD: log(hrv),
            hrvWindowSeconds: 300, sleepHours: session.timeInBedHours,
            sleepStartUnix: session.startUnix, sleepEndUnix: session.endUnix - 1,
            strain: nil, steps: nil, sleepDurationReliable: true, respiratoryRate: 15,
            restingHRWindowSeconds: 300, respiratoryWindows: 3, skinTemperatureC: 34,
            skinTemperatureSeconds: 600, skinTemperatureSource: NightTemperature.source,
            oxygenCandidatePct: 97,
            oxygenCandidateRecipe: OxygenHighSignalEvidence.recipe)
    }

    private func summary(with session: SleepSession) -> CaptureSummary {
        var result = CaptureSummary.empty
        result.sleepSessions = [session]
        result.confirmedWakeSessionID = session.lifecycleID
        result.confirmedOnsetSessionID = session.lifecycleID
        return result
    }

    private func activity(_ start: Int, _ end: Int, kind: String = "walk", steps: Int = 100,
                          meanHR: Double? = nil) -> ActivitySession {
        ActivitySession(startUnix: start, endUnix: end, kind: kind, steps: steps, meanHR: meanHR,
                        walkTicks: 0, runTicks: 0)
    }

    private func sample(unix: Int) -> V18Sample {
        V18Sample(
            header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix),
                                     unix: UInt32(unix), subsecQ15: 0),
            heartRate: 60, rrIntervalsMS: [], dynamicAccelG: 0.01,
            gravityXG: 0, gravityYG: 0, gravityZG: 1,
            stepCounter: nil, stepCadence: nil, activityClass: 0,
            skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
            sleepStateByte: 2 << 4, sleepState: 2,
            cardiacFlags: nil, hrQualityFlags: nil,
            spo2CandidateRaw: nil, spo2CandidatePct: nil,
            spo2CandidateKind: .absent,
            signalQualityLogVariance: nil, psnrB: nil, psnrA: nil)
    }

    private struct PipelineInputs {
        let days: CurrentValueSubject<[DayMetrics], Never>
        let summary: CurrentValueSubject<CaptureSummary?, Never>
        let analyzing: CurrentValueSubject<Bool, Never>
        let reconciling = CurrentValueSubject<Bool, Never>(false)
        let immediate: CurrentValueSubject<DayMetrics?, Never>
    }

    private final class SnapshotLog { var values: [HealthMonitorSnapshot] = [] }

    private func startPipeline(_ inputs: PipelineInputs) -> SnapshotLog {
        let log = SnapshotLog()
        AppStore.healthMonitorPublisher(
            days: inputs.days.eraseToAnyPublisher(),
            summary: inputs.summary.eraseToAnyPublisher(),
            analyzing: inputs.analyzing.eraseToAnyPublisher(),
            reconciling: inputs.reconciling.eraseToAnyPublisher(),
            immediateRecoveryDay: inputs.immediate.eraseToAnyPublisher())
            .sink { log.values.append($0) }
            .store(in: &cancellables)
        return log
    }

    // MARK: - 1. Stale Health Monitor session rejection

    func testStaleHealthMonitorSessionIsRejectedEvenWhileAnalyzing() {
        let old = session(start: nightStart, hours: 8)
        let revised = session(start: nightStart + 1800, hours: 7)
        let staleDay = day(for: old)
        for analyzing in [false, true] {
            let snapshot = HealthMonitor.make(days: [staleDay], session: revised, analyzing: analyzing)
            XCTAssertEqual(snapshot.availableCount, 0, "analyzing=\(analyzing)")
            XCTAssertNil(snapshot[.rhr].value)
            XCTAssertNil(snapshot[.hrv].value)
            XCTAssertNil(snapshot[.respiration].value)
            XCTAssertNil(snapshot[.oxygen].nightlyOxygenCandidate)
            XCTAssertNil(snapshot[.temperature].nightlyTemperatureCandidate)
        }
        // The exact session keeps its genuine count and is flagged, not hidden.
        let exact = HealthMonitor.make(days: [staleDay], session: old, analyzing: true)
        XCTAssertEqual(exact[.rhr].value, 58)
        XCTAssertEqual(exact.availableCount, 3)
        XCTAssertEqual(exact.freshness, .recalculating)
        XCTAssertEqual(HealthMonitor.make(days: [staleDay], session: old).freshness, .current)
    }

    // MARK: - 2. Newly synchronized morning metrics publication

    func testNewlySynchronizedMorningMetricsPublish() {
        let night = session(start: nightStart, hours: 8)
        let inputs = PipelineInputs(days: .init([]), summary: .init(summary(with: night)),
                                    analyzing: .init(false), immediate: .init(nil))
        let log = startPipeline(inputs)
        XCTAssertEqual(log.values.last?.availableCount, 0)
        inputs.days.send([day(for: night)])
        XCTAssertEqual(log.values.last?[.rhr].value, 58)
        XCTAssertEqual(log.values.last?.availableCount, 3)
        XCTAssertEqual(log.values.last?.freshness, .current)
    }

    // MARK: - 3. Correct shorter sleep replaces incorrect longer cache

    func testCorrectShorterSleepReplacesIncorrectLongerCache() {
        let cachedEightHours = session(start: nightStart, hours: 8)
        let validatedSevenHours = session(start: nightStart, hours: 7)
        XCTAssertTrue(cachedEightHours.isComplete)
        XCTAssertTrue(validatedSevenHours.isComplete)
        let result = SleepSession.retainingUncovered(
            previous: [cachedEightHours], fresh: [validatedSevenHours],
            coverageStart: nightStart - 600, coverageEnd: nightStart + 9 * 3600)
        XCTAssertEqual(result.map(\.endUnix), [validatedSevenHours.endUnix])
    }

    func testIncompleteFreshSessionDoesNotReplaceCompleteCache() {
        let cached = session(start: nightStart, hours: 8)
        let partial = incompleteSession(start: nightStart, hours: 7)
        XCTAssertFalse(partial.isComplete)
        let result = SleepSession.retainingUncovered(
            previous: [cached], fresh: [partial],
            coverageStart: nightStart - 600, coverageEnd: nightStart + 9 * 3600)
        XCTAssertEqual(result.map(\.endUnix), [cached.endUnix])
    }

    // MARK: - 4. Explicit manual sleep correction preservation

    func testManualSleepCorrectionIsPreservedAgainstDetectorCandidate() {
        let manual = session(start: nightStart, hours: 8, edited: true)
        let detector = session(start: nightStart, hours: 7)
        let overrides = [String(nightStart): [nightStart, manual.endUnix]]
        let result = SleepSession.retainingUncovered(
            previous: [manual], fresh: [detector],
            coverageStart: nightStart - 600, coverageEnd: nightStart + 9 * 3600,
            samples: [], overrides: overrides)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.isEdited, true)
        XCTAssertEqual(result.first?.startUnix, manual.startUnix)
        XCTAssertEqual(result.first?.endUnix, manual.endUnix)
    }

    // MARK: - 5 and 6. Archive write failure, retry and no false success

    private func temporaryArchive() throws -> (writer: HistoricalArchiveWriter, blocker: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let writer = HistoricalArchiveWriter(url: dir.appendingPathComponent("archive.json"))
        // A directory where the database file belongs makes the open fail.
        try FileManager.default.createDirectory(at: writer.databaseURL, withIntermediateDirectories: false)
        return (writer, writer.databaseURL)
    }

    func testArchiveWriteFailureIsReportedAndRetryPersistsTheRetainedRecords() throws {
        let (writer, blocker) = try temporaryArchive()
        let record = sample(unix: 1_800_000_000)

        let failed = expectation(description: "write fails")
        var firstResult: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistRecordsReportingProgress([record]) { firstResult = $0; failed.fulfill() }
        wait(for: [failed], timeout: 10)
        guard case .failure = firstResult else { return XCTFail("a failed write must be reported as a failure") }

        try FileManager.default.removeItem(at: blocker)
        let retried = expectation(description: "retry succeeds")
        var retryResult: Result<HistoryDatabase.CommitProgress, Error>?
        writer.persistRecordsReportingProgress([]) { retryResult = $0; retried.fulfill() }
        wait(for: [retried], timeout: 10)
        guard case .success(let progress) = retryResult else { return XCTFail("retry must succeed once storage works") }
        XCTAssertGreaterThan(progress.changed, 0)

        let read = expectation(description: "durable read")
        var stored: [V18Sample] = []
        writer.samples(from: 1_800_000_000, through: 1_800_000_000) { result in
            stored = (try? result.get()) ?? []
            read.fulfill()
        }
        wait(for: [read], timeout: 10)
        XCTAssertEqual(stored.map(\.unix), [1_800_000_000])
    }

    func testFailedArchiveWriteIsNeverReportedAsDurableSuccess() throws {
        let (writer, _) = try temporaryArchive()
        let record = sample(unix: 1_800_000_100)
        let persist = expectation(description: "persist-only path")
        let merge = expectation(description: "merge-and-hydrate path")
        var persistSucceeded = true
        var mergeSucceeded = true
        writer.persistRecordsReportingProgress([record]) { result in
            if case .failure = result { persistSucceeded = false }
            persist.fulfill()
        }
        writer.merge([record]) { result in
            if case .failure = result { mergeSucceeded = false }
            merge.fulfill()
        }
        wait(for: [persist, merge], timeout: 10)
        XCTAssertFalse(persistSucceeded)
        XCTAssertFalse(mergeSucceeded)
    }

    // MARK: - 7. Cross-session metric contamination

    func testSessionBoundMetricsAreNeverCombinedAcrossSleepWindows() {
        let nightA = session(start: nightStart, hours: 8)
        let nightB = session(start: nightStart + 1800, hours: 7)
        var previous = day(for: nightA)
        previous.sleepPerformancePct = 88
        var fresh = day(for: nightB, rhr: 52, hrv: 60)
        fresh.respiratoryRate = 17
        fresh.respiratoryWindows = 5
        fresh.sleepPerformancePct = 71
        fresh.oxygenCandidatePct = 95
        fresh.skinTemperatureC = 35
        fresh.skinTemperatureSeconds = 900

        // Sleep not replaced: every session-bound field stays with night A.
        let kept = DailyAnalysis.mergeDay(previous: previous, fresh: fresh, replacesSleep: false)
        XCTAssertEqual(kept.sleepStartUnix, previous.sleepStartUnix)
        XCTAssertEqual(kept.sleepEndUnix, previous.sleepEndUnix)
        XCTAssertEqual(kept.restingHR, 58)
        XCTAssertEqual(kept.respiratoryRate, 15)
        XCTAssertEqual(kept.respiratoryWindows, 3)
        XCTAssertEqual(kept.sleepPerformancePct, 88)
        XCTAssertEqual(kept.skinTemperatureC, 34)
        XCTAssertEqual(kept.skinTemperatureSeconds, 600)
        XCTAssertEqual(kept.oxygenCandidatePct, 97)

        // Sleep replaced: every session-bound field comes from night B,
        // including a metric that night B could not calculate.
        fresh.respiratoryRate = nil
        fresh.respiratoryWindows = nil
        let replaced = DailyAnalysis.mergeDay(previous: previous, fresh: fresh, replacesSleep: true)
        XCTAssertEqual(replaced.sleepStartUnix, nightB.startUnix)
        XCTAssertEqual(replaced.restingHR, 52)
        XCTAssertNil(replaced.respiratoryRate)
        XCTAssertNil(replaced.respiratoryWindows)
        XCTAssertEqual(replaced.sleepPerformancePct, 71)
        XCTAssertEqual(replaced.skinTemperatureC, 35)
        XCTAssertEqual(replaced.oxygenCandidatePct, 95)
    }

    func testTemperatureBackfillRepairsRecordedMissingAndInsufficientCoverage() {
        let night = session(start: nightStart, hours: 8)
        let fresh = day(for: night)
        for count in [0, 94] {
            var previous = fresh
            previous.skinTemperatureC = nil
            previous.skinTemperatureSeconds = count
            previous.skinTemperatureSource = nil
            let repaired = DailyAnalysis.mergeDay(previous: previous, fresh: fresh, replacesSleep: false)
            XCTAssertEqual(repaired.skinTemperatureC, fresh.skinTemperatureC)
            XCTAssertEqual(repaired.skinTemperatureSeconds, fresh.skinTemperatureSeconds)
            XCTAssertEqual(repaired.skinTemperatureSource, NightTemperature.source)
        }
    }

    func testTemperatureBackfillPrefersMoreEvidenceWithoutLosingValidPartialHistory() {
        let night = session(start: nightStart, hours: 8)
        let previous = day(for: night)
        var fresh = previous
        fresh.skinTemperatureC = 33.5
        fresh.skinTemperatureSeconds = 900
        let repaired = DailyAnalysis.mergeDay(previous: previous, fresh: fresh, replacesSleep: false)
        XCTAssertEqual(repaired.skinTemperatureC, 33.5)
        XCTAssertEqual(repaired.skinTemperatureSeconds, 900)
        XCTAssertEqual(repaired.skinTemperatureSource, NightTemperature.source)

        var partial = fresh
        partial.skinTemperatureC = 35
        partial.skinTemperatureSeconds = 500
        for replacesSleep in [false, true] {
            let kept = DailyAnalysis.mergeDay(previous: repaired, fresh: partial, replacesSleep: replacesSleep)
            XCTAssertEqual(kept.skinTemperatureC, 33.5)
            XCTAssertEqual(kept.skinTemperatureSeconds, 900)
        }
        partial.skinTemperatureC = nil
        partial.skinTemperatureSeconds = 0
        partial.skinTemperatureSource = nil
        let kept = DailyAnalysis.mergeDay(previous: repaired, fresh: partial, replacesSleep: true)
        XCTAssertEqual(kept.skinTemperatureC, 33.5)
        XCTAssertEqual(kept.skinTemperatureSeconds, 900)
        XCTAssertEqual(kept.skinTemperatureSource, NightTemperature.source)

        // A complete authoritative replay is allowed to revise the value or
        // remove it if none of the exact-night samples qualify.
        let cleared = DailyAnalysis.mergeDay(previous: repaired, fresh: partial,
            replacesSleep: true, temperatureCoverageIsComplete: true)
        XCTAssertNil(cleared.skinTemperatureC)
        XCTAssertEqual(cleared.skinTemperatureSeconds, 0)
        XCTAssertNil(cleared.skinTemperatureSource)
        var revised = repaired
        revised.skinTemperatureC = 33.2
        let authoritative = DailyAnalysis.mergeDay(previous: repaired, fresh: revised,
            replacesSleep: false, temperatureCoverageIsComplete: true)
        XCTAssertEqual(authoritative.skinTemperatureC, 33.2)
    }

    func testTemperatureBackfillNeverBorrowsFromAnotherNightOrInvalidSource() {
        let night = session(start: nightStart, hours: 8)
        let previous = day(for: night)
        var fresh = previous
        fresh.skinTemperatureC = 36
        fresh.skinTemperatureSeconds = 2000
        fresh.skinTemperatureSource = "unknown"
        let kept = DailyAnalysis.mergeDay(previous: previous, fresh: fresh, replacesSleep: true)
        XCTAssertEqual(kept.skinTemperatureC, previous.skinTemperatureC)
        XCTAssertEqual(kept.skinTemperatureSource, NightTemperature.source)
        var correction = day(for: session(start: nightStart + 30, hours: 8))
        correction.skinTemperatureC = nil
        correction.skinTemperatureSeconds = 0
        correction.skinTemperatureSource = nil
        let corrected = DailyAnalysis.mergeDay(previous: previous, fresh: correction, replacesSleep: true)
        XCTAssertNil(corrected.skinTemperatureC)
        XCTAssertNil(corrected.skinTemperatureSource)
        XCTAssertEqual(corrected.skinTemperatureSeconds, 0)
    }

    func testOxygenUsesExactCorrectedNightBounds() {
        let night = session(start: nightStart + 1, hours: 8, edited: true)
        func sample(_ unix: Int, _ candidate: Int) -> V18Sample {
            V18Sample(header: BandRecordHeader(version: 18, flags: 128,
                recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
                heartRate: 60, dynamicAccelG: 0.01, spo2CandidateRaw: candidate,
                spo2CandidatePct: candidate, spo2CandidateKind: .pct, psnrA: 35)
        }
        // Two qualifying bursts with unequal lengths, including the exact
        // inclusive endpoints. Median of 92 and 96 is 94, not the sample mean.
        let first = [90, 90, 92, 94, 94].enumerated().map {
            sample(night.startUnix + $0.offset, $0.element)
        }
        let last = (night.endUnix - 9..<night.endUnix).map { sample($0, 96) }
        let inNight = first + last
        let outside = [sample(night.startUnix - 1, 100), sample(night.endUnix, 100)]
        let metrics = DailyAnalysis.metrics(from: outside + inNight, sex: .male,
            maxHR: nil, calendar: .current, analyzedSleepSessions: [night])
        let recorded = DailyAnalysis.recoveryDay(for: night, in: metrics, calendar: .current)
        XCTAssertEqual(recorded?.sleepStartUnix, night.startUnix)
        XCTAssertEqual(recorded?.sleepEndUnix, night.endUnix - 1)
        XCTAssertEqual(recorded?.qualifiedOxygenCandidate, 94)
        XCTAssertEqual(recorded?.oxygenCandidateRecipe, OxygenHighSignalEvidence.recipe)
    }

    func testOxygenPreservesOnlyQualifiedSameNightEvidenceAcrossPartialSync() {
        let night = session(start: nightStart, hours: 8)
        let previous = day(for: night)
        var partial = previous
        partial.oxygenCandidatePct = nil
        partial.oxygenCandidateRecipe = nil
        let kept = DailyAnalysis.mergeDay(previous: previous, fresh: partial, replacesSleep: true)
        XCTAssertEqual(kept.qualifiedOxygenCandidate, 97)
        XCTAssertEqual(DailyAnalysis.mergeDay(previous: kept, fresh: partial, replacesSleep: true), kept)

        let complete = DailyAnalysis.mergeDay(previous: kept, fresh: partial, replacesSleep: true,
                                              oxygenCoverageIsComplete: true)
        XCTAssertNil(complete.oxygenCandidatePct)
        XCTAssertNil(complete.oxygenCandidateRecipe)

        var legacy = previous
        legacy.oxygenCandidateRecipe = nil
        XCTAssertNil(DailyAnalysis.mergeDay(previous: legacy, fresh: partial,
                                            replacesSleep: false).oxygenCandidatePct)
        legacy.oxygenCandidateRecipe = "v18-byte74-low-motion-psnr-a-v1"
        XCTAssertNil(legacy.qualifiedOxygenCandidate)
        XCTAssertNil(DailyAnalysis.mergeDay(previous: legacy, fresh: partial,
                                            replacesSleep: false).oxygenCandidatePct)
        var recomputed = previous
        recomputed.oxygenCandidatePct = 94
        XCTAssertEqual(DailyAnalysis.mergeDay(previous: legacy, fresh: recomputed,
                                              replacesSleep: false).qualifiedOxygenCandidate, 94)
        let correction = day(for: session(start: nightStart + 1, hours: 8))
        var unavailableCorrection = correction
        unavailableCorrection.oxygenCandidatePct = nil
        XCTAssertNil(DailyAnalysis.mergeDay(previous: kept, fresh: unavailableCorrection,
                                            replacesSleep: true).oxygenCandidatePct)
    }

    func testLegacyGapsFillOnlyWhenSleepIdentityMatches() {
        let nightA = session(start: nightStart, hours: 8)
        let nightB = session(start: nightStart + 1800, hours: 7)
        var legacy = day(for: nightA)
        legacy.respiratoryRate = nil
        legacy.respiratoryWindows = nil
        legacy.sleepPerformancePct = nil
        legacy.oxygenCandidatePct = nil
        legacy.skinTemperatureC = nil
        legacy.skinTemperatureSeconds = nil
        legacy.skinTemperatureSource = nil

        var sameNight = day(for: nightA)
        sameNight.sleepPerformancePct = 80
        let filled = DailyAnalysis.mergeDay(previous: legacy, fresh: sameNight, replacesSleep: false)
        XCTAssertEqual(filled.respiratoryRate, 15)
        XCTAssertEqual(filled.respiratoryWindows, 3)
        XCTAssertEqual(filled.sleepPerformancePct, 80)
        XCTAssertEqual(filled.oxygenCandidatePct, 97)
        XCTAssertEqual(filled.skinTemperatureC, 34)
        XCTAssertEqual(filled.skinTemperatureSource, NightTemperature.source)

        var otherNight = day(for: nightB)
        otherNight.sleepPerformancePct = 71
        let notFilled = DailyAnalysis.mergeDay(previous: legacy, fresh: otherNight, replacesSleep: false)
        XCTAssertNil(notFilled.respiratoryRate)
        XCTAssertNil(notFilled.respiratoryWindows)
        XCTAssertNil(notFilled.sleepPerformancePct)
        XCTAssertNil(notFilled.oxygenCandidatePct)
        XCTAssertNil(notFilled.skinTemperatureC)
        XCTAssertNil(notFilled.skinTemperatureSource)
    }

    // MARK: - 8. Genuine duplicate activity removal

    func testGenuineDuplicateActivitiesCollapseToTheHigherQualitySession() {
        let sparse = activity(1000, 1599, steps: 100, meanHR: nil)
        let measured = activity(1010, 1600, steps: 120, meanHR: 110)
        for input in [[sparse, measured], [measured, sparse]] {
            let result = ActivityDeduplication.deduplicate(input)
            XCTAssertEqual(result.count, 1)
            XCTAssertEqual(result.first?.startUnix, 1010)
        }
        // The same start is the same identity, whatever the label.
        let sameStart = ActivityDeduplication.deduplicate([
            activity(2000, 2599, kind: "walk"), activity(2000, 2599, kind: "run", meanHR: 150)])
        XCTAssertEqual(sameStart.count, 1)
    }

    // MARK: - 9. Legitimate consecutive activities

    func testLegitimateConsecutiveAndDifferentKindActivitiesArePreserved() {
        let first = activity(1000, 1599)
        let second = activity(1600, 2199)
        XCTAssertEqual(ActivityDeduplication.deduplicate([first, second]).map(\.startUnix), [1000, 1600])
        // A brief overlap at a boundary is not a duplicate.
        let touching = activity(1590, 2189)
        XCTAssertEqual(ActivityDeduplication.deduplicate([first, touching]).count, 2)
        // Different activity types are kept even when their clock times overlap.
        let run = activity(1200, 1799, kind: "run")
        XCTAssertEqual(ActivityDeduplication.deduplicate([first, run]).count, 2)
    }

    // MARK: - 10. Immediate recovery publisher refresh

    func testImmediateRecoveryDayRefreshesMonitorUntilSavedDayArrives() {
        let night = session(start: nightStart, hours: 8)
        let inputs = PipelineInputs(days: .init([]), summary: .init(summary(with: night)),
                                    analyzing: .init(false), immediate: .init(nil))
        let log = startPipeline(inputs)
        XCTAssertEqual(log.values.last?.availableCount, 0)
        inputs.immediate.send(day(for: night))
        XCTAssertEqual(log.values.last?[.rhr].value, 58)
        inputs.immediate.send(nil)
        XCTAssertEqual(log.values.last?.availableCount, 0)
        // A transient day for a different window is never attributed to this one.
        inputs.immediate.send(day(for: session(start: nightStart + 1800, hours: 7)))
        XCTAssertEqual(log.values.last?.availableCount, 0)
    }

    func testTemperatureBaselineAndCardRefreshAfterHistoricalBackfill() {
        let night = session(start: nightStart, hours: 8)
        let prior = (1...7).reversed().map { offset in
            day(for: session(start: nightStart - offset * 86400, hours: 8))
        }
        var pending = prior
        pending[0].skinTemperatureC = nil
        pending[0].skinTemperatureSeconds = 0
        pending[0].skinTemperatureSource = nil
        var current = day(for: night)
        current.skinTemperatureC = 33.625
        let inputs = PipelineInputs(days: .init(pending + [current]),
                                    summary: .init(summary(with: night)),
                                    analyzing: .init(false), immediate: .init(nil))
        let log = startPipeline(inputs)
        XCTAssertEqual(log.values.last?[.temperature].baselineDays, 6)
        XCTAssertNil(log.values.last?[.temperature].temperatureDeltaDisplayText)
        XCTAssertEqual(log.values.last?[.temperature].nightlyTemperatureCandidate, 33.625)

        pending[0] = DailyAnalysis.mergeDay(previous: pending[0],
            fresh: prior[0], replacesSleep: false)
        inputs.days.send(pending + [current])
        XCTAssertEqual(log.values.last?[.temperature].baselineDays, 7)
        XCTAssertEqual(log.values.last?[.temperature].temperatureDeltaDisplayText, "-0.4")
        XCTAssertTrue(log.values.last?[.temperature].monitorTemperatureOutsideRange ?? false)
        XCTAssertFalse(log.values.last?[.temperature].verifiedWithinRange ?? true)
    }

    // MARK: - 11. Automatic UI refresh after upgrade

    func testUpgradeFlagMarksMonitorUpdatingBeforeHistoryAnalysisStarts() {
        let night = session(start: nightStart, hours: 8)
        let inputs = PipelineInputs(days: .init([day(for: night)]), summary: .init(summary(with: night)),
                                    analyzing: .init(false), immediate: .init(nil))
        let log = startPipeline(inputs)
        XCTAssertEqual(log.values.last?.freshness, .current)
        inputs.reconciling.send(true)
        XCTAssertEqual(log.values.last?.freshness, .recalculating)
        XCTAssertEqual(log.values.last?[.rhr].value, 58)
        inputs.summary.send(summary(with: session(start: nightStart + 1800, hours: 7)))
        XCTAssertEqual(log.values.last?.availableCount, 0)
        XCTAssertEqual(log.values.last?.freshness, .recalculating)
        inputs.reconciling.send(false)
        XCTAssertEqual(log.values.last?.freshness, .current)
    }

    func testMonitorRefreshesAutomaticallyAfterSleepUpgrade() {
        let old = session(start: nightStart, hours: 8)
        let revised = session(start: nightStart + 1800, hours: 7)
        let inputs = PipelineInputs(days: .init([day(for: old)]), summary: .init(summary(with: old)),
                                    analyzing: .init(false), immediate: .init(nil))
        let log = startPipeline(inputs)
        XCTAssertEqual(log.values.last?[.rhr].value, 58)

        // Upgrade starts: same session, values still its own, flagged.
        inputs.analyzing.send(true)
        XCTAssertEqual(log.values.last?[.rhr].value, 58)
        XCTAssertEqual(log.values.last?.freshness, .recalculating)

        // Upgrade publishes the revised session before its day is saved:
        // the superseded night's values must disappear, not be re-attributed.
        inputs.summary.send(summary(with: revised))
        XCTAssertEqual(log.values.last?.availableCount, 0)

        // Upgrade finishes: the revised night's own metrics appear with no
        // user action.
        inputs.days.send([day(for: revised, rhr: 55, hrv: 44)])
        inputs.analyzing.send(false)
        XCTAssertEqual(log.values.last?[.rhr].value, 55)
        XCTAssertEqual(log.values.last?.freshness, .current)
    }
}
