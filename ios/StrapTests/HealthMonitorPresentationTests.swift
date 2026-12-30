import XCTest
@testable import Strap

final class HealthMonitorPresentationTests: XCTestCase {
    private func unavailable(_ vital: HealthVital) -> HealthReading {
        HealthReading(vital: vital, value: nil, status: .unavailable, baselineDays: 0, reference: nil)
    }

    private func qualified(_ vital: HealthVital, _ value: Double,
                           _ range: ClosedRange<Double>, nights: Int = 12) -> HealthReading {
        HealthReading(vital: vital, value: value, status: range.contains(value) ? .withinRange : .outsideRange,
                      baselineDays: nights, reference: range)
    }

    private var oxygen: HealthReading {
        HealthReading(vital: .oxygen, value: nil, status: .candidate, baselineDays: 12,
                      reference: nil, nightlyOxygenCandidate: 95.4)
    }

    private var temperature: HealthReading {
        HealthReading(vital: .temperature, value: -0.1, status: .candidate, baselineDays: 12,
                      reference: -1.1...0.8, nightlyTemperatureCandidate: 32.3)
    }

    func testFormerZeroOfFiveMixedDeparturesReportComparableAndEstimatedSeparately() {
        let readings = [qualified(.respiration, 17.1, 14...17),
                        oxygen, qualified(.rhr, 61, 63...70),
                        qualified(.hrv, 63, 41...62), temperature]
        let snapshot = HealthMonitorSnapshot(readings: readings)
        // Reproduce the old contradictory compact count. No supplied value or
        // qualified comparison status is changed by the presentation.
        XCTAssertEqual(snapshot.withinCount, 0)
        XCTAssertEqual(readings.filter { $0.status == .outsideRange }.count, 3)
        XCTAssertEqual(snapshot.availableCount, 4)

        let summary = HealthMonitorPresentationSummary(snapshot)
        XCTAssertEqual(summary.comparedText, "3/5 compared")
        XCTAssertEqual(summary.within, 0)
        XCTAssertEqual(summary.mathematicalOutside, 3)
        XCTAssertEqual(summary.favorableOutside, 2)
        XCTAssertEqual(summary.otherOutside, 1)
        XCTAssertEqual(summary.estimates, 2)
        XCTAssertEqual(summary.unavailable, 0)
        XCTAssertEqual(summary.tone, .caution)
        XCTAssertEqual(summary.headline, "1 OTHER OUTSIDE")
        XCTAssertTrue(summary.accessibilityText.contains("2 favorable outside range"))
        XCTAssertTrue(summary.accessibilityText.contains("2 unverified estimates"))

        let rhr = HealthMonitorReadingPresentation(snapshot[.rhr])
        XCTAssertEqual(rhr.category, .favorableDeparture)
        XCTAssertEqual(rhr.status, "Lower · favorable outside range")
        XCTAssertEqual(rhr.valueText, snapshot[.rhr].monitorValueText)
        XCTAssertEqual(rhr.rangeText, "Personal range: 63 to 70 bpm")
        XCTAssertEqual(rhr.baselineText, "Baseline: 12 prior nights")
        XCTAssertEqual(rhr.category.tone, .positive)
        XCTAssertEqual(snapshot[.rhr].status, .outsideRange)
        XCTAssertFalse(snapshot[.rhr].verifiedWithinRange)
    }

    func testQualifiedWithinAndTwoEstimatesDoesNotClaimFiveVerified() {
        let snapshot = HealthMonitorSnapshot(readings: [
            qualified(.respiration, 17, 14...19), oxygen, qualified(.rhr, 61, 60...70),
            qualified(.hrv, 56, 41...62), temperature
        ])
        let summary = HealthMonitorPresentationSummary(snapshot)
        XCTAssertEqual(summary.comparedText, "3/5 compared")
        XCTAssertEqual(summary.headline, "3 IN RANGE")
        XCTAssertEqual(summary.within, 3)
        XCTAssertEqual(summary.estimates, 2)
        XCTAssertEqual(summary.tone, .positive)

        for reading in [oxygen, temperature] {
            let shown = HealthMonitorReadingPresentation(reading)
            XCTAssertEqual(shown.category, .estimate)
            XCTAssertEqual(shown.category.tone, .neutral)
            XCTAssertFalse(shown.category.symbol.contains("checkmark"))
        }
        XCTAssertNil(oxygen.value)
        XCTAssertEqual(HealthMonitorReadingPresentation(oxygen).valueText, "95")
        XCTAssertNil(HealthMonitorReadingPresentation(oxygen).rangeText)
        XCTAssertNil(HealthMonitorReadingPresentation(oxygen).baselineText)
        XCTAssertEqual(HealthMonitorReadingPresentation(temperature).valueText, "-0.1")
        XCTAssertEqual(HealthMonitorReadingPresentation(temperature).rangeText,
                       "Personal range: -1.1 to +0.8 °C")
        XCTAssertEqual(HealthMonitorReadingPresentation(temperature).status, "Band estimate · within range")
    }

