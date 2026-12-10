import XCTest
@testable import Strap

final class StressLiveContinuityTests: XCTestCase {
    func testLiveRRIsQualifiedAndSourceSeparated() throws {
        let now = 1_800_000_000
        let reference = StressEngineV2.QuietAwakeReference(hrMean: 65, hrMAD: 4,
            lnRMSSDMedian: log(50), lnRMSSDMAD: 0.2, calibrationDays: 3,
            dateRangeStart: now - 3 * 86400, dateRangeEnd: now - 3600)
        var windows = LiveRRSourceWindows()
        for offset in 0..<180 {
            let time = now - 179 + offset
            let sample = LiveSample(unix: time, heartRate: 60,
                rrIntervalsMS: [offset.isMultiple(of: 2) ? 980 : 1020])
            for source in ["WHOOP Type-40", "Bluetooth 2A37"] {
                windows.ingest(LiveRRRecord.received(sample, source: source,
                    at: Date(timeIntervalSince1970: Double(time))))
            }
        }
        let result = try XCTUnwrap(StressEngineV2.estimateLive(windows: windows,
            reference: reference, nowUnix: now, onWrist: true, workoutActive: false))
        XCTAssertEqual(result.confidence, .low)
        XCTAssertEqual(result.measuredDurationSeconds, 0)
        XCTAssertTrue(result.estimated)
        XCTAssertGreaterThan(result.index, 0)
        let ln = try XCTUnwrap(Hrv.fromLiveSamples(
            windows.samplesBySource(at: now)[result.source.rawValue] ?? []).lnRMSSD)
        let shared = try XCTUnwrap(StressEngineV2.hybridDeviation(lnRMSSD: ln, hr: 60, reference: reference))
        XCTAssertEqual(try XCTUnwrap(result.unclampedScore), shared, accuracy: 1e-10)
        XCTAssertEqual(result.index, Stats.rounded(max(0, min(3, shared)), 2))
        XCTAssertLessThanOrEqual(result.rrBeats, 180)
        XCTAssertNil(StressEngineV2.estimateLive(windows: windows, reference: reference,
            nowUnix: now, onWrist: false, workoutActive: false))
        XCTAssertNil(StressEngineV2.estimateLive(windows: windows, reference: reference,
            nowUnix: now, onWrist: true, workoutActive: true))
        XCTAssertNil(StressEngineV2.estimateLive(windows: windows, reference: reference,
            nowUnix: now + 120, onWrist: true, workoutActive: false))
    }

    func testFutureAndExpiredCalibrationRejected() {
        let now = 1_800_000_000
        for end in [now + 1, now - 15 * 86400] {
            let ref = StressEngineV2.QuietAwakeReference(hrMean: 65, hrMAD: 4,
                lnRMSSDMedian: log(50), lnRMSSDMAD: 0.2, calibrationDays: 3,
                dateRangeStart: end - 3 * 86400, dateRangeEnd: end)
            XCTAssertFalse(StressEngineV2.validReference(ref, nowUnix: now))
        }
    }
}
