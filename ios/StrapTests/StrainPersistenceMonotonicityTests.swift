import XCTest
@testable import Strap

final class StrainPersistenceMonotonicityTests: XCTestCase {

    private func makeDay(
        dateKey: String = "2026-12-08",
        strain: Double?,
        zoneSeconds: [Int]? = nil,
        zoneStart: Int? = nil,
        zoneEnd: Int? = nil,
        restingHR: Double? = 65.0
    ) -> DayMetrics {
        DayMetrics(
            dateKey: dateKey,
            state: "sleep",
            restingHR: restingHR,
            lnRMSSD: log(48.0),
            hrvWindowSeconds: 600,
            sleepHours: 7.0,
            sleepStartUnix: 1_796_662_596,
            sleepEndUnix: 1_796_691_557,
            strain: strain,
            steps: 5000,
            sleepDurationReliable: true,
            respiratoryRate: 18.8,
            zoneSeconds: zoneSeconds,
            zoneCoverageStartUnix: zoneStart,
            zoneCoverageEndUnix: zoneEnd
        )
    }

    func testLegacyRowWithoutZoneCoverageNeverLosesStrainToPartialSyncTail() {
        // Legacy row has 11.7 strain but no zoneCoverageStartUnix/EndUnix metadata.
        let previous = makeDay(strain: 11.7, zoneSeconds: nil, zoneStart: nil, zoneEnd: nil)
        // A rolling-window edge tail arrives with 0.4 strain.
        let partialTail = makeDay(strain: 0.4, zoneSeconds: [600, 0, 0, 0, 0], zoneStart: 1_796_700_000, zoneEnd: 1_796_701_200)

        let merged = DailyAnalysis.mergeDay(previous: previous, fresh: partialTail, replacesSleep: false)
        XCTAssertEqual(merged.strain ?? 0, 11.7, accuracy: 0.001,
                       "A partial sync tail must never overwrite a legacy row's higher daily strain downward")
    }

    func testPartialSyncWithHigherStrainAdvancesMonotonically() {
        let previous = makeDay(strain: 4.2, zoneSeconds: [3600, 600, 0, 0, 0], zoneStart: 1_796_695_000, zoneEnd: 1_796_710_000)
        // Fresh sync covers afternoon workout (higher strain 12.6, different start)
        let fresh = makeDay(strain: 12.6, zoneSeconds: [1800, 1800, 1200, 600, 0], zoneStart: 1_796_720_000, zoneEnd: 1_796_745_000)

        let merged = DailyAnalysis.mergeDay(previous: previous, fresh: fresh, replacesSleep: false)
        XCTAssertEqual(merged.strain ?? 0, 12.6, accuracy: 0.001)
    }

    func testAuthoritativeFullDaySupersetRecomputationCanReplacePreviousStrain() {
        let previous = makeDay(strain: 12.0, zoneSeconds: [3600, 600, 0, 0, 0], zoneStart: 1_796_695_000, zoneEnd: 1_796_740_000)
        let freshFull = makeDay(strain: 10.5, zoneSeconds: [7200, 1200, 300, 0, 0], zoneStart: 1_796_691_600, zoneEnd: 1_796_750_000)

        let merged = DailyAnalysis.mergeDay(previous: previous, fresh: freshFull, replacesSleep: false)
        XCTAssertEqual(merged.strain ?? 0, 10.5, accuracy: 0.001,
                       "An authoritative full-day superset recomputation may update daily strain")
    }
}