    func testFavorableDirectionAndLowRestingHRCautionAreNotWithinRange() {
        XCTAssertEqual(HealthMonitorReadingPresentation(qualified(.rhr, 49, 55...70)).category, .otherDeparture)
        XCTAssertEqual(HealthMonitorReadingPresentation(qualified(.rhr, 50, 55...70)).category, .favorableDeparture)
        XCTAssertEqual(HealthMonitorReadingPresentation(qualified(.hrv, 90, 40...80)).category, .favorableDeparture)
        XCTAssertEqual(HealthMonitorReadingPresentation(qualified(.hrv, 30, 40...80)).category, .otherDeparture)
        XCTAssertEqual(HealthMonitorReadingPresentation(qualified(.rhr, 80, 55...70)).status, "Above personal range")
        XCTAssertEqual(HealthMonitorReadingPresentation(qualified(.respiration, 12, 14...17)).status, "Below personal range")
    }

    func testAllUnavailableAndKnownPriorRangeRemainHonest() {
        let summary = HealthMonitorPresentationSummary(HealthMonitorSnapshot(readings: HealthVital.allCases.map(unavailable)))
        XCTAssertEqual(summary.compared, 0)
        XCTAssertEqual(summary.unavailable, 5)
        XCTAssertEqual(summary.headline, "UNAVAILABLE")
        XCTAssertEqual(summary.tone, .neutral)
        XCTAssertNil(summary.comparisonText)
        XCTAssertEqual(summary.availabilityText, "5 unavailable")

        let pastRange = HealthReading(vital: .hrv, value: nil, status: .unavailable,
                                      baselineDays: 30, reference: 40...70)
        let shown = HealthMonitorReadingPresentation(pastRange)
        XCTAssertEqual(shown.category, .unavailable)
        XCTAssertNil(shown.valueText)
        XCTAssertEqual(shown.rangeText, "Personal range: 40 to 70 ms")
        XCTAssertEqual(shown.baselineText, "Baseline: 30 prior nights")
    }

    func testMissingCalibrationCandidatesAndEstimateOnlyState() {
        let warmingTemp = HealthReading(vital: .temperature, value: nil, status: .calibrating,
                                         baselineDays: 5, reference: nil, nightlyTemperatureCandidate: 33.4)
        let warmingHRV = HealthReading(vital: .hrv, value: 58.0, status: .calibrating,
                                        baselineDays: 5, reference: nil)
        let shown = HealthMonitorReadingPresentation(warmingTemp)
        XCTAssertEqual(shown.category, .estimate)
        XCTAssertEqual(shown.valueText, "33.4")
        XCTAssertEqual(shown.baselineText, "Estimate baseline: 5/7 prior nights")
        XCTAssertNil(shown.rangeText)
        XCTAssertEqual(HealthMonitorReadingPresentation(warmingHRV).category, .baselinePending)

        let summary = HealthMonitorPresentationSummary(HealthMonitorSnapshot(readings: [
            unavailable(.respiration), oxygen, unavailable(.rhr), warmingHRV, warmingTemp
        ]))
        XCTAssertEqual(summary.compared, 0)
        XCTAssertEqual(summary.estimates, 2)
        XCTAssertEqual(summary.baselinePending, 1)
        XCTAssertEqual(summary.unavailable, 2)
        XCTAssertEqual(summary.tone, .neutral)
        XCTAssertEqual(summary.headline, "ESTIMATES AVAILABLE")
    }

