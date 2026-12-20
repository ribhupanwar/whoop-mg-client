import Foundation
import XCTest
@testable import Strap

/// These tests use synthetic samples and saved-record fixtures. They check
/// honest explanations and provenance, not respiratory measurement accuracy.
final class RespirationAvailabilityRegressionTests: XCTestCase {
    private let start = 1_800_000_000

    private func sample(_ second: Int, modulated: Bool = false) -> V18Sample {
        let rr = modulated ? 1000 + Int(80 * sin(2 * .pi * 15 * Double(second) / 60)) : 1000
        return V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
            recordIndex: UInt32(second), unix: UInt32(start + second), subsecQ15: 0),
            heartRate: 60, rrIntervalsMS: [rr], dynamicAccelG: 0.01)
    }

    private func session() -> SleepSession {
        let end = start + 8 * 3600
        let segment = SleepStageSegment(startUnix: start, endUnix: end, stage: .light)
        let staging = SleepStaging(segments: [segment], deepMinutes: 0, lightMinutes: 480,
            remMinutes: 0, wakeMinutes: 0, epochs: 960, hrCoverage: 1, reason: nil)
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: end, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: false)
    }

    private func day(_ session: SleepSession, reason: String? = nil,
                     rpm: Double? = nil, windows: Int? = 0,
                     rrCoverageSeconds: Int? = nil, offset: Int = 0) throws -> DayMetrics {
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(session.endUnix - 1)))
        let base = DayMetrics(dateKey: key, state: "sleep", restingHR: 55, lnRMSSD: log(45),
            hrvWindowSeconds: 300, sleepHours: 8,
            sleepStartUnix: session.startUnix + offset, sleepEndUnix: session.endUnix - 1 + offset,
            strain: nil, steps: nil, sleepDurationReliable: true,
            respiratoryRate: rpm, restingHRWindowSeconds: 300, respiratoryWindows: windows,
            rrCoverageSeconds: rrCoverageSeconds)
        // JSON injection lets this regression compile on the prior model too:
        // the old decoder silently ignores this missing optional field.
        var json = try object(base)
        json["respiratoryReason"] = reason
        return try JSONDecoder().decode(DayMetrics.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func object(_ day: DayMetrics) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(day)) as? [String: Any])
    }

    private func reason(_ day: DayMetrics) throws -> String? {
        try object(day)["respiratoryReason"] as? String
    }

    func testLongFlatSignalDoesNotClaimItsRecordingWasTooShort() {
        let result = Respiration.estimate((0..<900).map { sample($0) })
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertEqual(result.beats, 900)
        XCTAssertEqual(result.windows, 0)
        XCTAssertFalse(result.reason?.contains("short of") == true)
        XCTAssertTrue(result.reason?.contains("no qualifying respiratory modulation") == true)
    }

    func testGenuinelyShortSignalRetainsTheDurationExplanation() {
        let result = Respiration.estimate((0..<100).map { sample($0) })
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertTrue(result.reason?.contains("100 s, short of 150 s") == true)
    }

    func testAdequateWallClockSpanWithoutAnEligibleWindowIsNotCalledAbsentModulation() {
        // 150 observed seconds at 800 ms per beat meet the 80% coverage gate,
        // but reconstruct only 120 seconds: no spectral window is attempted.
        let rows = (0..<150).map { second in
            V18Sample(header: BandRecordHeader(version: 18, flags: 0x80,
                recordIndex: UInt32(second), unix: UInt32(start + second), subsecQ15: 0),
                heartRate: 75, rrIntervalsMS: [800], dynamicAccelG: 0.01)
        }
        let result = Respiration.estimate(rows)
        XCTAssertNil(result.breathsPerMinute)
        XCTAssertEqual(result.beats, 150)
        XCTAssertEqual(result.windows, 0)
        XCTAssertEqual(result.reason,
            "no usable RSA peak train — no continuous R-R segment met the 150 s analysis window requirements")
    }

    func testMessageChangesPreserveSupportedSyntheticOutput() throws {
        let result = Respiration.estimate((0..<900).map { sample($0, modulated: true) })
        XCTAssertEqual(try XCTUnwrap(result.breathsPerMinute), 15, accuracy: 0.5)
        // Recipe 7 counts actual non-overlapping 120 s spectral windows.
        XCTAssertEqual(result.windows, 7)
        XCTAssertNil(result.reason)
    }

    func testDailyCheckpointPublishesCanonicalRespiratoryGroup() throws {
        let night = session()
        let rows = (0..<900).map { sample($0, modulated: true) }
        let expected = Respiration.estimate(rows)
        XCTAssertNotNil(expected.breathsPerMinute)
        let days = DailyAnalysis.metrics(from: rows, sex: .male, maxHR: 180,
            analyzedSleepSessions: [night])
        let recorded = try XCTUnwrap(DailyAnalysis.recoveryDay(for: night, in: days))
        XCTAssertEqual(recorded.respiratoryRate, expected.breathsPerMinute)
        XCTAssertEqual(recorded.respiratoryWindows, expected.windows)
        XCTAssertEqual(recorded.respiratoryReason, expected.reason)
        XCTAssertEqual(HealthMonitor.make(days: days, session: night)[.respiration].value,
                       expected.breathsPerMinute)
        let restored = try JSONDecoder().decode(DayMetrics.self, from: JSONEncoder().encode(recorded))
        XCTAssertEqual(restored.respiratoryRate, expected.breathsPerMinute)
        XCTAssertEqual(restored.respiratoryWindows, expected.windows)
    }

    func testQualifiedSameNightRespirationReplacesRejectedPartialResult() throws {
        let night = session()
        let rejected = try day(night, reason: "Insufficient RSA consensus", windows: 0)
        let qualified = try day(night, rpm: 18.6, windows: 3)
        let recovered = DailyAnalysis.mergeDay(previous: rejected, fresh: qualified, replacesSleep: false)
        XCTAssertEqual(recovered.respiratoryRate, 18.6)
        XCTAssertEqual(recovered.respiratoryWindows, 3)
        XCTAssertNil(recovered.respiratoryReason)
        let other = try day(night, rpm: 18.6, windows: 3, offset: 60)
        XCTAssertNil(DailyAnalysis.mergeDay(previous: rejected, fresh: other,
                                            replacesSleep: false).respiratoryRate)
        let bad = try day(night, rpm: 18.6, windows: 0)
        XCTAssertNil(DailyAnalysis.mergeDay(previous: rejected, fresh: bad,
                                            replacesSleep: false).respiratoryRate)
    }

    func testPartialSameNightReconciliationPreservesQualifiedRespiration() throws {
        let night = session()
        let saved = try day(night, rpm: 18.6, windows: 12)
        let rejected = try day(night, reason: "Insufficient RSA consensus", windows: 0)
        let partial = DailyAnalysis.mergeDay(previous: saved, fresh: rejected, replacesSleep: true)
        XCTAssertEqual(partial.respiratoryRate, 18.6)
        XCTAssertEqual(partial.respiratoryWindows, 12)
        XCTAssertNil(partial.respiratoryReason)
        XCTAssertEqual(HealthMonitor.make(days: [partial], session: night)[.respiration].value, 18.6)

        let weaker = try day(night, rpm: 17.2, windows: 3)
        let kept = DailyAnalysis.mergeDay(previous: saved, fresh: weaker, replacesSleep: true)
        XCTAssertEqual(kept.respiratoryRate, 18.6)
        var fullWeak = weaker
        fullWeak.rrCoverageSeconds = night.endUnix - night.startUnix
        let authoritative = DailyAnalysis.mergeDay(previous: saved, fresh: fullWeak,
            replacesSleep: true, respiratoryCoverageIsComplete: true)
        XCTAssertEqual(authoritative.respiratoryRate, 17.2)
        var fullRejection = rejected
        fullRejection.rrCoverageSeconds = night.endUnix - night.startUnix
        let completeRejection = DailyAnalysis.mergeDay(previous: saved, fresh: fullRejection,
            replacesSleep: true, respiratoryCoverageIsComplete: true)
        XCTAssertNil(completeRejection.respiratoryRate)
        XCTAssertEqual(completeRejection.respiratoryReason, rejected.respiratoryReason)

        let changed = try day(night, reason: "New bounds lack RR", offset: 60)
        let replaced = DailyAnalysis.mergeDay(previous: saved, fresh: changed, replacesSleep: true)
        XCTAssertNil(replaced.respiratoryRate)
        XCTAssertEqual(replaced.respiratoryReason, changed.respiratoryReason)

        let invalidSaved = try day(night, rpm: 18.6, windows: 0)
        let recovered = DailyAnalysis.mergeDay(previous: invalidSaved, fresh: weaker, replacesSleep: false)
        XCTAssertEqual(recovered.respiratoryRate, 17.2)
        XCTAssertEqual(recovered.respiratoryWindows, 3)
    }

    func testOptionalReasonSurvivesEncodingAndLegacyRecordsDecodeWithoutOne() throws {
        let night = session()
        let legacy = try day(night, windows: nil)
        XCTAssertNil(try reason(legacy))
        let rejected = try day(night, reason: "Insufficient RSA consensus")
        XCTAssertEqual(try reason(rejected), "Insufficient RSA consensus")
        let roundTrip = try JSONDecoder().decode(DayMetrics.self, from: JSONEncoder().encode(rejected))
        XCTAssertEqual(try reason(roundTrip), "Insufficient RSA consensus")
    }

    func testActiveReadingExplainsExactNightFailure() throws {
        let night = session()
        let rejected = try day(night, reason: "Insufficient RSA consensus")
        let monitor = HealthMonitor.make(days: [rejected], session: night)
        XCTAssertNil(monitor[.respiration].value)
        XCTAssertEqual(monitor[.respiration].status, .unavailable)
        XCTAssertEqual(monitor[.respiration].referenceText, "Insufficient RSA consensus")
        let other = try day(night, reason: "Unrelated night", offset: -60)
        let mismatch = HealthMonitor.make(days: [other], session: night)
        XCTAssertNotEqual(mismatch[.respiration].referenceText, "Unrelated night")
    }

    func testInconsistentCachedRateCannotPublishOverItsExactNightRejection() throws {
        let night = session()
        let stale = try day(night, reason: "Insufficient RSA consensus", rpm: 18.6, windows: 3)
        let refused = HealthMonitor.make(days: [stale], session: night)[.respiration]
        XCTAssertNil(refused.value)
        XCTAssertEqual(refused.referenceText, "Insufficient RSA consensus")

        let qualified = try day(night, rpm: 18.6, windows: 3)
        let reconciled = DailyAnalysis.mergeDay(previous: stale, fresh: qualified, replacesSleep: false)
        XCTAssertEqual(HealthMonitor.make(days: [reconciled], session: night)[.respiration].value, 18.6)
    }

    func testDurableMorningRespirationFillsOnlyTheExactNightWhileCanonicalAnalysisRuns() throws {
        var night = session()
        // The fixture starts at 08:00 UTC. Give it a recorded overnight zone
        // so classification is independent of the simulator's local timezone.
        night.timezoneIdentifier = "America/Los_Angeles"
        var summary = CaptureSummary.empty
        summary.sleepSessions = [night]
        summary.confirmedWakeSessionID = night.lifecycleID
        summary.confirmedOnsetSessionID = night.lifecycleID
        XCTAssertEqual(summary.latestSleepSession, night)
        let refused = try day(night, reason: "Insufficient RSA consensus")
        let qualified = try day(night, rpm: 18.6, windows: 3)
        let priorQualified = try day(night, rpm: 16.5, windows: 3)
        let otherWindow = try day(night, rpm: 19.6, windows: 3, offset: 60)

        func rate(_ canonical: DayMetrics, _ morning: DayMetrics?) -> Double? {
            AppStore.healthMonitorSnapshot(days: [canonical], summary: summary, analyzing: true,
                                           immediateRecoveryDay: morning)[.respiration].value
        }
        XCTAssertEqual(rate(refused, qualified), 18.6)
        XCTAssertEqual(rate(priorQualified, qualified), 16.5)
        XCTAssertNil(rate(refused, otherWindow))
        XCTAssertNil(rate(refused, nil))
    }

    func testFailureExplanationWinsOverExistingSevenNightReference() throws {
        let night = session()
        let rejected = try day(night, reason: "Missing eligible RR windows")
        let wake = Date(timeIntervalSince1970: Double(night.endUnix - 1))
        var prior: [DayMetrics] = []
        for index in 1...7 {
            let priorDate = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -index, to: wake))
            var json = try object(day(night, rpm: 15, windows: 3, offset: -index * 86400))
            json["dateKey"] = JournalStore.dayKey(for: priorDate)
            prior.append(try JSONDecoder().decode(DayMetrics.self,
                from: JSONSerialization.data(withJSONObject: json)))
        }
        let reading = HealthMonitor.make(days: prior + [rejected], session: night)[.respiration]
        XCTAssertEqual(reading.baselineDays, 7)
        XCTAssertNotNil(reading.reference)
        XCTAssertEqual(reading.referenceText, "Missing eligible RR windows")
    }

    func testReasonMovesWithTheAtomicRespiratoryGroup() throws {
        let night = session()
        let previous = try day(night, reason: "previous failure")
        let fresh = try day(night, reason: "fresh failure", offset: 60)
        let kept = DailyAnalysis.mergeDay(previous: previous, fresh: fresh, replacesSleep: false)
        XCTAssertEqual(try reason(kept), "previous failure")
        XCTAssertEqual(kept.sleepStartUnix, previous.sleepStartUnix)
        let replaced = DailyAnalysis.mergeDay(previous: previous, fresh: fresh, replacesSleep: true)
        XCTAssertEqual(try reason(replaced), "fresh failure")
        XCTAssertEqual(replaced.sleepStartUnix, fresh.sleepStartUnix)
        let recovered = try day(night, rpm: 15, windows: 3)
        let available = DailyAnalysis.mergeDay(previous: previous, fresh: recovered, replacesSleep: true)
        XCTAssertEqual(available.respiratoryRate, 15)
        XCTAssertNil(try reason(available))
    }

    func testLegacyReasonFillRequiresSameKnownBounds() throws {
        let night = session()
        let legacy = try day(night, windows: nil)
        let fresh = try day(night, reason: "fresh failure")
        XCTAssertEqual(try reason(DailyAnalysis.mergeDay(previous: legacy, fresh: fresh, replacesSleep: false)), "fresh failure")
        let other = try day(night, reason: "other night", offset: 60)
        XCTAssertNil(try reason(DailyAnalysis.mergeDay(previous: legacy, fresh: other, replacesSleep: false)))
        let reasonOnly = try day(night, reason: "recorded failure", windows: nil)
        XCTAssertEqual(try reason(DailyAnalysis.mergeDay(previous: reasonOnly, fresh: fresh, replacesSleep: false)), "recorded failure")
    }

    func testImportedDisplayRateDoesNotInheritLocalFailureReason() throws {
        let night = session()
        let local = try day(night, reason: "local RSA rejected")
        var imported = WhoopImportedDay(dateKey: local.dateKey)
        XCTAssertEqual(try reason(imported.fillingDisplayGaps(in: local)), "local RSA rejected")
        imported.respiratoryRate = 17
        let display = imported.fillingDisplayGaps(in: local)
        XCTAssertEqual(display.respiratoryRate, 17)
        XCTAssertNil(try reason(display))
    }

    func testUnqualifiedRateRejectedUniformlyAcrossTimelinePublicationAndMonitor() throws {
        var night = session()
        night.timezoneIdentifier = "America/Los_Angeles"
        let rejectedWithReason = try day(night, reason: "Too few windows", rpm: 19.2, windows: 2)
        let zeroWindows = try day(night, rpm: 19.2, windows: 0)
        let implausible = try day(night, rpm: 40.0, windows: 4)
        var summary = CaptureSummary.empty
        summary.sleepSessions = [night]
        summary.confirmedWakeSessionID = night.lifecycleID
        summary.confirmedOnsetSessionID = night.lifecycleID
        let wakeDate = Date(timeIntervalSince1970: Double(night.endUnix - 1))
        let wakeCalendar = Calendar(identifier: .gregorian)
        for bad in [rejectedWithReason, zeroWindows, implausible] {
            let latest = LatestNightDisplay(dateKey: bad.dateKey, pending: false,
                recoveryScore: 70, sleepPerformance: 85, day: bad)
            XCTAssertNil(latest.value(.respiration))
            let publication = DailyMetricPublication.make(days: [bad], summary: summary, immediateDay: nil,
                reconciling: false, archiveRevision: 1, recovery: 70, sleepPerformance: 85,
                now: wakeDate, calendar: wakeCalendar)
            XCTAssertNil(publication.byDate[bad.dateKey]?.respiration)
            XCTAssertEqual(publication.byDate[bad.dateKey]?.respirationStatus, .unavailable)
            let timeline = MetricTimeline.make(days: [bad], live: [], manual: [], caloriesByDay: [:],
                ending: wakeDate, count: 1, sleepNeedHours: 8, calendar: wakeCalendar)
            let applied = publication.applying(to: timeline)
            XCTAssertNil(applied.last?.value(.respiration))
            let monitor = AppStore.healthMonitorSnapshot(days: [bad], summary: summary, analyzing: false,
                immediateRecoveryDay: nil, dailyVitals: publication.byDate[bad.dateKey])
            XCTAssertNil(monitor[.respiration].value)
        }
    }

    func testSettledRespirationNotOverwrittenByIncompleteOrEqualWindowSyncWhileProvisionalFillsGaps() throws {
        var night = session()
        night.timezoneIdentifier = "America/Los_Angeles"
        let settled = try day(night, rpm: 18.4, windows: 12)
        let incompleteEqual = try day(night, rpm: 19.2, windows: 12)
        let incompleteFewer = try day(night, rpm: 17.8, windows: 6)
        let stronger = try day(night, rpm: 18.5, windows: 15)

        // Partial syncs with equal or fewer windows must never overwrite a qualified result,
        // even when sleep metadata triggers replacesSleep=true.
        for candidate in [incompleteEqual, incompleteFewer] {
            for replaces in [false, true] {
                let merged = DailyAnalysis.mergeDay(previous: settled, fresh: candidate, replacesSleep: replaces,
                    respiratoryCoverageIsComplete: false)
                XCTAssertEqual(merged.respiratoryRate, 18.4)
                XCTAssertEqual(merged.respiratoryWindows, 12)
            }
        }
        // Authoritative full-night recomputation OR strictly more qualifying windows updates cleanly.
        let upgraded = DailyAnalysis.mergeDay(previous: settled, fresh: stronger, replacesSleep: false,
            respiratoryCoverageIsComplete: false)
        XCTAssertEqual(upgraded.respiratoryRate, 18.5)
        XCTAssertEqual(upgraded.respiratoryWindows, 15)
        var fullEqual = incompleteEqual
        fullEqual.rrCoverageSeconds = night.endUnix - night.startUnix
        let authoritative = DailyAnalysis.mergeDay(previous: settled, fresh: fullEqual, replacesSleep: true,
            respiratoryCoverageIsComplete: true)
        XCTAssertEqual(authoritative.respiratoryRate, 19.2)

        // Provisional immediateRecoveryDay unifies HealthMonitor and DailyMetricPublication when canonical lacks RR,
        // without overriding a canonical night that already has qualified RR.
        var summary = CaptureSummary.empty
        summary.sleepSessions = [night]
        summary.confirmedWakeSessionID = night.lifecycleID
        summary.confirmedOnsetSessionID = night.lifecycleID
        let canonicalPendingRR = try day(night, reason: "recomputing", windows: 0)
        let wakeDate = Date(timeIntervalSince1970: Double(night.endUnix - 1))
        let publication = DailyMetricPublication.make(days: [canonicalPendingRR], summary: summary,
            immediateDay: settled, reconciling: false, archiveRevision: 2, recovery: 75, sleepPerformance: 85,
            now: wakeDate)
        let key = try XCTUnwrap(publication.latestNight?.dateKey)
        XCTAssertEqual(publication.byDate[key]?.respiration, 18.4)
        XCTAssertEqual(publication.latestNight?.value(.respiration), 18.4)
        let monitor = AppStore.healthMonitorSnapshot(days: [canonicalPendingRR], summary: summary, analyzing: false,
            immediateRecoveryDay: settled, dailyVitals: publication.byDate[key])
        XCTAssertEqual(monitor[.respiration].value, 18.4)

        let canonicalSettled = try day(night, rpm: 16.9, windows: 14)
        let settledPub = DailyMetricPublication.make(days: [canonicalSettled], summary: summary,
            immediateDay: settled, reconciling: false, archiveRevision: 3, recovery: 75, sleepPerformance: 85,
            now: wakeDate)
        XCTAssertEqual(settledPub.byDate[key]?.respiration, 16.9)
    }

    func testRowCompleteArchiveWithEightyPercentRRDoesNotOverwriteQualifiedRate() throws {
        let night = session()
        let saved = try day(night, rpm: 15.0, windows: 240, rrCoverageSeconds: 28_800)
        let rejected = try day(night, reason: "No qualifying RR windows",
                               rpm: nil, windows: 0, rrCoverageSeconds: 23_040)
        let qualifiedButPartial = try day(night, rpm: 19.2, windows: 241, rrCoverageSeconds: 23_040)
        let missingEvidence = try day(night, rpm: 19.2, windows: 241)
        for fresh in [rejected, qualifiedButPartial, missingEvidence] {
            for rowComplete in [false, true] {
                for replacesSleep in [false, true] {
                    let merged = DailyAnalysis.mergeDay(previous: saved, fresh: fresh,
                        replacesSleep: replacesSleep, respiratoryCoverageIsComplete: rowComplete)
                    XCTAssertEqual(merged.respiratoryRate, 15.0)
                    XCTAssertEqual(merged.respiratoryWindows, 240)
                    XCTAssertEqual(merged.rrCoverageSeconds, 28_800)
                    XCTAssertNil(merged.respiratoryReason)
                }
            }
        }
        let corrected = try day(night, reason: "Corrected bounds lack usable RR",
                                rpm: nil, windows: 0, rrCoverageSeconds: 23_040, offset: 60)
        let replaced = DailyAnalysis.mergeDay(previous: saved, fresh: corrected,
            replacesSleep: true, respiratoryCoverageIsComplete: true)
        XCTAssertEqual(replaced.sleepStartUnix, corrected.sleepStartUnix)
        XCTAssertNil(replaced.respiratoryRate)
        XCTAssertEqual(replaced.respiratoryWindows, 0)
        XCTAssertEqual(replaced.rrCoverageSeconds, 23_040)
        XCTAssertEqual(replaced.respiratoryReason, corrected.respiratoryReason)
    }

    func testFullRowCoverageWithoutRRCoverageDoesNotOverwriteQualifiedRate() throws {
        let night = session()
        let saved = try day(night, rpm: 15.0, windows: 240, rrCoverageSeconds: 28_800)
        // Fresh result has row-complete archive but explicitly zero valid R-R payload coverage.
        let freshRowCompleteNoRR = try day(night, reason: "No R-R payloads in archive",
                                           rpm: nil, windows: 0, rrCoverageSeconds: 0)
        let merged = DailyAnalysis.mergeDay(previous: saved, fresh: freshRowCompleteNoRR,
            replacesSleep: true, respiratoryCoverageIsComplete: true)
        XCTAssertEqual(merged.respiratoryRate, 15.0)
        XCTAssertEqual(merged.respiratoryWindows, 240)
        XCTAssertEqual(merged.rrCoverageSeconds, 28_800)
        XCTAssertNil(merged.respiratoryReason)
    }

    func testEqualWindowCountsDifferentCoveragePrefersHigherCoverage() throws {
        let night = session()
        let partial = try day(night, rpm: 15.0, windows: 120, rrCoverageSeconds: 14_400)
        let fuller = try day(night, rpm: 16.0, windows: 120, rrCoverageSeconds: 28_800)
        let merged = DailyAnalysis.mergeDay(previous: partial, fresh: fuller,
            replacesSleep: false, respiratoryCoverageIsComplete: false)
        XCTAssertEqual(merged.respiratoryRate, 16.0)
        XCTAssertEqual(merged.respiratoryWindows, 120)
        XCTAssertEqual(merged.rrCoverageSeconds, 28_800)
    }

    func testPartialNightReconciliationPreservesQualifiedPrevious() throws {
        let night = session()
        let saved = try day(night, rpm: 15.0, windows: 240, rrCoverageSeconds: 28_800)
        let partial = try day(night, rpm: 18.0, windows: 120, rrCoverageSeconds: 14_400)
        let merged = DailyAnalysis.mergeDay(previous: saved, fresh: partial,
            replacesSleep: false, respiratoryCoverageIsComplete: false)
        XCTAssertEqual(merged.respiratoryRate, 15.0)
        XCTAssertEqual(merged.respiratoryWindows, 240)
        XCTAssertEqual(merged.rrCoverageSeconds, 28_800)
    }

    func testCompleteNightAuthoritativeReplacesQualifiedWhenFreshAlsoQualified() throws {
        let night = session()
        let saved = try day(night, rpm: 15.0, windows: 240, rrCoverageSeconds: 28_800)
        let fresh = try day(night, rpm: 16.5, windows: 240, rrCoverageSeconds: 28_800)
        let merged = DailyAnalysis.mergeDay(previous: saved, fresh: fresh,
            replacesSleep: true, respiratoryCoverageIsComplete: true)
        XCTAssertEqual(merged.respiratoryRate, 16.5)
        XCTAssertEqual(merged.respiratoryWindows, 240)
    }

    func testRelaunchAndRepeatedHistoricalSyncStabilizesQualifiedRate() throws {
        let night = session()
        var current = try day(night, rpm: 15.0, windows: 240, rrCoverageSeconds: 28_800)
        for _ in 0..<5 {
            let unqualifiedFresh = try day(night, reason: "temporary rejection",
                                           rpm: nil, windows: 0, rrCoverageSeconds: 0)
            current = DailyAnalysis.mergeDay(previous: current, fresh: unqualifiedFresh,
                replacesSleep: false, respiratoryCoverageIsComplete: true)
        }
        XCTAssertEqual(current.respiratoryRate, 15.0)
        XCTAssertEqual(current.respiratoryWindows, 240)
        XCTAssertNil(current.respiratoryReason)
    }

    func testCorrectedSleepBoundariesOwnAllRespiratoryFields() throws {
        let night = session()
        let saved = try day(night, rpm: 15.0, windows: 240, rrCoverageSeconds: 28_800)
        let corrected = try day(night, rpm: 16.0, windows: 240, rrCoverageSeconds: 28_800, offset: 60)
        let merged = DailyAnalysis.mergeDay(previous: saved, fresh: corrected, replacesSleep: true)
        XCTAssertEqual(merged.respiratoryRate, 16.0)
        XCTAssertEqual(merged.respiratoryWindows, 240)
        XCTAssertEqual(merged.sleepStartUnix, corrected.sleepStartUnix)
    }

    func testRRCoverageCompleteMatchesFullNightSeconds() throws {
        let night = session()
        let full = try day(night, rpm: 15.0, windows: 240, rrCoverageSeconds: 28_800)
        XCTAssertTrue(full.rrCoverageComplete)
        let missingLastSecond = try day(night, rpm: 15.0, windows: 240, rrCoverageSeconds: 28_799)
        XCTAssertFalse(missingLastSecond.rrCoverageComplete)
        let partial = try day(night, rpm: 15.0, windows: 240, rrCoverageSeconds: 14_400)
        XCTAssertFalse(partial.rrCoverageComplete)
        let empty = try day(night, rpm: 15.0, windows: 0, rrCoverageSeconds: 0)
        XCTAssertFalse(empty.rrCoverageComplete)
    }

    func testLegacyDayMetricsWithoutRRCoverageDecodesCleanly() throws {
        let night = session()
        let current = try day(night, rpm: 16.2, windows: 10, rrCoverageSeconds: 18_000)
        var json = try object(current)
        json.removeValue(forKey: "rrCoverageSeconds")
        let decoded = try JSONDecoder().decode(DayMetrics.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.rrCoverageSeconds)
        XCTAssertFalse(decoded.rrCoverageComplete)
        XCTAssertEqual(decoded.qualifiedRespiratoryRate, 16.2)
    }
}
