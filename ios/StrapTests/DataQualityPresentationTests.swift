import Foundation
import XCTest
@testable import Strap

final class DataQualityPresentationTests: XCTestCase {
    private let end = 1_796_607_600
    private var now: Date { Date(timeIntervalSince1970: Double(end + 60)) }
    private var india: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return c
    }

    private func night(_ offset: Int = 0, zone: String? = "Asia/Kolkata") -> SleepSession {
        let wake = end + offset
        let start = wake - 28_800
        let staging = SleepStaging(segments: [.init(startUnix: start, endUnix: wake, stage: .light)],
            deepMinutes: 0, lightMinutes: 480, remMinutes: 0, wakeMinutes: 0, epochs: 960, hrCoverage: 1, reason: nil)
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: start,
            startUnix: start, endUnix: wake, staging: staging, heartRate: [], movementBouts: 0,
            isEdited: false, timezoneIdentifier: zone)
    }

    private func day(_ n: SleepSession, hrvSeconds: Int = 401, rhrSeconds: Int? = 402,
                     rrWindows: Int? = 4, rrReason: String? = nil, oxygen: Double? = 96.7,
                     temperatureSeconds: Int? = 8000) -> DayMetrics {
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(n.endUnix - 1)), calendar: india)
        return DayMetrics(dateKey: key, state: "sleep", restingHR: 60, lnRMSSD: log(45),
            hrvWindowSeconds: hrvSeconds, sleepHours: 8, sleepStartUnix: n.startUnix,
            sleepEndUnix: n.endUnix - 1, strain: nil, steps: nil,
            sleepDurationReliable: true, respiratoryRate: 16, restingHRWindowSeconds: rhrSeconds,
            respiratoryWindows: rrWindows, respiratoryReason: rrReason, rrCoverageSeconds: 501,
            skinTemperatureC: 33, skinTemperatureSeconds: temperatureSeconds, skinTemperatureSource: NightTemperature.source,
            oxygenCandidatePct: oxygen, oxygenCandidateRecipe: OxygenHighSignalEvidence.recipe)
    }

    private func captured(_ session: SleepSession? = nil, prior: Bool = true) -> HealthMonitorSnapshot {
        let n = session ?? night()
        let old = prior ? (1...7).map { day(night(-86400 * $0)) } : []
        var snapshot = HealthMonitor.make(days: old + [day(n)], session: n, calendar: india)
        snapshot.observation.publishedAt = now
        return snapshot
    }

    private func quality(_ snapshot: HealthMonitorSnapshot?, sameDay: Bool = true,
                         sameSource: Bool = true, sameGeneration: Bool = true,
                         sameRevisionEpoch: Bool = true,
                         boundaryPending: Bool = false, updating: Bool = false,
                         sourceKnown: Bool = true, zone: String = "Asia/Kolkata",
                         current: Date? = nil) -> DataQualityNightPresentation {
        let input = DataQualityNightPublication.resolve(snapshot: snapshot, sameDay: sameDay,
            sameSourceAndArchive: sameSource, sameSleepGeneration: sameGeneration,
            sameRevisionHydrationGeneration: sameRevisionEpoch,
            boundaryPending: boundaryPending, updating: updating,
            sourceAssociationKnown: sourceKnown, currentZoneIdentifier: zone)
        return DataQualityNightPresentation(input, now: current ?? now,
            locale: Locale(identifier: "en_US_POSIX"), localZone: india.timeZone)
    }

    private func row(_ display: DataQualityNightPresentation, _ vital: HealthVital) throws -> DataQualityMetricRow {
        try XCTUnwrap(display.rows.first { $0.id == vital.rawValue })
    }

    func testFiveVitalEvidenceConfidenceDoesNotDuplicateOrPromoteRangeAndEstimates() throws {
        let snapshot = captured()
        let display = quality(snapshot)
        XCTAssertEqual(display.rows.count, HealthVital.allCases.count)
        XCTAssertEqual(Set(display.rows.map(\.id)), Set(HealthVital.allCases.map(\.rawValue)))
        XCTAssertTrue(display.context.contains("Asia/Kolkata, recorded zone"))
        XCTAssertTrue(display.publication?.contains("Snapshot assembled:") == true)
        for vital in [HealthVital.hrv, .rhr] {
            let reading = try row(display, vital)
            XCTAssertEqual(reading.evidence, .qualified)
            XCTAssertTrue(reading.hasCurrentQualifiedEvidence)
            XCTAssertTrue(reading.freshness.contains("saved night"))
            XCTAssertEqual(reading.comparison, HealthMonitorReadingPresentation(snapshot[vital]).status)
            XCTAssertTrue(reading.accessibilityText.contains("not a clinical"))
            XCTAssertTrue(snapshot[vital].signalEvidence?.exactNightValueLinked == true)
        }
        XCTAssertEqual(try row(display, .hrv).coverage, ["Saved resting HRV window: 401 s"])
        XCTAssertEqual(try row(display, .rhr).coverage, ["Saved resting HR window: 402 s"])
        let respiration = try row(display, .respiration)
        XCTAssertEqual(respiration.evidence, .qualifiedEstimate)
        XCTAssertFalse(respiration.hasCurrentQualifiedEvidence)
        XCTAssertTrue(respiration.coverage.contains("Saved accepted respiratory windows: 4"))
        for vital in [HealthVital.oxygen, .temperature] {
            let estimate = try row(display, vital)
            XCTAssertEqual(estimate.evidence, .unverifiedEstimate)
            XCTAssertFalse(estimate.hasCurrentQualifiedEvidence)
        }
        // No estimate is converted to a measured saturation percentage.
        XCTAssertNil(snapshot[.oxygen].value)
        XCTAssertFalse(try row(display, .oxygen).accessibilityText.contains("96.7"))
        // Availability is not personal baseline status. Qualified HRV can
        // exist before its personal comparison is ready.
        let uncalibrated = try row(quality(captured(prior: false)), .hrv)
        XCTAssertEqual(uncalibrated.evidence, .qualified)
        XCTAssertEqual(uncalibrated.comparison, "Building baseline")
    }

    func testStrictScopeWithholdsPriorDaySourceArchiveAndSleepGenerationEvenWithoutHeldWake() {
        let snapshot = captured()
        let cases = [quality(snapshot, sameDay: false), quality(snapshot, sameSource: false),
                     quality(snapshot, sameGeneration: false, boundaryPending: false),
                     quality(snapshot, boundaryPending: true), quality(snapshot, sourceKnown: false),
                     quality(snapshot, sameRevisionEpoch: false)]
        for invalid in cases {
            XCTAssertNil(invalid.publication)
            XCTAssertEqual(invalid.rows.count, 5)
            for row in invalid.rows {
                XCTAssertFalse(row.hasCurrentQualifiedEvidence)
                XCTAssertNil(row.comparison)
                XCTAssertTrue(row.source.contains("not verified"))
                XCTAssertEqual(row.coverage, ["Signal coverage not available."])
                XCTAssertEqual(row.explanation, invalid.context)
            }
        }
        XCTAssertTrue(cases[2].context.contains("sleep evaluation"))
        XCTAssertTrue(cases[3].context.contains("onset, wake or staging"))
        XCTAssertTrue(cases[4].context.contains("association"))
        XCTAssertTrue(cases[5].context.contains("revision-evidence scope"))
        // A -> B -> A can restore the same preferred device, archive and
        // sleep IDs, but the old publication cannot regain the current epoch.
        XCTAssertEqual(quality(snapshot, sameSource: true, sameGeneration: true,
            sameRevisionEpoch: false).rows.filter(\.hasCurrentQualifiedEvidence).count, 0)
        XCTAssertTrue(quality(nil).rows.allSatisfy { $0.evidence == .unavailable })
        XCTAssertFalse(quality(snapshot, updating: true).rows.contains(where: \.hasCurrentQualifiedEvidence))
        XCTAssertTrue(quality(snapshot, updating: true).rows.allSatisfy { $0.freshness.contains("analysis pending") })
        let current = quality(snapshot)
        XCTAssertEqual(current.rows.filter(\.hasCurrentQualifiedEvidence).count, 2)
    }

    func testRecordedZoneMayTravelButLegacyFallbackMayNotAndPublicationTimeIsSeparate() throws {
        let recorded = captured()
        XCTAssertEqual(quality(recorded, zone: "America/Los_Angeles").rows.filter(\.hasCurrentQualifiedEvidence).count, 2)
        let legacy = captured(night(zone: nil))
        XCTAssertTrue(quality(legacy).context.contains("display-zone fallback"))
        XCTAssertTrue(quality(legacy, zone: "America/Los_Angeles").context.contains("earlier display-zone"))
        XCTAssertFalse(quality(legacy, zone: "America/Los_Angeles").rows.contains(where: \.hasCurrentQualifiedEvidence))

        let invalidTimes: [Date?] = [nil, Date(timeIntervalSince1970: Double(end - 1)),
            now.addingTimeInterval(1), Date(timeIntervalSince1970: .infinity)]
        for invalidTime in invalidTimes {
            var copy = recorded
            copy.observation.publishedAt = invalidTime
            let display = quality(copy)
            XCTAssertNil(display.publication)
            XCTAssertFalse(display.rows.contains(where: \.hasCurrentQualifiedEvidence))
            XCTAssertTrue(try row(display, .hrv).freshness.contains("publication time unverified"))
        }

        var futureWindow = recorded
        futureWindow.observation.night = .selected(startUnix: end, endUnix: end + 61,
            timeZoneIdentifier: "Asia/Kolkata", recordedZone: true)
        let invalid = quality(futureWindow)
        XCTAssertFalse(invalid.rows.contains(where: \.hasCurrentQualifiedEvidence))
        XCTAssertEqual(try row(invalid, .rhr).evidence, .unlinked)
        XCTAssertEqual(try row(invalid, .rhr).coverage, ["Signal coverage not recorded for this reading."])
    }

    func testMissingSignalAndWrongDayOverrideKeepExactReasonAndNoFalseCoverage() throws {
        let n = night()
        let weak = day(n, hrvSeconds: 299, rhrSeconds: 0, rrWindows: 0,
                       rrReason: "Synthetic RR rejection", oxygen: nil, temperatureSeconds: 299)
        var missing = HealthMonitor.make(days: [weak], session: n, calendar: india)
        missing.observation.publishedAt = now
        let display = quality(missing)
        XCTAssertTrue(display.rows.allSatisfy { $0.evidence == .unavailable })
        XCTAssertTrue(try XCTUnwrap(row(display, .hrv).explanation).contains("300-second"))
        XCTAssertEqual(try row(display, .respiration).explanation, "Synthetic RR rejection")
        XCTAssertTrue(try XCTUnwrap(row(display, .temperature).explanation).contains("300-second"))
        XCTAssertNotNil(try row(display, .oxygen).explanation)
        XCTAssertFalse(display.rows.contains(where: \.hasCurrentQualifiedEvidence))

        let wrong = day(night(-86400))
        let override = DailyMetricPresentation(dateKey: wrong.dateKey, sleepSessionID: "other-night",
            archiveRevision: 3, measuredAt: now, day: wrong, pending: false)
        var mismatch = HealthMonitor.make(days: [day(n)], session: n, calendar: india, dailyVitals: override)
        mismatch.observation.publishedAt = now
        for vital in [HealthVital.hrv, .rhr, .respiration] {
            let result = try row(quality(mismatch), vital)
            XCTAssertEqual(result.evidence, .unlinked)
            XCTAssertFalse(result.hasCurrentQualifiedEvidence)
            XCTAssertNil(result.comparison)
            XCTAssertTrue(result.explanation?.contains("not linked") == true)
            XCTAssertEqual(result.coverage, ["Signal coverage not recorded for this reading."])
        }
        var mixed = HealthMonitor.make(days: [day(n)], session: n, calendar: india,
                                       respiratoryCoverageMayBeMixed: true)
        mixed.observation.publishedAt = now
        let respiration = try row(quality(mixed), .respiration)
        XCTAssertEqual(respiration.evidence, .qualifiedEstimate)
        XCTAssertTrue(respiration.coverage.contains(where: { $0.contains("not shown") }))
        XCTAssertFalse(respiration.coverage.contains(where: { $0.contains("501 s") }))
    }

    func testMissingAndDuplicateRowsNeverBorrowAnotherRowEvidence() throws {
        let original = captured()
        var duplicate = original.readings
        duplicate.append(original[.hrv])
        var snapshot = HealthMonitorSnapshot(readings: duplicate)
        snapshot.observation = original.observation
        let result = try row(quality(snapshot), .hrv)
        XCTAssertFalse(result.hasCurrentQualifiedEvidence)
        XCTAssertTrue(result.explanation?.contains("conflicting") == true)
        XCTAssertNil(result.comparison)
        let absent = HealthMonitorSnapshot(readings: original.readings.filter { $0.vital != .hrv },
                                           observation: original.observation)
        XCTAssertTrue(try row(quality(absent), .hrv).explanation?.contains("no reading") == true)
        XCTAssertTrue(try row(quality(absent), .rhr).hasCurrentQualifiedEvidence)
    }

    func testLiveHeartRateNeverConvertsAnOldOrUnverifiedReceiptToCurrent() {
        func evaluate(_ bpm: Int?, _ delta: TimeInterval?, connected: Bool = true,
                      authenticated: Bool = true, linkStart: TimeInterval? = -60,
                      notifications: Int = 1) -> DataQualityMetricRow {
            DataQualityLivePresentation.heartRate(.init(bpm: bpm,
                receivedAt: delta.map { now.addingTimeInterval($0) }, connected: connected,
                authenticatedAssociation: authenticated,
                linkStartedAt: linkStart.map { now.addingTimeInterval($0) },
                notificationCount: notifications), now: now)
        }
        for freshAge in [0.0, -8.0] {
            let fresh = evaluate(60, freshAge)
            XCTAssertEqual(fresh.evidence, .liveReceipt)
            XCTAssertTrue(fresh.freshness.contains("Received"))
            XCTAssertFalse(fresh.hasCurrentQualifiedEvidence)
        }
        let stale = evaluate(60, -8.001)
        XCTAssertEqual(stale.evidence, .unavailable)
        XCTAssertTrue(stale.explanation?.contains("aged out") == true)
        let future = evaluate(60, 0.01)
        XCTAssertEqual(future.evidence, .unavailable)
        XCTAssertFalse(future.freshness.contains("Received"))
        let disconnected = evaluate(60, -1, connected: false)
        XCTAssertEqual(disconnected.evidence, .unavailable)
        XCTAssertTrue(disconnected.explanation?.contains("disconnected") == true)
        XCTAssertFalse(disconnected.freshness.contains("Received"))
        for invalid in [evaluate(nil, 0), evaluate(24, 0), evaluate(231, 0), evaluate(60, nil)] {
            XCTAssertEqual(invalid.evidence, .unavailable)
            XCTAssertFalse(invalid.hasCurrentQualifiedEvidence)
        }
        // A prior-link HR can still be less than eight seconds old after
        // reset/reconnect. Neither fresh transport nor a completed HELLO
        // establishes that a current-link HR notification has arrived.
        let unauthenticated = evaluate(60, -2, authenticated: false, linkStart: -1, notifications: 0)
        XCTAssertEqual(unauthenticated.evidence, .unavailable)
        XCTAssertFalse(unauthenticated.freshness.contains("Received"))
        XCTAssertTrue(unauthenticated.explanation?.contains("authentication") == true)
        let noNotification = evaluate(60, -2, linkStart: -1, notifications: 0)
        XCTAssertEqual(noNotification.evidence, .unavailable)
        XCTAssertTrue(noNotification.explanation?.contains("current connection") == true)
        let predatesLink = evaluate(60, -2, linkStart: -1, notifications: 1)
        XCTAssertEqual(predatesLink.evidence, .unavailable)
        XCTAssertFalse(predatesLink.freshness.contains("Received"))
        XCTAssertTrue(predatesLink.explanation?.contains("predates") == true)
        for invalid in [evaluate(60, -1, linkStart: nil), evaluate(60, -1, linkStart: 1),
                        evaluate(60, -1, linkStart: -.infinity), evaluate(60, -1, notifications: -1)] {
            XCTAssertEqual(invalid.evidence, .unavailable)
            XCTAssertFalse(invalid.freshness.contains("Received"))
        }
        XCTAssertEqual(evaluate(60, -1, linkStart: -1, notifications: 1).evidence, .liveReceipt)
        XCTAssertEqual(evaluate(60, -0.5, linkStart: -1, notifications: 1).evidence, .liveReceipt)
    }

    func testStressUsesActualPublicationAndSeparateCurrentLiveCoverage() {
        let stamp = Int(now.timeIntervalSince1970)
        let legacy = StressResult(index: nil, reason: nil, diagnostics: nil)
        func minute(_ unix: Int, live: Bool = false) -> StressEngineV2.StressMinute {
            .init(unix: unix, index: 0, unclampedScore: 0, method: .hrv,
                  confidence: live ? .low : .high,
                  source: live ? .type40 : .historical, rrBeats: 90, hr: 64,
                  measuredDurationSeconds: live ? 0 : 60, estimated: live, provenance: "synthetic")
        }
        func stress(_ points: [StressEngineV2.StressMinute], live: StressEngineV2.StressMinute? = nil,
                    pending: Bool = false, reason: RRStreamDiagnosticReason? = nil,
                    verified: Int = 0) -> DataQualityMetricRow {
            let display = StressMonitorPresentation(v2: nil, persistedMinutes: points,
                legacy: legacy, legacySeries: [], now: now, provisionalLive: live, metricsPending: pending,
                verifiedLiveCoverageSeconds: verified, streamDiagnosticReason: reason)
            return DataQualityLivePresentation.stress(display, now: now)
        }
        let live = stress([minute(stamp - 120)], live: minute(stamp - 1, live: true), verified: 37)
        XCTAssertEqual(live.evidence, .provisionalEstimate)
        XCTAssertTrue(live.freshness.contains("Provisional live estimate"))
        XCTAssertTrue(live.source.contains("low confidence, motion unverified"))
        XCTAssertTrue(live.coverage.contains("Current verified live R–R coverage: 37 s"))
        XCTAssertFalse(live.hasCurrentQualifiedEvidence)
        let recent = stress([minute(stamp - 60)])
        XCTAssertEqual(recent.evidence, .qualifiedEstimate)
        XCTAssertTrue(recent.freshness.contains("Recent saved estimate"))
        let retained = stress([minute(stamp - 3600)], pending: true)
        XCTAssertEqual(retained.evidence, .retainedEstimate)
        XCTAssertTrue(retained.freshness.contains("not live"))
        XCTAssertTrue(retained.freshness.contains("analysis pending"))
        XCTAssertFalse(retained.coverage.contains(where: { $0.contains(": 0 s") }))
        let blocked = stress([], reason: .charging)
        XCTAssertEqual(blocked.evidence, .unavailable)
        XCTAssertTrue(blocked.explanation?.contains("Charging") == true)
        let none = stress([])
        XCTAssertEqual(none.evidence, .unavailable)
        XCTAssertTrue(none.coverage.contains("Current live R–R coverage not established."))
        let pending = stress([], pending: true)
        XCTAssertEqual(pending.evidence, .pending)
        XCTAssertTrue(pending.explanation?.contains("Metrics pending") == true)
    }
}
