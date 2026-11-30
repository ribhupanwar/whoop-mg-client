import XCTest
@testable import Strap

final class StressEngineV3Tests: XCTestCase {
    private let now = 1_800_000_000
    private var reference: StressEngineV3.Reference {
        StressEngineV3.Reference(hr: Array(repeating: [55.0, 65, 75], count: 6).flatMap { $0 },
            lnRMSSD: Array(repeating: [log(20.0), log(40.0), log(80.0)], count: 6).flatMap { $0 },
            days: 3, endUnix: now - 86400)
    }
    func testPercentileUsesMidRankAndRejectsInvalid() throws {
        XCTAssertEqual(try XCTUnwrap(StressEngineV3.percentile(2, in: [1,2,2,3])), 0.5)
        XCTAssertNil(StressEngineV3.percentile(.nan, in: [1]))
        XCTAssertNil(StressEngineV3.percentile(2, in: []))
    }
    func testLowerHRVIncreasesScoreAtFixedHR() throws {
        let a = try XCTUnwrap(StressEngineV3.score(hr: 70, rmssd: 20, motion: 0,
            reference: reference, unix: now, source: "test"))
        let b = try XCTUnwrap(StressEngineV3.score(hr: 70, rmssd: 80, motion: 0,
            reference: reference, unix: now, source: "test"))
        XCTAssertGreaterThan(a.index, b.index)
        let c = try XCTUnwrap(StressEngineV3.score(hr: 70, rmssd: 20, motion: 0.2,
            reference: reference, unix: now, source: "test"))
        XCTAssertLessThan(c.index, a.index)
    }
    func testNoMotionRequiresProvisionalAndNoInventedRR() throws {
        XCTAssertNil(StressEngineV3.score(hr: 70, rmssd: 20, motion: nil,
            reference: reference, unix: now, source: "test"))
        let live = try XCTUnwrap(StressEngineV3.score(hr: 70, rmssd: 20, motion: nil,
            reference: reference, unix: now, source: "test", provisional: true))
        XCTAssertEqual(live.confidence, "low")
        XCTAssertNil(live.motionG)
        XCTAssertNil(StressEngineV3.score(hr: 70, rmssd: nil, motion: nil,
            reference: reference, unix: now, source: "test", provisional: true))
        XCTAssertNil(StressEngineV3.score(hr: 70, rmssd: 20, motion: 0.5,
            reference: reference, unix: now, source: "test"))
    }
    func testColdStartAndExpiredReference() {
        let report = StressEngineV3.build(samples: [], sleep: [], workouts: [], nowUnix: now)
        XCTAssertNil(report.reference)
        XCTAssertTrue(report.points.isEmpty)
        XCTAssertNil(StressEngineV3.score(hr: 70, rmssd: 20, motion: 0,
            reference: reference, unix: now + 2 * 86400, source: "test"))
    }
    func testLiveOffWristAndWorkoutAreUnavailable() {
        XCTAssertNil(StressEngineV3.live(windows: LiveRRSourceWindows(), reference: reference,
            nowUnix: now, onWrist: false, workoutActive: false))
        XCTAssertNil(StressEngineV3.live(windows: LiveRRSourceWindows(), reference: reference,
            nowUnix: now, onWrist: true, workoutActive: true))
    }

    private func rows(start: Int, seconds: Int, hr: Int = 60, motion: Double? = 0.01) -> [V18Sample] {
        (0..<seconds).map { offset in
            let unix = start + offset
            return V18Sample(
                header: BandRecordHeader(version: 18, flags: 0x80, recordIndex: UInt32(unix),
                    unix: UInt32(unix), subsecQ15: 0),
                heartRate: hr, rrIntervalsMS: [offset.isMultiple(of: 2) ? 980 : 1020],
                dynamicAccelG: motion, gravityXG: nil, gravityYG: nil, gravityZG: nil,
                stepCounter: nil, stepCadence: nil, activityClass: 0,
                skinTempC: nil, tempAux1C: nil, tempAux2C: nil, sleepStateByte: nil,
                sleepState: nil, cardiacFlags: nil, hrQualityFlags: nil,
                spo2CandidateRaw: nil, spo2CandidatePct: nil, spo2CandidateKind: .absent,
                signalQualityLogVariance: nil, psnrB: nil, psnrA: nil, rrPaddingValid: true)
        }
    }
    func testHistoricalReplayHasPastOnlyCalibrationAndWorkoutGaps() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let calibration = (2...4).flatMap { day in
            rows(start: now - day * 86400, seconds: 2100)
        }
        let recent = rows(start: now - 600, seconds: 600, hr: 70)
        let baseline = StressEngineV3.build(samples: calibration + recent, sleep: [], workouts: [],
            nowUnix: now, calendar: utc)
        XCTAssertEqual(baseline.reference?.days, 3)
        XCTAssertLessThanOrEqual(try XCTUnwrap(baseline.reference).endUnix, now - 86400 - 300)
        XCTAssertFalse(baseline.points.isEmpty)
        XCTAssertTrue(baseline.points.allSatisfy { $0.unix <= now && (0...3).contains($0.index) })
        let duplicate = StressEngineV3.build(samples: calibration + recent + recent, sleep: [], workouts: [],
            nowUnix: now, calendar: utc)
        XCTAssertEqual(baseline, duplicate)
        let excluded = StressEngineV3.build(samples: calibration + recent, sleep: [],
            workouts: [(start: now - 600, end: now)], nowUnix: now, calendar: utc)
        XCTAssertEqual(baseline.reference, excluded.reference)
        XCTAssertTrue(excluded.points.isEmpty)
        let missingMotion = StressEngineV3.build(samples: calibration + rows(start: now - 600,
            seconds: 600, motion: nil), sleep: [], workouts: [], nowUnix: now, calendar: utc)
        XCTAssertTrue(missingMotion.points.isEmpty)
    }

    func testQualifiedLiveUsesOneTransportAndExpires() throws {
        var windows = LiveRRSourceWindows()
        for offset in 0..<240 {
            let unix = now - 239 + offset
            let sample = LiveSample(unix: unix, heartRate: 65,
                rrIntervalsMS: [offset.isMultiple(of: 2) ? 980 : 1020])
            for source in ["WHOOP Type-40", "Bluetooth 2A37"] {
                windows.ingest(LiveRRRecord.received(sample, source: source,
                    at: Date(timeIntervalSince1970: Double(unix))))
            }
        }
        let p = try XCTUnwrap(StressEngineV3.live(windows: windows, reference: reference,
            nowUnix: now, onWrist: true, workoutActive: false))
        XCTAssertEqual(p.unix, now)
        XCTAssertEqual(p.confidence, "low")
        XCTAssertNil(p.motionG)
        XCTAssertTrue(["WHOOP Type-40", "Bluetooth 2A37"].contains(p.source))
        XCTAssertNil(StressEngineV3.live(windows: windows, reference: reference,
            nowUnix: now + 30, onWrist: true, workoutActive: false))
    }
}