    func testRangeFormattingUsesExistingVisiblePrecisionAndIndependentSource() {
        let narrow = qualified(.hrv, 63.001, 62.999...63.0)
        let shown = HealthMonitorReadingPresentation(narrow)
        XCTAssertEqual(shown.valueText, narrow.monitorValueText)
        XCTAssertEqual(shown.rangeText, "Personal range: 62.999 to 63.000 ms")
        XCTAssertEqual(shown.category, .favorableDeparture)

        let point = qualified(.respiration, 16.0, 16.0...16.0)
        XCTAssertEqual(HealthMonitorReadingPresentation(point).rangeText,
                       "Personal range: 16.0 to 16.0 rpm")

        let estimate = HealthReading(vital: .temperature, value: 0.51, status: .candidate,
                                     baselineDays: 7, reference: -0.5...0.5,
                                     nightlyTemperatureCandidate: 34.51)
        let boundary = HealthMonitorReadingPresentation(estimate)
        XCTAssertEqual(boundary.valueText, "+0.5")
        XCTAssertEqual(boundary.category, .estimate)
        XCTAssertEqual(boundary.status, "Band estimate · Above personal range")
        XCTAssertEqual(boundary.rangeText, "Personal range: -0.5 to +0.5 °C")
        XCTAssertEqual(boundary.category.tone, .neutral)

        // Two distinct temperature bounds cannot both be displayed as +0.0.
        let distinct = HealthReading(vital: .temperature, value: 0.015, status: .candidate,
                                     baselineDays: 7, reference: 0.01...0.02,
                                     nightlyTemperatureCandidate: 34)
        XCTAssertEqual(HealthMonitorReadingPresentation(distinct).rangeText,
                       "Personal range: +0.01 to +0.02 °C")
    }

    func testMalformedEvidenceAndFreshnessFailClosedForPresentation() {
        let forged = HealthReading(vital: .hrv, value: 90, status: .withinRange, baselineDays: 12, reference: 40...60)
        let nonfinite = HealthReading(vital: .rhr, value: .nan, status: .calibrating, baselineDays: 0, reference: nil)
        let invalidOxygen = HealthReading(vital: .oxygen, value: nil, status: .candidate, baselineDays: 12, reference: nil,
                                         nightlyOxygenCandidate: 101)
        for reading in [forged, nonfinite, invalidOxygen] {
            let presentation = HealthMonitorReadingPresentation(reading)
            XCTAssertEqual(presentation.category, .unavailable)
            XCTAssertNil(presentation.valueText)
        }
        let unreliable = HealthMonitorPresentationSummary(HealthMonitorSnapshot(readings: [
            qualified(.hrv, 60, 40...70), qualified(.hrv, 65, 40...70)
        ]))
        XCTAssertEqual(unreliable.unavailable, 5)
        XCTAssertEqual(unreliable.compared, 0)

        let reading = qualified(.rhr, 61, 60...70)
        let updating = HealthMonitorPresentationSummary(HealthMonitorSnapshot(readings: [reading], freshness: .recalculating))
        XCTAssertEqual(updating.tone, .neutral)
        XCTAssertEqual(updating.headline, "UPDATING…")
        XCTAssertEqual(updating.compared, 1)
        XCTAssertEqual(HealthMonitorReadingPresentation(reading).valueText, reading.monitorValueText)
    }

    func testSummaryCategoriesPartitionEveryCombinationAndPreserveQualifiedRangeCounts() {
        let rrs = [unavailable(.respiration), qualified(.respiration, 16, 14...17), qualified(.respiration, 18, 14...17),
                   HealthReading(vital: .respiration, value: 16, status: .calibrating, baselineDays: 2, reference: nil)]
        let rhrs = [unavailable(.rhr), qualified(.rhr, 61, 60...70), qualified(.rhr, 55, 60...70), qualified(.rhr, 49, 60...70),
                    HealthReading(vital: .rhr, value: 61, status: .calibrating, baselineDays: 2, reference: nil)]
        let hrvs = [unavailable(.hrv), qualified(.hrv, 50, 40...70), qualified(.hrv, 71, 40...70), qualified(.hrv, 35, 40...70),
                    HealthReading(vital: .hrv, value: 50, status: .calibrating, baselineDays: 2, reference: nil)]
        let oxygenOptions = [unavailable(.oxygen), oxygen]
        let tempOptions = [unavailable(.temperature), temperature,
                           HealthReading(vital: .temperature, value: nil, status: .calibrating,
                                         baselineDays: 2, reference: nil, nightlyTemperatureCandidate: 33)]
        var combinations = 0
        for rr in rrs { for rhr in rhrs { for hrv in hrvs { for oxy in oxygenOptions { for temp in tempOptions {
            let readings = [rr, oxy, rhr, hrv, temp]
            let snapshot = HealthMonitorSnapshot(readings: readings)
            let summary = HealthMonitorPresentationSummary(snapshot)
            XCTAssertEqual(summary.total, 5)
            XCTAssertEqual(summary.compared + summary.estimates + summary.baselinePending + summary.unavailable, 5)
            XCTAssertEqual(summary.within, snapshot.withinCount)
            XCTAssertEqual(summary.mathematicalOutside, readings.filter { $0.status == .outsideRange }.count)
            XCTAssertEqual(summary.tone == .positive, summary.compared > 0 && summary.otherOutside == 0)
            combinations += 1
        } } } } }
        XCTAssertEqual(combinations, 600)
    }
}
