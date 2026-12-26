import Foundation
import XCTest
#if canImport(Strap)
@testable import Strap
#endif

/// Tiny synthetic contracts for the sorted/range allocation fast paths.
/// Tests assert existing evidence selection/calibration and score parity,
/// not clinical accuracy, model parity, or an on-device memory budget.
final class StressAllocationEquivalenceTests: XCTestCase {
    private let start = 1_790_000_100 // multiple of 300: exact existing bucket alignment
    private var now: Int { start + 6 * 86_400 + 300 }
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    private func row(_ unix: Int, hr: Int, rr: [Int], motion: Double?, index: UInt32? = nil) -> V18Sample {
        V18Sample(header: BandRecordHeader(version: 18, flags: 128,
            recordIndex: index ?? UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
            heartRate: hr, rrIntervalsMS: rr, dynamicAccelG: motion)
    }

    private func quietRows(_ start: Int, count: Int) -> [V18Sample] {
        (0..<count).map { i in
            row(start + i, hr: 62 + i % 7, rr: [800 + (i % 17) * 10], motion: 0.006)
        }
    }

    private func priorDays() -> [DayMetrics] {
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(now)))
        return (1...4).map { offset in
            let date = calendar.date(byAdding: .day, value: -offset, to: today)!
            return DayMetrics(dateKey: calendar.dateKey(for: date), state: "awake",
                restingHR: nil, lnRMSSD: nil, hrvWindowSeconds: 0, sleepHours: 0,
                sleepStartUnix: nil, sleepEndUnix: nil, strain: nil, steps: nil,
                awakeLnRMSSD: 3.7 + Double(offset) / 10, awakeRestingHR: 60 + Double(offset))
        }
    }

    func testV2ArchiveRangesRetainWholeRecordReplayPriorityAndCutoffs() {
        let rows = quietRows(now - 720, count: 720)
        let before = StressEngineV2.build(samples: rows, priorDays: priorDays(),
            nowUnix: now, calendar: calendar)
        XCTAssertNotNil(before.reference)
        XCTAssertTrue(before.minutes.contains { $0.method != .unavailable })
        let conflict = row(rows[300].unix, hr: 0, rr: [800, 810, 820], motion: nil)
        // V2 uses the prior whole-record winner, not a shared RR-only policy.
        // Valid original HR wins this richer but contact-invalid duplicate.
        let arbitrary = [row(0, hr: 65, rr: [800], motion: 0.01),
                         row(now + 1, hr: 65, rr: [800], motion: 0.01), conflict]
            + Array(rows.reversed())
        let after = StressEngineV2.build(samples: arbitrary, priorDays: priorDays(),
            nowUnix: now, calendar: calendar)
        XCTAssertEqual(before, after)
    }

    func testV2LiveSourceAdmissionAndMinuteGroupingRemainIdentical() {
        let rows = quietRows(now - 720, count: 720)
        let device = "synthetic-v2-fixture"
        let token = LiveRRRecord.stressDeviceToken(device)
        let other = LiveRRRecord.stressDeviceToken("synthetic-other-fixture")
        XCTAssertNotNil(token)
        XCTAssertNotEqual(token, other)
        let aligned = (now - 300) / 60 * 60
        func live(_ second: Int, _ source: String, _ rr: [Int],
                  _ scope: String?, received: Bool = true) -> LiveRRRecord {
            LiveRRRecord(id: "\(second):\(source):\(rr):\(String(describing:scope))",
                source: source, receivedAtUnix: received ? Double(second) : nil,
                sample: LiveSample(unix: second, heartRate: 77, rrIntervalsMS: rr),
                stressEligibleDeviceToken: scope)
        }
        let type40 = (0..<60).map { live(aligned + $0, "WHOOP Type-40", [820 + ($0 % 7) * 10], token) }
        let standard = (0..<30).map { live(aligned + $0, "Bluetooth 2A37", [850], token) }
        let disallowed = (0..<60).map { live(aligned + $0, "WHOOP Type-40", [600, 600], other) }
        let stale = live(aligned, "WHOOP Type-40", [900,900], token, received: false)
        // Fewer invalid RR values wins a same-second replay; no source merge.
        let poorer = live(aligned, "WHOOP Type-40", [820, 0], token)
        let expected = StressEngineV2.build(samples: rows, liveRecords: type40 + standard,
            priorDays: priorDays(), nowUnix: now, calendar: calendar, deviceID: device)
        let actual = StressEngineV2.build(samples: Array(rows.reversed()),
            liveRecords: [poorer, stale] + disallowed + Array((type40 + standard).reversed()),
            priorDays: priorDays(), nowUnix: now, calendar: calendar, deviceID: device)
        XCTAssertTrue(actual.minutes.contains { $0.source == .type40 })
        XCTAssertEqual(expected, actual)
    }

    func testV3CalibrationAndScoringPreserveAbsoluteBucketsAndRRTie() throws {
        var rows: [V18Sample] = []
        for day in 1...4 { rows += quietRows(start + day * 86_400, count: 2400) }
        rows += quietRows(now - 1800, count: 1800)
        let reference = try XCTUnwrap(StressEngineV3.buildCalibrationReference(
            samples: rows, sleep: [], workouts: [], nowUnix: now, calendar: calendar))
        let bounded = StressEngineV3.buildBoundedCalibrationReference(nowUnix: now,
            sleep: [], workouts: [], calendar: calendar) { lower, upper in
            // Deliberately offer one adjacent row: the preexisting loader
            // gate alone excludes it from this chunk, not a new policy.
            rows.filter { $0.unix >= lower - 1 && $0.unix <= upper + 1 }
        }
        XCTAssertEqual(reference, bounded)
        let before = StressEngineV3.build(samples: rows, sleep: [], workouts: [],
            nowUnix: now, calendar: calendar)
        XCTAssertFalse(before.points.isEmpty)
        let selected = rows[310]
        let poorer = row(selected.unix, hr: 99, rr: selected.rrIntervalsMS + [0], motion: 0.20)
        let replay = [poorer, row(now, hr: 90, rr: [800], motion: 0.006)] + Array(rows.reversed())
        XCTAssertEqual(reference, StressEngineV3.buildCalibrationReference(samples: replay,
            sleep: [], workouts: [], nowUnix: now, calendar: calendar))
        XCTAssertEqual(before, StressEngineV3.build(samples: replay, sleep: [], workouts: [],
            nowUnix: now, calendar: calendar))
    }

    func testV3CachedReferenceAndRecentRangeRemainEquivalent() {
        let rows = quietRows(now - 1800, count: 1800)
        let ref = StressEngineV3.Reference(hr: (0..<30).map { 60 + Double($0 % 9) },
            lnRMSSD: (0..<30).map { 3.7 + Double($0 % 11) / 20 }, days: 12,
            endUnix: now - StressEngineV3.horizon - StressEngineV3.window)
        let before = StressEngineV3.build(samples: rows, sleep: [], workouts: [],
            nowUnix: now, calendar: calendar, cachedReference: ref)
        XCTAssertEqual(before.reference, ref)
        XCTAssertFalse(before.points.isEmpty)
        let picked = rows[60]
        let poorer = row(picked.unix, hr: 80, rr: picked.rrIntervalsMS + [0], motion: 0.4)
        let arbitrary = [poorer, row(now, hr: 65, rr: [800], motion: 0.006)]
            + Array(rows.reversed())
        XCTAssertEqual(before, StressEngineV3.build(samples: arbitrary, sleep: [], workouts: [],
            nowUnix: now, calendar: calendar, cachedReference: ref))
    }
}
