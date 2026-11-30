import XCTest
@testable import Strap

final class VO2HealthspanPatentResearchTests: XCTestCase {
    private func input(recoveries: Int = 14,
                       passive: Double? = 48,
                       gps: Double? = 50,
                       age: Int? = 20,
                       minutes: Double? = 40,
                       offset: Double? = nil,
                       lab: Double? = nil,
                       pairedLabPassive: Double? = nil) -> VO2MaxPatentResearch.Inputs {
        VO2MaxPatentResearch.Inputs(
            recoveriesInLast21Days: recoveries, passiveEstimate: passive,
            gpsEstimate: gps, gpsRunAgeDays: age, gpsRunDurationMinutes: minutes,
            lastPairedGPSMinusPassive: offset,
            labMeasuredVO2Max: lab, passiveAtLabMeasurement: pairedLabPassive)
    }

    func testVO2ModeSelectionAndMissingness() {
        XCTAssertNil(VO2MaxPatentResearch.estimate(input(recoveries: 13)))
        XCTAssertNil(VO2MaxPatentResearch.estimate(input(passive: nil)))
        XCTAssertEqual(VO2MaxPatentResearch.estimate(input())?.mode, .gpsAugmented)
        XCTAssertEqual(VO2MaxPatentResearch.estimate(input(age: 91))?.mode, .passive)
        XCTAssertEqual(VO2MaxPatentResearch.estimate(input(minutes: 14.9))?.mode, .passive)
        let stale = VO2MaxPatentResearch.estimate(input(age: 91, offset: 2))
        XCTAssertEqual(stale?.mode, .passivePlusGPS)
        XCTAssertEqual(stale?.value, 50)
        XCTAssertEqual(VO2MaxPatentResearch.estimate(input(lab: 55, pairedLabPassive: 47))?.value, 56)
        XCTAssertEqual(VO2MaxPatentResearch.estimate(input(lab: 55))?.value, 55)
        XCTAssertEqual(VO2MaxPatentResearch.estimate(input(gps: .nan))?.mode, .passive)
    }

    func testHealthspanFormulaRejectsMissingAndDuplicateInputs() {
        XCTAssertEqual(HealthspanHazardResearch.ageImpact(hazardRatio: 1), 0)
        XCTAssertNil(HealthspanHazardResearch.ageImpact(hazardRatio: 0))
        XCTAssertNil(HealthspanHazardResearch.ageImpact(hazardRatio: .nan))
        let complete = HealthspanContributor.allCases.map {
            HealthspanHazardResearch.Impact(
                contributor: $0, adjustedHazardRatio: 1, source: "synthetic unit test")
        }
        let result = HealthspanHazardResearch.estimate(chronologicalAge: 40, impacts: complete)
        XCTAssertEqual(result?.estimatedAge, 40)
        XCTAssertNil(HealthspanHazardResearch.estimate(
            chronologicalAge: 40, impacts: Array(complete.dropLast())))
        XCTAssertNil(HealthspanHazardResearch.estimate(
            chronologicalAge: 40, impacts: complete.dropLast() + [complete[0]]))
    }

    func testPaceOfAgingIsBoundedAndDoesNotImputeProjection() {
        XCTAssertEqual(HealthspanHazardResearch.paceOfAging(
            currentAge: 40, projectedAgeInSixMonths: 40.5), 1)
        XCTAssertEqual(HealthspanHazardResearch.paceOfAging(
            currentAge: 40, projectedAgeInSixMonths: 42), 3)
        XCTAssertEqual(HealthspanHazardResearch.paceOfAging(
            currentAge: 40, projectedAgeInSixMonths: 39), -1)
        XCTAssertNil(HealthspanHazardResearch.paceOfAging(
            currentAge: 40, projectedAgeInSixMonths: .nan))
    }
}
