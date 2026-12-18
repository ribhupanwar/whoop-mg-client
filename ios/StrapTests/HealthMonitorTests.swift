import XCTest
@testable import Strap

final class HealthMonitorTests: XCTestCase {
    private let end = 1_800_000_000
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 0)!
        return result
    }
    private var session: SleepSession {
        SleepSession.make(samples: [], period: SleepPeriod(startUnix: end - 3600, endUnix: end - 1,
            quietFraction: 1, meanHR: 60, wakeEvents: 0))
    }
    private func day(_ offset: Int, rhr: Double = 60, hrv: Double = 28, temp: Double = 34) -> DayMetrics {
        let wake = end + offset * 86400
        return DayMetrics(dateKey: JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(wake - 1)), calendar: calendar),
            state: "sleep", restingHR: rhr, lnRMSSD: log(hrv), hrvWindowSeconds: 300,
            sleepHours: 1, sleepStartUnix: wake - 3600, sleepEndUnix: wake - 1, strain: nil, steps: nil,
            sleepDurationReliable: true, respiratoryRate: 16, restingHRWindowSeconds: 300,
            respiratoryWindows: 1, skinTemperatureC: temp, skinTemperatureSeconds: 600,
            skinTemperatureSource: NightTemperature.source, oxygenCandidatePct: 97,
            oxygenCandidateRecipe: OxygenHighSignalEvidence.recipe)
    }
    func testNoGreenChecksWithoutPriorBaseline() {
        let report = HealthMonitor.make(days: [day(0)], session: session, calendar: calendar)
        XCTAssertEqual(report[.rhr].value, 60)
        XCTAssertEqual(report[.rhr].status, .calibrating)
        XCTAssertEqual(report.withinCount, 0)
        XCTAssertEqual(report[.oxygen].status, .candidate)
        XCTAssertNil(report[.temperature].value)
        XCTAssertEqual(report[.temperature].nightlyTemperatureCandidate, 34)
        XCTAssertFalse(report[.temperature].verifiedWithinRange)
    }
    func testOnlyEarlierDistinctQualifiedNightsCountTowardRange() throws {
        let prior = (-7 ... -1).map { day($0) }
        let report = HealthMonitor.make(days: prior + [day(0), day(1, rhr: 200)], session: session, calendar: calendar)
        XCTAssertEqual(report[.rhr].baselineDays, 7)
        XCTAssertEqual(report[.rhr].status, .withinRange)
        XCTAssertEqual(try XCTUnwrap(report[.hrv].value), 28, accuracy: 1e-8)
        XCTAssertEqual(report[.hrv].status, .withinRange)
        XCTAssertEqual(report[.respiration].status, .withinRange)
        XCTAssertFalse(report[.oxygen].verifiedWithinRange)
        XCTAssertFalse(report[.temperature].verifiedWithinRange)
        let duplicates = HealthMonitor.make(days: Array(repeating: day(-1), count: 7) + [day(0)], session: session, calendar: calendar)
        XCTAssertEqual(duplicates[.rhr].baselineDays, 1)
        XCTAssertEqual(duplicates.withinCount, 0)
    }
    func testDuplicatePriorNightUsesLatestCompletedIntervalRegardlessOfInputOrder() {
        let prior = (-7 ... -1).map { day($0) }
        let original = day(-1, rhr: 85)
        // A later saved revision for the same calendar day. DayMetrics has
        // immutable fields, so create the revision using its initializer.
        let revised = DayMetrics(
            dateKey: original.dateKey, state: original.state,
            restingHR: original.restingHR, lnRMSSD: original.lnRMSSD,
            hrvWindowSeconds: original.hrvWindowSeconds,
            sleepHours: original.sleepHours,
            sleepStartUnix: original.sleepStartUnix,
            sleepEndUnix: original.sleepEndUnix.map { $0 + 60 },
            strain: original.strain, steps: original.steps,
            sleepDurationReliable: original.sleepDurationReliable,
            respiratoryRate: original.respiratoryRate,
            restingHRWindowSeconds: original.restingHRWindowSeconds,
            respiratoryWindows: original.respiratoryWindows,
            skinTemperatureC: original.skinTemperatureC,
            skinTemperatureSeconds: original.skinTemperatureSeconds,
            skinTemperatureSource: original.skinTemperatureSource,
            oxygenCandidatePct: original.oxygenCandidatePct)
        let current = day(0, rhr: 60)
        let first = HealthMonitor.make(days: prior + [revised, current],
                                       session: session, calendar: calendar)
        let second = HealthMonitor.make(days: [revised] + prior + [current],
                                        session: session, calendar: calendar)
        XCTAssertEqual(first[.rhr].baselineDays, 7)
        XCTAssertEqual(first[.rhr].reference, second[.rhr].reference)
        XCTAssertEqual(first[.rhr].reference?.upperBound, 85)
    }
    func testOutOfRangeAndInsufficientQualityAreNotNormal() {
        let prior = (-7 ... -1).map { day($0) }
        let report = HealthMonitor.make(days: prior + [day(0, rhr: 76)], session: session, calendar: calendar)
        XCTAssertEqual(report[.rhr].status, .outsideRange)
        var insufficient = day(0)
        insufficient.restingHRWindowSeconds = 0
        let weakReport = HealthMonitor.make(days: prior + [insufficient], session: session, calendar: calendar)
        XCTAssertNil(weakReport[.rhr].value)
        XCTAssertEqual(weakReport[.rhr].status, .unavailable)
    }
    func testMonitorDirectionDoesNotChangeMeasuredStatusOrRangeCount() {
        let prior = (-7 ... -1).map { day($0, rhr: 63, hrv: 49) }
        let report = HealthMonitor.make(days: prior + [day(0, rhr: 62, hrv: 57)], session: session, calendar: calendar)
        XCTAssertEqual(report[.rhr].status, .outsideRange)
        XCTAssertEqual(report[.hrv].status, .outsideRange)
        XCTAssertEqual(report[.rhr].monitorStatusText, "low < 63")
        XCTAssertEqual(report[.hrv].monitorStatusText, "elevated > 49")
        XCTAssertTrue(report[.rhr].monitorShowsPositiveDirection)
        XCTAssertTrue(report[.hrv].monitorShowsPositiveDirection)
        XCTAssertEqual(report[.respiration].monitorStatusText, "within 16.0 – 16.0")
        let veryLow = HealthMonitor.make(days: prior + [day(0, rhr: 40, hrv: 57)], session: session, calendar: calendar)
        XCTAssertFalse(veryLow[.rhr].monitorShowsPositiveDirection)
        XCTAssertTrue(veryLow[.rhr].monitorShowsWarning)
        XCTAssertFalse(report[.rhr].monitorShowsWarning)
        XCTAssertFalse(report[.hrv].monitorShowsWarning)
        XCTAssertFalse(report[.rhr].verifiedWithinRange)
        XCTAssertFalse(report[.hrv].verifiedWithinRange)
        XCTAssertEqual(report.withinCount, 1)
        XCTAssertEqual(report[.oxygen].monitorStatusText, "Band estimate")
        XCTAssertFalse(report[.oxygen].verifiedWithinRange)
        XCTAssertNil(report[.oxygen].value)
        XCTAssertEqual(report[.temperature].monitorStatusText, "within +0.0 to +0.0")
        XCTAssertTrue(report[.temperature].monitorTemperatureWithinRange)
        XCTAssertFalse(report[.temperature].verifiedWithinRange)
        let reverse = HealthMonitor.make(days: prior + [day(0, rhr: 76, hrv: 23)], session: session, calendar: calendar)
        XCTAssertTrue(reverse[.rhr].monitorShowsWarning)
        XCTAssertTrue(reverse[.hrv].monitorShowsWarning)
        let short = HealthMonitor.make(days: Array(prior.dropFirst()) + [day(0, rhr: 62, hrv: 57)], session: session, calendar: calendar)
        XCTAssertEqual(short[.rhr].monitorStatusText, "BUILDING BASELINE")
        XCTAssertFalse(short[.rhr].isFavourableDirection)
    }
    func testTemperatureDeviationAndEmpiricalRangeUseMatchingRecordedSource() throws {
        let prior = (-7 ... -1).map { day($0, temp: 34) }
        let report = HealthMonitor.make(days: prior + [day(0, temp: 34.6)], session: session, calendar: calendar)
        XCTAssertEqual(try XCTUnwrap(report[.temperature].value), 0.6, accuracy: 1e-8)
        XCTAssertEqual(report[.temperature].reference, 0...0)
        XCTAssertEqual(report[.temperature].status, .candidate)
        var unknownSource = day(-7)
        unknownSource.skinTemperatureSource = "unknown sensor"
        let missing = HealthMonitor.make(days: [unknownSource] + Array(prior.dropFirst()) + [day(0, temp: 34.6)],
                                         session: session, calendar: calendar)
        XCTAssertEqual(missing[.temperature].baselineDays, 6)
        XCTAssertEqual(missing[.temperature].nightlyTemperatureCandidate, 34.6)
        XCTAssertNil(missing[.temperature].value)
    }
    func testSkinTemperatureCardShowsSignedDeviationAndPersonalRange() throws {
        let prior = [33.5, 34.5, 34, 34, 34, 34, 34].enumerated().map {
            day($0.offset - 7, temp: $0.element)
        }
        let within = HealthMonitor.make(days: prior + [day(0, temp: 33.625)],
            session: session, calendar: calendar)[.temperature]
        XCTAssertEqual(within.temperatureDeltaDisplayText, "-0.4")
        XCTAssertEqual(within.monitorStatusText, "within -0.5 to +0.5")
        XCTAssertTrue(within.monitorTemperatureWithinRange)
        XCTAssertFalse(within.monitorTemperatureOutsideRange)
        XCTAssertFalse(within.verifiedWithinRange)
        XCTAssertEqual(within.status, .candidate)

        let high = HealthMonitor.make(days: prior + [day(0, temp: 35)],
            session: session, calendar: calendar)[.temperature]
        XCTAssertEqual(high.temperatureDeltaDisplayText, "+1.0")
        XCTAssertEqual(high.monitorStatusText, "high > +0.5")
        XCTAssertTrue(high.monitorTemperatureOutsideRange)
        XCTAssertFalse(high.monitorTemperatureWithinRange)

        let roundedBoundary = HealthMonitor.make(days: prior + [day(0, temp: 34.51)],
            session: session, calendar: calendar)[.temperature]
        XCTAssertEqual(roundedBoundary.temperatureDeltaDisplayText, "+0.5")
        XCTAssertEqual(roundedBoundary.monitorStatusText, "Above personal range")
        XCTAssertTrue(roundedBoundary.monitorTemperatureOutsideRange)

        let warming = HealthMonitor.make(days: Array(prior.dropFirst()) + [day(0)],
            session: session, calendar: calendar)[.temperature]
        XCTAssertNil(warming.temperatureDeltaDisplayText)
        XCTAssertEqual(warming.nightlyTemperatureCandidate, 34)
        XCTAssertFalse(warming.monitorTemperatureWithinRange)
        XCTAssertFalse(warming.monitorTemperatureOutsideRange)
        var invalid = day(0)
        invalid.skinTemperatureSeconds = 0
        let missing = HealthMonitor.make(days: prior + [invalid],
            session: session, calendar: calendar)[.temperature]
        XCTAssertNil(missing.temperatureDeltaDisplayText)
        XCTAssertNil(missing.nightlyTemperatureCandidate)
        XCTAssertFalse(missing.monitorTemperatureWithinRange)
        XCTAssertFalse(missing.monitorTemperatureOutsideRange)
    }

    func testPreviouslyCommittedVitalsRemainAvailableUntilBoundsChange() {
        let prior = (-7 ... -1).map { day($0) }
        let old = day(0)
        let changed = session.applyingSavedBounds([String(session.sourceStartUnix): [session.startUnix + 30, session.endUnix]])
        XCTAssertEqual(HealthMonitor.make(days: prior + [old], session: changed, calendar: calendar).availableCount, 0)
        let report = HealthMonitor.make(days: prior + [old], session: session, calendar: calendar)
        XCTAssertEqual(report.availableCount, 4) // Unvalidated oxygen is not a measured vital.
        XCTAssertNil(report[.oxygen].value)
        XCTAssertEqual(report[.oxygen].nightlyOxygenCandidate, 97)
        XCTAssertEqual(report[.oxygen].status, .candidate)
        XCTAssertNil(report[.oxygen].reference)
        XCTAssertFalse(report[.oxygen].verifiedWithinRange)
        XCTAssertNil(HealthMonitor.make(days: prior + [old], session: changed, calendar: calendar)[.oxygen].nightlyOxygenCandidate)
    }
    func testUnavailableOrInvalidOxygenCandidateNeverBecomesMeasuredValue() {
        var missing = day(0)
        missing.oxygenCandidatePct = nil
        let unavailable = HealthMonitor.make(days: [missing], session: session, calendar: calendar)
        XCTAssertNil(unavailable[.oxygen].nightlyOxygenCandidate)
        XCTAssertNil(unavailable[.oxygen].value)
        XCTAssertEqual(unavailable[.oxygen].status, .unavailable)

        for invalid in [69.0, 100.1, Double.nan] {
            var rejected = day(0)
            rejected.oxygenCandidatePct = invalid
            let report = HealthMonitor.make(days: [rejected], session: session, calendar: calendar)
            XCTAssertNil(report[.oxygen].nightlyOxygenCandidate)
            XCTAssertNil(report[.oxygen].value)
            XCTAssertEqual(report[.oxygen].status, .unavailable)
            XCTAssertEqual(report.availableCount, unavailable.availableCount)
            XCTAssertEqual(report.withinCount, unavailable.withinCount)
        }
    }

    func testNewlySynchronizedOxygenCandidateRefreshesWithoutChangingMeasuredCounts() {
        var pending = day(0)
        pending.oxygenCandidatePct = nil
        let before = HealthMonitor.make(days: [pending], session: session, calendar: calendar)
        XCTAssertNil(before[.oxygen].nightlyOxygenCandidate)
        XCTAssertEqual(before[.oxygen].status, .unavailable)

        var synchronized = pending
        synchronized.oxygenCandidatePct = 96.4
        let after = HealthMonitor.make(days: [synchronized], session: session, calendar: calendar)
        XCTAssertEqual(after[.oxygen].nightlyOxygenCandidate, 96.4)
        XCTAssertEqual(after[.oxygen].status, .candidate)
        XCTAssertNil(after[.oxygen].value)
        XCTAssertNil(after[.oxygen].reference)
        XCTAssertFalse(after[.oxygen].verifiedWithinRange)
        XCTAssertEqual(after.availableCount, before.availableCount)
        XCTAssertEqual(after.withinCount, before.withinCount)
    }

    func testOxygenCardRoundsDirectlyWithoutChangingSavedEstimate() {
        for (raw, expected) in [(93.3, "93"), (93.49, "93"), (93.5, "94"),
                                (93.8, "94"), (99.8, "100")] {
            var saved = day(0)
            saved.oxygenCandidatePct = raw
            let oxygen = HealthMonitor.make(days: [saved], session: session,
                                           calendar: calendar)[.oxygen]
            XCTAssertEqual(oxygen.roundedOxygenCandidateDisplayText, expected)
            XCTAssertEqual(oxygen.nightlyOxygenCandidate, raw)
            XCTAssertNil(oxygen.value)
            XCTAssertNil(oxygen.monitorValueText)
            XCTAssertEqual(oxygen.status, .candidate)
            XCTAssertFalse(oxygen.verifiedWithinRange)
        }
        for invalid in [69.9, 100.1, Double.nan, Double.infinity] {
            var saved = day(0)
            saved.oxygenCandidatePct = invalid
            XCTAssertNil(HealthMonitor.make(days: [saved], session: session,
                calendar: calendar)[.oxygen].roundedOxygenCandidateDisplayText)
        }
        var missing = day(0)
        missing.oxygenCandidatePct = nil
        XCTAssertNil(HealthMonitor.make(days: [missing], session: session,
            calendar: calendar)[.oxygen].roundedOxygenCandidateDisplayText)
    }

    func testQualifiedOxygenCandidatePresentationRemainsSeparateFromMeasurement() {
        var saved = day(0)
        saved.oxygenCandidatePct = 93.3
        let snapshot = HealthMonitor.make(days: [saved], session: session, calendar: calendar)
        let oxygen = snapshot[.oxygen]
        XCTAssertEqual(oxygen.oxygenCandidateDisplayText, "93.3")
        XCTAssertEqual(oxygen.monitorStatusText, "Band estimate")
        XCTAssertNil(oxygen.monitorValueText)
        XCTAssertNil(oxygen.value)
        XCTAssertNil(oxygen.reference)
        XCTAssertFalse(oxygen.verifiedWithinRange)
        XCTAssertFalse(oxygen.monitorShowsPositiveDirection)
        XCTAssertFalse(oxygen.monitorShowsWarning)

        // A missing candidate, legacy provenance, invalid value or different
        // sleep bounds must never acquire a visible candidate number.
        var missing = saved
        missing.oxygenCandidatePct = nil
        var legacy = saved
        legacy.oxygenCandidateRecipe = nil
        var invalid = saved
        invalid.oxygenCandidatePct = .nan
        for day in [missing, legacy, invalid] {
            XCTAssertNil(HealthMonitor.make(days: [day], session: session,
                calendar: calendar)[.oxygen].oxygenCandidateDisplayText)
        }
        let corrected = session.applyingSavedBounds([
            String(session.sourceStartUnix): [session.startUnix + 30, session.endUnix]
        ])
        XCTAssertNil(HealthMonitor.make(days: [saved], session: corrected,
            calendar: calendar)[.oxygen].oxygenCandidateDisplayText)
        XCTAssertNil(snapshot[.rhr].oxygenCandidateDisplayText)
    }

    func testLegacyOxygenIsRemovedOnRestoreAndRepeatedRefresh() throws {
        var legacy = day(0)
        legacy.oxygenCandidateRecipe = nil
        var restored = try JSONDecoder().decode(DayMetrics.self, from: JSONEncoder().encode(legacy))
        XCTAssertNil(restored.oxygenCandidateRecipe)
        for _ in 0..<2 {
            restored.removeStaleOxygenCandidate()
            let oxygen = HealthMonitor.make(days: [restored], session: session, calendar: calendar)[.oxygen]
            XCTAssertNil(restored.oxygenCandidatePct)
            XCTAssertNil(oxygen.nightlyOxygenCandidate)
            XCTAssertNil(oxygen.value)
        }

    // #525: burst summary tests
    func testNightlyBurstEstimatePersistsAndRemainsSeparateFromMeasuredOxygen() throws {
        var current = day(0)
        let bursts = DayMetrics.OxygenBurstSummary(medianOfWindowMedians: 96.5,
            observedWindows: 4, qualifyingWindows: 3, validSeconds: 30)
        current.oxygenBurstSummary = bursts
        let restored = try JSONDecoder().decode(DayMetrics.self, from: JSONEncoder().encode(current))
        let report = HealthMonitor.make(days: [restored], session: session, calendar: calendar)
        XCTAssertEqual(report[.oxygen].nightlyOxygenBurstSummary?.displayEstimate, 96.5)
        XCTAssertEqual(report[.oxygen].nightlyOxygenCandidate, 97)
        XCTAssertNil(report[.oxygen].value)
        XCTAssertFalse(report[.oxygen].verifiedWithinRange)
    }

    func testBurstSummaryRejectsInsufficientOrInvalidEvidence() {
        XCTAssertNil(DayMetrics.OxygenBurstSummary(medianOfWindowMedians: 96,
            observedWindows: 1, qualifyingWindows: 1, validSeconds: 30).displayEstimate)
        XCTAssertNil(DayMetrics.OxygenBurstSummary(medianOfWindowMedians: 96,
            observedWindows: 2, qualifyingWindows: 2, validSeconds: 9).displayEstimate)
        XCTAssertNil(DayMetrics.OxygenBurstSummary(medianOfWindowMedians: 101,
            observedWindows: 2, qualifyingWindows: 2, validSeconds: 10).displayEstimate)
        XCTAssertNil(DayMetrics.OxygenBurstSummary(medianOfWindowMedians: 96,
            observedWindows: 1, qualifyingWindows: 2, validSeconds: 10).displayEstimate)
    }

    func testExactNightMergeFillsBurstEvidenceWithoutChangingLegacyMean() {
        let old = day(0)
        var fresh = old
        fresh.oxygenBurstSummary = .init(medianOfWindowMedians: 95,
            observedWindows: 2, qualifyingWindows: 2, validSeconds: 10)
        let merged = DailyAnalysis.mergeDay(previous: old, fresh: fresh, replacesSleep: false)
        XCTAssertEqual(merged.oxygenBurstSummary, fresh.oxygenBurstSummary)
        XCTAssertEqual(merged.oxygenCandidatePct, old.oxygenCandidatePct)
        XCTAssertEqual(merged.restingHR, old.restingHR)
        XCTAssertNil(DailyAnalysis.mergeDay(previous: fresh, fresh: day(1),
            replacesSleep: true).oxygenBurstSummary)
    }    }

    func testSavedOxygenCandidateRoundTripsWithoutBecomingMeasuredValue() throws {
        let restored = try JSONDecoder().decode(DayMetrics.self, from: JSONEncoder().encode(day(0)))
        XCTAssertEqual(restored.oxygenCandidatePct, 97)
        let report = HealthMonitor.make(days: [restored], session: session, calendar: calendar)
        XCTAssertEqual(report[.oxygen].nightlyOxygenCandidate, 97)
        XCTAssertEqual(report[.oxygen].status, .candidate)
        XCTAssertNil(report[.oxygen].value)
        XCTAssertFalse(report[.oxygen].verifiedWithinRange)
    }

    func testLegacyDayDecodesWithoutInventingTemperatureBaseline() throws {
        let original = day(0)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        for key in ["skinTemperatureC", "skinTemperatureSeconds", "skinTemperatureSource", "restingHRWindowSeconds", "respiratoryWindows"] {
            json.removeValue(forKey: key)
        }
        let decoded = try JSONDecoder().decode(DayMetrics.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.restingHR, original.restingHR)
        XCTAssertEqual(decoded.lnRMSSD, original.lnRMSSD)
        XCTAssertNil(decoded.skinTemperatureC)
    }
}
