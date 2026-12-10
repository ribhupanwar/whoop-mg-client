import XCTest
@testable import Strap

/// Missing physiological evidence must stay unavailable. No metric may become
/// a normal-looking default. Synthetic samples and saved rows only.
final class DailyMissingSensorEvidenceRegressionTests: XCTestCase {
    private let nightStart = 1_799_964_000

    private func session(staging: SleepStaging) -> SleepSession {
        let end = nightStart + 8 * 3600
        return SleepSession(
            version: SleepSession.algorithmVersion, sourceStartUnix: nightStart,
            startUnix: nightStart, endUnix: end, staging: staging, heartRate: [],
            movementBouts: 0, isEdited: false, sourceEndUnix: end,
            bandSleepConfirmed: true, timezoneIdentifier: "UTC")
    }

    private func day(for session: SleepSession, overrides: (inout Builder) -> Void) -> DayMetrics {
        var builder = Builder(session: session)
        overrides(&builder)
        return builder.make()
    }

    private struct Builder {
        let session: SleepSession
        var restingHR: Double? = 56
        var lnRMSSD: Double? = log(45)
        var hrvWindowSeconds = 300
        var restingHRWindowSeconds: Int? = 300
        var respiratoryRate: Double? = 15
        var respiratoryWindows: Int? = 3
        var skinTemperatureC: Double? = 34.2
        var skinTemperatureSeconds: Int? = 900
        var skinTemperatureSource: String? = NightTemperature.source
        var oxygenCandidatePct: Double? = 97

        func make() -> DayMetrics {
            let wake = Date(timeIntervalSince1970: Double(session.endUnix - 1))
            return DayMetrics(
                dateKey: JournalStore.dayKey(for: wake), state: "sleep",
                restingHR: restingHR, lnRMSSD: lnRMSSD, hrvWindowSeconds: hrvWindowSeconds,
                sleepHours: 8, sleepStartUnix: session.startUnix,
                sleepEndUnix: session.endUnix - 1, strain: nil, steps: nil,
                sleepDurationReliable: true, respiratoryRate: respiratoryRate,
                sleepPerformancePct: nil,
                restingHRWindowSeconds: restingHRWindowSeconds,
                respiratoryWindows: respiratoryWindows,
                skinTemperatureC: skinTemperatureC,
                skinTemperatureSeconds: skinTemperatureSeconds,
                skinTemperatureSource: skinTemperatureSource,
                oxygenCandidatePct: oxygenCandidatePct)
        }
    }

    func testSpO2WithoutAnEligibleCandidateProducesNoPercentage() {
        // On-wrist seconds with no banked optical candidate byte at all.
        let noCandidate = (0..<10).map { offset in
            V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80,
                                         recordIndex: UInt32(offset),
                                         unix: UInt32(nightStart + offset), subsecQ15: 0),
                heartRate: 60, rrIntervalsMS: [], dynamicAccelG: 0.01,
                sleepState: 2, spo2CandidateKind: .absent)
        }
        let summary = Recovery.spo2Summary(noCandidate)
        XCTAssertNil(summary.pct)
        XCTAssertEqual(summary.readings, 0)
        XCTAssertNotNil(summary.reason)
        XCTAssertFalse(summary.available)
    }

    func testRespirationNeedsWindowsEvenWhenAValueIsPresent() {
        let night = session(staging: SleepStaging.unavailable)
        let missing = day(for: night) { $0.respiratoryWindows = 0 }
        let nilWindows = day(for: night) { $0.respiratoryWindows = nil }

        for row in [missing, nilWindows] {
            let monitor = HealthMonitor.make(days: [row], session: night)
            XCTAssertNil(monitor[.respiration].value)
            XCTAssertEqual(monitor[.respiration].status, .unavailable)
        }
    }

    func testHRVAndRHRWithoutAQualifyingWindowStayUnavailable() {
        let night = session(staging: SleepStaging.unavailable)
        let shortWindows = day(for: night) {
            $0.hrvWindowSeconds = 60
            $0.restingHRWindowSeconds = 60
        }
        let monitor = HealthMonitor.make(days: [shortWindows], session: night)

        XCTAssertNil(monitor[.hrv].value)
        XCTAssertNil(monitor[.rhr].value)
        XCTAssertEqual(monitor[.hrv].status, .unavailable)
        XCTAssertEqual(monitor[.rhr].status, .unavailable)
        // The fixture still contains valid respiratory evidence; absence
        // of cardiac windows must not hide an independently measured vital.
        XCTAssertEqual(monitor[.respiration].value, 15)
        XCTAssertEqual(monitor.availableCount, 1)
    }

    func testEmptyBeatTrainProducesNoHRVValue() {
        let result = Hrv.fromSamples([], rrRange: 300...2000)
        XCTAssertNil(result.rmssdMS)
        XCTAssertNil(result.lnRMSSD)
        XCTAssertNil(result.sdnnMS)
        XCTAssertEqual(result.beats, 0)
    }

    func testSkinTemperatureNeedsEligibleSecondsAndProvenance() {
        let night = session(staging: SleepStaging.unavailable)
        let noSeconds = day(for: night) {
            $0.skinTemperatureSeconds = 0
            $0.skinTemperatureSource = nil
        }
        let monitor = HealthMonitor.make(days: [noSeconds], session: night)

        XCTAssertNil(monitor[.temperature].value)
        XCTAssertNil(monitor[.temperature].nightlyTemperatureCandidate)
        XCTAssertEqual(monitor[.temperature].status, .unavailable)
    }

    func testUnstageableNightNeverBecomesAllLightSleep() {
        let night = session(staging: .unavailable)
        XCTAssertFalse(night.staging.stageable)
        XCTAssertEqual(night.staging.minutes(for: .light), 0)
        XCTAssertEqual(night.staging.minutes(for: .deep), 0)
        XCTAssertEqual(night.staging.minutes(for: .rem), 0)
        XCTAssertEqual(night.staging.minutes(for: .wake), 0)
        XCTAssertNotNil(night.staging.reason)
        XCTAssertNil(night.asleepHours)
        XCTAssertNil(night.efficiencyPct)
        XCTAssertNil(SleepReport.analyze(
            samples: [], session: night, needHours: 8, nights: [], sleepBaseline: nil))
    }

    func testNightTemperatureNeedsEnoughEligibleSeconds() {
        let short = (0..<10).map { offset in
            V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80,
                                         recordIndex: UInt32(offset),
                                         unix: UInt32(nightStart + offset), subsecQ15: 0),
                heartRate: 55, rrIntervalsMS: [1000], dynamicAccelG: 0.002,
                skinTempC: 34.0, sleepState: 2)
        }
        let measured = NightTemperature.measure(short, session: session(staging: .unavailable))
        XCTAssertNil(measured.celsius)
        XCTAssertLessThan(measured.seconds, 300)
    }
}
