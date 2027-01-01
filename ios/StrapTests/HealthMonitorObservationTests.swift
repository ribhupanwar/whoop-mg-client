import Foundation
import XCTest
@testable import Strap

final class HealthMonitorObservationTests: XCTestCase {
    private let start = 1_796_578_800 // synthetic timestamp, never user data
    private let end = 1_796_607_600
    private var india: Calendar { calendar("Asia/Kolkata") }
    private var travel: Calendar { calendar("America/Los_Angeles") }

    private func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }

    private func night(zone: String? = "Asia/Kolkata", offset: Int = 0) -> SleepSession {
        let s = start + offset, e = end + offset
        let staging = SleepStaging(segments: [.init(startUnix: s, endUnix: e, stage: .light)],
            deepMinutes: 0, lightMinutes: 480, remMinutes: 0, wakeMinutes: 0, epochs: 960, hrCoverage: 1, reason: nil)
        return SleepSession(version: SleepSession.algorithmVersion, sourceStartUnix: s, startUnix: s, endUnix: e,
            staging: staging, heartRate: [], movementBouts: 0, isEdited: false, timezoneIdentifier: zone)
    }

    private func day(_ n: SleepSession, hrvSeconds: Int = 401, rhrSeconds: Int? = 402,
                     tempSeconds: Int? = 403, rrWindows: Int? = 4, rhr: Double = 60,
                     oxygen: Double? = 96.7, reason: String? = nil) -> DayMetrics {
        let zone = SleepReliabilityV5.wakeDayCalendar(for: n, fallback: india)
        return DayMetrics(dateKey: JournalStore.dayKey(for: Date(timeIntervalSince1970: Double(n.endUnix - 1)), calendar: zone),
            state: "sleep", restingHR: rhr, lnRMSSD: log(45), hrvWindowSeconds: hrvSeconds, sleepHours: 8,
            sleepStartUnix: n.startUnix, sleepEndUnix: n.endUnix - 1, strain: nil, steps: nil,
            sleepDurationReliable: true, respiratoryRate: 16, restingHRWindowSeconds: rhrSeconds,
            respiratoryWindows: rrWindows, respiratoryReason: reason, rrCoverageSeconds: 501,
            skinTemperatureC: 33, skinTemperatureSeconds: tempSeconds, skinTemperatureSource: NightTemperature.source,
            oxygenCandidatePct: oxygen, oxygenCandidateRecipe: OxygenHighSignalEvidence.recipe)
    }

    func testExactRecordedNightAndSeparatePublicationTimestampSurviveTravelAndLaterSelection() {
        let n = night(), saved = day(n)
        var snap = HealthMonitor.make(days: [saved], session: n, calendar: travel)
        let assembly = Date(timeIntervalSince1970: Double(n.endUnix + 3600))
        snap.observation.publishedAt = assembly
        XCTAssertEqual(snap.observation.night, .selected(startUnix: n.startUnix, endUnix: n.endUnix,
            timeZoneIdentifier: "Asia/Kolkata", recordedZone: true))
        XCTAssertEqual(snap.observation.publishedAt, assembly)
        let presentation = HealthMonitorObservationPresentation(snap, locale: Locale(identifier: "en_US_POSIX"),
                                                                localZone: travel.timeZone)
        XCTAssertTrue(presentation.windowText.contains("Asia/Kolkata, recorded zone"))
        XCTAssertTrue(presentation.publicationText?.contains("America/Los_Angeles") == true)
        let later = night(offset: 86400)
        let newer = HealthMonitor.make(days: [day(later)], session: later, calendar: travel)
        XCTAssertNotEqual(newer.observation.night, snap.observation.night)
        let share = HealthMonitorSharePresentation.text(snap, generatedAt: assembly.addingTimeInterval(300),
                                                        locale: Locale(identifier: "en_US_POSIX"), localZone: travel.timeZone)
        XCTAssertTrue(share.contains(presentation.windowText))
        XCTAssertTrue(share.contains(presentation.publicationText!))
        XCTAssertFalse(share.contains(HealthMonitorObservationPresentation(newer,
            locale: Locale(identifier: "en_US_POSIX"), localZone: travel.timeZone).windowText))
        XCTAssertTrue(share.contains("Blood oxygen: —"))
        XCTAssertFalse(share.contains("Blood oxygen: 96"))
        XCTAssertFalse(share.contains("96.7"))
        XCTAssertEqual(snap[.oxygen].nightlyOxygenCandidate, 96.7)
        XCTAssertNil(snap[.oxygen].value)
    }

    func testNoStoredZoneLabelsDisplayFallbackNotARecordedMeasurementZone() {
        let n = night(zone: nil)
        let snap = HealthMonitor.make(days: [], session: n, calendar: travel)
        XCTAssertEqual(snap.observation.night, .selected(startUnix: n.startUnix, endUnix: n.endUnix,
            timeZoneIdentifier: "America/Los_Angeles", recordedZone: false))
        let presentation = HealthMonitorObservationPresentation(snap, localZone: india.timeZone)
        XCTAssertTrue(presentation.windowText.contains("display-zone fallback"))
        XCTAssertNil(presentation.publicationText)
    }

    func testPendingAndNoCurrentNightHaveNoFabricatedObservationOrSignal() {
        let n = night(), saved = day(n), assembly = Date(timeIntervalSince1970: Double(n.endUnix + 100))
        let pending = DailyMetricPresentation(dateKey: saved.dateKey, sleepSessionID: n.lifecycleID,
            archiveRevision: 2, measuredAt: assembly, day: saved, pending: true)
        let snap = AppStore.healthMonitorSnapshot(days: [saved], summary: nil, analyzing: false,
            immediateRecoveryDay: nil, dailyVitals: pending, publishedAt: assembly)
        XCTAssertEqual(snap.observation.night, .awaitingAnalysis)
        XCTAssertEqual(snap.observation.publishedAt, assembly)
        for reading in snap.readings {
            XCTAssertNil(reading.value)
            XCTAssertNil(reading.signalEvidence?.source)
            XCTAssertEqual(reading.signalEvidence?.facts, [])
        }
        let absent = HealthMonitor.make(days: [saved], session: nil)
        XCTAssertEqual(absent.observation.night, .noCurrentNight)
        XCTAssertNil(absent.observation.publishedAt)
        XCTAssertEqual(HealthMonitorObservationPresentation(absent).compactText, "Awaiting current night")
        let updating = HealthMonitor.make(days: [saved], session: nil, analyzing: true)
        XCTAssertEqual(updating.observation.night, .awaitingAnalysis)
        XCTAssertEqual(updating.freshness, .recalculating)
    }

    func testEvidenceUsesExactRowOfTheExistingDailyOverrideNotOtherNight() {
        let n = night(), first = day(n, hrvSeconds: 401, rhrSeconds: 402, rrWindows: 4)
        let chosen = day(n, hrvSeconds: 701, rhrSeconds: nil, rrWindows: 7)
        let daily = DailyMetricPresentation(dateKey: chosen.dateKey, sleepSessionID: n.lifecycleID,
            archiveRevision: 3, measuredAt: Date(timeIntervalSince1970: Double(n.endUnix - 1)), day: chosen, pending: false)
        let snap = HealthMonitor.make(days: [first], session: n, calendar: india, dailyVitals: daily)
        XCTAssertEqual(snap[.hrv].signalEvidence?.facts, ["Saved resting HRV window: 701 s"])
        XCTAssertEqual(snap[.rhr].signalEvidence?.facts, ["Legacy shared overnight window: 701 s"])
        XCTAssertTrue(snap[.respiration].signalEvidence?.facts.contains("Saved accepted respiratory windows: 7") == true)
        XCTAssertEqual(snap[.temperature].signalEvidence?.facts, ["Saved skin-temperature evidence: 403 s"])
        let wrong = day(night(offset: -86400), hrvSeconds: 999, rhrSeconds: 999)
        let mismatched = DailyMetricPresentation(dateKey: wrong.dateKey, sleepSessionID: "other",
            archiveRevision: 4, measuredAt: nil, day: wrong, pending: false)
        let unsafeLink = HealthMonitor.make(days: [first], session: n, calendar: india, dailyVitals: mismatched)
        XCTAssertNil(unsafeLink[.hrv].signalEvidence?.source)
        XCTAssertEqual(unsafeLink[.hrv].signalEvidence?.facts, [])
        XCTAssertTrue(unsafeLink[.hrv].signalEvidence?.reason?.contains("not linked") == true)
        let wrongIdentity = DailyMetricPresentation(dateKey: chosen.dateKey, sleepSessionID: "other",
            archiveRevision: 4, measuredAt: nil, day: chosen, pending: false)
        let unsafeIdentity = HealthMonitor.make(days: [first], session: n, calendar: india, dailyVitals: wrongIdentity)
        XCTAssertNil(unsafeIdentity[.hrv].signalEvidence?.source)
        XCTAssertEqual(unsafeIdentity[.hrv].signalEvidence?.facts, [])
        let pending = DailyMetricPresentation(dateKey: chosen.dateKey, sleepSessionID: n.lifecycleID,
            archiveRevision: 4, measuredAt: nil, day: chosen, pending: true)
        let waiting = HealthMonitor.make(days: [first], session: n, calendar: india, dailyVitals: pending)
        for vital in [HealthVital.hrv, .rhr, .respiration] {
            XCTAssertNil(waiting[vital].value)
            XCTAssertNil(waiting[vital].signalEvidence?.source)
            XCTAssertEqual(waiting[vital].signalEvidence?.facts, [])
            XCTAssertTrue(waiting[vital].signalEvidence?.reason?.contains("Awaiting") == true)
        }
    }

    func testUnavailableReasonsDoNotRequirePersonalRangeOrInventQualification() {
        let n = night(), weak = day(n, hrvSeconds: 299, rhrSeconds: 0, tempSeconds: 299, rrWindows: 0,
                                    oxygen: nil, reason: "Synthetic exact-night RR rejection")
        var summary = CaptureSummary.empty
        summary.sleepSessions = [n]
        summary.confirmedWakeSessionID = n.lifecycleID
        summary.confirmedOnsetSessionID = n.lifecycleID
        let oxygen = OxygenPipelineAssessment(deviceID: "synthetic-device", archiveRevision: 10,
            sleepSessionID: n.lifecycleID, v18CandidatePct: nil, v18QualifiedSeconds: 0,
            v20ActiveSeconds: 2, v20DistinctEmitterConfigs: 1, v20SaturatedOrFlatlineSeconds: 0,
            quietContactConfirmedSeconds: 0, calibrationProvenance: .singleEmitterConfigInsufficient,
            confidence: .unavailable, wavelengthMappingVerified: false, blocker: "Synthetic exact optical blocker")
        let snap = AppStore.healthMonitorSnapshot(days: [weak], summary: summary, analyzing: false,
            immediateRecoveryDay: nil, oxygenAssessment: oxygen, expectedDeviceID: "synthetic-device",
            expectedArchiveRevision: 10)
        for reading in snap.readings { XCTAssertNil(reading.value) }
        XCTAssertEqual(snap[.oxygen].signalEvidence?.reason, "Synthetic exact optical blocker")
        XCTAssertNil(HealthMonitorReadingPresentation(snap[.oxygen]).rangeText)
        let oxygenDetail = HealthMonitorDetailEvidencePresentation(snap[.oxygen],
            presentation: HealthMonitorReadingPresentation(snap[.oxygen]))
        XCTAssertEqual(oxygenDetail.supplementalReason, "Synthetic exact optical blocker")
        XCTAssertEqual(oxygenDetail.referenceText, "Research estimate only — not a validated oxygen reading")
        let privateShare = HealthMonitorSharePresentation.text(snap,
            generatedAt: Date(timeIntervalSince1970: Double(n.endUnix + 10)))
        XCTAssertFalse(privateShare.contains("Synthetic exact optical blocker"))
        XCTAssertTrue(snap[.oxygen].signalEvidence?.facts.contains("Optical assessment candidate coverage: 0 s") == true)
        XCTAssertTrue(snap[.hrv].signalEvidence?.reason?.contains("300-second") == true)
        XCTAssertTrue(snap[.rhr].signalEvidence?.reason?.contains("300-second") == true)
        XCTAssertTrue(snap[.temperature].signalEvidence?.reason?.contains("300-second") == true)
        XCTAssertEqual(snap[.respiration].signalEvidence?.reason, "Synthetic exact-night RR rejection")
        let stale = AppStore.healthMonitorSnapshot(days: [weak], summary: summary, analyzing: false,
            immediateRecoveryDay: nil, oxygenAssessment: oxygen, expectedDeviceID: "synthetic-device",
            expectedArchiveRevision: 11)
        XCTAssertNotEqual(stale[.oxygen].signalEvidence?.reason, "Synthetic exact optical blocker")
        XCTAssertEqual(stale[.oxygen].signalEvidence?.facts, [])
    }

    func testShareStatusUsesTheSameExistingQualifiedAndEstimateCategories() {
        let n = night(), current = day(n, rhr: 60)
        let older = (1...7).map { day(night(offset: -86400 * $0), rhr: 65) }
        let snap = HealthMonitor.make(days: older + [current], session: n, calendar: india)
        let rhr = HealthMonitorReadingPresentation(snap[.rhr])
        XCTAssertEqual(rhr.category, .favorableDeparture)
        let share = HealthMonitorSharePresentation.text(snap, generatedAt: Date(timeIntervalSince1970: Double(n.endUnix + 100)))
        XCTAssertTrue(share.contains("Status: " + rhr.status))
        XCTAssertTrue(share.contains(rhr.rangeText!))
        XCTAssertTrue(share.contains("Blood oxygen: —"))
        XCTAssertTrue(share.contains("Band estimate · unverified"))
        XCTAssertFalse(share.contains("96.7"))
        XCTAssertFalse(share.contains("verified oxygen reading:"))
    }

    func testImmediateRespiratoryOverlayDoesNotPairNewEstimateWithOldCoverage() {
        let n = night()
        var canonical = day(n, rrWindows: 0, reason: "Old canonical RR rejected")
        canonical.rrCoverageSeconds = 100
        var immediate = day(n, rrWindows: 7, reason: nil)
        immediate.respiratoryRate = 17.25
        immediate.rrCoverageSeconds = 800
        var summary = CaptureSummary.empty
        summary.sleepSessions = [n]
        summary.confirmedWakeSessionID = n.lifecycleID
        summary.confirmedOnsetSessionID = n.lifecycleID
        // The existing daily publisher overlays only rate, windows and reason
        // on the canonical exact-night row; exercise that same incoming tuple.
        var publishedDay = canonical
        publishedDay.respiratoryRate = immediate.respiratoryRate
        publishedDay.respiratoryWindows = immediate.respiratoryWindows
        publishedDay.respiratoryReason = immediate.respiratoryReason
        let daily = DailyMetricPresentation(dateKey: publishedDay.dateKey, sleepSessionID: n.lifecycleID,
            archiveRevision: 4, measuredAt: nil, day: publishedDay, pending: false)
        for override in [nil, daily] {
            let snapshot = AppStore.healthMonitorSnapshot(days: [canonical], summary: summary, analyzing: false,
                immediateRecoveryDay: immediate, dailyVitals: override)
            let reading = snapshot[.respiration]
            XCTAssertEqual(reading.value, 17.25)
            XCTAssertEqual(reading.signalEvidence?.facts,
                ["Saved accepted respiratory windows: 7",
                 "R–R coverage not shown: this night includes a morning respiratory overlay."])
            let share = HealthMonitorSharePresentation.text(snapshot,
                generatedAt: Date(timeIntervalSince1970: Double(n.endUnix + 10)))
            XCTAssertFalse(share.contains("Saved valid R–R payload coverage: 100 s"))
            XCTAssertFalse(share.contains("Saved valid R–R payload coverage: 800 s"))
        }
        // Whole immediate row is not a mixed tuple, and retains its coverage.
        let whole = AppStore.healthMonitorSnapshot(days: [], summary: summary, analyzing: false,
            immediateRecoveryDay: immediate)
        XCTAssertEqual(whole[.respiration].value, 17.25)
        XCTAssertTrue(whole[.respiration].signalEvidence?.facts.contains("Saved valid R–R payload coverage: 800 s") == true)
        // A qualified canonical result is not overlaid and keeps its own facts.
        var qualified = canonical
        qualified.respiratoryWindows = 4
        qualified.respiratoryRate = 16
        qualified.respiratoryReason = nil
        let retained = AppStore.healthMonitorSnapshot(days: [qualified], summary: summary, analyzing: false,
            immediateRecoveryDay: immediate)
        XCTAssertEqual(retained[.respiration].value, 16)
        XCTAssertTrue(retained[.respiration].signalEvidence?.facts.contains("Saved valid R–R payload coverage: 100 s") == true)
        var wrongNight = day(night(offset: -86400), rrWindows: 7)
        wrongNight.respiratoryRate = 18
        wrongNight.rrCoverageSeconds = 900
        let wrongScope = AppStore.healthMonitorSnapshot(days: [canonical], summary: summary, analyzing: false,
            immediateRecoveryDay: wrongNight)
        XCTAssertNil(wrongScope[.respiration].value)
        XCTAssertTrue(wrongScope[.respiration].signalEvidence?.facts.contains("Saved valid R–R payload coverage: 100 s") == true)
        XCTAssertFalse(wrongScope[.respiration].signalEvidence?.facts.contains("Saved valid R–R payload coverage: 900 s") == true)
    }

    func testUnavailableReasonFollowsSelectedDailyRowWithoutConflictingLegacyReason() {
        let n = night()
        var first = day(n, rrWindows: 0, reason: "Synthetic first legacy row reason")
        first.rrCoverageSeconds = 100
        var chosen = day(n, rrWindows: 0, reason: "Synthetic selected daily override reason")
        chosen.rrCoverageSeconds = 700
        XCTAssertEqual(DailyAnalysis.recoveryDay(for: n, in: [first, chosen]), chosen)
        let daily = DailyMetricPresentation(dateKey: chosen.dateKey, sleepSessionID: n.lifecycleID,
            archiveRevision: 4, measuredAt: nil, day: chosen, pending: false)
        let snapshot = HealthMonitor.make(days: [first, chosen], session: n, calendar: india, dailyVitals: daily)
        let reading = snapshot[.respiration]
        XCTAssertNil(reading.value)
        // Existing source-model field remains unchanged; only the display
        // chooses the reason linked to the actual daily override.
        XCTAssertEqual(reading.unavailableReason, "Synthetic first legacy row reason")
        XCTAssertEqual(reading.signalEvidence?.reason, "Synthetic selected daily override reason")
        let share = HealthMonitorSharePresentation.text(snapshot,
            generatedAt: Date(timeIntervalSince1970: Double(n.endUnix + 10)))
        XCTAssertFalse(share.contains("Synthetic first legacy row reason"))
        XCTAssertEqual(share.components(separatedBy: "Synthetic selected daily override reason").count, 2)
        let detail = HealthMonitorDetailEvidencePresentation(reading,
            presentation: HealthMonitorReadingPresentation(reading))
        XCTAssertEqual(detail.referenceText, "Synthetic selected daily override reason")
        XCTAssertNil(detail.supplementalReason)
        // Keep an independently qualified historical range even when today's
        // selected daily row is unavailable. Exactly one linked reason remains.
        let older = (1...7).map { day(night(offset: -86400 * $0), rrWindows: 4) }
        let withRange = HealthMonitor.make(days: older + [first, chosen],
            session: n, calendar: india, dailyVitals: daily)
        let prior = HealthMonitorReadingPresentation(withRange[.respiration])
        XCTAssertNotNil(prior.rangeText)
        let rangeDetail = HealthMonitorDetailEvidencePresentation(withRange[.respiration], presentation: prior)
        XCTAssertEqual(rangeDetail.referenceText, prior.rangeText)
        XCTAssertEqual(rangeDetail.supplementalReason, "Synthetic selected daily override reason")
        let rangeShare = HealthMonitorSharePresentation.text(withRange,
            generatedAt: Date(timeIntervalSince1970: Double(n.endUnix + 10)))
        XCTAssertTrue(rangeShare.contains(prior.rangeText!))
        XCTAssertFalse(rangeShare.contains("Synthetic first legacy row reason"))
        XCTAssertEqual(rangeShare.components(separatedBy: "Synthetic selected daily override reason").count, 2)
    }
}
