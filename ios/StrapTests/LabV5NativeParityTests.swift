import Foundation
import XCTest
@testable import Strap

final class LabV5NativeParityTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }

    // Match HealthKit's UUID identity and count units with deterministic fixtures.
    private func stepID(_ value: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012lld", Int64(value)))!
    }

    // MARK: - 1. P0 Native HRV Late-Weighting Parity

    func testLateWeightedRMSSDMatchesPythonParityFixture() throws {
        // Exact cases from tools/research/hrv_late_weighted_parity_fixture.json
        let cases: [(name: String, values: [Double], midpoints: [Double], bounds: Range<Int>, expected: Double)] = [
            ("two_window_linear_1x_to_2x", [20.0, 60.0], [150.0, 450.0], 0..<600, 43.333333333333336),
            ("four_window_night_ramp", [35.0, 42.0, 55.0, 68.0], [150.0, 450.0, 750.0, 1050.0], 0..<1200, 52.333333333333336),
            ("clamped_outside_bounds", [30.0, 50.0], [-100.0, 1000.0], 0..<600, 43.333333333333336),
            ("single_window_invariant", [48.5], [300.0], 0..<600, 48.5),
        ]
        for item in cases {
            let actual = try XCTUnwrap(
                Hrv.lateWeightedRMSSD(values: item.values, midpoints: item.midpoints, bounds: item.bounds),
                item.name
            )
            XCTAssertEqual(actual, item.expected, accuracy: 1e-9, item.name)
        }
        // Invalid inputs fail closed
        XCTAssertNil(Hrv.lateWeightedRMSSD(values: [], midpoints: [], bounds: 0..<600))
        XCTAssertNil(Hrv.lateWeightedRMSSD(values: [30.0], midpoints: [100.0], bounds: 600..<600))
    }

    // MARK: - 2. P0 Healthspan 366-Day Step Ledger (Partial Overlap, DST, Relaunch, No Overwrite)

    func testAppleHealthStepHistoryPartialOverlapAndPartialReimportProtection() {
        let base = 1_780_000_000.0
        let watch = AppleHealthImport.Record(
            id: stepID(1),
            type: AppleHealthStepHistory.stepCountIdentifier,
            sourceBundle: "com.apple.health.watch",
            startUnix: base,
            endUnix: base + 60,
            timezone: "UTC",
            values: ["value": 120], unit: "count"
        )
        let phone = AppleHealthImport.Record(
            id: stepID(2),
            type: AppleHealthStepHistory.stepCountIdentifier,
            sourceBundle: "com.apple.health.iphone",
            startUnix: base,
            endUnix: base + 600,
            timezone: "UTC",
            values: ["value": 1000], unit: "count"
        )
        // Third-party WHOOP app summary on the same day must be excluded when first-party exists
        let whoop = AppleHealthImport.Record(
            id: stepID(3),
            type: AppleHealthStepHistory.stepCountIdentifier,
            sourceBundle: "com.whoop.iphone",
            startUnix: base,
            endUnix: base + 86_400,
            timezone: "UTC",
            values: ["value": 9500], unit: "count"
        )

        let agg = AppleHealthStepHistory.aggregateDailySteps(
            records: [watch, phone, whoop],
            calendar: utcCalendar
        )
        XCTAssertEqual(agg.count, 1)
        let day = agg.values.first!
        // Phone (1000) takes precedence as larger daily total; Watch [0..60] is 100% covered inside Phone [0..600]
        XCTAssertEqual(day.steps, 1000)
        XCTAssertEqual(day.skippedOverlaps, 1)

        // Reverse precedence test: two disjoint Watch segments inside a 10-min Phone interval
        // leaving 80% uncovered -> Phone contributes 400, NOT dropped to 0!
        let wA = AppleHealthImport.Record(
            id: stepID(4),
            type: AppleHealthStepHistory.stepCountIdentifier,
            sourceBundle: "com.apple.health.watch",
            startUnix: base + 1000,
            endUnix: base + 1060,
            timezone: "UTC",
            values: ["value": 500], unit: "count"
        )
        let wB = AppleHealthImport.Record(
            id: stepID(5),
            type: AppleHealthStepHistory.stepCountIdentifier,
            sourceBundle: "com.apple.health.watch",
            startUnix: base + 1300,
            endUnix: base + 1360,
            timezone: "UTC",
            values: ["value": 500], unit: "count"
        )
        let pLong = AppleHealthImport.Record(
            id: stepID(6),
            type: AppleHealthStepHistory.stepCountIdentifier,
            sourceBundle: "com.apple.health.iphone",
            startUnix: base + 1000,
            endUnix: base + 1600, // 600s, 120s covered by wA+wB -> 480s uncovered (80%)
            timezone: "UTC",
            values: ["value": 500], unit: "count"
        )
        let aggStrict = AppleHealthStepHistory.aggregateDailySteps(
            records: [wA, wB, pLong],
            calendar: utcCalendar
        )
        let strictDay = aggStrict.values.first!
        XCTAssertEqual(strictDay.steps, 1000)
        XCTAssertEqual(strictDay.skippedOverlaps, 1)
        XCTAssertEqual(strictDay.hasEstimatedPartialOverlap, false)

        let aggPartial = AppleHealthStepHistory.aggregateDailySteps(
            records: [wA, wB, pLong],
            calendar: utcCalendar,
            policy: .proportionalUncovered
        )
        let partialDay = aggPartial.values.first!
        // Watch total 1000 + Phone uncovered 80% * 500 = 400 -> 1400 steps!
        XCTAssertEqual(partialDay.steps, 1400)
        XCTAssertEqual(partialDay.skippedOverlaps, 1)
        XCTAssertEqual(partialDay.hasEstimatedPartialOverlap, true)

        // Partial band coverage resolves cleanly without double-counting
        let replaced = AppleHealthStepHistory.resolveEffectiveSteps(bandSteps: 120, bandCoverage: .partial, appleHealthBackfill: 7500)
        XCTAssertEqual(replaced.steps, 7500)
        XCTAssertEqual(replaced.provenance, "apple_health_replaces_partial_band")
        let keptComplete = AppleHealthStepHistory.resolveEffectiveSteps(bandSteps: 7800, bandCoverage: .complete, appleHealthBackfill: 7500)
        XCTAssertEqual(keptComplete.steps, 7800)
        XCTAssertEqual(keptComplete.provenance, "band")

        // Unknown step coverage (e.g. only awake HR endpoint span exists) must NOT let
        // an incomplete or unverified Apple Health total replace a band-recorded total.
        let keptUnknown = AppleHealthStepHistory.resolveEffectiveSteps(bandSteps: 4200, bandCoverage: .unknown, appleHealthBackfill: 500)
        XCTAssertEqual(keptUnknown.steps, 4200)
        XCTAssertEqual(keptUnknown.provenance, "band")
        let keptUnknownHigher = AppleHealthStepHistory.resolveEffectiveSteps(bandSteps: 4200, bandCoverage: .unknown, appleHealthBackfill: 8900)
        XCTAssertEqual(keptUnknownHigher.steps, 4200)
        XCTAssertEqual(keptUnknownHigher.provenance, "band")
    }

    func testAppleHealthStepHistoryIncrementalPartialImportPreservesFullDay() async {
        let suiteName = "strap.stephistory.v5.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base = 1_780_000_000.0
        let fullImport = (0..<10).map { i in
            AppleHealthImport.Record(
                id: stepID(100 + i),
                type: AppleHealthStepHistory.stepCountIdentifier,
                sourceBundle: "com.apple.health.watch",
                startUnix: base + Double(i * 120),
                endUnix: base + Double(i * 120 + 60),
                timezone: "UTC",
                values: ["value": 200], unit: "count"
            )
        }
        let history = AppleHealthStepHistory(defaults: defaults)
        let r1 = await history.sync(records: fullImport, calendar: utcCalendar)
        let key = JournalStore.dayKey(for: Date(timeIntervalSince1970: base), calendar: utcCalendar)
        XCTAssertEqual(r1[key], 2000)

        // Relaunch with a partial re-import of the same day must NOT wipe out the fuller cached day
        let partialImport = Array(fullImport.prefix(2))
        let relaunched = AppleHealthStepHistory(defaults: defaults)
        let r2 = await relaunched.sync(records: partialImport, calendar: utcCalendar)
        XCTAssertEqual(r2[key], 2000)

        // Explicit full snapshot propagates legitimate deletions & downward revisions
        let r3 = await relaunched.sync(records: partialImport, calendar: utcCalendar, isFullSnapshot: true)
        XCTAssertEqual(r3[key], 400)
        let afterFull = AppleHealthStepHistory(defaults: defaults)
        let r4 = await afterFull.sync(records: partialImport, calendar: utcCalendar, isFullSnapshot: true)
        XCTAssertEqual(r4[key], 400)
    }

    // MARK: - 3. P0 TITAN 51-D Physics Features & Upstream Cardio Safeguard

    func testTitanLabV3GaitVetoAndCardioProtection() {
        let n = 125
        let ax = (0..<n).map { i in 0.05 * sin(2.0 * .pi * 1.2 * Double(i) / 25.0) }
        let ay = (0..<n).map { i in 0.08 * cos(2.0 * .pi * 1.2 * Double(i) / 25.0) }
        let az = (0..<n).map { i in 1.0 + 0.12 * sin(2.0 * .pi * 1.8 * Double(i) / 25.0) }
        let gx = (0..<n).map { i in 12.0 * sin(2.0 * .pi * 0.9 * Double(i) / 25.0) }
        let gy = (0..<n).map { i in 8.0 * cos(2.0 * .pi * 0.9 * Double(i) / 25.0) }
        let gz = (0..<n).map { i in 45.0 * sin(2.0 * .pi * 0.9 * Double(i) / 25.0) }

        let feats = TitanLabV3.extractExtraFeatures(
            ax: ax, ay: ay, az: az, gxDps: gx, gyDps: gy, gzDps: gz, sampleRateHz: 25.0
        )
        XCTAssertEqual(feats.count, 8)
        // Z-axis dominates gravity & gyro -> gyro_grav_par_ratio well above 0.50
        XCTAssertGreaterThan(feats[7], 0.80)

        // Exact 90-degree XY rotation invariance
        let rotFeats = TitanLabV3.extractExtraFeatures(
            ax: ay.map { -$0 }, ay: ax, az: az,
            gxDps: gy.map { -$0 }, gyDps: gx, gzDps: gz, sampleRateHz: 25.0
        )
        for i in 0..<8 {
            XCTAssertEqual(feats[i], rotFeats[i], accuracy: 1e-12)
        }

        // Fast rowing classified as upstream cardio must NEVER be falsely routed to gait veto
        let rowDecision = TitanLabV3.evaluateGymSetWithGaitVeto(
            isPeriodicSet: true,
            periodS: 1.22,
            locomotionProb: 0.65,
            gyroGravParRatio: 0.62,
            borderlineGyroGravParMin: 0.50,
            isCardioUpstream: true
        )
        XCTAssertFalse(rowDecision.accepted)
        XCTAssertEqual(rowDecision.reason, "upstream_cardio_preserved")

        // Borderline gym rep with low forearm twist (0.32) is preserved
        let gymDecision = TitanLabV3.evaluateGymSetWithGaitVeto(
            isPeriodicSet: true,
            periodS: 1.25,
            locomotionProb: 0.55,
            gyroGravParRatio: 0.32,
            borderlineGyroGravParMin: 0.50,
            isCardioUpstream: false
        )
        XCTAssertTrue(gymDecision.accepted)
        XCTAssertEqual(gymDecision.reason, "accepted_gym_set")

        // Borderline ambulation with high forearm twist (0.72) is vetoed
        let walkDecision = TitanLabV3.evaluateGymSetWithGaitVeto(
            isPeriodicSet: true,
            periodS: 1.25,
            locomotionProb: 0.55,
            gyroGravParRatio: 0.72,
            borderlineGyroGravParMin: 0.50,
            isCardioUpstream: false
        )
        XCTAssertFalse(walkDecision.accepted)
        XCTAssertEqual(walkDecision.reason, "borderline_ambulation_veto")

        // Temporal context ignores single-window spike and vetoes sustained locomotion
        let spike = TitanLabV3.evaluateTemporalGymGaitVeto(
            isPeriodicSet: true,
            periodS: 1.25,
            trailingLocomotionProbs: [0.75],
            gyroGravParRatio: 0.72
        )
        XCTAssertTrue(spike.accepted)
        let sustained = TitanLabV3.evaluateTemporalGymGaitVeto(
            isPeriodicSet: true,
            periodS: 1.25,
            trailingLocomotionProbs: [0.62, 0.58, 0.65],
            gyroGravParRatio: 0.72
        )
        XCTAssertFalse(sustained.accepted)
        XCTAssertEqual(sustained.reason, "borderline_ambulation_veto")
    }
}
