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

    func testLiveCalibrationRebuildsFromCompletedDaysWithoutHistoricalDrain() throws {
        let now = 1_800_000_000
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: Double(now))
        func day(_ offset: Int, hr: Double? = 65, ln: Double? = log(50)) throws -> DayMetrics {
            let dayDate = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: date))
            return DayMetrics(dateKey: JournalStore.dayKey(for: dayDate, calendar: calendar),
                state: "awake", restingHR: nil, lnRMSSD: nil, hrvWindowSeconds: 0,
                sleepHours: 0, sleepStartUnix: nil, sleepEndUnix: nil, strain: nil, steps: nil,
                awakeLnRMSSD: ln, awakeRestingHR: hr)
        }
        let valid = try [day(-1), day(-2), day(-3)]
        let invalid = try [day(0), day(1), day(-15), day(-4, hr: nil), day(-5, ln: nil)]
        let old = StressEngineV2.QuietAwakeReference(hrMean: 100, hrMAD: 4,
            lnRMSSDMedian: log(100), lnRMSSDMAD: 0.2, calibrationDays: 3,
            dateRangeStart: now - 3 * 86400, dateRangeEnd: now - 3600)
        func resolve(_ days: [DayMetrics], model: Int? = 1) -> StressEngineV2.QuietAwakeReference? {
            StressEngineV2.referenceForLive(summaryReference: old, summaryModelVersion: model,
                priorDays: days, nowUnix: now, calendar: calendar, reuseCalibration: false)
        }
        let rebuilt = try XCTUnwrap(resolve(valid + invalid))
        XCTAssertEqual(rebuilt.calibrationDays, 3)
        XCTAssertEqual(rebuilt.hrMean, 65)
        XCTAssertEqual(rebuilt.lnRMSSDMedian, log(50), accuracy: 1e-10)
        XCTAssertNil(resolve(invalid))
        XCTAssertNil(resolve(Array(valid.prefix(2))))
        XCTAssertNil(resolve(valid + [valid[0]]))
        XCTAssertEqual(resolve([], model: StressEngineV2.modelVersion), old)

        var windows = LiveRRSourceWindows()
        for offset in 0..<180 {
            let time = now - 179 + offset
            let sample = LiveSample(unix: time, heartRate: 60,
                rrIntervalsMS: [offset.isMultiple(of: 2) ? 980 : 1020])
            windows.ingest(LiveRRRecord.received(sample, source: "WHOOP Type-40",
                at: Date(timeIntervalSince1970: Double(time))))
        }
        let result = try XCTUnwrap(StressEngineV2.estimateLive(windows: windows,
            reference: rebuilt, nowUnix: now, onWrist: true, workoutActive: false))
        XCTAssertTrue(result.estimated)
        XCTAssertEqual(result.confidence, .low)
        XCTAssertEqual(result.measuredDurationSeconds, 0)
        XCTAssertNil(StressEngineV2.estimateLive(windows: windows, reference: rebuilt,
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
