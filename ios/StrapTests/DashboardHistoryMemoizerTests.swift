import XCTest
@testable import Strap

final class DashboardHistoryMemoizerTests: XCTestCase {
    private func day(_ key: String, restingHR: Double = 60) -> DayMetrics {
        DayMetrics(dateKey: key, state: "fixture", restingHR: restingHR, lnRMSSD: 4,
            hrvWindowSeconds: 300, sleepHours: 7, sleepStartUnix: nil, sleepEndUnix: nil,
            strain: 8, steps: 1000, sleepDurationReliable: true)
    }

    func testWindowPreservesRecordedDaysAndKeepsTodaySupplementOutOfArchive() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 16)))
        let archive = ["2025-01-01", "2026-12-03", "2026-12-09", "2026-12-10", "2026-12-15", "2026-12-17"].map { day($0) }
        let window = DashboardHistoryWindow(archive: archive, todaySupplement: day("2026-12-16"),
            window: 7, now: now, calendar: calendar)
        XCTAssertEqual(window.recent.map(\.dateKey), ["2026-12-10", "2026-12-15", "2026-12-16"])
        XCTAssertEqual(window.currentWeek, window.recent)
        XCTAssertEqual(window.precedingWeek.map(\.dateKey), ["2026-12-03", "2026-12-09"])
        XCTAssertNil(window.archiveByKey["2026-12-16"])
        XCTAssertNil(window.archiveByKey["2026-12-17"])
        XCTAssertEqual(window.archiveByKey.count, 2)
    }

    func testHistoryAndMissingRecoveryMemoizationInvalidateOnEveryExactInputChange() throws {
        let memo = DashboardHistoryMemoizer()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let calendar = Calendar(identifier: .gregorian)
        let initial = DashboardHistoryMemoizer.Revision(local: 1, imported: 1)
        let second = DashboardHistoryMemoizer.Revision(local: 2, imported: 1)
        let first = day("2026-12-14")
        let newer = day("2026-12-14", restingHR: 53)
        XCTAssertEqual(memo.days(revision: initial, local: [first], imported: [:]), [first])
        XCTAssertEqual(memo.days(revision: second, local: [newer], imported: [:]), [newer])
        var evaluations = 0
        func compute() -> Double? { evaluations += 1; return nil }
        for _ in 0..<5 {
            XCTAssertNil(memo.recovery(revision: initial, sleepNeedHours: 8, calendar: calendar,
                date: date, compute: compute))
        }
        XCTAssertEqual(evaluations, 1)
        XCTAssertNil(memo.recovery(revision: second, sleepNeedHours: 8, calendar: calendar,
            date: date, compute: compute))
        XCTAssertNil(memo.recovery(revision: second, sleepNeedHours: 9, calendar: calendar,
            date: date, compute: compute))
        let imported = DashboardHistoryMemoizer.Revision(local: 2, imported: 2)
        XCTAssertNil(memo.recovery(revision: imported, sleepNeedHours: 9, calendar: calendar,
            date: date, compute: compute))
        XCTAssertEqual(evaluations, 4)
    }

    // MARK: Incremental invalidation (Batch 5)

    private func imported(_ key: String, recovery: Double) -> WhoopImportedDay {
        var value = WhoopImportedDay(dateKey: key)
        value.recovery = recovery
        return value
    }

    private func keys(_ range: ClosedRange<Int>) -> [String] {
        range.map { String(format: "2026-11-%02d", $0) }
    }

    func testIncrementalUnionEqualsFullRebuildAcrossRandomEdits() {
        let memo = DashboardHistoryMemoizer()
        var local: [String: DayMetrics] = [:]
        var overlay: [String: WhoopImportedDay] = [:]
        var generator = SystemRandomNumberGenerator()
        for key in keys(1...28) { local[key] = day(key) }
        var number: UInt64 = 1
        _ = memo.days(revision: .init(local: number, imported: number), local: Array(local.values), imported: overlay)
        for _ in 0..<200 {
            number += 1
            let key = keys(1...30).randomElement(using: &generator)!
            switch Int.random(in: 0..<5, using: &generator) {
            case 0: local[key] = day(key, restingHR: Double(Int.random(in: 40...80, using: &generator)))
            case 1: local[key] = nil
            case 2: overlay[key] = imported(key, recovery: Double(Int.random(in: 1...99, using: &generator)))
            case 3: overlay[key] = nil
            default: break   // revision bump with identical data
            }
            let result = memo.days(revision: .init(local: number, imported: number),
                                   local: Array(local.values), imported: overlay)
            XCTAssertEqual(result, DashboardHistoryMemoizer.fullUnion(local: local, imported: overlay))
            XCTAssertEqual(result.map(\.dateKey), result.map(\.dateKey).sorted())
        }
        XCTAssertEqual(memo.fullRebuilds, 1, "only the first build is a full rebuild")
        XCTAssertGreaterThan(memo.incrementalUpdates, 100)
    }

    func testOnlyChangedDaysAreReportedAndLargeChangesFallBackToFullRebuild() {
        let memo = DashboardHistoryMemoizer()
        let all = keys(1...28).map { day($0) }
        _ = memo.days(revision: .init(local: 1, imported: 1), local: all, imported: [:])
        var edited = all
        edited[10] = day(edited[10].dateKey, restingHR: 49)
        _ = memo.days(revision: .init(local: 2, imported: 1), local: edited, imported: [:])
        XCTAssertEqual(memo.lastChangedKeys, [edited[10].dateKey])
        XCTAssertEqual(memo.fullRebuilds, 1)
        let bulk = (0..<(DashboardHistoryMemoizer.patchLimit + 5)).map { day(String(format: "2025-%04d", $0), restingHR: 50) }
        XCTAssertEqual(memo.days(revision: .init(local: 3, imported: 1), local: bulk, imported: [:]),
                       DashboardHistoryMemoizer.fullUnion(
                           local: Dictionary(uniqueKeysWithValues: bulk.map { ($0.dateKey, $0) }), imported: [:]))
        XCTAssertEqual(memo.fullRebuilds, 2)
    }

    func testRecoveryScoresBeforeAChangedDaySurviveAndLaterOnesAreRecomputed() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let memo = DashboardHistoryMemoizer()
        let days = keys(1...20).map { day($0) }
        let first = DashboardHistoryMemoizer.Revision(local: 1, imported: 1)
        _ = memo.days(revision: first, local: days, imported: [:])
        func date(_ d: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: d))! }
        var computed: [Int] = []
        func score(_ revision: DashboardHistoryMemoizer.Revision, _ d: Int) -> Double? {
            memo.recovery(revision: revision, sleepNeedHours: 8, calendar: calendar, date: date(d)) {
                computed.append(d); return Double(d)
            }
        }
        for d in [5, 10, 15, 20] { XCTAssertEqual(score(first, d), Double(d)) }
        XCTAssertEqual(computed, [5, 10, 15, 20])
        // Day 12 changes: scores for dates >= 12 are stale, earlier ones remain valid.
        var edited = days
        edited[11] = day("2026-11-12", restingHR: 44)
        let second = DashboardHistoryMemoizer.Revision(local: 2, imported: 1)
        _ = memo.days(revision: second, local: edited, imported: [:])
        computed.removeAll()
        for d in [5, 10, 15, 20] { XCTAssertEqual(score(second, d), Double(d)) }
        XCTAssertEqual(computed, [15, 20])
        // An imported-only change on day 18 leaves earlier scores alone too.
        let third = DashboardHistoryMemoizer.Revision(local: 2, imported: 2)
        _ = memo.days(revision: third, local: edited, imported: ["2026-11-18": imported("2026-11-18", recovery: 70)])
        computed.removeAll()
        for d in [5, 10, 15, 20] { _ = score(third, d) }
        XCTAssertEqual(computed, [20])
        // A revision bump with identical data keeps everything.
        let fourth = DashboardHistoryMemoizer.Revision(local: 3, imported: 2)
        _ = memo.days(revision: fourth, local: edited, imported: ["2026-11-18": imported("2026-11-18", recovery: 70)])
        computed.removeAll()
        for d in [5, 10, 15, 20] { _ = score(fourth, d) }
        XCTAssertTrue(computed.isEmpty)
    }

    func testSkippedRevisionsAccumulateTheEarliestChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let memo = DashboardHistoryMemoizer()
        let days = keys(1...20).map { day($0) }
        let r1 = DashboardHistoryMemoizer.Revision(local: 1, imported: 1)
        _ = memo.days(revision: r1, local: days, imported: [:])
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 8))!
        var evaluations = 0
        func score(_ r: DashboardHistoryMemoizer.Revision) {
            _ = memo.recovery(revision: r, sleepNeedHours: 8, calendar: calendar, date: date) { evaluations += 1; return 1 }
        }
        score(r1)
        var edited = days
        edited[14] = day("2026-11-15", restingHR: 50)           // later change first
        _ = memo.days(revision: .init(local: 2, imported: 1), local: edited, imported: [:])
        edited[2] = day("2026-11-03", restingHR: 51)            // earlier change second
        let r3 = DashboardHistoryMemoizer.Revision(local: 3, imported: 1)
        _ = memo.days(revision: r3, local: edited, imported: [:])
        score(r3)
        XCTAssertEqual(evaluations, 2, "the earlier change in the skipped chain invalidates day 8")
    }

    func testChangedSettingsOrCalendarAlwaysClearEverything() throws {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var tokyo = utc; tokyo.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 9 * 3600))
        let memo = DashboardHistoryMemoizer()
        let r = DashboardHistoryMemoizer.Revision(local: 1, imported: 1)
        _ = memo.days(revision: r, local: [day("2026-11-01")], imported: [:])
        let date = utc.date(from: DateComponents(year: 2026, month: 11, day: 8))!
        var evaluations = 0
        func score(_ need: Double, _ calendar: Calendar) {
            _ = memo.recovery(revision: r, sleepNeedHours: need, calendar: calendar, date: date) { evaluations += 1; return 1 }
        }
        score(8, utc); score(8, utc); XCTAssertEqual(evaluations, 1)
        score(8.5, utc); XCTAssertEqual(evaluations, 2)
        score(8.5, tokyo); XCTAssertEqual(evaluations, 3)
    }

    /// Recovery reads every local day, repeated keys included, so a change that
    /// a key-indexed diff cannot attribute must discard all cached scores.
    func testDuplicateLocalDayKeysDiscardEveryCachedRecoveryScore() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let memo = DashboardHistoryMemoizer()
        let base = keys(1...20).map { day($0) }
        let r1 = DashboardHistoryMemoizer.Revision(local: 1, imported: 1)
        _ = memo.days(revision: r1, local: base, imported: [:])
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3))!
        var evaluations = 0
        func score(_ r: DashboardHistoryMemoizer.Revision) {
            _ = memo.recovery(revision: r, sleepNeedHours: 8, calendar: calendar, date: date) { evaluations += 1; return 1 }
        }
        score(r1)
        // A repeated key appears, even though its last value is unchanged.
        let r2 = DashboardHistoryMemoizer.Revision(local: 2, imported: 1)
        _ = memo.days(revision: r2, local: base + [day("2026-11-19")], imported: [:])
        score(r2)
        XCTAssertEqual(evaluations, 2, "duplicates make the change unattributable")
        // The duplicate disappears again: still unattributable for one step.
        let r3 = DashboardHistoryMemoizer.Revision(local: 3, imported: 1)
        _ = memo.days(revision: r3, local: base, imported: [:])
        score(r3)
        XCTAssertEqual(evaluations, 3)
        // With no duplicates on either side attribution resumes.
        let r4 = DashboardHistoryMemoizer.Revision(local: 4, imported: 1)
        _ = memo.days(revision: r4, local: base, imported: [:])
        score(r4)
        XCTAssertEqual(evaluations, 3)
    }
}
