import XCTest
@testable import Strap

final class LiveStrainReconcileTests: XCTestCase {
    private let today = "2026-12-12"

    func testSyncedBatchRaisesRawSoLaterEffortStillCounts() throws {
        let low = try XCTUnwrap(WhoopDerivedStrain.raw(forScore: 3))
        let high = try XCTUnwrap(WhoopDerivedStrain.raw(forScore: 10))
        let result = try XCTUnwrap(WhoopDerivedStrain.reconcileLive(
            batch: 10, liveDateKey: today, todayKey: today, raw: low, score: 3))
        XCTAssertEqual(result.raw, high, accuracy: 1e-12)
        XCTAssertEqual(result.score, 10, accuracy: 1e-9)

        var raw = result.raw
        for _ in 0..<1800 {
            raw = WhoopDerivedStrain.accumulateStep(currentRaw: raw, hr: 170, deltaSeconds: 1,
                                                    restingHR: 60, maxHR: 190)
        }
        XCTAssertGreaterThan(try XCTUnwrap(WhoopDerivedStrain.display(raw: raw)), 10)
    }

    func testHigherLiveStateIsNeverLoweredOrAddedTwice() throws {
        let high = try XCTUnwrap(WhoopDerivedStrain.raw(forScore: 12))
        let result = try XCTUnwrap(WhoopDerivedStrain.reconcileLive(
            batch: 8, liveDateKey: today, todayKey: today, raw: high, score: 12))
        XCTAssertEqual(result.raw, high, accuracy: 1e-12)
        XCTAssertEqual(result.score, 12, accuracy: 1e-9)
        let repeated = try XCTUnwrap(WhoopDerivedStrain.reconcileLive(
            batch: 8, liveDateKey: today, todayKey: today, raw: result.raw, score: result.score))
        XCTAssertEqual(repeated.raw, high, accuracy: 1e-12)
        XCTAssertEqual(repeated.score, 12, accuracy: 1e-9)
    }

    func testNewDayUsesOnlyTodaysBatch() throws {
        let expected = try XCTUnwrap(WhoopDerivedStrain.raw(forScore: 4))
        for oldKey in ["2026-12-11", ""] {
            let result = try XCTUnwrap(WhoopDerivedStrain.reconcileLive(
                batch: 4, liveDateKey: oldKey, todayKey: today, raw: 0.01, score: 14))
            XCTAssertEqual(result.raw, expected, accuracy: 1e-12)
            XCTAssertEqual(result.score, 4, accuracy: 1e-9)
        }
    }

    func testInvalidBatchIsIgnored() {
        for invalid in [Double.nan, .infinity, -1, 22] {
            XCTAssertNil(WhoopDerivedStrain.reconcileLive(
                batch: invalid, liveDateKey: today, todayKey: today, raw: 0, score: nil))
        }
    }

    func testInvalidLiveStateDoesNotPoisonValidBatch() throws {
        let expected = try XCTUnwrap(WhoopDerivedStrain.raw(forScore: 8))
        let result = try XCTUnwrap(WhoopDerivedStrain.reconcileLive(
            batch: 8, liveDateKey: today, todayKey: today, raw: .nan, score: .infinity))
        XCTAssertEqual(result.raw, expected, accuracy: 1e-12)
        XCTAssertEqual(result.score, 8, accuracy: 1e-9)
    }

    func testAlreadyInconsistentLiveDisplayReseedsRaw() throws {
        let low = try XCTUnwrap(WhoopDerivedStrain.raw(forScore: 3))
        let high = try XCTUnwrap(WhoopDerivedStrain.raw(forScore: 12))
        let result = try XCTUnwrap(WhoopDerivedStrain.reconcileLive(
            batch: 8, liveDateKey: today, todayKey: today, raw: low, score: 12))
        XCTAssertEqual(result.raw, high, accuracy: 1e-12)
        XCTAssertEqual(result.score, 12, accuracy: 1e-9)
    }

    func testAuthoritativeCanonicalCorrectionUpdatesLiveStrainDownward() throws {
        let highRaw = try XCTUnwrap(WhoopDerivedStrain.raw(forScore: 14))
        let correctedRaw = try XCTUnwrap(WhoopDerivedStrain.raw(forScore: 8))
        let aligned = try XCTUnwrap(WhoopDerivedStrain.reconcileLive(
            batch: 8, liveDateKey: today, todayKey: today,
            raw: highRaw, score: 14, authoritativeBatch: true))
        XCTAssertEqual(aligned.raw, correctedRaw, accuracy: 1e-12)
        XCTAssertEqual(aligned.score, 8, accuracy: 1e-9)
    }
}
